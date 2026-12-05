"""Unit tests for explicit bank_id validation in Memory.set_channel_config and
Memory.set_recall_config, and blank query parameter 400s in HTTP GET /coverage
and GET /accounting.

Offline unit tests (Tier 1, no Postgres required) using unittest + in-memory
fakes. Invented examples only.
"""
from __future__ import annotations

import json
import sys
import threading
import types
import unittest
import urllib.error
import urllib.request
from contextlib import contextmanager


def _ensure_importable():
    """Allow importing prospecta.memory/service in minimal environments."""
    try:
        import prospecta.memory  # noqa: F401
        import prospecta.service  # noqa: F401
        return
    except ModuleNotFoundError:
        pass

    if "psycopg" not in sys.modules:
        psycopg_stub = types.ModuleType("psycopg")
        psycopg_stub.connect = lambda *a, **kw: None
        psycopg_stub.Connection = object
        psycopg_stub.Cursor = object
        sys.modules["psycopg"] = psycopg_stub
    if "psycopg_pool" not in sys.modules:
        pool_stub = types.ModuleType("psycopg_pool")
        pool_stub.ConnectionPool = object
        sys.modules["psycopg_pool"] = pool_stub
    if "pgvector" not in sys.modules:
        pgv_stub = types.ModuleType("pgvector")
        pgv_psycopg = types.ModuleType("pgvector.psycopg")
        pgv_psycopg.register_vector = lambda *a, **kw: None
        pgv_stub.psycopg = pgv_psycopg
        sys.modules["pgvector"] = pgv_stub
        sys.modules["pgvector.psycopg"] = pgv_psycopg
    if "yaml" not in sys.modules:
        yaml_stub = types.ModuleType("yaml")
        yaml_stub.safe_load = lambda s: {}
        sys.modules["yaml"] = yaml_stub
    if "litellm" not in sys.modules:
        litellm_stub = types.ModuleType("litellm")
        sys.modules["litellm"] = litellm_stub
    if "jinja2" not in sys.modules:
        jinja2_stub = types.ModuleType("jinja2")
        jinja2_stub.Environment = object
        jinja2_stub.FileSystemLoader = object
        sys.modules["jinja2"] = jinja2_stub


_ensure_importable()

from prospecta.memory import Memory  # noqa: E402
from prospecta.service import Server, Service, make_handler  # noqa: E402


class _NoDbCursor:
    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        raise AssertionError(f"database should not be queried for invalid bank_id: {sql}")


class _NoDbPool:
    def __init__(self):
        self.calls = 0

    @contextmanager
    def connection(self):
        self.calls += 1
        yield self

    @contextmanager
    def cursor(self):
        self.calls += 1
        yield _NoDbCursor()


class _FakeMemory:
    def __init__(self):
        self.default_bank_id = "harbour"
        self._default_bank_id = "harbour"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 4 for _ in texts]
        self._pool = _NoDbPool()
        self.accounting_calls: list[tuple[str | None, int, bool]] = []

    def recall_accounting(self, bank_id=None, *, review_limit=50, all_banks=False):
        self.accounting_calls.append((bank_id, review_limit, all_banks))
        return {
            "notes_tracked": 0,
            "considered": 0,
            "recalled": 0,
            "used": 0,
            "harmful": 0,
            "by_status": {"unverified": 0, "verified": 0, "harmful": 0, "superseded": 0},
            "review_candidates": [],
        }


class _FakeIndexer:
    def __init__(self):
        self.coverage_calls: list[tuple[str | None, str | None]] = []

    def coverage(self, kind=None, project=None):
        self.coverage_calls.append((kind, project))
        return []


def _http_get(base: str, path: str):
    req = urllib.request.Request(base + path, method="GET")
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read())
        finally:
            e.close()


class TestMemoryAndServiceConfigParity(unittest.TestCase):
    def test_memory_set_channel_config_rejects_empty_bank_id_before_db(self):
        mem = object.__new__(Memory)
        pool = _NoDbPool()
        mem._pool = pool
        mem._default_bank_id = "harbour"

        with self.assertRaises(ValueError):
            mem.set_channel_config([], bank_id="")
        self.assertEqual(pool.calls, 0)

    def test_memory_set_recall_config_rejects_empty_bank_id_before_db(self):
        mem = object.__new__(Memory)
        pool = _NoDbPool()
        mem._pool = pool
        mem._default_bank_id = "harbour"

        with self.assertRaises(ValueError):
            mem.set_recall_config({}, bank_id="")
        self.assertEqual(pool.calls, 0)

    def test_http_get_coverage_and_accounting_blank_query_values(self):
        mem = _FakeMemory()
        ix = _FakeIndexer()
        svc = Service(mem, ix)
        srv = Server(("127.0.0.1", 0), make_handler(svc, None))
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        base = f"http://127.0.0.1:{srv.server_address[1]}"
        try:
            st_cov, err_cov = _http_get(base, "/coverage?bank=")
            self.assertEqual(st_cov, 400)
            self.assertIn("non-empty", err_cov["error"])
            self.assertEqual(mem._pool.calls, 0)
            self.assertEqual(ix.coverage_calls, [])

            st_acc_bank, err_acc_bank = _http_get(base, "/accounting?bank=")
            self.assertEqual(st_acc_bank, 400)
            self.assertIn("non-empty", err_acc_bank["error"])
            self.assertEqual(mem._pool.calls, 0)
            self.assertEqual(mem.accounting_calls, [])

            st_acc_limit, err_acc_limit = _http_get(base, "/accounting?limit=")
            self.assertEqual(st_acc_limit, 400)
            self.assertIn("limit", err_acc_limit["error"])
            self.assertEqual(mem.accounting_calls, [])
        finally:
            srv.shutdown()
            srv.server_close()


if __name__ == "__main__":
    unittest.main()
