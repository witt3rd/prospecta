"""`prospecta create-bank` and `prospecta stats` CLI subcommands."""
from __future__ import annotations

import json
import sys

from prospecta.bank_defaults import DEFAULT_BANK_PROFILE, validate_profile_config
from prospecta.db.queries import SELECT_BANK
from prospecta.memory import BankConfigConflict, Memory


def _parse_profile_config_arg(
    raw: str | None, *, profile: str | None = None
) -> dict | None:
    """Parse and validate `--profile-config` JSON string; returns None when omitted."""
    if raw is None:
        return None
    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError as e:
        raise ValueError(f"--profile-config must be valid JSON: {e}") from e
    if not isinstance(parsed, dict):
        raise ValueError("--profile-config must be a JSON object")
    return validate_profile_config(parsed, profile=profile)


def run_create_bank(args) -> int:
    if not args.database_url:
        print("error: --database-url or DATABASE_URL env var required", file=sys.stderr)
        return 2
    profile = getattr(args, "profile", DEFAULT_BANK_PROFILE) or DEFAULT_BANK_PROFILE
    raw_profile_config = getattr(args, "profile_config", None)
    try:
        profile_config = _parse_profile_config_arg(raw_profile_config, profile=profile)
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 4
    mem = Memory(database_url=args.database_url, bank_id=args.id)
    try:
        kwargs = {
            "embedding_dim": args.embedding_dim,
            "embedding_model_id": args.embedding_model_id,
            "mission": args.mission,
            "retain_mission": args.retain_mission,
            "profile": profile,
        }
        if profile_config is not None:
            kwargs["profile_config"] = profile_config
        mem.create_bank(args.id, **kwargs)
    except BankConfigConflict as e:
        print(f"error: {e}", file=sys.stderr)
        return 3
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 4
    finally:
        mem.close()
    print(f"Bank {args.id!r} ready (embedding_dim={args.embedding_dim}, profile={profile})")
    return 0


def run_set_profile(args) -> int:
    """`prospecta set-profile`: update a bank's `profile` and/or `profile_config`."""
    if not args.database_url:
        print("error: --database-url or DATABASE_URL env var required", file=sys.stderr)
        return 2
    profile = getattr(args, "profile", None)
    raw_profile_config = getattr(args, "profile_config", None)
    if profile is None and raw_profile_config is None:
        print("error: at least one of --profile or --profile-config is required", file=sys.stderr)
        return 4
    try:
        parsed_config = _parse_profile_config_arg(raw_profile_config, profile=profile)
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 4

    bank_id = args.bank or "prospecta"
    mem = Memory(database_url=args.database_url, bank_id=bank_id)
    try:
        if parsed_config is None:
            _, existing_config = _fetch_bank_profile(mem, bank_id)
            config_to_set = existing_config
        else:
            config_to_set = parsed_config
        mem.set_profile_config(config_to_set, bank_id=bank_id, profile=profile)
        updated_profile, updated_config = _fetch_bank_profile(mem, bank_id)
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 4
    finally:
        mem.close()

    output = {
        "bank_id": bank_id,
        "profile": updated_profile if updated_profile is not None else profile,
        "profile_config": updated_config,
    }
    print(json.dumps(output, indent=2))
    return 0


def _fetch_bank_profile(mem: Memory, bank_id: str) -> tuple[str | None, dict]:
    """Read `(profile, profile_config)` for `bank_id` from the `banks` table."""
    with mem._pool.cursor() as cur:  # type: ignore[attr-defined]
        cur.execute(SELECT_BANK, {"bank_id": bank_id})
        row = cur.fetchone()
    if row is None:
        return None, {}
    profile = row[7] if len(row) > 7 else None
    cfg = row[8] if len(row) > 8 and isinstance(row[8], dict) else {}
    return profile, cfg


def run_stats(args) -> int:
    if not args.database_url:
        print("error: --database-url or DATABASE_URL env var required", file=sys.stderr)
        return 2
    bank_id = args.bank or "prospecta"
    mem = Memory(database_url=args.database_url, bank_id=bank_id)
    try:
        stats = mem.bank_stats(bank_id)
        profile, profile_config = _fetch_bank_profile(mem, bank_id)
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 3
    finally:
        mem.close()
    output = {
        "bank_id": stats.bank_id,
        "profile": profile,
        "profile_config": profile_config,
        "documents": stats.documents,
        "memory_items": stats.memory_items,
        "last_retain_at": stats.last_retain_at.isoformat() if stats.last_retain_at else None,
    }
    print(json.dumps(output, indent=2))
    return 0


def run_migrate_bank(args) -> int:
    """`prospecta migrate-bank`: see docs/embedding-migration.md (dump first)."""
    from prospecta._embed_migrate import migrate_bank

    if not args.database_url:
        print("error: --database-url or DATABASE_URL env var required", file=sys.stderr)
        return 2
    try:
        from prospecta import defaults
        embed = defaults.make_default_embedder(
            args.embed_model, dimensions=args.embedding_dim
        )
    except ImportError as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    mem = Memory(database_url=args.database_url, bank_id=args.source_bank)
    try:
        report = migrate_bank(
            mem, args.source_bank, target_bank=args.target_bank, embed=embed,
            embedding_dim=args.embedding_dim,
            embedding_model_id=args.embedding_model_id,
            batch_size=args.batch_size, max_documents=args.max_documents,
        )
    except BankConfigConflict as e:
        print(f"error: {e}", file=sys.stderr)
        return 3
    except Exception as e:
        print(f"error: {e} (re-run the same command to resume)", file=sys.stderr)
        return 4
    finally:
        mem.close()
    print(json.dumps(report.__dict__, indent=2))
    return 0 if report.remaining == 0 else 5
