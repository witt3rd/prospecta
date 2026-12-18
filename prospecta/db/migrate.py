"""Migration runner.

Applies numbered SQL files from prospecta/db/migrations/ in order.
Tracks applied migrations in prospecta_schema_version table.
Serializes concurrent migration attempts via pg_advisory_xact_lock.
"""
from __future__ import annotations

import logging
import re
from pathlib import Path

import psycopg

from prospecta._engine import session
from prospecta.db.schema import (
    check_schema_writable, ensure_schema, resolve_schema, scoped_url,
)

logger = logging.getLogger(__name__)

MIGRATIONS_DIR = Path(__file__).parent / "migrations"

# Advisory-lock key for migration serialization.
# 0x70726F73706563 = ASCII "prospec" (7 bytes, 56 bits) — safely fits in signed bigint.
# Verified during schema ralplan: longer values overflowed.
MIGRATE_LOCK_KEY = 0x70726F73706563


def _list_migrations() -> list[tuple[int, Path]]:
    """Find all NNNN_*.sql migration files in dependency order."""
    files: list[tuple[int, Path]] = []
    for f in sorted(MIGRATIONS_DIR.glob("*.sql")):
        m = re.match(r"^(\d+)_", f.name)
        if m:
            files.append((int(m.group(1)), f))
    return files


def _render(sql: str) -> str:
    """Fill a migration's placeholders. `{{EXACT_TSV_EXPRESSION}}` (0020) is the one word
    rule of exact_tsv.indexed_expression(), so the rule is defined once."""
    from prospecta.db.exact_tsv import column_expression
    return sql.replace("{{EXACT_TSV_EXPRESSION}}", column_expression())


def _ensure_version_table(conn: psycopg.Connection) -> None:
    """Create prospecta_schema_version if it doesn't exist."""
    with conn.cursor() as cur:
        cur.execute(
            """
            CREATE TABLE IF NOT EXISTS prospecta_schema_version (
                version INTEGER PRIMARY KEY,
                applied_at TIMESTAMPTZ NOT NULL DEFAULT now(),
                description TEXT NOT NULL DEFAULT ''
            )
            """
        )


def _applied_versions(conn: psycopg.Connection) -> set[int]:
    with conn.cursor() as cur:
        cur.execute("SELECT version FROM prospecta_schema_version")
        return {row[0] for row in cur.fetchall()}


def run_migrations(database_url: str, schema: str | None = None) -> dict:
    """Apply pending migrations idempotently.

    With `schema` (or $PROSPECTA_SCHEMA) every object lands in that schema
    only (shared-database mode): the schema is created if missing, checked
    writable, and no extension is created.

    Uses pg_advisory_xact_lock to serialize concurrent migration attempts.
    Returns {"applied": [versions], "skipped": [versions]}.
    """
    applied: list[int] = []
    skipped: list[int] = []

    schema = resolve_schema(schema)
    if schema is not None:
        ensure_schema(database_url, schema)
        check_schema_writable(database_url, schema)
        database_url = scoped_url(database_url, schema)

    with psycopg.connect(database_url, autocommit=False) as conn:
        # Acquire advisory lock for the duration of this transaction.
        # If another process holds it, this BLOCKS until it's released.
        with conn.cursor() as cur:
            cur.execute("SELECT pg_advisory_xact_lock(%s)", (MIGRATE_LOCK_KEY,))

        _ensure_version_table(conn)
        current = _applied_versions(conn)

        for version, path in _list_migrations():
            if version in current:
                skipped.append(version)
                logger.debug("Migration %d already applied: %s", version, path.name)
                continue

            sql = _render(path.read_text())
            logger.info("Applying migration %d: %s", version, path.name)
            with conn.cursor() as cur:
                cur.execute(sql)
                cur.execute(
                    "INSERT INTO prospecta_schema_version (version, description) VALUES (%s, %s)",
                    (version, path.stem),
                )
            applied.append(version)

        conn.commit()

    if 4 in current or 4 in applied:
        finish_0004(database_url)
    if 5 in current or 5 in applied:
        finish_0005(database_url)
    # Migration 0018 is applied (it is a version marker) but its index, memory_items_keyword_gin, is
    # no longer built here: the keyword channel was removed and no code reads the index. A database
    # that has it keeps it.
    if 20 in current or 20 in applied:
        from prospecta.db.exact_tsv import ensure_exact_tsv_index
        ensure_exact_tsv_index(database_url)
        ensure_bank_lexical_indexes(database_url)

    return {"applied": applied, "skipped": skipped}


def ensure_bank_lexical_indexes(database_url: str) -> dict:
    return session(database_url, 'build.lexical')


BACKFILL_BATCH = 5000


def finish_0004(database_url: str, *, batch_size: int = BACKFILL_BATCH) -> dict:
    return session(database_url, 'build.chunks', batch=batch_size)


def finish_0005(database_url: str, *, batch_size: int = BACKFILL_BATCH) -> dict:
    return session(database_url, 'build.filters', batch=batch_size)


def get_schema_version(database_url: str, schema: str | None = None) -> int | None:
    """Return the highest applied version, or None if no migrations applied."""
    database_url = scoped_url(database_url, resolve_schema(schema))
    with psycopg.connect(database_url) as conn:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT EXISTS (
                    SELECT 1 FROM information_schema.tables
                    WHERE table_name = 'prospecta_schema_version'
                      AND table_schema = current_schema()
                )
                """
            )
            row = cur.fetchone()
            if not row or not row[0]:
                return None
            cur.execute("SELECT MAX(version) FROM prospecta_schema_version")
            row = cur.fetchone()
            return row[0] if row else None
