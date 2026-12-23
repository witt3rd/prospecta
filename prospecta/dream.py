from __future__ import annotations

import ctypes
import datetime
import json
import math
import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, Sequence

from prospecta._filters import coerce_date, filter_fields, today as _today_in_tz
from prospecta.bank_defaults import effective_profile_config
from prospecta.db.queries import (
    REVIEW_HARMFUL_MIN,
    REVIEW_RECALLED_WITHOUT_USE_MIN,
)


def _load_core_ffi():
    try:
        from prospecta._core_ffi import call_lean_json, call_lean_str, init_lean_module, load_core_library
        return load_core_library, init_lean_module, call_lean_json, call_lean_str
    except ModuleNotFoundError:
        import importlib.util

        mod_path = Path(__file__).resolve().with_name("_core_ffi.py")
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.load_core_library, mod.init_lean_module, mod.call_lean_json, mod.call_lean_str


load_core_library, _init_lean_module, _call_lean_json, _call_lean_str = _load_core_ffi()


def _load_default_promote_used_min() -> int:
    lib = load_core_library(auto_build=True, verify_abi=True)
    fn = lib.prospecta_dream_default_promote_used_min
    fn.argtypes = []
    fn.restype = ctypes.c_uint32
    return int(fn())


DEFAULT_COSINE_THRESHOLD: float = 0.90
DEFAULT_JACCARD_THRESHOLD: float = 0.85
DEFAULT_PROMOTE_USED_MIN: int = _load_default_promote_used_min()

_TSV_TOKEN_RE = re.compile(r"'((?:[^']|'')*)'(?::[0-9A-Za-z,]+)?")
_FALLBACK_WORD_RE = re.compile(r"[a-z0-9_./-]+")


def _call_dream_json(sym_name: str, payload: dict[str, Any]) -> dict[str, Any]:
    lib = load_core_library(auto_build=True, verify_abi=True)
    _init_lean_module(lib, "initialize_ProspectaSpec_ProspectaSpec_FFI_Dream")
    resp = _call_lean_json(lib, sym_name, payload)
    if resp.get("status") != "ok":
        raise ValueError(resp.get("error") or f"{sym_name} FFI error")
    return resp


def parse_exact_tsv(val: Any, *, fallback_text: str | None = None) -> frozenset[str]:
    """Parse Postgres `exact_tsv::text` (or pre-parsed token collection) into lexemes."""
    if val is not None:
        if isinstance(val, (set, frozenset, list, tuple)):
            return frozenset(str(x).strip().lower() for x in val if str(x).strip())
        if isinstance(val, str):
            matches = _TSV_TOKEN_RE.findall(val)
            if matches:
                return frozenset(m.replace("''", "'").lower() for m in matches if m)
            toks = [t.strip().lower() for t in val.split() if t.strip()]
            if toks:
                return frozenset(toks)
    if fallback_text:
        return frozenset(_FALLBACK_WORD_RE.findall(fallback_text.lower()))
    return frozenset()


@dataclass(frozen=True)
class NoteSnapshot:
    """In-memory view of one document + its chunk vector/exact_tsv + Slice 2 accounting."""

    bank_id: str
    document_id: str
    source: str
    content: str
    embedding: list[float] | None = None
    exact_tokens: frozenset[str] = field(default_factory=frozenset)
    considered: int = 0
    recalled: int = 0
    used: int = 0
    harmful: int = 0
    verification_status: str = "unverified"
    metadata: dict[str, Any] = field(default_factory=dict)
    tags: list[str] = field(default_factory=list)
    created_on: datetime.date | str | None = None
    created_at: datetime.datetime | datetime.date | str | None = None


@dataclass
class DreamCluster:
    """A connected component of near-duplicate notes."""

    notes: list[NoteSnapshot]
    canonical: NoteSnapshot
    duplicates: list[NoteSnapshot]
    max_cosine: float
    max_exact_jaccard: float
    match_signals: tuple[str, ...]


@dataclass
class DreamProposal:
    """Typed consolidation proposal emitted by the dreaming engine."""

    proposal_id: str
    kind: str
    bank_id: str
    target_bank_id: str | None
    action: str
    reason: str
    dry_run: bool
    applied: bool
    auto_apply_allowed: bool
    blocked_reason: str | None
    evidence: dict[str, Any]
    provenance: dict[str, Any]


def _note_date(note: NoteSnapshot) -> datetime.date | None:
    """Resolve a note's effective date (`created_on`, metadata date, or `created_at` date)."""
    d = coerce_date(note.created_on)
    if d is not None:
        return d
    if isinstance(note.metadata, dict):
        d = filter_fields(note.metadata).get("created_on")
        if d is not None:
            return d
    return coerce_date(note.created_at)


def _lean_note_payload(note: NoteSnapshot, *, include_cluster_fields: bool = False) -> dict[str, Any]:
    d = _note_date(note)
    payload: dict[str, Any] = {
        "document_id": note.document_id,
        "source": note.source,
        "considered": int(note.considered),
        "recalled": int(note.recalled),
        "used": int(note.used),
        "harmful": int(note.harmful),
        "verification_status": note.verification_status,
        "date": d.isoformat() if d is not None else None,
        "created_on_days": d.toordinal() if d is not None else None,
    }
    if include_cluster_fields:
        values = [float(x) for x in note.embedding] if note.embedding is not None else []
        payload["raw_embedding"] = values if values and all(map(math.isfinite, values)) else None
        payload["exact_tokens"] = sorted(note.exact_tokens)
    return payload


def cluster_near_duplicates(
    notes: Sequence[NoteSnapshot],
    *,
    cosine_threshold: float = DEFAULT_COSINE_THRESHOLD,
    jaccard_threshold: float = DEFAULT_JACCARD_THRESHOLD,
    include_superseded: bool = False,
    include_harmful: bool = True,
) -> list[DreamCluster]:
    """Cluster eligible notes into near-duplicate groups using Lean FFI (`clusterNearDuplicates`)."""
    if len(notes) < 2:
        return []
    resp = _call_dream_json(
        "prospecta_lean_dream_cluster_near_duplicates_json",
        {
            "cosine_threshold": float(cosine_threshold),
            "jaccard_threshold": float(jaccard_threshold),
            "include_superseded": bool(include_superseded),
            "include_harmful": bool(include_harmful),
            "notes": [_lean_note_payload(n, include_cluster_fields=True) for n in notes],
        },
    )
    by_id = {n.document_id: n for n in notes}
    clusters: list[DreamCluster] = []
    for lc in resp["clusters"]:
        ranked = [by_id[did] for did in lc["note_ids"]]
        canonical = by_id[lc["canonical_id"]]
        duplicates = [by_id[did] for did in lc["duplicate_ids"]]
        clusters.append(
            DreamCluster(
                notes=ranked,
                canonical=canonical,
                duplicates=duplicates,
                max_cosine=float(lc["max_cosine"]),
                max_exact_jaccard=float(lc["max_exact_jaccard"]),
                match_signals=tuple(lc["match_signals"]),
            )
        )
    return clusters


def plan_dream(
    notes: Sequence[NoteSnapshot],
    *,
    bank_id: str,
    profile: str,
    profile_config: dict[str, Any] | None = None,
    target_bank_id: str | None = None,
    dry_run: bool = True,
    cosine_threshold: float = DEFAULT_COSINE_THRESHOLD,
    jaccard_threshold: float = DEFAULT_JACCARD_THRESHOLD,
    promote_used_min: int = DEFAULT_PROMOTE_USED_MIN,
    include_superseded: bool = False,
    include_harmful: bool = True,
    as_of_date: datetime.date | None = None,
) -> tuple[list[DreamCluster], list[DreamProposal]]:
    """Return proposals, never applied, even when previewing an apply request."""
    effective_profile_config(profile, profile_config)  # validate the supplied profile
    result = _compile(notes, bank_id, profile, profile_config, target_bank_id, dry_run,
                      cosine_threshold, jaccard_threshold, promote_used_min, include_superseded,
                      include_harmful, as_of_date, preview=True)
    report = json.loads(result['report'])
    proposals = [DreamProposal(**p) for p in report['proposals']]
    by_id = {n.document_id: n for n in notes}
    clusters = []
    for p in proposals:
        if p.kind == 'merge':
            ranked = [by_id[key] for key in p.provenance['source_document_ids']]
            clusters.append(DreamCluster(ranked, ranked[0], ranked[1:],
                                        float(p.evidence['max_cosine']), float(p.evidence['max_exact_jaccard']),
                                        tuple(p.evidence['match_signals'])))
    return clusters, proposals


def _compile(notes, bank, profile, stored, target, dry_run, cosine, jaccard, promote_min,
             superseded, harmful, as_of, *, preview):
    return _call_dream_json('prospecta_lean_dream_python', {
        'bank_id': bank, 'profile': profile, 'stored': stored or {}, 'target_bank_id': target,
        'dry_run': dry_run, 'preview': preview, 'cosine_threshold': float(cosine),
        'jaccard_threshold': float(jaccard), 'promote_used_min': promote_min,
        'include_superseded': superseded, 'include_harmful': harmful,
        'as_of': (as_of or _today_in_tz()).toordinal(),
        'notes': [_lean_note_payload(n, include_cluster_fields=True) for n in notes],
    })
