"""Shared pytest fixtures."""
from __future__ import annotations

import time
from urllib.parse import urlparse, urlunparse

import psycopg
import pytest
from testcontainers.postgres import PostgresContainer


def _normalize_url(url: str) -> str:
    """Strip driver hint so the URL is psycopg3-compatible."""
    if "+psycopg2" in url:
        url = url.replace("+psycopg2", "")
    if "+psycopg" in url:
        url = url.replace("+psycopg", "")
    return url


class _ExternalPg:
    """Stand-in for a container when PROSPECTA_TEST_PG_URL points at a
    throwaway Postgres+pgvector (e.g. a user-space pgserver)."""

    def __init__(self, url: str) -> None:
        self._url = url

    def get_connection_url(self) -> str:
        return self._url

    def stop(self) -> None:
        pass


@pytest.fixture(scope="session")
def pg_container():
    """Session-scoped Postgres testcontainer with pgvector pre-enabled."""
    import os

    ext = os.environ.get("PROSPECTA_TEST_PG_URL")
    if ext:
        with psycopg.connect(ext, autocommit=True) as conn:
            conn.execute("CREATE EXTENSION IF NOT EXISTS vector")
        yield _ExternalPg(ext)
        return
    container = PostgresContainer("pgvector/pgvector:pg16")
    container.start()
    try:
        url = _normalize_url(container.get_connection_url())
        with psycopg.connect(url) as conn:
            with conn.cursor() as cur:
                cur.execute("CREATE EXTENSION IF NOT EXISTS vector;")
            conn.commit()
        yield container
    finally:
        container.stop()


@pytest.fixture(scope="session")
def pg_url(pg_container) -> str:
    return _normalize_url(pg_container.get_connection_url())


@pytest.fixture
def fresh_db(pg_container):
    """Per-test fresh database with migrations applied. Returns its URL."""
    base_url = _normalize_url(pg_container.get_connection_url())
    db_name = f"test_{int(time.time() * 1_000_000)}"
    with psycopg.connect(base_url, autocommit=True) as conn:
        with conn.cursor() as cur:
            cur.execute(f'CREATE DATABASE "{db_name}"')

    parsed = urlparse(base_url)
    new_url = urlunparse(parsed._replace(path=f"/{db_name}"))
    with psycopg.connect(new_url, autocommit=True) as conn:
        with conn.cursor() as cur:
            cur.execute("CREATE EXTENSION IF NOT EXISTS vector")

    from prospecta.db.migrate import run_migrations
    run_migrations(new_url)

    yield new_url

    with psycopg.connect(base_url, autocommit=True) as conn:
        with conn.cursor() as cur:
            cur.execute(
                "SELECT pg_terminate_backend(pid) FROM pg_stat_activity "
                "WHERE datname = %s AND pid <> pg_backend_pid()",
                (db_name,),
            )
            cur.execute(f'DROP DATABASE "{db_name}"')


_PG_FIXTURES = {"pg_container", "pg_url", "fresh_db"}


def pytest_collection_modifyitems(config, items):
    """Tier 1 (PROSPECTA_TIER1=1): skip tests that need Postgres (they run in
    Tier 2: docs/decisions/0001-land-direct.md)."""
    import os

    if os.environ.get("PROSPECTA_TIER1") != "1":
        return
    skip = pytest.mark.skip(reason="needs Postgres: Tier 2 only")
    for item in items:
        if _PG_FIXTURES & set(getattr(item, "fixturenames", ())):
            item.add_marker(skip)
