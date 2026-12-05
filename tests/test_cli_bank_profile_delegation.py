"""Unit tests for CLI bank profile/feedback and `stats --bank-only` delegation to Memory helpers.

Covers:
  - `prospecta.cli.bank._fetch_bank_profile`, `run_set_profile`, and `run_stats`
    delegating to `Memory.bank_profile(...)` (without touching `mem._pool`)
  - `prospecta.cli.bank.run_feedback` delegating to `Memory.record_feedback(...)`
    (JSON output, pretty output, missing-document exit code 3, validation exit code 4,
    unexpected error exit code 2)
  - `prospecta.cli.stats.cmd_stats` with `--bank-only` delegating to
    `Memory.bank_profile(bank_id)` and emitting `profile`, `profile_config`, and
    `effective_profile_config` in `--json` and pretty output (and omitting them when
    `--bank-only` is False)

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
from prospecta.cli.__main__ import main  # noqa: E402
from prospecta.cli.stats import cmd_stats  # noqa: E402
from prospecta.memory import BankStats  # noqa: E402


SAMPLE_DOC_ID = "11111111-2222-3333-4444-555555555555"


class _ForbiddenPool:
    def cursor(self):
        raise AssertionError("CLI should delegate to Memory helper instead of _pool.cursor()")

    def connection(self):
        raise AssertionError("CLI should delegate to Memory helper instead of _pool.connection()")


class _DelegatingBankMemory:
    def __init__(self, *, database_url, bank_id, profile="task_domain", stored_config=None, feedback_error=None):
        self.database_url = database_url
        self.default_bank_id = bank_id
        self.profile = profile
        self.stored_config = dict(stored_config or {})
        self.feedback_error = feedback_error
        self._pool = _ForbiddenPool()
        self.bank_profile_calls = []
        self.set_profile_calls = []
        self.feedback_calls = []
        self.closed = False

    def bank_profile(self, bank_id=None):
        target = self.default_bank_id if bank_id is None else bank_id
        self.bank_profile_calls.append(target)
        return {
            "bank_id": target,
            "profile": self.profile,
            "profile_config": dict(self.stored_config),
            "effective_profile_config": {
                "auto_retire": self.profile == "task_domain",
                **self.stored_config,
            },
        }

    def set_profile_config(self, config, bank_id=None, *, profile=None):
        self.set_profile_calls.append((dict(config), bank_id, profile))
        if profile is not None:
            self.profile = profile
        self.stored_config = dict(config)

    def bank_stats(self, bank_id=None):
        return BankStats(
            bank_id=bank_id or self.default_bank_id,
            documents=4,
            memory_items=12,
            last_retain_at=datetime.datetime(2026, 3, 1, 10, 0, tzinfo=datetime.timezone.utc),
        )

    def record_feedback(self, document_id, signal, *, bank_id=None, context=None):
        self.feedback_calls.append((document_id, signal, bank_id, context))
        if self.feedback_error is not None:
            raise self.feedback_error
        return {
            "feedback_id": 11,
            "feedback_at": "2026-03-01T10:00:00+00:00",
            "bank_id": bank_id or self.default_bank_id,
            "document_id": document_id,
            "considered": 1,
            "recalled": 1,
            "used": 1 if signal == "used" else 0,
            "harmful": 1 if signal == "harmful" else 0,
            "verification_status": "verified" if signal == "verified" else "unverified",
            "last_feedback_at": "2026-03-01T10:00:00+00:00",
        }

    def close(self):
        self.closed = True


class _FakeConn:
    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


class _StatsPool:
    def connection(self):
        return _FakeConn()


class _StatsMemory:
    def __init__(self, bank_id="harbour-notes"):
        self.default_bank_id = bank_id
        self._pool = _StatsPool()
        self.bank_profile_calls = []

    def bank_profile(self, bank_id=None):
        target = self.default_bank_id if bank_id is None else bank_id
        self.bank_profile_calls.append(target)
        return {
            "bank_id": target,
            "profile": "staging",
            "profile_config": {"promote_to": "main-notes"},
            "effective_profile_config": {
                "auto_retire": False,
                "promote_to": "main-notes",
                "window": 14,
            },
        }


class TestCliBankProfileAndFeedbackDelegation(unittest.TestCase):
    def test_run_set_profile_delegates_to_bank_profile_without_pool_cursor(self):
        created = []

        def _make_mem(*, database_url, bank_id):
            mem = _DelegatingBankMemory(
                database_url=database_url,
                bank_id=bank_id,
                profile="task_domain",
                stored_config={"window": 14},
            )
            created.append(mem)
            return mem

        stdout = io.StringIO()
        with patch.object(cli_bank, "Memory", _make_mem), contextlib.redirect_stdout(stdout):
            rc = cli_bank.run_set_profile(
                argparse.Namespace(
                    database_url="postgres://u:p@localhost/db",
                    bank="harbour-notes",
                    profile="lived_experience",
                    profile_config=None,
                )
            )

        self.assertEqual(rc, 0)
        self.assertTrue(created[0].closed)
        self.assertEqual(created[0].bank_profile_calls, ["harbour-notes", "harbour-notes"])
        self.assertEqual(
            created[0].set_profile_calls,
            [({"window": 14}, "harbour-notes", "lived_experience")],
        )
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["profile"], "lived_experience")
        self.assertEqual(payload["profile_config"], {"window": 14})

    def test_run_stats_delegates_to_bank_profile_without_pool_cursor(self):
        created = []

        def _make_mem(*, database_url, bank_id):
            mem = _DelegatingBankMemory(
                database_url=database_url,
                bank_id=bank_id,
                profile="staging",
                stored_config={"promote_to": "harbour-notes"},
            )
            created.append(mem)
            return mem

        stdout = io.StringIO()
        with patch.object(cli_bank, "Memory", _make_mem), contextlib.redirect_stdout(stdout):
            rc = cli_bank.run_stats(
                argparse.Namespace(database_url="postgres://u:p@localhost/db", bank="stage-notes")
            )

        self.assertEqual(rc, 0)
        self.assertTrue(created[0].closed)
        self.assertEqual(created[0].bank_profile_calls, ["stage-notes"])
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["profile"], "staging")
        self.assertEqual(payload["profile_config"], {"promote_to": "harbour-notes"})

    def test_run_feedback_delegates_to_memory_record_feedback(self):
        created = []

        def _make_mem(*, database_url, bank_id):
            mem = _DelegatingBankMemory(database_url=database_url, bank_id=bank_id)
            created.append(mem)
            return mem

        stdout = io.StringIO()
        with patch.object(cli_bank, "Memory", _make_mem), contextlib.redirect_stdout(stdout):
            rc = main(
                [
                    "--database-url",
                    "postgres://u:p@localhost/db",
                    "--bank",
                    "harbour-notes",
                    "feedback",
                    "--document-id",
                    SAMPLE_DOC_ID,
                    "--signal",
                    "used",
                    "--context",
                    '{"query": "tide table"}',
                    "--json",
                ]
            )

        self.assertEqual(rc, 0)
        self.assertTrue(created[0].closed)
        self.assertEqual(
            created[0].feedback_calls,
            [(SAMPLE_DOC_ID, "used", "harbour-notes", {"query": "tide table"})],
        )
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["status"], "ok")
        self.assertEqual(payload["accounting"]["used"], 1)

    def test_run_feedback_maps_memory_errors(self):
        # Missing document -> exit 3
        def _make_missing(*, database_url, bank_id):
            return _DelegatingBankMemory(
                database_url=database_url,
                bank_id=bank_id,
                feedback_error=ValueError(
                    f"No such document {SAMPLE_DOC_ID!r} in bank {bank_id!r}"
                ),
            )

        stderr = io.StringIO()
        with patch.object(cli_bank, "Memory", _make_missing), contextlib.redirect_stderr(stderr):
            rc = cli_bank.run_feedback(
                argparse.Namespace(
                    database_url="postgres://u:p@localhost/db",
                    bank="harbour-notes",
                    document_id=SAMPLE_DOC_ID,
                    signal="used",
                    context=None,
                    json=False,
                )
            )
        self.assertEqual(rc, 3)
        self.assertIn("no such document", stderr.getvalue())

        # Validation ValueError -> exit 4
        def _make_bad_val(*, database_url, bank_id):
            return _DelegatingBankMemory(
                database_url=database_url,
                bank_id=bank_id,
                feedback_error=ValueError("invalid context"),
            )

        stderr = io.StringIO()
        with patch.object(cli_bank, "Memory", _make_bad_val), contextlib.redirect_stderr(stderr):
            rc = cli_bank.run_feedback(
                argparse.Namespace(
                    database_url="postgres://u:p@localhost/db",
                    bank="harbour-notes",
                    document_id=SAMPLE_DOC_ID,
                    signal="used",
                    context=None,
                    json=False,
                )
            )
        self.assertEqual(rc, 4)
        self.assertIn("invalid context", stderr.getvalue())

        # Unexpected exception -> exit 2
        def _make_boom(*, database_url, bank_id):
            return _DelegatingBankMemory(
                database_url=database_url,
                bank_id=bank_id,
                feedback_error=RuntimeError("db down"),
            )

        stderr = io.StringIO()
        with patch.object(cli_bank, "Memory", _make_boom), contextlib.redirect_stderr(stderr):
            rc = cli_bank.run_feedback(
                argparse.Namespace(
                    database_url="postgres://u:p@localhost/db",
                    bank="harbour-notes",
                    document_id=SAMPLE_DOC_ID,
                    signal="used",
                    context=None,
                    json=False,
                )
            )
        self.assertEqual(rc, 2)
        self.assertIn("feedback failed: db down", stderr.getvalue())

    def test_cmd_stats_bank_only_includes_profile_in_json_and_pretty(self):
        mem = _StatsMemory(bank_id="stage-notes")
        counters = {"banks": 1, "documents": 5, "memory_items": 15}

        # --bank-only --json includes profile, profile_config, effective_profile_config
        stdout_json = io.StringIO()
        with (
            patch.object(_common, "make_memory", return_value=mem),
            patch.object(db_queries, "stats", return_value=counters),
            contextlib.redirect_stdout(stdout_json),
        ):
            rc = cmd_stats(argparse.Namespace(bank_only=True, accounting=False, json=True))
        self.assertEqual(rc, 0)
        self.assertEqual(mem.bank_profile_calls, ["stage-notes"])
        payload = json.loads(stdout_json.getvalue())
        self.assertEqual(payload["profile"], "staging")
        self.assertEqual(payload["profile_config"], {"promote_to": "main-notes"})
        self.assertEqual(
            payload["effective_profile_config"],
            {"auto_retire": False, "promote_to": "main-notes", "window": 14},
        )

        # --bank-only pretty output prints profile and effective_profile_config
        mem2 = _StatsMemory(bank_id="stage-notes")
        stdout_pretty = io.StringIO()
        with (
            patch.object(_common, "make_memory", return_value=mem2),
            patch.object(db_queries, "stats", return_value=counters),
            contextlib.redirect_stdout(stdout_pretty),
        ):
            rc2 = cmd_stats(argparse.Namespace(bank_only=True, accounting=False, json=False))
        self.assertEqual(rc2, 0)
        out = stdout_pretty.getvalue()
        self.assertIn("profile: staging", out)
        self.assertIn("effective_profile_config:", out)
        self.assertIn('"promote_to": "main-notes"', out)

        # Without --bank-only, bank_profile is NOT called and profile keys are omitted
        mem3 = _StatsMemory(bank_id="stage-notes")
        stdout_global = io.StringIO()
        with (
            patch.object(_common, "make_memory", return_value=mem3),
            patch.object(db_queries, "stats", return_value=counters),
            contextlib.redirect_stdout(stdout_global),
        ):
            rc3 = cmd_stats(argparse.Namespace(bank_only=False, accounting=False, json=True))
        self.assertEqual(rc3, 0)
        self.assertEqual(mem3.bank_profile_calls, [])
        global_payload = json.loads(stdout_global.getvalue())
        self.assertNotIn("profile", global_payload)
        self.assertNotIn("effective_profile_config", global_payload)


if __name__ == "__main__":
    unittest.main()
