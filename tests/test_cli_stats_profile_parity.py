"""Unit tests for CLI bank stats `effective_profile_config` and stats exit-code parity.

Covers:
  - `prospecta.cli.bank.run_stats` emitting `effective_profile_config` from
    `Memory.bank_profile(...)` (and computing it via `effective_profile_config()`
    when `bank_profile` omits it or when falling back to `_pool.cursor()`)
  - `prospecta.cli.stats.cmd_stats` mapping `ValueError` and `PermissionError`
    from `bank_profile` / `recall_accounting` to exit code 3 (parity with
    `run_stats` / `run_set_profile` / `cmd_eval` / `cmd_search`), while other
    exceptions still return exit code 2

Uses unittest + invented examples only (pytest-compatible without Postgres).
"""
from __future__ import annotations

import argparse
import contextlib
import datetime
import io
import json
import sys
import types
import unittest
from unittest.mock import patch


def _ensure_cli_importable():
    """Allow importing prospecta.cli.* in minimal environments without psycopg/pgvector."""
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


_ensure_cli_importable()

import prospecta.db.queries as db_queries  # noqa: E402
from prospecta.cli import _common  # noqa: E402
from prospecta.cli import bank as cli_bank  # noqa: E402
from prospecta.cli.stats import cmd_stats  # noqa: E402
from prospecta.memory import BankStats  # noqa: E402


class _FakeConn:
    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


class _FakePoolConn:
    def connection(self):
        return _FakeConn()


class _FakeBankCursor:
    def __init__(self, rows: dict[str, tuple]):
        self._rows = rows
        self._one = None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        key = params["bank_id"] if isinstance(params, dict) else params[0]
        self._one = self._rows.get(key)

    def fetchone(self):
        return self._one


class _FakeCursorPool:
    def __init__(self, rows: dict[str, tuple]):
        self._rows = rows

    @contextlib.contextmanager
    def cursor(self):
        yield _FakeBankCursor(self._rows)


class TestRunStatsEffectiveProfileConfig(unittest.TestCase):
    def test_run_stats_includes_effective_profile_config_from_bank_profile(self):
        now = datetime.datetime(2026, 3, 2, 8, 30, tzinfo=datetime.timezone.utc)

        class _Mem:
            def __init__(self, *, database_url, bank_id):
                self.database_url = database_url
                self.default_bank_id = bank_id
                self.closed = False

            def bank_stats(self, bank_id):
                return BankStats(
                    bank_id=bank_id,
                    documents=2,
                    memory_items=6,
                    last_retain_at=now,
                )

            def bank_profile(self, bank_id=None):
                return {
                    "bank_id": bank_id or self.default_bank_id,
                    "profile": "staging",
                    "profile_config": {"promote_to": "harbour-notes"},
                    "effective_profile_config": {
                        "recall_allowed": False,
                        "auto_retire": True,
                        "promote_to": "harbour-notes",
                    },
                }

            def close(self):
                self.closed = True

        stdout = io.StringIO()
        with patch.object(cli_bank, "Memory", _Mem), contextlib.redirect_stdout(stdout):
            rc = cli_bank.run_stats(
                argparse.Namespace(database_url="postgres://u:p@localhost/db", bank="stage-notes")
            )

        self.assertEqual(rc, 0)
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["profile"], "staging")
        self.assertEqual(payload["profile_config"], {"promote_to": "harbour-notes"})
        self.assertEqual(
            payload["effective_profile_config"],
            {
                "recall_allowed": False,
                "auto_retire": True,
                "promote_to": "harbour-notes",
            },
        )

    def test_run_stats_computes_effective_profile_config_on_legacy_fallback(self):
        now = datetime.datetime(2026, 3, 2, 8, 30, tzinfo=datetime.timezone.utc)
        rows = {
            "diary-bank": (
                "diary-bank",
                32,
                None,
                None,
                None,
                now,
                now,
                "lived_experience",
                {"window": 30},
            )
        }

        class _LegacyMem:
            def __init__(self, *, database_url, bank_id):
                self._pool = _FakeCursorPool(rows)
                self.closed = False

            def bank_stats(self, bank_id):
                return BankStats(
                    bank_id=bank_id,
                    documents=1,
                    memory_items=3,
                    last_retain_at=now,
                )

            def close(self):
                self.closed = True

        stdout = io.StringIO()
        with patch.object(cli_bank, "Memory", _LegacyMem), contextlib.redirect_stdout(stdout):
            rc = cli_bank.run_stats(
                argparse.Namespace(database_url="postgres://u:p@localhost/db", bank="diary-bank")
            )

        self.assertEqual(rc, 0)
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["profile"], "lived_experience")
        self.assertEqual(payload["profile_config"], {"window": 30})
        self.assertEqual(
            payload["effective_profile_config"],
            {"recall_allowed": True, "auto_retire": False, "window": 30},
        )


class TestCmdStatsExitParity(unittest.TestCase):
    def test_cmd_stats_maps_value_and_permission_errors_to_exit_3(self):
        counters = {"banks": 1, "documents": 2, "memory_items": 5}

        class _FailingProfileMem:
            def __init__(self, err):
                self.default_bank_id = "missing-bank"
                self._pool = _FakePoolConn()
                self._err = err

            def bank_profile(self, bank_id=None):
                raise self._err

        for err in (
            ValueError("No such bank: 'missing-bank'"),
            PermissionError("recall_allowed=false"),
        ):
            mem = _FailingProfileMem(err)
            stderr = io.StringIO()
            with (
                patch.object(_common, "make_memory", return_value=mem),
                patch.object(db_queries, "stats", return_value=counters),
                contextlib.redirect_stderr(stderr),
            ):
                rc = cmd_stats(argparse.Namespace(bank_only=True, accounting=False, json=True))
            self.assertEqual(rc, 3)
            self.assertIn(f"error: {err}", stderr.getvalue())
            self.assertNotIn("stats failed:", stderr.getvalue())

        class _FailingAccountingMem:
            def __init__(self, err):
                self.default_bank_id = "harbour-notes"
                self._pool = _FakePoolConn()
                self._err = err

            def recall_accounting(self, **kwargs):
                raise self._err

        for err in (
            ValueError("No such bank: 'harbour-notes'"),
            PermissionError("bank locked"),
        ):
            mem = _FailingAccountingMem(err)
            stderr = io.StringIO()
            with (
                patch.object(_common, "make_memory", return_value=mem),
                patch.object(db_queries, "stats", return_value=counters),
                contextlib.redirect_stderr(stderr),
            ):
                rc = cmd_stats(argparse.Namespace(bank_only=False, accounting=True, json=False))
            self.assertEqual(rc, 3)
            self.assertIn(f"error: {err}", stderr.getvalue())
            self.assertNotIn("stats failed:", stderr.getvalue())

    def test_cmd_stats_unexpected_error_still_returns_2(self):
        class _BoomMem:
            default_bank_id = "harbour-notes"
            _pool = _FakePoolConn()

        stderr = io.StringIO()
        with (
            patch.object(_common, "make_memory", return_value=_BoomMem()),
            patch.object(db_queries, "stats", side_effect=RuntimeError("db down")),
            contextlib.redirect_stderr(stderr),
        ):
            rc = cmd_stats(argparse.Namespace(bank_only=False, accounting=False, json=True))

        self.assertEqual(rc, 2)
        self.assertIn("error: stats failed: db down", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
