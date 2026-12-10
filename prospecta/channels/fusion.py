"""Weighted reciprocal-rank fusion at document level (design 8.2):
score(d) = sum_c w_c / (k + rank_c(d)); ties broken by source name. With `hybrid_chunk` as the one
channel the fused order is that channel's own document order, scored w / (k + rank).

Weighted RRF fusion is implemented in Lean 4.35 (`ProspectaSpec.FFI.Fusion`)
and invoked via `libprospecta_core` FFI (`prospecta._core_ffi`)."""
from __future__ import annotations

import ctypes
import json
from dataclasses import dataclass, field
from fractions import Fraction

from prospecta.channels.base import Candidate


def _load_core_ffi():
    try:
        from prospecta._core_ffi import load_core_library
        return load_core_library
    except ModuleNotFoundError:
        import importlib.util
        from pathlib import Path

        mod_path = Path(__file__).resolve().parent.parent / "_core_ffi.py"
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.load_core_library


load_core_library = _load_core_ffi()

_INITIALIZED_LIBS: set[int] = set()
_LEAN_STR_DATA_OFFSET = ctypes.sizeof(ctypes.c_size_t) * 4


@dataclass(frozen=True)
class FusedDoc:
    document_id: str
    source: str
    score: float
    best: Candidate                       # the evidence child
    ranks: dict[str, int] = field(default_factory=dict)     # channel -> rank
    scores: dict[str, float] = field(default_factory=dict)  # channel -> own score


def _fusion_lib() -> ctypes.CDLL:
    lib = load_core_library(auto_build=True, verify_abi=True)
    key = id(lib)
    if key not in _INITIALIZED_LIBS:
        lib.lean_mk_string.argtypes = [ctypes.c_char_p]
        lib.lean_mk_string.restype = ctypes.c_void_p

        lib.lean_dec_ref_cold.argtypes = [ctypes.c_void_p]
        lib.lean_dec_ref_cold.restype = None

        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Fusion.argtypes = [ctypes.c_uint8]
        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Fusion.restype = ctypes.c_void_p

        res = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Fusion(1)
        if res:
            tag = ctypes.c_uint8.from_address(res + 7).value
            lib.lean_dec_ref_cold(res)
            if tag != 0:
                raise RuntimeError(f"initialize_ProspectaSpec_ProspectaSpec_FFI_Fusion failed with tag={tag}")

        lib.prospecta_lean_fusion_fuse_json.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_fusion_fuse_json.restype = ctypes.c_void_p

        lib.prospecta_lean_fusion_default_rrf_k.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_fusion_default_rrf_k.restype = ctypes.c_uint32

        _INITIALIZED_LIBS.add(key)
    return lib


def _mk_lean_str(lib: ctypes.CDLL, value: str) -> ctypes.c_void_p:
    ptr = lib.lean_mk_string(value.encode("utf-8"))
    if not ptr:
        raise RuntimeError("lean_mk_string returned NULL")
    return ptr


def _read_and_dec_lean_str(lib: ctypes.CDLL, obj: ctypes.c_void_p) -> str:
    if not obj:
        raise RuntimeError("Lean fusion FFI returned NULL string object")
    try:
        raw = ctypes.c_char_p(obj + _LEAN_STR_DATA_OFFSET).value
        if raw is None:
            raise RuntimeError("Lean fusion FFI returned empty string buffer")
        return raw.decode("utf-8")
    finally:
        lib.lean_dec_ref_cold(obj)


def _to_exact_rat(value: float | int) -> dict[str, int]:
    f = Fraction(value).limit_denominator(10_000_000)
    return {"num": int(f.numerator), "den": int(f.denominator)}


def _from_exact_rat(rat: dict[str, int]) -> float:
    return float(rat["num"]) / float(rat["den"])


def fuse(
    lists: dict[str, list[Candidate]],
    weights: dict[str, float],
    *,
    k: int = 60,
    pool: int | None = None,
) -> list[FusedDoc]:
    """Fuse per-channel candidate lists. Channels with weight 0 (or absent
    from `weights`) contribute nothing. A document appearing twice in one
    channel counts once, at its best (lowest) rank. `pool` None (default)
    returns every fused document; the score cut is the caller's (stages)."""
    if k < 0:
        raise ValueError(f"k must be non-negative, got {k!r}")
    if pool is not None and pool < 0:
        raise ValueError(f"pool must be non-negative, got {pool!r}")

    cand_by_key: dict[tuple[str, str, str | None, int], Candidate] = {}
    lean_lists: dict[str, list[dict]] = {}
    for ch, cands in lists.items():
        items: list[dict] = []
        for c in cands:
            cand_by_key.setdefault((c.channel, c.document_id, c.item_id, c.rank), c)
            items.append({
                "document_id": c.document_id,
                "item_id": c.item_id,
                "source": c.source,
                "channel": c.channel,
                "rank": int(c.rank),
                "score": _to_exact_rat(float(c.score)),
                "evidence": c.evidence,
            })
        lean_lists[ch] = items

    payload = {
        "lists": lean_lists,
        "weights": {ch: _to_exact_rat(float(w)) for ch, w in weights.items()},
        "k": int(k),
        "pool": int(pool) if pool is not None else None,
    }

    lib = _fusion_lib()
    req_obj = _mk_lean_str(lib, json.dumps(payload))
    resp = json.loads(_read_and_dec_lean_str(lib, lib.prospecta_lean_fusion_fuse_json(req_obj)))
    if resp.get("status") != "ok":
        raise ValueError(resp.get("error") or "fusion FFI error")

    out: list[FusedDoc] = []
    for entry in resp["fused"]:
        b = entry["best"]
        best = cand_by_key.get((b["channel"], b["document_id"], b["item_id"], b["rank"]))
        if best is None:
            best = Candidate(
                document_id=b["document_id"],
                item_id=b["item_id"],
                source=b["source"],
                channel=b["channel"],
                rank=b["rank"],
                score=_from_exact_rat(b["score"]),
                evidence=b["evidence"],
            )
        out.append(FusedDoc(
            document_id=entry["document_id"],
            source=entry["source"],
            score=_from_exact_rat(entry["score"]),
            best=best,
            ranks={ch: int(r) for ch, r in entry["ranks"].items()},
            scores={ch: _from_exact_rat(r) for ch, r in entry["scores"].items()},
        ))
    return out
