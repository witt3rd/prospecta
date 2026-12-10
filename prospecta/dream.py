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
import hashlib
import json
import math
import re
from dataclasses import dataclass, field
from fractions import Fraction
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

PROPOSAL_TYPES: tuple[str, ...] = ("merge", "retire", "promote_from_staging")

DEFAULT_COSINE_THRESHOLD: float = 0.90
DEFAULT_JACCARD_THRESHOLD: float = 0.85
DEFAULT_PROMOTE_USED_MIN: int = 1
DEFAULT_SCAN_LIMIT: int = 500

_TSV_TOKEN_RE = re.compile(r"'((?:[^']|'')*)'(?::[0-9A-Za-z,]+)?")
_FALLBACK_WORD_RE = re.compile(r"[a-z0-9_./-]+")


def _load_core_ffi():
    try:
        from prospecta._core_ffi import load_core_library
        return load_core_library
    except ModuleNotFoundError:
        import importlib.util

        mod_path = Path(__file__).resolve().with_name("_core_ffi.py")
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.load_core_library


load_core_library = _load_core_ffi()

_INITIALIZED_LIBS: set[int] = set()
_LEAN_STR_SIZE_OFFSET = ctypes.sizeof(ctypes.c_size_t)
_LEAN_STR_DATA_OFFSET = ctypes.sizeof(ctypes.c_size_t) * 4


def _dream_lib() -> ctypes.CDLL:
    lib = load_core_library(auto_build=True, verify_abi=True)
    key = id(lib)
    if key not in _INITIALIZED_LIBS:
        lib.lean_mk_string_from_bytes.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        lib.lean_mk_string_from_bytes.restype = ctypes.c_void_p

        lib.lean_dec_ref_cold.argtypes = [ctypes.c_void_p]
        lib.lean_dec_ref_cold.restype = None

        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Dream.argtypes = [ctypes.c_uint8]
        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Dream.restype = ctypes.c_void_p

        res = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Dream(1)
        if not res:
            raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_Dream returned NULL")
        tag = ctypes.c_uint8.from_address(res + 7).value
        lib.lean_dec_ref_cold(res)
        if tag != 0:
            raise RuntimeError(f"initialize_ProspectaSpec_ProspectaSpec_FFI_Dream failed (tag={tag})")

        for sym in (
            "prospecta_lean_dream_plan_note_proposals_json",
            "prospecta_lean_dream_apply_proposals_json",
            "prospecta_lean_dream_cluster_near_duplicates_json",
        ):
            fn = getattr(lib, sym)
            fn.argtypes = [ctypes.c_void_p]
            fn.restype = ctypes.c_void_p

        _INITIALIZED_LIBS.add(key)
    return lib


def _mk_lean_str(lib: ctypes.CDLL, value: str) -> ctypes.c_void_p:
    raw = value.encode("utf-8")
    ptr = lib.lean_mk_string_from_bytes(raw, len(raw))
    if not ptr:
        raise RuntimeError("lean_mk_string_from_bytes returned NULL")
    return ptr


def _read_and_dec_lean_str(lib: ctypes.CDLL, obj: ctypes.c_void_p) -> str:
    if not obj:
        raise RuntimeError("Lean Dream FFI returned NULL string object")
    try:
        size = ctypes.c_size_t.from_address(obj + _LEAN_STR_SIZE_OFFSET).value
        raw = ctypes.string_at(obj + _LEAN_STR_DATA_OFFSET, size - 1)
        return raw.decode("utf-8")
    finally:
        lib.lean_dec_ref_cold(obj)


def _call_dream_json(sym_name: str, payload: dict[str, Any]) -> dict[str, Any]:
    lib = _dream_lib()
    fn = getattr(lib, sym_name)
    out_obj = fn(_mk_lean_str(lib, json.dumps(payload)))
    resp = json.loads(_read_and_dec_lean_str(lib, out_obj))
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


def _pair_cosine(a: Sequence[float] | None, b: Sequence[float] | None) -> float:
    if a is None or b is None or len(a) != len(b) or not a:
        return 0.0
    dot = sum(x * y for x, y in zip(a, b))
    na = sum(x * x for x in a)
    nb = sum(y * y for y in b)
    if na <= 0.0 or nb <= 0.0:
        return 0.0
    return max(-1.0, min(1.0, dot / math.sqrt(na * nb)))


def _pair_jaccard(a: frozenset[str], b: frozenset[str]) -> float:
    if not a or not b:
        return 0.0
    union = len(a | b)
    return len(a & b) / union if union else 0.0


def _encode_embedding_ints(vec: Sequence[float] | None) -> list[int] | None:
    if vec is None or not vec:
        return None
    vals = [float(x) for x in vec]
    if not all(math.isfinite(x) for x in vals):
        return None
    if all(x.is_integer() and abs(x) <= 1_000_000_000_000 for x in vals):
        return [int(x) for x in vals]
    max_abs = max(abs(x) for x in vals)
    if max_abs <= 0.0:
        return [0] * len(vals)
    scale = 1_000_000_000.0 / max_abs
    return [round(x * scale) for x in vals]


def _encode_exact_rat(val: float | int) -> dict[str, int]:
    if isinstance(val, int) and not isinstance(val, bool):
        return {"num": int(val), "den": 1}
    frac = Fraction(str(float(val))).limit_denominator(1_000_000_000)
    return {"num": int(frac.numerator), "den": int(frac.denominator)}


def _sanitize_stored_config(profile_config: dict[str, Any] | None) -> dict[str, Any]:
    if not isinstance(profile_config, dict):
        return {}
    out: dict[str, Any] = {}
    if isinstance(profile_config.get("recall_allowed"), bool):
        out["recall_allowed"] = profile_config["recall_allowed"]
    if isinstance(profile_config.get("auto_retire"), bool):
        out["auto_retire"] = profile_config["auto_retire"]
    if isinstance(profile_config.get("promote_to"), str):
        out["promote_to"] = profile_config["promote_to"]
    ret = profile_config.get("retention_days")
    if isinstance(ret, int) and not isinstance(ret, bool):
        out["retention_days"] = ret
    win = profile_config.get("window")
    if isinstance(win, int) and not isinstance(win, bool):
        out["window"] = win
    return out


def _proposal_id(kind: str, bank_id: str, doc_ids: Sequence[str]) -> str:
    payload = f"{kind}:{bank_id}:{','.join(sorted(doc_ids))}"
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()[:16]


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
        by_kind = {k: 0 for k in PROPOSAL_TYPES}
        applied_by_kind = {k: 0 for k in PROPOSAL_TYPES}
        blocked = 0
        for p in self.proposals:
            by_kind[p.kind] = by_kind.get(p.kind, 0) + 1
            if p.applied:
                applied_by_kind[p.kind] = applied_by_kind.get(p.kind, 0) + 1
            if p.blocked_reason is not None:
                blocked += 1
        return {
            "notes_scanned": self.notes_scanned,
            "notes_active": self.notes_active,
            "notes_superseded": self.notes_superseded,
            "notes_harmful": self.notes_harmful,
            "superseded_excluded": self.superseded_excluded,
            "harmful_excluded": self.harmful_excluded,
            "clusters_found": self.clusters_found,
            "total_proposals": len(self.proposals),
            "merge": by_kind["merge"],
            "retire": by_kind["retire"],
            "promote_from_staging": by_kind["promote_from_staging"],
            "applied_total": sum(applied_by_kind.values()),
            "applied_merge": applied_by_kind["merge"],
            "applied_retire": applied_by_kind["retire"],
            "applied_promote_from_staging": applied_by_kind["promote_from_staging"],
            "blocked": blocked,
        }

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
        "created_on_days": d.toordinal() if d is not None else None,
    }
    if include_cluster_fields:
        payload["embedding"] = _encode_embedding_ints(note.embedding)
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
            "cosine_threshold": _encode_exact_rat(cosine_threshold),
            "jaccard_threshold": _encode_exact_rat(jaccard_threshold),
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
        max_cos = 0.0
        max_jac = 0.0
        for i in range(len(ranked)):
            for j in range(i + 1, len(ranked)):
                cos = _pair_cosine(ranked[i].embedding, ranked[j].embedding)
                jac = _pair_jaccard(ranked[i].exact_tokens, ranked[j].exact_tokens)
                if cos >= cosine_threshold - 1e-12 or jac >= jaccard_threshold - 1e-12:
                    if cos > max_cos:
                        max_cos = cos
                    if jac > max_jac:
                        max_jac = jac
        clusters.append(
            DreamCluster(
                notes=ranked,
                canonical=canonical,
                duplicates=duplicates,
                max_cosine=round(max_cos, 6),
                max_exact_jaccard=round(max_jac, 6),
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
    """Build typed merge, retire, and promote_from_staging proposals via Lean FFI (`ProspectaSpec.FFI.Dream`)."""
    eff_cfg = effective_profile_config(profile, profile_config)
    stored_sanitized = _sanitize_stored_config(profile_config)
    today_date = as_of_date if as_of_date is not None else _today_in_tz()
    as_of_days = today_date.toordinal()

    win_resp = _call_dream_json(
        "prospecta_lean_dream_plan_note_proposals_json",
        {
            "bank_id": bank_id,
            "profile": profile,
            "stored": stored_sanitized,
            "target_bank_id": target_bank_id,
            "dry_run": bool(dry_run),
            "promote_used_min": int(promote_used_min),
            "as_of": as_of_days,
            "notes": [_lean_note_payload(n) for n in notes],
        },
    )
    windowed_ids = set(win_resp["windowed_doc_ids"])
    windowed_notes = [n for n in notes if n.document_id in windowed_ids]

    clusters = cluster_near_duplicates(
        windowed_notes,
        cosine_threshold=cosine_threshold,
        jaccard_threshold=jaccard_threshold,
        include_superseded=include_superseded,
        include_harmful=include_harmful,
    )
    proposals: list[DreamProposal] = []
    duplicate_doc_ids: set[str] = set()

    for c in clusters:
        dup_ids = [d.document_id for d in c.duplicates]
        dup_sources = [d.source for d in c.duplicates]
        duplicate_doc_ids.update(dup_ids)
        all_ids = [c.canonical.document_id, *dup_ids]
        all_sources = [c.canonical.source, *dup_sources]
        proposals.append(
            DreamProposal(
                proposal_id=_proposal_id("merge", bank_id, all_ids),
                kind="merge",
                bank_id=bank_id,
                target_bank_id=bank_id,
                action="merge_cluster",
                reason="near_duplicate_cluster",
                dry_run=dry_run,
                applied=False,
                auto_apply_allowed=True,
                blocked_reason=None,
                evidence={
                    "cluster_size": len(c.notes),
                    "max_cosine": c.max_cosine,
                    "max_exact_jaccard": c.max_exact_jaccard,
                    "match_signals": list(c.match_signals),
                    "canonical_accounting": {
                        "considered": c.canonical.considered,
                        "recalled": c.canonical.recalled,
                        "used": c.canonical.used,
                        "harmful": c.canonical.harmful,
                        "verification_status": c.canonical.verification_status,
                    },
                },
                provenance={
                    "canonical_document_id": c.canonical.document_id,
                    "canonical_source": c.canonical.source,
                    "merged_document_ids": dup_ids,
                    "merged_sources": dup_sources,
                    "source_document_ids": all_ids,
                    "sources": all_sources,
                    "preserved": True,
                },
            )
        )

    eligible_notes = [
        n
        for n in sorted(windowed_notes, key=lambda x: (x.source, x.document_id))
        if n.document_id not in duplicate_doc_ids
        and (not n.is_superseded or include_superseded)
        and (not n.is_harmful or include_harmful)
    ]
    retention_days = eff_cfg.get("retention_days")

    for n in eligible_notes:
        note_resp = _call_dream_json(
            "prospecta_lean_dream_plan_note_proposals_json",
            {
                "bank_id": bank_id,
                "profile": profile,
                "stored": stored_sanitized,
                "target_bank_id": target_bank_id,
                "dry_run": bool(dry_run),
                "promote_used_min": int(promote_used_min),
                "as_of": as_of_days,
                "notes": [_lean_note_payload(n)],
            },
        )
        if not note_resp["proposals"]:
            continue
        lp = note_resp["proposals"][0]
        kind = lp["kind"]

        if kind == "retire":
            retire_reason = lp["retire_reason"]
            evidence: dict[str, Any] = {
                "considered": n.considered,
                "recalled": n.recalled,
                "used": n.used,
                "harmful": n.harmful,
                "verification_status": n.verification_status,
            }
            if retire_reason == "retention_expired":
                note_day = _note_date(n)
                evidence["retention_days"] = retention_days
                evidence["age_days"] = (today_date - note_day).days if note_day is not None else None
                evidence["note_date"] = note_day.isoformat() if note_day is not None else None
            proposals.append(
                DreamProposal(
                    proposal_id=_proposal_id("retire", bank_id, [n.document_id]),
                    kind="retire",
                    bank_id=lp["bank_id"],
                    target_bank_id=lp["target_bank_id"],
                    action="retire_note",
                    reason=retire_reason,
                    dry_run=lp["dry_run"],
                    applied=lp["applied"],
                    auto_apply_allowed=lp["auto_apply_allowed"],
                    blocked_reason=lp["blocked_reason"],
                    evidence=evidence,
                    provenance={
                        "source_document_ids": [n.document_id],
                        "sources": [n.source],
                        "origin_bank_id": bank_id,
                        "origin_profile": profile,
                        "preserved": True,
                    },
                )
            )
        elif kind == "promote_from_staging":
            proposals.append(
                DreamProposal(
                    proposal_id=_proposal_id("promote_from_staging", bank_id, [n.document_id]),
                    kind="promote_from_staging",
                    bank_id=lp["bank_id"],
                    target_bank_id=lp["target_bank_id"],
                    action="promote_note",
                    reason=lp["promote_reason"],
                    dry_run=lp["dry_run"],
                    applied=lp["applied"],
                    auto_apply_allowed=lp["auto_apply_allowed"],
                    blocked_reason=lp["blocked_reason"],
                    evidence={
                        "considered": n.considered,
                        "recalled": n.recalled,
                        "used": n.used,
                        "harmful": n.harmful,
                        "verification_status": n.verification_status,
                    },
                    provenance={
                        "source_document_ids": [n.document_id],
                        "sources": [n.source],
                        "origin_bank_id": bank_id,
                        "origin_document_id": n.document_id,
                        "origin_source": n.source,
                        "origin_profile": profile,
                        "target_bank_id": lp["target_bank_id"],
                        "preserved": True,
                    },
                )
            )

    return clusters, proposals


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

        cur.execute(
            """
            SELECT
                d.id,
                d.source,
                d.original_text,
                d.document_metadata,
                d.tags,
                mi.embedding,
                mi.exact_tsv::text,
                COALESCE(na.considered, 0) AS considered,
                COALESCE(na.recalled, 0) AS recalled,
                COALESCE(na.used, 0) AS used,
                COALESCE(na.harmful, 0) AS harmful,
                COALESCE(na.verification_status, 'unverified') AS verification_status,
                d.created_on,
                d.created_at
            FROM documents d
            LEFT JOIN LATERAL (
                SELECT embedding, exact_tsv
                FROM memory_items m
                WHERE m.bank_id = d.bank_id AND m.document_id = d.id AND m.kind = 'chunk'
                ORDER BY m.chunk_index ASC NULLS LAST, m.id ASC
                LIMIT 1
            ) mi ON true
            LEFT JOIN note_accounting na
              ON na.bank_id = d.bank_id AND na.document_id = d.id
            WHERE d.bank_id = %(bank_id)s
            ORDER BY d.created_at ASC, d.id ASC
            LIMIT %(limit)s
            """,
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


def _apply_proposals(
    conn,
    *,
    bank_id: str,
    profile: str,
    profile_config: dict[str, Any] | None = None,
    proposals: list[DreamProposal],
    notes_by_id: dict[str, NoteSnapshot],
    promote_fn: Callable[[NoteSnapshot, str], str] | None = None,
) -> None:
    """Apply eligible proposals when dry_run=False. Policy enforcement delegated to Lean FFI (`applyProposals`)."""
    if not proposals:
        return
    resp = _call_dream_json(
        "prospecta_lean_dream_apply_proposals_json",
        {
            "dry_run": False,
            "profile": profile,
            "stored": _sanitize_stored_config(profile_config),
            "proposals": [
                {
                    "kind": p.kind,
                    "bank_id": p.bank_id,
                    "target_bank_id": p.target_bank_id,
                    "dry_run": p.dry_run,
                    "applied": p.applied,
                    "auto_apply_allowed": p.auto_apply_allowed,
                    "blocked_reason": p.blocked_reason,
                    "retire_reason": p.reason if p.kind == "retire" else None,
                    "promote_reason": p.reason if p.kind == "promote_from_staging" else None,
                }
                for p in proposals
            ],
        },
    )
    for p, lp in zip(proposals, resp["proposals"]):
        p.auto_apply_allowed = lp["auto_apply_allowed"]
        p.blocked_reason = lp["blocked_reason"]
        if not lp["applied"]:
            p.applied = False
            continue

        if p.kind == "merge":
            canon_id = p.provenance["canonical_document_id"]
            canon_source = p.provenance["canonical_source"]
            dup_ids = p.provenance["merged_document_ids"]
            dup_sources = p.provenance["merged_sources"]
            with conn.cursor() as cur:
                cur.execute(
                    """
                    UPDATE documents
                    SET document_metadata = COALESCE(document_metadata, '{}'::jsonb) || %s::jsonb,
                        updated_at = now()
                    WHERE bank_id = %s AND id = %s::uuid
                    """,
                    (
                        json.dumps({
                            "merged_from_ids": dup_ids,
                            "merged_from_sources": dup_sources,
                        }),
                        bank_id,
                        canon_id,
                    ),
                )
            for dup_id in dup_ids:
                record_recall_feedback(
                    conn,
                    bank_id=bank_id,
                    document_id=dup_id,
                    signal="superseded",
                    context={
                        "dream_action": "merge",
                        "proposal_id": p.proposal_id,
                        "canonical_document_id": canon_id,
                        "canonical_source": canon_source,
                        "provenance": p.provenance,
                    },
                )
            p.applied = True

        elif p.kind == "retire":
            doc_id = p.provenance["source_document_ids"][0]
            record_recall_feedback(
                conn,
                bank_id=bank_id,
                document_id=doc_id,
                signal="superseded",
                context={
                    "dream_action": "retire",
                    "proposal_id": p.proposal_id,
                    "reason": p.reason,
                    "provenance": p.provenance,
                },
            )
            p.applied = True

        elif p.kind == "promote_from_staging":
            target = p.target_bank_id
            doc_id = p.provenance["origin_document_id"]
            note = notes_by_id[doc_id]
            promoted_id = None
            if promote_fn is not None:
                promoted_id = promote_fn(note, target)
            p.provenance["promoted_document_id"] = promoted_id
            record_recall_feedback(
                conn,
                bank_id=bank_id,
                document_id=doc_id,
                signal="superseded",
                context={
                    "dream_action": "promote_from_staging",
                    "proposal_id": p.proposal_id,
                    "target_bank_id": target,
                    "promoted_document_id": promoted_id,
                    "provenance": p.provenance,
                },
            )
            p.applied = True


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

    notes_superseded = sum(1 for n in notes if n.is_superseded)
    notes_harmful = sum(1 for n in notes if not n.is_superseded and n.is_harmful)
    notes_active = len(notes) - notes_superseded
    superseded_excluded = 0 if include_superseded else notes_superseded
    harmful_excluded = 0 if include_harmful else notes_harmful

    clusters, proposals = plan_dream(
        notes,
        bank_id=bank_id,
        profile=profile,
        profile_config=profile_config,
        target_bank_id=effective_target,
        dry_run=dry_run,
        cosine_threshold=cosine_threshold,
        jaccard_threshold=jaccard_threshold,
        promote_used_min=promote_used_min,
        include_superseded=include_superseded,
        include_harmful=include_harmful,
        as_of_date=as_of_date,
    )

    if not dry_run:
        notes_by_id = {n.document_id: n for n in notes}
        _apply_proposals(
            conn,
            bank_id=bank_id,
            profile=profile,
            profile_config=profile_config,
            proposals=proposals,
            notes_by_id=notes_by_id,
            promote_fn=promote_fn,
        )

    return DreamReport(
        bank_id=bank_id,
        profile=profile,
        target_bank_id=effective_target,
        dry_run=dry_run,
        notes_scanned=len(notes),
        clusters_found=len(clusters),
        proposals=proposals,
        include_superseded=bool(include_superseded),
        include_harmful=bool(include_harmful),
        notes_active=notes_active,
        notes_superseded=notes_superseded,
        notes_harmful=notes_harmful,
        superseded_excluded=superseded_excluded,
        harmful_excluded=harmful_excluded,
    )
