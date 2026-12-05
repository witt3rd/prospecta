"""Tests for `prospecta feedback` CLI subcommand backed by `record_recall_feedback`.

Covers:
  - `_build_parser()` wiring for `feedback` (`--document-id`, `--signal`, `--context`, `--json`, `--bank`)
  - `main(["feedback", ...])` dispatch to `run_feedback` and `record_recall_feedback`
  - JSON (`--json`) and human-readable output formats
  - Document existence check (unknown document returns exit code 3 and rolls back)
  - Validation and error exit codes: missing DATABASE_URL (2), invalid bank_id /
    invalid UUID / missing document_id / invalid signal / invalid `--context` JSON
    or non-object (4), DB exception (2)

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

from prospecta.cli import bank as cli_bank  # noqa: E402
from prospecta.cli.__main__ import _build_parser, main  # noqa: E402
from prospecta.db.queries import RECALL_FEEDBACK_SIGNALS  # noqa: E402


SAMPLE_DOC_ID = "11111111-2222-3333-4444-555555555555"


class _FakeCursor:
    def __init__(self, doc_exists: bool):
        self._doc_exists = doc_exists
        self.queries = []

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        self.queries.append((sql, params))

    def fetchone(self):
        return (1,) if self._doc_exists else None


class _FakeConn:
    def __init__(self, doc_exists: bool = True):
        self._doc_exists = doc_exists
        self.committed = False
        self.rolled_back = False
        self.cursor_obj = _FakeCursor(doc_exists)

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def cursor(self):
        return self.cursor_obj

    def commit(self):
        self.committed = True

    def rollback(self):
        self.rolled_back = True


class _FakePool:
    def __init__(self, conn: _FakeConn):
        self._conn = conn

    def connection(self):
        return self._conn


class _FakeMemory:
    def __init__(self, *, database_url, bank_id, conn: _FakeConn):
        self.database_url = database_url
        self.bank_id = bank_id
        self._pool = _FakePool(conn)
        self.closed = False

    def close(self):
        self.closed = True


class TestFeedbackCLI(unittest.TestCase):
    def test_parser_exposes_feedback_flags(self):
        parser = _build_parser()
        args = parser.parse_args(
            [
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
        self.assertEqual(args.command, "feedback")
        self.assertEqual(args.bank, "harbour-notes")
        self.assertEqual(args.document_id, SAMPLE_DOC_ID)
        self.assertEqual(args.signal, "used")
        self.assertEqual(args.context, '{"query": "tide table"}')
        self.assertTrue(args.json)

        for sig in RECALL_FEEDBACK_SIGNALS:
            parsed = parser.parse_args(
                ["feedback", "--document-id", SAMPLE_DOC_ID, "--signal", sig]
            )
            self.assertEqual(parsed.signal, sig)
            self.assertIsNone(parsed.context)
            self.assertFalse(parsed.json)

        with self.assertRaises(SystemExit):
            parser.parse_args(
                ["feedback", "--document-id", SAMPLE_DOC_ID, "--signal", "bogus"]
            )

    def test_main_dispatches_feedback_json(self):
        conn = _FakeConn(doc_exists=True)
        created = []
        recorded_calls = []

        def _make_fake_memory(*, database_url, bank_id):
            mem = _FakeMemory(database_url=database_url, bank_id=bank_id, conn=conn)
            created.append(mem)
            return mem

        def _fake_record(c, *, bank_id, document_id, signal, context=None):
            recorded_calls.append((c, bank_id, document_id, signal, context))
            return {
                "feedback_id": 7,
                "feedback_at": "2026-02-01T12:00:00+00:00",
                "bank_id": bank_id,
                "document_id": document_id,
                "considered": 2,
                "recalled": 1,
                "used": 1,
                "harmful": 0,
                "verification_status": "verified",
                "last_feedback_at": "2026-02-01T12:00:00+00:00",
            }

        stdout = io.StringIO()
        with (
            patch.object(cli_bank, "Memory", _make_fake_memory),
            patch.object(cli_bank, "record_recall_feedback", _fake_record),
            contextlib.redirect_stdout(stdout),
        ):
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
                    "verified",
                    "--context",
                    '{"note": "checked logbook"}',
                    "--json",
                ]
            )

        self.assertEqual(rc, 0)
        self.assertEqual(len(created), 1)
        self.assertTrue(created[0].closed)
        self.assertTrue(conn.committed)
        self.assertFalse(conn.rolled_back)
        self.assertEqual(
            recorded_calls,
            [
                (
                    conn,
                    "harbour-notes",
                    SAMPLE_DOC_ID,
                    "verified",
                    {"note": "checked logbook"},
                )
            ],
        )
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["status"], "ok")
        self.assertEqual(payload["accounting"]["bank_id"], "harbour-notes")
        self.assertEqual(payload["accounting"]["document_id"], SAMPLE_DOC_ID)
        self.assertEqual(payload["accounting"]["verification_status"], "verified")

    def test_run_feedback_pretty_output(self):
        conn = _FakeConn(doc_exists=True)

        def _make_fake_memory(*, database_url, bank_id):
            return _FakeMemory(database_url=database_url, bank_id=bank_id, conn=conn)

        def _fake_record(c, *, bank_id, document_id, signal, context=None):
            return {
                "feedback_id": 9,
                "feedback_at": "2026-02-01T12:00:00+00:00",
                "bank_id": bank_id,
                "document_id": document_id,
                "considered": 1,
                "recalled": 1,
                "used": 0,
                "harmful": 1,
                "verification_status": "harmful",
                "last_feedback_at": "2026-02-01T12:00:00+00:00",
            }

        args = argparse.Namespace(
            database_url="postgres://u:p@localhost/db",
            bank="harbour-notes",
            document_id=SAMPLE_DOC_ID,
            signal="harmful",
            context=None,
            json=False,
        )
        stdout = io.StringIO()
        with (
            patch.object(cli_bank, "Memory", _make_fake_memory),
            patch.object(cli_bank, "record_recall_feedback", _fake_record),
            contextlib.redirect_stdout(stdout),
        ):
            rc = cli_bank.run_feedback(args)

        self.assertEqual(rc, 0)
        out = stdout.getvalue()
        self.assertIn("feedback recorded:", out)
        self.assertIn("bank=harbour-notes", out)
        self.assertIn(f"document_id={SAMPLE_DOC_ID}", out)
        self.assertIn("signal=harmful", out)
        self.assertIn("status=harmful", out)

    def test_run_feedback_missing_document_returns_3(self):
        conn = _FakeConn(doc_exists=False)
        created = []

        def _make_fake_memory(*, database_url, bank_id):
            mem = _FakeMemory(database_url=database_url, bank_id=bank_id, conn=conn)
            created.append(mem)
            return mem

        def _fail_record(*a, **kw):
            raise AssertionError("record_recall_feedback should not be called")

        args = argparse.Namespace(
            database_url="postgres://u:p@localhost/db",
            bank="harbour-notes",
            document_id=SAMPLE_DOC_ID,
            signal="used",
            context=None,
            json=True,
        )
        stderr = io.StringIO()
        with (
            patch.object(cli_bank, "Memory", _make_fake_memory),
            patch.object(cli_bank, "record_recall_feedback", _fail_record),
            contextlib.redirect_stderr(stderr),
        ):
            rc = cli_bank.run_feedback(args)

        self.assertEqual(rc, 3)
        self.assertTrue(conn.rolled_back)
        self.assertFalse(conn.committed)
        self.assertTrue(created[0].closed)
        self.assertIn("no such document", stderr.getvalue())

    def test_run_feedback_validation_errors(self):
        class NeverCalledMemory:
            def __init__(self, **kwargs):
                raise AssertionError("Memory should not be constructed on CLI validation error")

        # Missing database_url -> rc=2
        stderr = io.StringIO()
        with patch.object(cli_bank, "Memory", NeverCalledMemory), contextlib.redirect_stderr(stderr):
            rc = cli_bank.run_feedback(
                argparse.Namespace(
                    database_url=None,
                    bank="harbour-notes",
                    document_id=SAMPLE_DOC_ID,
                    signal="used",
                    context=None,
                    json=False,
                )
            )
        self.assertEqual(rc, 2)
        self.assertIn("error:", stderr.getvalue())

        # Bad UUID, bad signal, bad context JSON, non-object context, bad bank_id -> rc=4
        cases = [
            {"document_id": "not-a-uuid"},
            {"document_id": ""},
            {"signal": "bogus"},
            {"context": "{not-json"},
            {"context": '["a", "b"]'},
            {"bank": "bad bank!"},
        ]
        for overrides in cases:
            kw = {
                "database_url": "postgres://u:p@localhost/db",
                "bank": "harbour-notes",
                "document_id": SAMPLE_DOC_ID,
                "signal": "used",
                "context": None,
                "json": False,
            }
            kw.update(overrides)
            stderr = io.StringIO()
            with patch.object(cli_bank, "Memory", NeverCalledMemory), contextlib.redirect_stderr(stderr):
                rc = cli_bank.run_feedback(argparse.Namespace(**kw))
            self.assertEqual(rc, 4, f"expected rc=4 for {overrides!r}")
            self.assertIn("error:", stderr.getvalue())

    def test_run_feedback_db_error_returns_2(self):
        conn = _FakeConn(doc_exists=True)
        created = []

        def _make_fake_memory(*, database_url, bank_id):
            mem = _FakeMemory(database_url=database_url, bank_id=bank_id, conn=conn)
            created.append(mem)
            return mem

        def _boom(*a, **kw):
            raise RuntimeError("db unavailable")

        args = argparse.Namespace(
            database_url="postgres://u:p@localhost/db",
            bank="harbour-notes",
            document_id=SAMPLE_DOC_ID,
            signal="superseded",
            context=None,
            json=False,
        )
        stderr = io.StringIO()
        with (
            patch.object(cli_bank, "Memory", _make_fake_memory),
            patch.object(cli_bank, "record_recall_feedback", _boom),
            contextlib.redirect_stderr(stderr),
        ):
            rc = cli_bank.run_feedback(args)

        self.assertEqual(rc, 2)
        self.assertTrue(created[0].closed)
        self.assertIn("feedback failed: db unavailable", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
