"""`prospecta dream` — offline dreaming / consolidation pass (dry-run by default)."""
from __future__ import annotations

import json
import sys

from prospecta.dream import (
    DEFAULT_COSINE_THRESHOLD,
    DEFAULT_JACCARD_THRESHOLD,
    DEFAULT_PROMOTE_USED_MIN,
    DEFAULT_SCAN_LIMIT,
)


def cmd_dream(args) -> int:
    from prospecta.cli import _common

    try:
        memory = _common.make_memory(args)
    except SystemExit as e:
        return int(e.code) if isinstance(e.code, int) else 1

    dry_run = not bool(getattr(args, "apply", False))
    target_bank = getattr(args, "target_bank", None)
    try:
        cosine_threshold = float(getattr(args, "cosine_threshold", DEFAULT_COSINE_THRESHOLD))
        jaccard_threshold = float(getattr(args, "jaccard_threshold", DEFAULT_JACCARD_THRESHOLD))
        promote_used_min = getattr(args, "promote_used_min", DEFAULT_PROMOTE_USED_MIN)
        if promote_used_min is None:
            promote_used_min = DEFAULT_PROMOTE_USED_MIN
        elif isinstance(promote_used_min, bool) or not isinstance(promote_used_min, int):
            promote_used_min = int(promote_used_min)
        limit_raw = getattr(args, "limit", DEFAULT_SCAN_LIMIT)
        if isinstance(limit_raw, bool):
            raise ValueError("limit must be an integer 1..5000")
        limit = int(limit_raw)
    except (TypeError, ValueError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 4
    include_superseded = bool(getattr(args, "include_superseded", False))
    include_harmful_raw = getattr(args, "include_harmful", True)
    include_harmful = True if include_harmful_raw is None else bool(include_harmful_raw)
    as_of_date = getattr(args, "as_of_date", None)

    try:
        report = memory.dream(
            target_bank_id=target_bank,
            dry_run=dry_run,
            cosine_threshold=cosine_threshold,
            jaccard_threshold=jaccard_threshold,
            promote_used_min=promote_used_min,
            limit=limit,
            include_superseded=include_superseded,
            include_harmful=include_harmful,
            as_of_date=as_of_date,
        )
    except PermissionError as e:
        print(f"error: {e}", file=sys.stderr)
        return 3
    except ValueError as e:
        msg = str(e)
        print(f"error: {msg}", file=sys.stderr)
        if "no such" in msg.lower():
            return 3
        return 4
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
