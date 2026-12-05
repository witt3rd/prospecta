"""`prospecta dream` — offline dreaming / consolidation pass (dry-run by default)."""
from __future__ import annotations

import copy
import json
import sys

from prospecta.dream import (
    DEFAULT_COSINE_THRESHOLD,
    DEFAULT_JACCARD_THRESHOLD,
    DEFAULT_SCAN_LIMIT,
    NoteSnapshot,
    run_dream,
)


def _promote_via_memory(memory, note: NoteSnapshot, target_bank: str) -> str:
    target_mem = copy.copy(memory)
    target_mem._default_bank_id = target_bank
    target_mem._shadow_bank_id = None
    target_mem._shadow_embed = None
    meta = dict(note.metadata or {})
    meta["promoted_from_bank"] = note.bank_id
    meta["promoted_from_document_id"] = note.document_id
    meta["promoted_from_source"] = note.source
    return target_mem.retain(
        note.content,
        source=note.source,
        tags=list(note.tags or []),
        metadata=meta,
    )


def cmd_dream(args) -> int:
    from prospecta.cli import _common

    try:
        memory = _common.make_memory(args)
    except SystemExit as e:
        return int(e.code) if isinstance(e.code, int) else 1

    dry_run = not bool(getattr(args, "apply", False))
    target_bank = getattr(args, "target_bank", None)
    cosine_threshold = float(getattr(args, "cosine_threshold", DEFAULT_COSINE_THRESHOLD))
    jaccard_threshold = float(getattr(args, "jaccard_threshold", DEFAULT_JACCARD_THRESHOLD))
    limit = int(getattr(args, "limit", DEFAULT_SCAN_LIMIT))
    include_superseded = bool(getattr(args, "include_superseded", False))
    include_harmful_raw = getattr(args, "include_harmful", True)
    include_harmful = True if include_harmful_raw is None else bool(include_harmful_raw)

    try:
        with memory._pool.connection() as conn:  # type: ignore[attr-defined]
            report = run_dream(
                conn,
                bank_id=memory.default_bank_id,
                target_bank_id=target_bank,
                dry_run=dry_run,
                cosine_threshold=cosine_threshold,
                jaccard_threshold=jaccard_threshold,
                limit=limit,
                include_superseded=include_superseded,
                include_harmful=include_harmful,
                promote_fn=lambda note, tgt: _promote_via_memory(memory, note, tgt),
            )
            if dry_run:
                conn.rollback()
            else:
                conn.commit()
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    except Exception as e:
        print(f"error: dream failed: {e}", file=sys.stderr)
        return 2

    if getattr(args, "json", False):
        print(json.dumps(report.to_dict(), indent=2))
        return 0

    s = report.summary()
    mode = "dry-run" if report.dry_run else "apply"
    print(
        f"dream [{mode}] bank={report.bank_id} profile={report.profile} "
        f"notes={s['notes_scanned']} "
        f"(active={s['notes_active']} superseded={s['notes_superseded']} "
        f"harmful={s['notes_harmful']} excluded_superseded={s['superseded_excluded']} "
        f"excluded_harmful={s['harmful_excluded']}) "
        f"clusters={s['clusters_found']} "
        f"proposals={s['total_proposals']} "
        f"(merge={s['merge']} retire={s['retire']} promote_from_staging={s['promote_from_staging']} "
        f"applied={s['applied_total']} blocked={s['blocked']})"
    )
    for p in report.proposals:
        blocked = f" blocked={p.blocked_reason}" if p.blocked_reason else ""
        print(
            f"  [{p.kind}] id={p.proposal_id} reason={p.reason} "
            f"applied={p.applied}{blocked} sources={','.join(p.provenance.get('sources', []))}"
        )
    return 0
