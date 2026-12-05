"""`prospecta create-bank` and `prospecta stats` CLI subcommands."""
from __future__ import annotations

import json
import sys

import uuid

from prospecta.bank_defaults import (
    DEFAULT_BANK_PROFILE,
    effective_profile_config,
    validate_bank_profile,
    validate_profile_config,
)
from prospecta.db.queries import (
    RECALL_FEEDBACK_SIGNALS,
    SELECT_BANK,
    record_recall_feedback,
    validate_bank_id,
)
from prospecta.memory import BankConfigConflict, Memory


def _open_memory(database_url: str, bank_id: str) -> Memory:
    """Construct a `Memory` instance for CLI bank subcommands."""
    return Memory(database_url=database_url, bank_id=bank_id)


def _resolve_bank_id(args) -> str:
    """Return `--bank` when provided (including `""` so validation rejects it), else `'prospecta'`."""
    bank = getattr(args, "bank", None)
    return "prospecta" if bank is None else bank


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
    raw_profile = getattr(args, "profile", DEFAULT_BANK_PROFILE)
    profile = DEFAULT_BANK_PROFILE if raw_profile is None else raw_profile
    raw_profile_config = getattr(args, "profile_config", None)
    try:
        validate_bank_id(args.id)
        validate_bank_profile(profile)
        profile_config = _parse_profile_config_arg(raw_profile_config, profile=profile)
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 4
    mem = _open_memory(database_url=args.database_url, bank_id=args.id)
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
    except PermissionError as e:
        print(f"error: {e}", file=sys.stderr)
        return 3
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 4
    except Exception as e:
        print(f"error: create-bank failed: {e}", file=sys.stderr)
        return 2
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
    bank_id = _resolve_bank_id(args)
    try:
        validate_bank_id(bank_id)
        parsed_config = _parse_profile_config_arg(raw_profile_config, profile=profile)
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 4

    mem = _open_memory(database_url=args.database_url, bank_id=bank_id)
    try:
        if parsed_config is None:
            _, existing_config = _fetch_bank_profile(mem, bank_id)
            config_to_set = existing_config
        else:
            config_to_set = parsed_config
        mem.set_profile_config(config_to_set, bank_id=bank_id, profile=profile)
        updated_profile, updated_config, updated_eff_cfg = _fetch_bank_profile_info(mem, bank_id)
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 4
    except PermissionError as e:
        print(f"error: {e}", file=sys.stderr)
        return 3
    except Exception as e:
        print(f"error: set-profile failed: {e}", file=sys.stderr)
        return 2
    finally:
        mem.close()

    resolved_profile = updated_profile if updated_profile is not None else profile
    if not updated_eff_cfg and resolved_profile is not None:
        updated_eff_cfg = _effective_cfg_for_profile(resolved_profile, updated_config)

    output = {
        "bank_id": bank_id,
        "profile": resolved_profile,
        "profile_config": updated_config,
        "effective_profile_config": updated_eff_cfg,
    }
    print(json.dumps(output, indent=2))
    return 0


def _effective_cfg_for_profile(profile: str | None, cfg: dict) -> dict:
    if not isinstance(profile, str):
        return {}
    try:
        return effective_profile_config(profile, cfg)
    except ValueError:
        return {}


def _fetch_bank_profile_info(mem: Memory, bank_id: str) -> tuple[str | None, dict, dict]:
    """Read `(profile, profile_config, effective_profile_config)` via `Memory.bank_profile`
    (with `_pool` fallback for legacy test doubles).
    """
    bank_profile_fn = getattr(mem, "bank_profile", None)
    if callable(bank_profile_fn):
        info = bank_profile_fn(bank_id)
        profile = info.get("profile") if isinstance(info, dict) else None
        raw_cfg = info.get("profile_config") if isinstance(info, dict) else None
        cfg = dict(raw_cfg) if isinstance(raw_cfg, dict) else {}
        raw_eff = info.get("effective_profile_config") if isinstance(info, dict) else None
        eff_cfg = dict(raw_eff) if isinstance(raw_eff, dict) else _effective_cfg_for_profile(profile, cfg)
        return profile, cfg, eff_cfg
    with mem._pool.cursor() as cur:  # type: ignore[attr-defined]
        cur.execute(SELECT_BANK, {"bank_id": bank_id})
        row = cur.fetchone()
    if row is None:
        return None, {}, {}
    profile = row[7] if len(row) > 7 else None
    cfg = row[8] if len(row) > 8 and isinstance(row[8], dict) else {}
    return profile, cfg, _effective_cfg_for_profile(profile, cfg)


def _fetch_bank_profile(mem: Memory, bank_id: str) -> tuple[str | None, dict]:
    """Read `(profile, profile_config)` via `Memory.bank_profile` (with `_pool` fallback for legacy test doubles)."""
    profile, cfg, _ = _fetch_bank_profile_info(mem, bank_id)
    return profile, cfg


def run_stats(args) -> int:
    if not args.database_url:
        print("error: --database-url or DATABASE_URL env var required", file=sys.stderr)
        return 2
    bank_id = _resolve_bank_id(args)
    try:
        validate_bank_id(bank_id)
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 4
    mem = _open_memory(database_url=args.database_url, bank_id=bank_id)
    try:
        stats = mem.bank_stats(bank_id)
        profile, profile_config, eff_cfg = _fetch_bank_profile_info(mem, bank_id)
    except (ValueError, PermissionError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 3
    except Exception as e:
        print(f"error: stats failed: {e}", file=sys.stderr)
        return 2
    finally:
        mem.close()
    output = {
        "bank_id": stats.bank_id,
        "profile": profile,
        "profile_config": profile_config,
        "effective_profile_config": eff_cfg,
        "documents": stats.documents,
        "memory_items": stats.memory_items,
        "last_retain_at": stats.last_retain_at.isoformat() if stats.last_retain_at else None,
    }
    print(json.dumps(output, indent=2))
    return 0


def run_migrate_bank(args) -> int:
    """`prospecta migrate-bank`: see docs/embedding-migration.md (dump first)."""
    from prospecta._embed_migrate import default_target_bank, migrate_bank

    if not args.database_url:
        print("error: --database-url or DATABASE_URL env var required", file=sys.stderr)
        return 2
    target_bank = default_target_bank(args.source_bank) if args.target_bank is None else args.target_bank
    try:
        validate_bank_id(args.source_bank)
        validate_bank_id(target_bank)
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 4
    try:
        from prospecta import defaults
        embed = defaults.make_default_embedder(
            args.embed_model, dimensions=args.embedding_dim
        )
    except ImportError as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    mem = _open_memory(database_url=args.database_url, bank_id=args.source_bank)
    try:
        report = migrate_bank(
            mem, args.source_bank, target_bank=target_bank, embed=embed,
            embedding_dim=args.embedding_dim,
            embedding_model_id=args.embedding_model_id,
            batch_size=args.batch_size, max_documents=args.max_documents,
        )
    except BankConfigConflict as e:
        print(f"error: {e}", file=sys.stderr)
        return 3
    except PermissionError as e:
        print(f"error: {e}", file=sys.stderr)
        return 3
    except ValueError as e:
        msg = str(e)
        print(f"error: {msg}", file=sys.stderr)
        if "does not exist" in msg.lower() or "no such" in msg.lower():
            return 3
        return 4
    except Exception as e:
        print(f"error: {e} (re-run the same command to resume)", file=sys.stderr)
        return 2
    finally:
        mem.close()
    print(json.dumps(report.__dict__, indent=2))
    return 0 if report.remaining == 0 else 5


def _parse_context_arg(raw: str | None) -> dict:
    """Parse optional `--context` JSON string into a dict."""
    if raw is None:
        return {}
    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError as e:
        raise ValueError(f"--context must be valid JSON: {e}") from e
    if not isinstance(parsed, dict):
        raise ValueError("--context must be a JSON object")
    return parsed


def run_feedback(args) -> int:
    """`prospecta feedback`: record a recall/verification feedback signal."""
    if not getattr(args, "database_url", None):
        print("error: --database-url or DATABASE_URL env var required", file=sys.stderr)
        return 2

    bank_id = _resolve_bank_id(args)
    try:
        validate_bank_id(bank_id)
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 4

    raw_doc_id = getattr(args, "document_id", None)
    if not isinstance(raw_doc_id, str) or not raw_doc_id.strip():
        print("error: --document-id is required", file=sys.stderr)
        return 4
    try:
        doc_uuid = str(uuid.UUID(raw_doc_id.strip()))
    except ValueError:
        print(f"error: invalid --document-id: {raw_doc_id!r}", file=sys.stderr)
        return 4

    signal = getattr(args, "signal", None)
    if signal not in RECALL_FEEDBACK_SIGNALS:
        print(
            f"error: invalid --signal {signal!r}; expected one of {', '.join(RECALL_FEEDBACK_SIGNALS)}",
            file=sys.stderr,
        )
        return 4

    try:
        context = _parse_context_arg(getattr(args, "context", None))
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 4

    mem = _open_memory(database_url=args.database_url, bank_id=bank_id)
    try:
        record_feedback_fn = getattr(mem, "record_feedback", None)
        if callable(record_feedback_fn):
            accounting = record_feedback_fn(
                doc_uuid,
                signal,
                bank_id=bank_id,
                context=context,
            )
        else:
            with mem._pool.connection() as conn:  # type: ignore[attr-defined]
                with conn.cursor() as cur:
                    cur.execute(
                        "SELECT 1 FROM documents WHERE bank_id = %s AND id = %s::uuid",
                        (bank_id, doc_uuid),
                    )
                    if cur.fetchone() is None:
                        conn.rollback()
                        print(
                            f"error: no such document {doc_uuid!r} in bank {bank_id!r}",
                            file=sys.stderr,
                        )
                        return 3
                accounting = record_recall_feedback(
                    conn,
                    bank_id=bank_id,
                    document_id=doc_uuid,
                    signal=signal,
                    context=context,
                )
                conn.commit()
    except ValueError as e:
        msg = str(e)
        if "no such document" in msg.lower():
            print(f"error: no such document {doc_uuid!r} in bank {bank_id!r}", file=sys.stderr)
            return 3
        if "no such" in msg.lower():
            print(f"error: {msg}", file=sys.stderr)
            return 3
        print(f"error: {msg}", file=sys.stderr)
        return 4
    except PermissionError as e:
        print(f"error: {e}", file=sys.stderr)
        return 3
    except Exception as e:
        print(f"error: feedback failed: {e}", file=sys.stderr)
        return 2
    finally:
        mem.close()

    if getattr(args, "json", False):
        print(json.dumps({"status": "ok", "accounting": accounting}, indent=2, default=str))
    else:
        print(
            f"feedback recorded: bank={accounting['bank_id']} "
            f"document_id={accounting['document_id']} "
            f"signal={signal} "
            f"status={accounting['verification_status']} "
            f"considered={accounting['considered']} "
            f"recalled={accounting['recalled']} "
            f"used={accounting['used']} "
            f"harmful={accounting['harmful']}"
        )
    return 0
