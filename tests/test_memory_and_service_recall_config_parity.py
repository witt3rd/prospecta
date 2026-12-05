"""Offline unit tests for:
1. Memory.set_recall_config raising ValueError for an unknown bank (cur.rowcount == 0)
   with transaction rollback.
2. Service._enforce_lookup_recall_allowed reusing Service._read_bank_profile_info
   (both Memory.bank_profile and SELECT_BANK fallback paths, including missing bank).

Tier 1 (no Postgres required), invented examples only.
"""
from __future__ import annotations

import sys
import types
import unittest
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
from prospecta.service import ApiError, Service  # noqa: E402


class _FakeCursor:
    def __init__(self, *, rowcount: int = 0, fetchone_row=None):
        self.rowcount = rowcount
        self._fetchone_row = fetchone_row
        self.executed: list[tuple[str, object]] = []

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        self.executed.append((sql, params))

    def fetchone(self):
        return self._fetchone_row


class _FakeConn:
    def __init__(self, cursor: _FakeCursor):
        self._cursor = cursor
        self.commits = 0
        self.rollbacks = 0

    def cursor(self):
        return self._cursor

    def commit(self):
        self.commits += 1

    def rollback(self):
        self.rollbacks += 1


class _FakePool:
    def __init__(self, conn: _FakeConn):
        self._conn = conn

    @contextmanager
    def connection(self):
        yield self._conn


class _FakeMemoryFallback:
    """Minimal Memory double without bank_profile, exercising SELECT_BANK fallback."""

    def __init__(self, default_bank_id: str, row):
        self.default_bank_id = default_bank_id
        self._default_bank_id = default_bank_id
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 4 for _ in texts]
        self._cursor = _FakeCursor(fetchone_row=row)
        self._conn = _FakeConn(self._cursor)
        self._pool = _FakePool(self._conn)


class _FakeMemoryWithBankProfile:
    def __init__(self, profiles: dict[str, tuple[str, dict]]):
        self.default_bank_id = "harbour"
        self._default_bank_id = "harbour"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 4 for _ in texts]
        self._profiles = profiles
        self.bank_profile_calls: list[str] = []
        self._pool = _FakePool(_FakeConn(_FakeCursor()))

    def bank_profile(self, bank_id: str | None = None) -> dict:
        target = self._default_bank_id if bank_id is None else bank_id
        self.bank_profile_calls.append(target)
        if target not in self._profiles:
            raise ValueError(f"No such bank: {target!r}")
        profile, cfg = self._profiles[target]
        return {
            "bank_id": target,
            "profile": profile,
            "profile_config": dict(cfg),
        }


class TestMemoryAndServiceRecallConfigParity(unittest.TestCase):
    def test_memory_set_recall_config_unknown_bank_raises_value_error_and_rolls_back(self):
        cur = _FakeCursor(rowcount=0)
        conn = _FakeConn(cur)
        mem = object.__new__(Memory)
        mem._pool = _FakePool(conn)
        mem._default_bank_id = "harbour"

        with self.assertRaises(ValueError) as ctx:
            mem.set_recall_config({}, bank_id="missing-bank")
        self.assertIn("No such bank: 'missing-bank'", str(ctx.exception))
        self.assertEqual(conn.rollbacks, 1)
        self.assertEqual(conn.commits, 0)
        self.assertEqual(len(cur.executed), 1)
        self.assertIn("UPDATE banks SET recall_config", cur.executed[0][0])

    def test_memory_set_recall_config_existing_bank_commits(self):
        cur = _FakeCursor(rowcount=1)
        conn = _FakeConn(cur)
        mem = object.__new__(Memory)
        mem._pool = _FakePool(conn)
        mem._default_bank_id = "harbour"

        mem.set_recall_config({"depth": "deep"}, bank_id="harbour")
        self.assertEqual(conn.commits, 1)
        self.assertEqual(conn.rollbacks, 0)

    def test_enforce_lookup_recall_allowed_reuses_read_bank_profile_info(self):
        mem = _FakeMemoryWithBankProfile({
            "harbour": ("task_domain", {"recall_allowed": False}),
        })
        svc = Service(mem, None)
        seen: list[tuple[str, object]] = []
        orig = svc._read_bank_profile_info

        def spy(bank_id: str, *, memory=None):
            seen.append((bank_id, memory))
            return orig(bank_id, memory=memory)

        svc._read_bank_profile_info = spy
        with self.assertRaises(ApiError) as ctx:
            svc._enforce_lookup_recall_allowed(mem)
        self.assertEqual(ctx.exception.status, 403)
        self.assertIn("recall_allowed=false", ctx.exception.message)
        self.assertEqual(seen, [("harbour", mem)])
        self.assertEqual(mem.bank_profile_calls, ["harbour"])

    def test_enforce_lookup_recall_allowed_ignores_missing_bank(self):
        mem = _FakeMemoryWithBankProfile({})
        svc = Service(mem, None)
        # Missing bank returns cleanly (lookup proceeds to its normal missing-bank handling).
        svc._enforce_lookup_recall_allowed(mem)
        self.assertEqual(mem.bank_profile_calls, ["harbour"])

    def test_enforce_lookup_recall_allowed_fallback_select_bank(self):
        # Row shape from SELECT_BANK: (bank_id, dim, model, mission, retain_mission, created, updated, profile, profile_config)
        row = ("staging-box", 4, "m", None, None, None, None, "staging", {})
        mem = _FakeMemoryFallback("staging-box", row)
        svc = Service(mem, None)
        with self.assertRaises(ApiError) as ctx:
            svc._enforce_lookup_recall_allowed(mem)
        self.assertEqual(ctx.exception.status, 403)
        self.assertIn("staging bank cannot be queried", ctx.exception.message)
        self.assertEqual(mem._conn.rollbacks, 1)


if __name__ == "__main__":
    unittest.main()
