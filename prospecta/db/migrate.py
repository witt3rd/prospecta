"""Migration runner.

Applies numbered SQL files from db/migrations/ in order.
Tracks applied migrations in prospecta_schema_version table.
Serializes concurrent migration attempts via pg_advisory_xact_lock.
"""
from __future__ import annotations

import json
from pathlib import Path

from prospecta._engine import Program, session
from prospecta.db.schema import (
    resolve_schema, scoped_url,
)


# The transitional wheel packages the same SQL under its own namespace.
MIGRATIONS_DIR = Path(__file__).parent / "migrations"
if not MIGRATIONS_DIR.is_dir():
    MIGRATIONS_DIR = Path(__file__).resolve().parents[2] / "db" / "migrations"

# Advisory-lock key for migration serialization.
# 0x70726F73706563 = ASCII "prospec" (7 bytes, 56 bits) — safely fits in signed bigint.
# Verified during schema ralplan: longer values overflowed.
MIGRATE_LOCK_KEY = 0x70726F73706563


def _list_migrations() -> list[tuple[int, Path]]:
    """Find all NNNN_*.sql migration files in dependency order."""
    paths = list(MIGRATIONS_DIR.iterdir())
    with Program('schema.discover', {}, '') as p:
        p.resume(rows=[(path.name,) for path in paths])
        reply = p.inspect()
        if reply['status'] != 200:
            raise RuntimeError(reply['body'])
        return [(item['version'], paths[item['index']]) for item in json.loads(reply['body'])]


def _render(sql: str) -> str:
    with Program('schema.render', sql.encode(), '') as p:
        return p.inspect()['body']


def _catalog():
    rows = []
    for version, path in _list_migrations():
        script = path.read_text(encoding='utf-8')
        if '\x00' in script:
            raise ValueError('embedded NUL in migration script')
        rows.append((str(version), path.stem, script))
    return rows


def run_migrations(database_url: str, schema: str | None = None) -> dict:
    """Apply pending migrations idempotently.

    With `schema` (or $PROSPECTA_SCHEMA) every object lands in that schema
    only (shared-database mode): the schema is created if missing, checked
    writable, and no extension is created.

    Uses pg_advisory_xact_lock to serialize concurrent migration attempts.
    Returns {"applied": [versions], "skipped": [versions]}.
    """
    schema = resolve_schema(schema)
    database_url = scoped_url(database_url, schema)

    result = session(database_url, 'schema.migrate', catalog=_catalog(), scope=schema)
    return {k: result[k] for k in ('applied', 'skipped')}


def ensure_bank_lexical_indexes(database_url: str) -> dict:
    return session(database_url, 'build.lexical')


BACKFILL_BATCH = 5000


def finish_0004(database_url: str, *, batch_size: int = BACKFILL_BATCH) -> dict:
    return session(database_url, 'build.chunks', batch=batch_size)


def finish_0005(database_url: str, *, batch_size: int = BACKFILL_BATCH) -> dict:
    return session(database_url, 'build.filters', batch=batch_size)


def get_schema_version(database_url: str, schema: str | None = None) -> int | None:
    """Return the highest applied version, or None if no migrations applied."""
    return session(database_url, 'schema.version', scope=resolve_schema(schema))['version']
