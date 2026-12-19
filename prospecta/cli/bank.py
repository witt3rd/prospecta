"""Legacy embedding migration client."""
from __future__ import annotations

import json
import sys

from prospecta.db.queries import validate_bank_id
from prospecta.memory import BankConfigConflict, Memory


def _open_memory(database_url: str, bank_id: str) -> Memory:
    """Construct a `Memory` instance for CLI bank subcommands."""
    return Memory(database_url=database_url, bank_id=bank_id)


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
