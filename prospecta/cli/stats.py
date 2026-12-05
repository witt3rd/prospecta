"""`prospecta stats` — show counters across substrate."""
from __future__ import annotations

import json
import sys


def cmd_stats(args) -> int:
    from prospecta.cli import _common
    from prospecta.db.queries import recall_accounting_summary, stats as stats_query

    try:
        memory = _common.make_memory(args)
    except SystemExit as e:
        return int(e.code) if isinstance(e.code, int) else 1

    bank_only = bool(getattr(args, "bank_only", False))
    bank_id = memory.default_bank_id if bank_only else None
    accounting = None
    profile_info = None
    try:
        want_accounting = bool(getattr(args, "accounting", False))
        recall_accounting_fn = getattr(memory, "recall_accounting", None)
        with memory._pool.connection() as conn:  # type: ignore[attr-defined]
            counters = stats_query(conn, bank_id=bank_id)
            if want_accounting and not callable(recall_accounting_fn):
                accounting = recall_accounting_summary(conn, bank_id=bank_id)
        if want_accounting and callable(recall_accounting_fn):
            accounting = recall_accounting_fn(
                bank_id=bank_id,
                all_banks=not bank_only,
            )
        if bank_only:
            bank_profile_fn = getattr(memory, "bank_profile", None)
            if callable(bank_profile_fn):
                profile_info = bank_profile_fn(bank_id)
    except (ValueError, PermissionError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 3
    except Exception as e:
        print(f"error: stats failed: {e}", file=sys.stderr)
        return 2

    if getattr(args, "json", False):
        payload: dict = {
            "bank": memory.default_bank_id,
            "bank_only": bank_only,
            "counters": counters,
        }
        if isinstance(profile_info, dict):
            payload["profile"] = profile_info.get("profile")
            payload["profile_config"] = profile_info.get("profile_config", {})
            payload["effective_profile_config"] = profile_info.get(
                "effective_profile_config", {}
            )
        if accounting is not None:
            payload["accounting"] = accounting
        print(json.dumps(payload, indent=2, default=str))
        return 0

    print(
        f"bank: {memory.default_bank_id}"
        + (" (scoped)" if bank_only else "")
    )
    if isinstance(profile_info, dict):
        print(f"profile: {profile_info.get('profile')}")
        print(
            "effective_profile_config: "
            + json.dumps(profile_info.get("effective_profile_config", {}), sort_keys=True)
        )
    _common.pretty_print_stats_table(counters)

    if accounting is not None:
        print("accounting:")
        _common.pretty_print_stats_table({
            "notes_tracked": accounting["notes_tracked"],
            "considered": accounting["considered"],
            "recalled": accounting["recalled"],
            "used": accounting["used"],
            "harmful": accounting["harmful"],
            "status_unverified": accounting["by_status"]["unverified"],
            "status_verified": accounting["by_status"]["verified"],
            "status_harmful": accounting["by_status"]["harmful"],
            "status_superseded": accounting["by_status"]["superseded"],
        })
        candidates = accounting["review_candidates"]
        print(f"review_candidates: {len(candidates)}")
        for c in candidates:
            reasons = ",".join(c["reasons"])
            print(
                f"  {c['bank_id']} {c['document_id']} source={c['source']} "
                f"status={c['verification_status']} "
                f"considered={c['considered']} recalled={c['recalled']} "
                f"used={c['used']} harmful={c['harmful']} "
                f"reasons={reasons}"
            )
    return 0
