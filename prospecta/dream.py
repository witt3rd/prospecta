"""Offline dreaming and consolidation engine for prospecta (PROSPECTA-P0 Slice 3).

Clusters near-duplicate notes via pgvector (cosine similarity on stored embeddings)
and exact_tsv (lexical Jaccard over stored unstemmed word vectors), then emits typed
consolidation proposals driven by Slice 2 recall accounting (`note_accounting`):

  - `merge`: collapse a near-duplicate cluster onto the best-accounted canonical note
  - `retire`: mark harmful or recalled-without-use notes as superseded (evidence-gated,
    never calendar-based)
  - `promote_from_staging`: promote verified or used notes from a `staging` bank into
    a target bank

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

import hashlib
import json
import math
import re
import datetime
from dataclasses import dataclass, field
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


def cosine_similarity(a: Sequence[float] | None, b: Sequence[float] | None) -> float:
    """Cosine similarity in [-1, 1], or 0.0 when either vector is missing/zero/mismatched."""
    if a is None or b is None or len(a) != len(b) or not a:
        return 0.0
    dot = 0.0
    na = 0.0
    nb = 0.0
    for x, y in zip(a, b):
        dot += x * y
        na += x * x
        nb += y * y
    if na <= 0.0 or nb <= 0.0:
        return 0.0
    sim = dot / math.sqrt(na * nb)
    return max(-1.0, min(1.0, sim))


def jaccard_similarity(a: frozenset[str], b: frozenset[str]) -> float:
    """Token Jaccard similarity in [0, 1]."""
    if not a or not b:
        return 0.0
    union = len(a | b)
    return len(a & b) / union if union else 0.0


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


def _canonical_rank_key(note: NoteSnapshot) -> tuple:
    """Higher-quality notes sort first: non-superseded, non-harmful, verified, most used, most recalled."""
    is_superseded = 1 if note.is_superseded else 0
    is_harmful = 1 if note.is_harmful else 0
    is_verified = 0 if note.verification_status == "verified" else 1
    return (
        is_superseded,
        is_harmful,
        is_verified,
        -note.used,
        -note.recalled,
        note.harmful,
        -note.considered,
        note.source,
        note.document_id,
    )


def _filter_notes(
    notes: Sequence[NoteSnapshot],
    *,
    include_superseded: bool = False,
    include_harmful: bool = True,
) -> list[NoteSnapshot]:
    """Apply superseded and harmful guardrails to a note sequence."""
    out: list[NoteSnapshot] = []
    for n in notes:
        if n.is_superseded and not include_superseded:
            continue
        if n.is_harmful and not include_harmful:
            continue
        out.append(n)
    return out


def cluster_near_duplicates(
    notes: Sequence[NoteSnapshot],
    *,
    cosine_threshold: float = DEFAULT_COSINE_THRESHOLD,
    jaccard_threshold: float = DEFAULT_JACCARD_THRESHOLD,
    include_superseded: bool = False,
    include_harmful: bool = True,
) -> list[DreamCluster]:
    """Cluster eligible notes into near-duplicate groups using pgvector cosine + exact_tsv Jaccard."""
    active = _filter_notes(
        notes,
        include_superseded=include_superseded,
        include_harmful=include_harmful,
    )
    n_count = len(active)
    if n_count < 2:
        return []

    parent = list(range(n_count))

    def find(x: int) -> int:
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def union(a: int, b: int) -> None:
        ra, rb = find(a), find(b)
        if ra != rb:
            if ra < rb:
                parent[rb] = ra
            else:
                parent[ra] = rb

    pair_stats: dict[tuple[int, int], tuple[float, float, bool, bool]] = {}
    for i in range(n_count):
        ni = active[i]
        for j in range(i + 1, n_count):
            nj = active[j]
            cos = cosine_similarity(ni.embedding, nj.embedding)
            jac = jaccard_similarity(ni.exact_tokens, nj.exact_tokens)
            by_vec = cos >= cosine_threshold - 1e-12
            by_tsv = jac >= jaccard_threshold - 1e-12
            if by_vec or by_tsv:
                union(i, j)
                pair_stats[(i, j)] = (cos, jac, by_vec, by_tsv)

    groups: dict[int, list[int]] = {}
    for idx in range(n_count):
        groups.setdefault(find(idx), []).append(idx)

    clusters: list[DreamCluster] = []
    for root in sorted(groups):
        idxs = groups[root]
        if len(idxs) < 2:
            continue
        group_notes = [active[i] for i in idxs]
        ranked = sorted(group_notes, key=_canonical_rank_key)
        canonical = ranked[0]
        duplicates = ranked[1:]

        max_cos = 0.0
        max_jac = 0.0
        signals: set[str] = set()
        for pos_a in range(len(idxs)):
            for pos_b in range(pos_a + 1, len(idxs)):
                key = (idxs[pos_a], idxs[pos_b])
                if key in pair_stats:
                    cos, jac, by_vec, by_tsv = pair_stats[key]
                    if cos > max_cos:
                        max_cos = cos
                    if jac > max_jac:
                        max_jac = jac
                    if by_vec:
                        signals.add("pgvector")
                    if by_tsv:
                        signals.add("exact_tsv")

        clusters.append(
            DreamCluster(
                notes=ranked,
                canonical=canonical,
                duplicates=duplicates,
                max_cosine=round(max_cos, 6),
                max_exact_jaccard=round(max_jac, 6),
                match_signals=tuple(sorted(signals)),
            )
        )
    return clusters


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


def _retention_age_days(note: NoteSnapshot, *, as_of: datetime.date) -> int | None:
    """Return age in days relative to `as_of`, or None when the note has no date."""
    d = _note_date(note)
    if d is None:
        return None
    return (as_of - d).days


def _positive_int_policy(eff_cfg: dict[str, Any], key: str) -> int | None:
    """Return a positive int policy value (excluding bool) from effective_profile_config, else None."""
    val = eff_cfg.get(key)
    if isinstance(val, int) and not isinstance(val, bool) and val > 0:
        return val
    return None


def _filter_by_window(
    notes: Sequence[NoteSnapshot],
    *,
    window_days: int | None,
    as_of: datetime.date,
) -> list[NoteSnapshot]:
    """When `window_days` is set, keep notes dated within [as_of - window_days, as_of]."""
    if window_days is None:
        return list(notes)
    kept: list[NoteSnapshot] = []
    for n in notes:
        age = _retention_age_days(n, as_of=as_of)
        if age is not None and 0 <= age <= window_days:
            kept.append(n)
    return kept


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
    """Build typed merge, retire, and promote_from_staging proposals from notes + Slice 2 accounting."""
    eff_cfg = effective_profile_config(profile, profile_config)
    today_date = as_of_date if as_of_date is not None else _today_in_tz()
    window_days = _positive_int_policy(eff_cfg, "window")
    windowed_notes = _filter_by_window(notes, window_days=window_days, as_of=today_date)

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

    auto_retire = bool(eff_cfg.get("auto_retire", True))
    retention_days = _positive_int_policy(eff_cfg, "retention_days")
    retire_blocked_reason: str | None = None
    if not auto_retire:
        retire_blocked_reason = (
            "lived_experience_protected"
            if profile == "lived_experience"
            else "auto_retire_disabled"
        )
    eligible_notes = _filter_notes(
        windowed_notes,
        include_superseded=include_superseded,
        include_harmful=include_harmful,
    )
    for n in sorted(eligible_notes, key=lambda x: (x.source, x.document_id)):
        if n.document_id in duplicate_doc_ids:
            continue

        # Evidence-gated retirements (and explicit retention_days policy when configured)
        retire_reason = None
        age_days = _retention_age_days(n, as_of=today_date) if retention_days is not None else None
        if n.harmful >= REVIEW_HARMFUL_MIN or n.verification_status == "harmful":
            retire_reason = "harmful_feedback"
        elif (
            n.recalled >= REVIEW_RECALLED_WITHOUT_USE_MIN
            and n.used == 0
            and n.verification_status == "unverified"
        ):
            retire_reason = "recalled_without_use"
        elif (
            retention_days is not None
            and profile != "lived_experience"
            and age_days is not None
            and age_days >= retention_days
        ):
            retire_reason = "retention_expired"

        if retire_reason is not None:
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
                evidence["age_days"] = age_days
                evidence["note_date"] = note_day.isoformat() if note_day is not None else None
            proposals.append(
                DreamProposal(
                    proposal_id=_proposal_id("retire", bank_id, [n.document_id]),
                    kind="retire",
                    bank_id=bank_id,
                    target_bank_id=None,
                    action="retire_note",
                    reason=retire_reason,
                    dry_run=dry_run,
                    applied=False,
                    auto_apply_allowed=auto_retire,
                    blocked_reason=retire_blocked_reason,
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
            continue

        # Promotion from staging: evidence-gated (verified or used >= 1, zero harmful)
        if profile == "staging" and n.harmful == 0 and n.verification_status != "harmful":
            if n.verification_status == "verified" or n.used >= promote_used_min:
                reason = (
                    "verified_in_staging"
                    if n.verification_status == "verified"
                    else "used_in_staging"
                )
                blocked = None if target_bank_id else "missing_target_bank"
                proposals.append(
                    DreamProposal(
                        proposal_id=_proposal_id("promote_from_staging", bank_id, [n.document_id]),
                        kind="promote_from_staging",
                        bank_id=bank_id,
                        target_bank_id=target_bank_id,
                        action="promote_note",
                        reason=reason,
                        dry_run=dry_run,
                        applied=False,
                        auto_apply_allowed=target_bank_id is not None,
                        blocked_reason=blocked,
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
                            "target_bank_id": target_bank_id,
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
    """Apply eligible proposals when dry_run=False. Enforces effective_profile_config['auto_retire']."""
    eff_cfg = effective_profile_config(profile, profile_config)
    auto_retire = bool(eff_cfg.get("auto_retire", True))
    for p in proposals:
        if not p.auto_apply_allowed:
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
            if not auto_retire:
                # Belt-and-suspenders guard: never auto-retire when policy forbids it.
                p.auto_apply_allowed = False
                p.blocked_reason = (
                    "lived_experience_protected"
                    if profile == "lived_experience"
                    else "auto_retire_disabled"
                )
                p.applied = False
                continue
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
            if not target:
                p.blocked_reason = "missing_target_bank"
                continue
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
