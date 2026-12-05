"""Unit tests for Memory.bank_profile(...) in prospecta/memory.py.

Offline unit tests (Tier 1, no Postgres required) using unittest + in-memory
fakes to verify:
  1. `Memory.bank_profile(bank_id=None)` signature and default (`bank_id=None`).
  2. Returns `bank_id`, `profile`, `profile_config` (fresh dict copy), and
     `effective_profile_config` for `task_domain`, `lived_experience`, and
     `staging` banks, rolling back the read transaction.
  3. Defaults to `self._default_bank_id` when `bank_id=None`, and respects an
     explicit `bank_id`.
  4. Handles legacy/short rows without `profile`/`profile_config` columns by
     falling back to `DEFAULT_BANK_PROFILE` and `{}`.
  5. Raises `ValueError` for invalid `bank_id` or missing bank (rolling back
     the transaction).

Invented examples only.
"""
from __future__ import annotations

import datetime
import inspect
import sys
import types
import unittest
from contextlib import contextmanager


def _ensure_memory_importable():
    """Allow importing prospecta.memory in minimal environments without psycopg/pgvector."""
    try:
        import prospecta.memory  # noqa: F401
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


_ensure_memory_importable()

from prospecta.bank_defaults import DEFAULT_BANK_PROFILE, effective_profile_config  # noqa: E402
from prospecta.memory import Memory  # noqa: E402


class _FakeBankCursor:
    def __init__(self, rows_by_bank: dict[str, tuple]):
        self._rows_by_bank = rows_by_bank
        self._one = None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        s = " ".join(sql.split()).lower()
        self._one = None
        if "from banks" in s and "where bank_id = %(bank_id)s" in s:
            bank_id = (params or {}).get("bank_id")
            self._one = self._rows_by_bank.get(bank_id)
        else:
            raise AssertionError(f"unexpected SQL: {sql}")

    def fetchone(self):
        return self._one


class _TrackedConn:
    def __init__(self, rows_by_bank: dict[str, tuple]):
        self._rows_by_bank = rows_by_bank
        self.commits = 0
        self.rollbacks = 0

    def cursor(self):
        return _FakeBankCursor(self._rows_by_bank)

    def commit(self):
        self.commits += 1

    def rollback(self):
        self.rollbacks += 1


class _FakePool:
    def __init__(self, rows_by_bank: dict[str, tuple]):
        self._rows_by_bank = rows_by_bank
        self.conns: list[_TrackedConn] = []

    @contextmanager
    def connection(self):
        conn = _TrackedConn(self._rows_by_bank)
        self.conns.append(conn)
        yield conn


def _make_stub_memory(rows_by_bank: dict[str, tuple], *, bank_id: str = "harbour") -> tuple[Memory, _FakePool]:
    mem = object.__new__(Memory)
    pool = _FakePool(rows_by_bank)
    mem._pool = pool
    mem._default_bank_id = bank_id
    return mem, pool


def _bank_row(bank_id: str, profile: str = "task_domain", profile_config: dict | None = None) -> tuple:
    now = datetime.datetime(2026, 3, 1, 9, 0, 0, tzinfo=datetime.timezone.utc)
    return (bank_id, 64, "stub-embed", None, None, now, now, profile, profile_config)


class MemoryBankProfileTests(unittest.TestCase):
    def test_signature_and_default(self):
        sig = inspect.signature(Memory.bank_profile)
        params = sig.parameters
        self.assertIn("bank_id", params)
        self.assertIsNone(params["bank_id"].default)

    def test_defaults_to_default_bank_id_and_rolls_back(self):
        stored = {"window": 14, "promote_to": "harbour-notes"}
        mem, pool = _make_stub_memory(
            {"harbour": _bank_row("harbour", "staging", stored)},
            bank_id="harbour",
        )
        out = mem.bank_profile()
        self.assertEqual(out["bank_id"], "harbour")
        self.assertEqual(out["profile"], "staging")
        self.assertEqual(out["profile_config"], {"window": 14, "promote_to": "harbour-notes"})
        self.assertIsNot(out["profile_config"], stored)
        self.assertEqual(
            out["effective_profile_config"],
            effective_profile_config("staging", stored),
        )
        self.assertFalse(out["effective_profile_config"]["recall_allowed"])
        self.assertEqual(len(pool.conns), 1)
        self.assertEqual(pool.conns[0].commits, 0)
        self.assertEqual(pool.conns[0].rollbacks, 1)

    def test_explicit_bank_id_lived_experience_protects_auto_retire(self):
        mem, pool = _make_stub_memory(
            {
                "harbour": _bank_row("harbour", "task_domain", {}),
                "diary": _bank_row("diary", "lived_experience", {"auto_retire": True, "window": 30}),
            },
            bank_id="harbour",
        )
        out = mem.bank_profile("diary")
        self.assertEqual(out["bank_id"], "diary")
        self.assertEqual(out["profile"], "lived_experience")
        self.assertEqual(out["profile_config"], {"auto_retire": True, "window": 30})
        self.assertFalse(out["effective_profile_config"]["auto_retire"])
        self.assertTrue(out["effective_profile_config"]["recall_allowed"])
        self.assertEqual(out["effective_profile_config"]["window"], 30)
        self.assertEqual(pool.conns[0].rollbacks, 1)

    def test_null_or_short_row_falls_back_to_defaults(self):
        mem, _ = _make_stub_memory(
            {
                "nullcfg": _bank_row("nullcfg", "task_domain", None),
                "short": ("short", 64, None, None, None, None, None),
            }
        )
        out_null = mem.bank_profile("nullcfg")
        self.assertEqual(out_null["profile"], "task_domain")
        self.assertEqual(out_null["profile_config"], {})
        self.assertEqual(
            out_null["effective_profile_config"],
            effective_profile_config("task_domain", {}),
        )

        out_short = mem.bank_profile("short")
        self.assertEqual(out_short["profile"], DEFAULT_BANK_PROFILE)
        self.assertEqual(out_short["profile_config"], {})
        self.assertEqual(
            out_short["effective_profile_config"],
            effective_profile_config(DEFAULT_BANK_PROFILE, {}),
        )

    def test_missing_bank_raises_value_error_and_rolls_back(self):
        mem, pool = _make_stub_memory({})
        with self.assertRaisesRegex(ValueError, "No such bank"):
            mem.bank_profile("no-such-bank")
        self.assertEqual(len(pool.conns), 1)
        self.assertEqual(pool.conns[0].commits, 0)
        self.assertEqual(pool.conns[0].rollbacks, 1)

    def test_invalid_bank_id_raises_before_db(self):
        mem, pool = _make_stub_memory({})
        for bad in ("", "bad bank!", "x" * 64, 123):
            with self.assertRaises(ValueError):
                mem.bank_profile(bad)  # type: ignore[arg-type]
        self.assertEqual(pool.conns, [])


if __name__ == "__main__":
    unittest.main()
