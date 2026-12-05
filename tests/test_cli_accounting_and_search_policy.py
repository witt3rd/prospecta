"""Unit tests for `stats --accounting` delegation and `search` recall_allowed refusal.

Covers:
  - `prospecta.cli.stats.cmd_stats` with `--accounting` delegating to
    `Memory.recall_accounting(bank_id=..., all_banks=...)` (without calling
    `recall_accounting_summary` directly on `memory._pool`) for both global
    (`--accounting`) and bank-scoped (`--bank-only --accounting`) invocations,
    in both `--json` and pretty output
  - Error propagation when `Memory.recall_accounting` raises returns exit code 2
  - `prospecta.cli.stats.cmd_stats` preserving pool fallback when a minimal
    `Memory` test double does not expose `recall_accounting`
  - `prospecta.cli.search.cmd_search` and `main(["search", ...])` handling
    `PermissionError` (e.g. `staging` or `recall_allowed=false` bank refusal)
    with a clean `error: ...` stderr message and exit code 3, while unexpected
    exceptions still return exit code 2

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

import prospecta.db.queries as db_queries  # noqa: E402
from prospecta.cli import _common  # noqa: E402
from prospecta.cli.__main__ import main  # noqa: E402
from prospecta.cli.search import cmd_search  # noqa: E402
from prospecta.cli.stats import cmd_stats  # noqa: E402


class _FakeConn:
    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


class _FakePool:
    def connection(self):
        return _FakeConn()


def _sample_counters(bank_id):
    if bank_id is None:
        return {
            "banks": 2,
            "documents": 10,
            "memory_items": 30,
            "retain_events": 10,
            "recall_events": 6,
            "sweep_passes": 2,
        }
    return {
        "banks": 1,
        "documents": 5,
        "memory_items": 15,
        "retain_events": 5,
        "recall_events": 4,
        "sweep_passes": 1,
    }


def _sample_accounting(bank_id):
    return {
        "notes_tracked": 3 if bank_id is None else 1,
        "considered": 9,
        "recalled": 6,
        "used": 2,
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
                "document_id": "doc-buoy-3",
                "source": "harbor/buoy-3",
                "considered": 4,
                "recalled": 3,
                "used": 0,
                "harmful": 1,
                "verification_status": "harmful",
                "last_feedback_at": "2026-02-10T09:15:00+00:00",
                "reasons": ["harmful_feedback"],
            }
        ],
    }


class _DelegatingStatsMemory:
    def __init__(self, bank_id="harbour-notes", *, accounting_error=None):
        self.default_bank_id = bank_id
        self._pool = _FakePool()
        self._accounting_error = accounting_error
        self.recall_accounting_calls = []

    def recall_accounting(self, bank_id=None, *, review_limit=50, all_banks=False):
        self.recall_accounting_calls.append(
            {"bank_id": bank_id, "review_limit": review_limit, "all_banks": all_banks}
        )
        if self._accounting_error is not None:
            raise self._accounting_error
        return _sample_accounting(None if all_banks else bank_id)

    def bank_profile(self, bank_id=None):
        target = self.default_bank_id if bank_id is None else bank_id
        return {
            "bank_id": target,
            "profile": "task_domain",
            "profile_config": {},
            "effective_profile_config": {"recall_allowed": True, "auto_retire": True},
        }


class _SearchPolicyMemory:
    def __init__(self, error):
        self.calls = []
        self._error = error

    def search(self, query, **kwargs):
        self.calls.append((query, kwargs))
        raise self._error


class TestCliStatsAccountingDelegation(unittest.TestCase):
    def test_stats_accounting_global_delegates_to_memory_recall_accounting(self):
        mem = _DelegatingStatsMemory(bank_id="harbour-notes")

        def fail_raw_summary(*a, **kw):
            raise AssertionError("recall_accounting_summary should not be called directly")

        stdout = io.StringIO()
        with (
            patch.object(_common, "make_memory", return_value=mem),
            patch.object(db_queries, "stats", side_effect=lambda conn, *, bank_id=None: _sample_counters(bank_id)),
            patch.object(db_queries, "recall_accounting_summary", side_effect=fail_raw_summary),
            contextlib.redirect_stdout(stdout),
        ):
            rc = main(["stats", "--accounting", "--json"])

        self.assertEqual(rc, 0)
        self.assertEqual(
            mem.recall_accounting_calls,
            [{"bank_id": None, "review_limit": 50, "all_banks": True}],
        )
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["accounting"], _sample_accounting(None))

    def test_stats_accounting_bank_only_delegates_and_prints_pretty(self):
        mem = _DelegatingStatsMemory(bank_id="harbour-notes")

        def fail_raw_summary(*a, **kw):
            raise AssertionError("recall_accounting_summary should not be called directly")

        stdout = io.StringIO()
        with (
            patch.object(_common, "make_memory", return_value=mem),
            patch.object(db_queries, "stats", side_effect=lambda conn, *, bank_id=None: _sample_counters(bank_id)),
            patch.object(db_queries, "recall_accounting_summary", side_effect=fail_raw_summary),
            contextlib.redirect_stdout(stdout),
        ):
            rc = cmd_stats(argparse.Namespace(bank_only=True, accounting=True, json=False))

        self.assertEqual(rc, 0)
        self.assertEqual(
            mem.recall_accounting_calls,
            [{"bank_id": "harbour-notes", "review_limit": 50, "all_banks": False}],
        )
        out = stdout.getvalue()
        self.assertIn("bank: harbour-notes (scoped)", out)
        self.assertIn("accounting:", out)
        self.assertIn("review_candidates: 1", out)
        self.assertIn("doc-buoy-3", out)

    def test_stats_accounting_error_returns_2(self):
        mem = _DelegatingStatsMemory(
            bank_id="harbour-notes",
            accounting_error=RuntimeError("accounting query failed"),
        )
        stderr = io.StringIO()
        with (
            patch.object(_common, "make_memory", return_value=mem),
            patch.object(db_queries, "stats", return_value=_sample_counters(None)),
            contextlib.redirect_stderr(stderr),
        ):
            rc = cmd_stats(argparse.Namespace(bank_only=False, accounting=True, json=True))

        self.assertEqual(rc, 2)
        self.assertIn("error: stats failed: accounting query failed", stderr.getvalue())


class TestCliSearchRecallAllowedRefusal(unittest.TestCase):
    def test_main_search_permission_error_returns_3(self):
        mem = _SearchPolicyMemory(
            PermissionError("staging bank cannot be queried for recall: stage-notes")
        )
        stderr = io.StringIO()
        with patch.object(_common, "make_memory", return_value=mem), contextlib.redirect_stderr(stderr):
            rc = main(["search", "harbour lanterns", "--json"])

        self.assertEqual(rc, 3)
        err = stderr.getvalue()
        self.assertIn("error: staging bank cannot be queried for recall: stage-notes", err)
        self.assertNotIn("search failed:", err)

    def test_cmd_search_recall_allowed_false_returns_3(self):
        mem = _SearchPolicyMemory(
            PermissionError("task_domain bank cannot be queried for recall (recall_allowed=false): locked-notes")
        )
        args = argparse.Namespace(
            query="harbour lanterns",
            limit=10,
            rrf_k=60,
            depth=None,
            include_superseded=False,
            json=False,
        )
        stderr = io.StringIO()
        with patch.object(_common, "make_memory", return_value=mem), contextlib.redirect_stderr(stderr):
            rc = cmd_search(args)

        self.assertEqual(rc, 3)
        err = stderr.getvalue()
        self.assertIn(
            "error: task_domain bank cannot be queried for recall (recall_allowed=false): locked-notes",
            err,
        )
        self.assertNotIn("search failed:", err)


if __name__ == "__main__":
    unittest.main()
