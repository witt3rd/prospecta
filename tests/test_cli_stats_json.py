"""Tests for `--json` output flag on `prospecta stats` (including `--accounting`) CLI.

Covers:
  - `_build_parser()` exposes `--json` on `stats`, defaulting to False
  - `main(["stats", "--json"])` emits JSON with `bank`, `bank_only`, `counters`
    and omits `accounting` when `--accounting` is not passed
  - `main(["stats", "--bank-only", "--accounting", "--json"])` scopes queries to
    the active bank and includes `accounting` (totals, `by_status`, `review_candidates`)
  - `cmd_stats` without `json` attribute in Namespace defaults to pretty output
  - Error handling when `stats` / `recall_accounting_summary` raises returns 2

Uses unittest + invented examples only (pytest-compatible without Postgres).
"""
from __future__ import annotations

import argparse
import contextlib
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

from prospecta.cli import _common  # noqa: E402
from prospecta.cli.__main__ import _build_parser, main  # noqa: E402
from prospecta.cli.stats import cmd_stats  # noqa: E402
import prospecta.db.queries as db_queries  # noqa: E402


class _FakeConn:
    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


class _FakePool:
    def __init__(self, conn):
        self._conn = conn

    def connection(self):
        return self._conn


class _FakeMemory:
    def __init__(self, bank_id="harbour-notes"):
        self.default_bank_id = bank_id
        self._pool = _FakePool(_FakeConn())


def _sample_counters(bank_id):
    if bank_id is None:
        return {
            "banks": 2,
            "documents": 14,
            "memory_items": 42,
            "retain_events": 14,
            "recall_events": 9,
            "sweep_passes": 3,
        }
    return {
        "banks": 1,
        "documents": 7,
        "memory_items": 21,
        "retain_events": 7,
        "recall_events": 5,
        "sweep_passes": 2,
    }


def _sample_accounting(bank_id):
    return {
        "notes_tracked": 4 if bank_id is None else 2,
        "considered": 12,
        "recalled": 8,
        "used": 3,
        "harmful": 1,
        "by_status": {
            "unverified": 1,
            "verified": 1,
            "harmful": 1,
            "superseded": 0,
        },
        "review_candidates": [
            {
                "bank_id": bank_id or "harbour-notes",
                "document_id": "doc-beacon-9",
                "source": "harbor/beacon-9",
                "considered": 4,
                "recalled": 3,
                "used": 0,
                "harmful": 1,
                "verification_status": "harmful",
                "last_feedback_at": "2026-01-15T10:30:00+00:00",
                "reasons": ["harmful_feedback"],
            }
        ],
    }


class TestCliStatsJson(unittest.TestCase):
    def test_parser_default_and_flag(self):
        parser = _build_parser()
        args_default = parser.parse_args(["stats"])
        self.assertEqual(args_default.command, "stats")
        self.assertFalse(args_default.json)
        self.assertFalse(args_default.bank_only)
        self.assertFalse(args_default.accounting)

        args_flag = parser.parse_args(["stats", "--bank-only", "--accounting", "--json"])
        self.assertTrue(args_flag.json)
        self.assertTrue(args_flag.bank_only)
        self.assertTrue(args_flag.accounting)

    def test_main_stats_json_without_accounting(self):
        mem = _FakeMemory(bank_id="harbour-notes")
        seen = {}

        def fake_stats(conn, *, bank_id=None):
            seen["stats_bank_id"] = bank_id
            return _sample_counters(bank_id)

        def fail_accounting(*a, **kw):
            raise AssertionError("recall_accounting_summary should not be called")

        stdout = io.StringIO()
        with (
            patch.object(_common, "make_memory", return_value=mem),
            patch.object(db_queries, "stats", side_effect=fake_stats),
            patch.object(db_queries, "recall_accounting_summary", side_effect=fail_accounting),
            contextlib.redirect_stdout(stdout),
        ):
            rc = main(["stats", "--json"])

        self.assertEqual(rc, 0)
        self.assertIsNone(seen["stats_bank_id"])
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["bank"], "harbour-notes")
        self.assertIs(payload["bank_only"], False)
        self.assertEqual(payload["counters"], _sample_counters(None))
        self.assertNotIn("accounting", payload)

    def test_main_stats_accounting_json_bank_only(self):
        mem = _FakeMemory(bank_id="harbour-notes")
        seen = {}

        def fake_stats(conn, *, bank_id=None):
            seen["stats_bank_id"] = bank_id
            return _sample_counters(bank_id)

        def fake_accounting(conn, *, bank_id=None):
            seen["accounting_bank_id"] = bank_id
            return _sample_accounting(bank_id)

        stdout = io.StringIO()
        with (
            patch.object(_common, "make_memory", return_value=mem),
            patch.object(db_queries, "stats", side_effect=fake_stats),
            patch.object(db_queries, "recall_accounting_summary", side_effect=fake_accounting),
            contextlib.redirect_stdout(stdout),
        ):
            rc = main(["stats", "--bank-only", "--accounting", "--json"])

        self.assertEqual(rc, 0)
        self.assertEqual(seen["stats_bank_id"], "harbour-notes")
        self.assertEqual(seen["accounting_bank_id"], "harbour-notes")
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["bank"], "harbour-notes")
        self.assertIs(payload["bank_only"], True)
        self.assertEqual(payload["counters"], _sample_counters("harbour-notes"))
        self.assertEqual(payload["accounting"], _sample_accounting("harbour-notes"))

    def test_cmd_stats_without_json_attr_prints_pretty(self):
        mem = _FakeMemory(bank_id="harbour-notes")
        args = argparse.Namespace(bank_only=False, accounting=False)

        stdout = io.StringIO()
        with (
            patch.object(_common, "make_memory", return_value=mem),
            patch.object(db_queries, "stats", return_value=_sample_counters(None)),
            contextlib.redirect_stdout(stdout),
        ):
            rc = cmd_stats(args)

        self.assertEqual(rc, 0)
        out = stdout.getvalue()
        self.assertIn("bank: harbour-notes", out)
        self.assertIn("documents", out)

    def test_cmd_stats_error_returns_2(self):
        mem = _FakeMemory(bank_id="harbour-notes")
        args = argparse.Namespace(bank_only=False, accounting=True, json=True)

        stderr = io.StringIO()
        with (
            patch.object(_common, "make_memory", return_value=mem),
            patch.object(db_queries, "stats", side_effect=RuntimeError("db down")),
            contextlib.redirect_stderr(stderr),
        ):
            rc = cmd_stats(args)

        self.assertEqual(rc, 2)
        self.assertIn("error: stats failed: db down", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
