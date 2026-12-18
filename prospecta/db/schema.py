"""Shared-database mode: keep everything Prospecta owns inside one schema.

Prospecta never assumes it owns the whole database. When a schema name is
configured (``schema=`` / ``PROSPECTA_SCHEMA``) every connection gets
``search_path = "<schema>", public`` so all tables, indexes, functions and the
migration bookkeeping table are created in, and read from, that schema only.
Nothing is created elsewhere; the ``vector`` extension (and ``pg_search`` when
wanted) must already be installed by the database owner.

With no schema configured nothing changes: the standalone behaviour is kept.
"""
from __future__ import annotations

import os
from urllib.parse import parse_qsl, quote, urlsplit, urlunsplit

import psycopg

from prospecta._engine import Program, session

SCHEMA_ENV = "PROSPECTA_SCHEMA"


class SchemaError(RuntimeError):
    """The configured schema cannot be used (bad name, missing, not writable)."""


def validate_schema_name(name: str) -> str:
    """Lower-case SQL identifier, <= 63 bytes, not a system schema."""
    if not isinstance(name, str) or '\x00' in name:
        raise SchemaError('invalid schema name')
    with Program('schema.validate', {}, name) as p:
        if p.inspect()['status'] != 200:
            raise SchemaError('invalid schema name')
    return name


def resolve_schema(schema: str | None = None) -> str | None:
    """Explicit argument, else $PROSPECTA_SCHEMA, else None (standalone)."""
    s = schema if schema is not None else os.environ.get(SCHEMA_ENV)
    s = (s or "").strip()
    return validate_schema_name(s) if s else None


def scoped_url(database_url: str, schema: str | None) -> str:
    """The URL with a libpq ``options`` setting that pins the search_path.

    A no-op when schema is None. Applying it twice is harmless.
    """
    if schema is None:
        return database_url
    validate_schema_name(schema)
    opts = f'-c search_path="{schema}",public -c prospecta.shared=on'
    if "://" in database_url:
        parts = urlsplit(database_url)
        q = [f"{quote(k, safe='')}={quote(v, safe='')}"
             for k, v in parse_qsl(parts.query, keep_blank_values=True) if k != "options"]
        q.append(f"options={quote(opts, safe='')}")   # %20, never '+': libpq does not decode it
        return urlunsplit(parts._replace(query="&".join(q)))
    esc = opts.replace("\\", "\\\\").replace("'", "\\'")
    return f"{database_url} options='{esc}'"


def check_schema_writable(database_url: str, schema: str, *, need_vector: bool = True) -> None:
    """Run the engine's non-creating, rollback-only write probe."""
    try:
        session(database_url, 'schema.check', scope=validate_schema_name(schema), vector=need_vector)
    except psycopg.Error as exc:
        raise SchemaError('cannot connect to the database') from exc
