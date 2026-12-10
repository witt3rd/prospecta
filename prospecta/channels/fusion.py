"""Weighted reciprocal-rank fusion at document level (design 8.2):
score(d) = sum_c w_c / (k + rank_c(d)); ties broken by source name. With `hybrid_chunk` as the one
channel the fused order is that channel's own document order, scored w / (k + rank).

Weighted RRF fusion is implemented in Lean 4.35 (`ProspectaSpec.FFI.Fusion`)
and invoked via `libprospecta_core` FFI (`prospecta._core_ffi`)."""
from __future__ import annotations

from dataclasses import dataclass, field
from fractions import Fraction

from prospecta.channels.base import Candidate


def _load_core_ffi():
    try:
        from prospecta import _core_ffi
        return _core_ffi
    except ModuleNotFoundError:
        import importlib.util
        from pathlib import Path

        mod_path = Path(__file__).resolve().parent.parent / "_core_ffi.py"
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod


_core_ffi = _load_core_ffi()


@dataclass(frozen=True)
class FusedDoc:
    document_id: str
    source: str
    score: float
    best: Candidate                       # the evidence child
    ranks: dict[str, int] = field(default_factory=dict)     # channel -> rank
    scores: dict[str, float] = field(default_factory=dict)  # channel -> own score


def _fusion_lib():
    lib = _core_ffi.load_core_library(auto_build=True, verify_abi=True)
    _core_ffi.init_lean_module(lib, "initialize_ProspectaSpec_ProspectaSpec_FFI_Fusion")
    return lib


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
    resp = _core_ffi.call_lean_json(lib, "prospecta_lean_fusion_fuse_json", payload)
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
