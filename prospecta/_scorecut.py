"""Score-based candidate pools (captain's rule): what a stage SEES is decided by
a score relative to the best, never by a magic count. The only bound is the
physical context window of the model that reads it; a set that exceeds the
window is split into batches (map-reduce), never truncated.

Scoring & batching policy is implemented in Lean 4.35 (`ProspectaSpec.FFI.Scorecut`)
and invoked via `libprospecta_core` FFI (`prospecta._core_ffi`)."""
from __future__ import annotations

import ctypes
import json
from fractions import Fraction
from typing import Callable, Sequence, TypeVar

def _load_core_ffi():
    try:
        from prospecta._core_ffi import load_core_library
        return load_core_library
    except ModuleNotFoundError:
        import importlib.util
        from pathlib import Path

        mod_path = Path(__file__).resolve().with_name("_core_ffi.py")
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.load_core_library


load_core_library = _load_core_ffi()

T = TypeVar("T")

# Claude Sonnet 5.5 context window: 200,000 tokens (same figure and 4 chars/token
# estimate as _synth.DEFAULT_CONTEXT_TOKENS).
SONNET_CONTEXT_TOKENS = 200_000
RESERVED_TOKENS = 4_000        # template, question and answer
CHARS_PER_TOKEN = 4

# Defaults chosen from the v0.2 eval design (docs/limits.md).
# Pool cut = the size of the RERANK input only (quality/cost knob): fused score >= 0.15 x
# best fused (the scout's knee); configurable down to 0.05 (recall_config.rerank.min_rel_score).
POOL_MIN_REL = 0.15
# Recall depths: the named rerank-pool cut. `standard` is the default (automatic per-turn
# recall); `deep` is for explicit recall and for set / discovery questions.
DEPTHS = {"standard": POOL_MIN_REL, "deep": 0.05}
DEFAULT_DEPTH = "standard"

_DEPTH_TO_CODE = {None: -1, "standard": 0, "deep": 1}
_CODE_TO_DEPTH = {0: "standard", 1: "deep"}
_BOUND_LIBS: set[int] = set()


def _scorecut_lib() -> ctypes.CDLL:
    lib = load_core_library(auto_build=True, verify_abi=True)
    key = id(lib)
    if key not in _BOUND_LIBS:
        lib.prospecta_scorecut_estimate_tokens_len.argtypes = [ctypes.c_uint64]
        lib.prospecta_scorecut_estimate_tokens_len.restype = ctypes.c_uint64

        lib.prospecta_scorecut_resolve_depth.argtypes = [ctypes.c_int32, ctypes.c_int32]
        lib.prospecta_scorecut_resolve_depth.restype = ctypes.c_int32

        lib.prospecta_scorecut_pool_min_rel_json.argtypes = [ctypes.c_char_p]
        lib.prospecta_scorecut_pool_min_rel_json.restype = ctypes.c_void_p

        lib.prospecta_scorecut_rel_cut_json.argtypes = [ctypes.c_char_p]
        lib.prospecta_scorecut_rel_cut_json.restype = ctypes.c_void_p

        lib.prospecta_scorecut_split_batches_json.argtypes = [ctypes.c_char_p]
        lib.prospecta_scorecut_split_batches_json.restype = ctypes.c_void_p
        _BOUND_LIBS.add(key)
    return lib


def _call_json(fn, payload: dict) -> dict:
    lib = _scorecut_lib()
    raw_req = json.dumps(payload).encode("utf-8")
    ptr = fn(raw_req)
    if not ptr:
        raise RuntimeError("libprospecta_core scorecut FFI returned NULL")
    try:
        raw_resp = ctypes.cast(ptr, ctypes.c_char_p).value
        if raw_resp is None:
            raise RuntimeError("libprospecta_core scorecut FFI returned empty response")
        resp = json.loads(raw_resp.decode("utf-8"))
    finally:
        lib.prospecta_core_free(ptr)
    if resp.get("status") != "ok":
        raise ValueError(resp.get("error") or "scorecut FFI error")
    return resp


def _to_exact_rat(value: float | int) -> dict[str, int]:
    f = Fraction(value).limit_denominator(10_000_000)
    return {"num": int(f.numerator), "den": int(f.denominator)}


def check_depth(depth: str | None) -> str | None:
    """None (unset) or a valid depth name; anything else is a ValueError."""
    if depth is not None and (not isinstance(depth, str) or depth not in _DEPTH_TO_CODE):
        raise ValueError(f"depth must be one of {sorted(DEPTHS)}, got {depth!r}")
    return depth


def resolve_depth(depth: str | None, recall_cfg: dict | None) -> str:
    """Per-call depth, else the bank's recall_config.depth, else standard."""
    d = check_depth(depth)
    cd = check_depth((recall_cfg or {}).get("depth"))
    lib = _scorecut_lib()
    code = int(lib.prospecta_scorecut_resolve_depth(_DEPTH_TO_CODE[d], _DEPTH_TO_CODE[cd]))
    if code not in _CODE_TO_DEPTH:
        raise ValueError(f"invalid depth resolution from libprospecta_core: {code}")
    return _CODE_TO_DEPTH[code]


def pool_min_rel(depth: str | None, recall_cfg: dict | None) -> float:
    """Rerank pool cut: an explicit per-call depth wins, then an explicit
    recall_config.rerank.min_rel_score, then the bank's default depth."""
    lib = _scorecut_lib()
    explicit = ((recall_cfg or {}).get("rerank") or {}).get("min_rel_score")
    cfg_depth = (recall_cfg or {}).get("depth")
    resp = _call_json(
        lib.prospecta_scorecut_pool_min_rel_json,
        {
            "depth": depth,
            "cfg_explicit": None if explicit is None else _to_exact_rat(float(explicit)),
            "cfg_depth": cfg_depth,
        },
    )
    rat = resp["pool_min_rel"]
    return float(rat["num"]) / float(rat["den"])


def rel_cut(items: Sequence[T], score: Callable[[T], float], rel: float) -> list[T]:
    """Items (any order) whose score >= rel x the best score, in the given order.
    A best score <= 0 gives no basis for a relative cut: everything qualifies."""
    if not items:
        return []
    seq = list(items)
    lib = _scorecut_lib()
    resp = _call_json(
        lib.prospecta_scorecut_rel_cut_json,
        {
            "rel": _to_exact_rat(float(rel)),
            "items": [
                {"id": str(idx), "score": _to_exact_rat(float(score(it)))}
                for idx, it in enumerate(seq)
            ],
        },
    )
    return [seq[int(item_id)] for item_id in resp["kept_ids"]]


def estimate_tokens(text: str) -> int:
    lib = _scorecut_lib()
    return int(lib.prospecta_scorecut_estimate_tokens_len(len(text)))


def split_batches(items: Sequence[T], text_of: Callable[[T], str],
                  budget_tokens: int = SONNET_CONTEXT_TOKENS - RESERVED_TOKENS) -> list[list[T]]:
    """Consecutive batches that each fit `budget_tokens`; one item is never cut
    (a lone item over the budget gets a batch of its own)."""
    if not items:
        return []
    seq = list(items)
    lib = _scorecut_lib()
    resp = _call_json(
        lib.prospecta_scorecut_split_batches_json,
        {
            "budget_tokens": int(budget_tokens),
            "items": [
                {"id": str(idx), "char_len": len(text_of(it))}
                for idx, it in enumerate(seq)
            ],
        },
    )
    return [[seq[int(item_id)] for item_id in batch] for batch in resp["batches"]]
