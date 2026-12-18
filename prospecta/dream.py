"""Offline dreaming and consolidation engine for prospecta (PROSPECTA-P0 Slice 3).

Clusters near-duplicate notes via pgvector (cosine similarity on stored embeddings)
and exact_tsv (lexical Jaccard over stored unstemmed word vectors), then emits typed
consolidation proposals driven by Slice 2 recall accounting (`note_accounting`):

  - `merge`: collapse a near-duplicate cluster onto the best-accounted canonical note
  - `retire`: mark harmful or recalled-without-use notes as superseded (evidence-gated,
    never calendar-based)
  - `promote_from_staging`: promote verified or used notes from a `staging` bank into
    a target bank

Near-duplicate clustering, windowing, proposal planning, and policy-gated proposal
application are implemented in Lean 4.35 (`ProspectaSpec.FFI.Dream`) and invoked via
`libprospecta_core` FFI (`prospecta._core_ffi`).

Invariants:
  - `dry_run=True` is the default everywhere (library, CLI, HTTP).
  - Provenance is always preserved (`source_document_ids`, `sources`, origin bank/source).
  - Auto-retirement is gated by `effective_profile_config(profile, profile_config)["auto_retire"]`;
    `lived_experience` banks are NEVER auto-retired, even when `dry_run=False`.
  - When `effective_profile_config(profile, profile_config)["window"]` is configured (a positive
    int number of days), dreaming scopes clustering and proposals to notes dated within the
    trailing `window` days (`0 <= (as_of - note_date).days <= window`); undated notes are
    excluded from the windowed pass.
"""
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
    record_recall_feedback,
    validate_bank_id,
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


PROPOSAL_TYPES: tuple[str, ...] = ("merge", "retire", "promote_from_staging")

DEFAULT_COSINE_THRESHOLD: float = 0.90
DEFAULT_JACCARD_THRESHOLD: float = 0.85
DEFAULT_PROMOTE_USED_MIN: int = _load_default_promote_used_min()
DEFAULT_SCAN_LIMIT: int = 500

_TSV_TOKEN_RE = re.compile(r"'((?:[^']|'')*)'(?::[0-9A-Za-z,]+)?")
_FALLBACK_WORD_RE = re.compile(r"[a-z0-9_./-]+")


def _call_dream_json(sym_name: str, payload: dict[str, Any]) -> dict[str, Any]:
    lib = load_core_library(auto_build=True, verify_abi=True)
    _init_lean_module(lib, "initialize_ProspectaSpec_ProspectaSpec_FFI_Dream")
    resp = _call_lean_json(lib, sym_name, payload)
    if resp.get("status") != "ok":
        raise ValueError(resp.get("error") or f"{sym_name} FFI error")
    return resp


def _parse_vector(val: Any) -> list[float] | None:
    """Parse a stored pgvector value (list, tuple, ndarray, or '[...]' string)."""
    if val is None:
        return None
    if isinstance(val, str):
        s = val.strip()
        if not (s.startswith("[") and s.endswith("]")):
            return None
        inner = s[1:-1].strip()
        if not inner:
            return None
        try:
            vec = [float(x) for x in inner.split(",")]
        except ValueError:
            return None
    elif isinstance(val, (list, tuple)):
        try:
            vec = [float(x) for x in val]
        except (TypeError, ValueError):
            return None
    elif hasattr(val, "tolist"):
        try:
            vec = [float(x) for x in val.tolist()]
        except (TypeError, ValueError):
            return None
    else:
        return None
    if not vec or not all(math.isfinite(x) for x in vec):
        return None
    return vec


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


_NOTE_COUNTS = ('notes_active', 'notes_superseded', 'notes_harmful', 'superseded_excluded', 'harmful_excluded')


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

    @property
    def is_superseded(self) -> bool:
        return self.verification_status == "superseded"

    @property
    def is_harmful(self) -> bool:
        return self.harmful >= REVIEW_HARMFUL_MIN or self.verification_status == "harmful"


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

    def to_dict(self) -> dict[str, Any]:
        return {
            "proposal_id": self.proposal_id,
            "kind": self.kind,
            "bank_id": self.bank_id,
            "target_bank_id": self.target_bank_id,
            "action": self.action,
            "reason": self.reason,
            "dry_run": self.dry_run,
            "applied": self.applied,
            "auto_apply_allowed": self.auto_apply_allowed,
            "blocked_reason": self.blocked_reason,
            "evidence": self.evidence,
            "provenance": self.provenance,
        }


@dataclass
class DreamReport:
    """Complete result of a dreaming pass."""

    bank_id: str
    profile: str
    target_bank_id: str | None
    dry_run: bool
    notes_scanned: int
    clusters_found: int
    proposals: list[DreamProposal]
    include_superseded: bool = False
    include_harmful: bool = True
    notes_active: int = 0
    notes_superseded: int = 0
    notes_harmful: int = 0
    superseded_excluded: int = 0
    harmful_excluded: int = 0

    def summary(self) -> dict[str, int]:
        lib = load_core_library(auto_build=True, verify_abi=True)
        counts = _call_lean_json(lib, 'prospecta_lean_dream_counts', [p.to_dict() for p in self.proposals])
        if 'error' in counts:
            raise ValueError(counts['error'])
        return {'notes_scanned': self.notes_scanned, 'clusters_found': self.clusters_found,
                **{k: getattr(self, k) for k in _NOTE_COUNTS}, **counts}

    def to_dict(self) -> dict[str, Any]:
        return {
            "status": "ok",
            "bank_id": self.bank_id,
            "profile": self.profile,
            "target_bank_id": self.target_bank_id,
            "dry_run": self.dry_run,
            "include_superseded": self.include_superseded,
            "include_harmful": self.include_harmful,
            "notes_scanned": self.notes_scanned,
            "clusters_found": self.clusters_found,
            "summary": self.summary(),
            "proposals": [p.to_dict() for p in self.proposals],
        }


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


def fetch_dream_notes(conn, *, bank_id: str, limit: int = DEFAULT_SCAN_LIMIT) -> tuple[str, dict[str, Any], list[NoteSnapshot]]:
    """Load bank profile + active documents with pgvector embedding, exact_tsv, and Slice 2 accounting."""
    validate_bank_id(bank_id)
    with conn.cursor() as cur:
        cur.execute(
            "SELECT bank_id, profile, profile_config FROM banks WHERE bank_id = %s",
            (bank_id,),
        )
        bank_row = cur.fetchone()
        if bank_row is None:
            raise ValueError(f"no such bank: {bank_id}")
        profile = bank_row[1] or "task_domain"
        profile_config = bank_row[2] if isinstance(bank_row[2], dict) else {}

        lib = load_core_library(auto_build=True, verify_abi=True)
        cur.execute(
            _call_lean_str(lib, "prospecta_lean_dream_snapshot_sql", "psycopg"),
            {"bank_id": bank_id, "limit": int(limit)},
        )
        rows = cur.fetchall()

    notes: list[NoteSnapshot] = []
    for r in rows:
        if len(r) >= 14:
            doc_id, source, text, meta, tags, emb, tsv_text, cons, rec, used, harm, status, created_on, created_at = r[:14]
        else:
            doc_id, source, text, meta, tags, emb, tsv_text, cons, rec, used, harm, status = r
            created_on, created_at = None, None
        text_str = text if isinstance(text, str) else str(text or "")
        notes.append(
            NoteSnapshot(
                bank_id=bank_id,
                document_id=str(doc_id),
                source=source or str(doc_id),
                content=text_str,
                embedding=_parse_vector(emb),
                exact_tokens=parse_exact_tsv(tsv_text, fallback_text=text_str),
                considered=int(cons or 0),
                recalled=int(rec or 0),
                used=int(used or 0),
                harmful=int(harm or 0),
                verification_status=status or "unverified",
                metadata=dict(meta) if isinstance(meta, dict) else {},
                tags=list(tags) if isinstance(tags, (list, tuple)) else [],
                created_on=created_on,
                created_at=created_at,
            )
        )
    return profile, profile_config, notes


def _execute(conn, bank_id, notes, plan, promote_fn) -> DreamReport:
    """Interpret only the compiled plan. Caller owns transaction and rollback."""
    lib = load_core_library(auto_build=True, verify_abi=True)
    by_id = {n.document_id: n for n in notes}
    receipts = []
    pending = None
    for step in plan['steps']:
        op, key = step['op'], step['document_id']
        if pending is not None and (op != 'feedback' or key != pending):
            raise RuntimeError('promotion feedback out of order')
        if op == 'annotate':
            with conn.cursor() as cur:
                cur.execute(step['sql'], (step['metadata'], bank_id, key))
                if cur.rowcount != 1:
                    raise RuntimeError('merge target unavailable')
        elif op == 'promote':
            receipt = promote_fn(by_id[key], step['target']) if promote_fn else None
            if not isinstance(receipt, str) or not receipt:
                raise RuntimeError('promotion returned no document')
            receipts.append(receipt)
            pending = key
        elif op == 'feedback':
            context = step['context']
            if pending is not None:
                context = _call_lean_str(lib, 'prospecta_lean_dream_context', context, receipts[-1])
                pending = None
            record_recall_feedback(conn, bank_id=bank_id, document_id=key,
                                   signal=step['signal'], context=json.loads(context))
        else:
            raise RuntimeError('unknown dream effect')
    if pending is not None:
        raise RuntimeError('missing promotion feedback')
    data = json.loads(_call_lean_str(lib, 'prospecta_lean_dream_finish', plan['report'], json.dumps(receipts)))
    data.pop('status')
    summary = data.pop('summary')
    data['proposals'] = [DreamProposal(**p) for p in data['proposals']]
    return DreamReport(**data, **{key: summary[key] for key in _NOTE_COUNTS})


def run_dream(
    conn,
    *,
    bank_id: str,
    target_bank_id: str | None = None,
    dry_run: bool = True,
    cosine_threshold: float = DEFAULT_COSINE_THRESHOLD,
    jaccard_threshold: float = DEFAULT_JACCARD_THRESHOLD,
    promote_used_min: int = DEFAULT_PROMOTE_USED_MIN,
    limit: int = DEFAULT_SCAN_LIMIT,
    include_superseded: bool = False,
    include_harmful: bool = True,
    promote_fn: Callable[[NoteSnapshot, str], str] | None = None,
    as_of_date: datetime.date | None = None,
) -> DreamReport:
    """Run one offline dreaming pass on `bank_id` (dry-run by default)."""
    validate_bank_id(bank_id)
    if target_bank_id is not None:
        validate_bank_id(target_bank_id)
        if target_bank_id == bank_id:
            raise ValueError("target_bank_id must differ from bank_id")

    profile, profile_config, notes = fetch_dream_notes(conn, bank_id=bank_id, limit=limit)
    eff_cfg = effective_profile_config(profile, profile_config)
    effective_target = target_bank_id or eff_cfg.get("promote_to")
    if effective_target is not None:
        validate_bank_id(effective_target)

    if effective_target is not None:
        with conn.cursor() as cur:
            cur.execute("SELECT bank_id, profile FROM banks WHERE bank_id = %s", (effective_target,))
            trow = cur.fetchone()
            if trow is None:
                raise ValueError(f"no such target bank: {effective_target}")
            if trow[1] == "staging":
                raise ValueError(f"target bank cannot be staging: {effective_target}")

    plan = _compile(notes, bank_id, profile, profile_config, effective_target, dry_run,
                    cosine_threshold, jaccard_threshold, promote_used_min, include_superseded,
                    include_harmful, as_of_date, preview=False)
    return _execute(conn, bank_id, notes, plan, promote_fn)
