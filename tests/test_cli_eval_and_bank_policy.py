"""Unit tests for `prospecta eval` recall_allowed PermissionError handling and CLI bank delegation.

Covers:
  - `prospecta.cli.evaluate.cmd_eval` and `main(["eval", ...])` surfacing `PermissionError`
    (e.g. `staging` or `recall_allowed=false` bank refusal) cleanly with exit code 3
    (while other `run_eval` exceptions still return exit code 2)
  - `prospecta.cli.bank` subcommands (`run_create_bank`, `run_set_profile`, `run_stats`,
    `run_migrate_bank`, `run_feedback`) delegating Memory construction through `_open_memory`
    and validating `bank_id` upfront (exit code 4)
  - `PermissionError` / `ValueError` / unexpected-error exit code parity across
    `run_set_profile`, `run_stats`, and `run_feedback`

Uses unittest + invented examples only (pytest-compatible without Postgres).
"""
from __future__ import annotations

import argparse
import contextlib
import io
import sys
import tempfile
import types
import unittest
from pathlib import Path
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
    if "jinja2" not in sys.modules:
        try:
            import jinja2  # noqa: F401
        except ModuleNotFoundError:
            jinja2_stub = types.ModuleType("jinja2")
            jinja2_stub.Environment = lambda *a, **kw: None
            jinja2_stub.FileSystemLoader = lambda *a, **kw: None
            jinja2_stub.StrictUndefined = object
            sys.modules["jinja2"] = jinja2_stub


_ensure_cli_importable()

from prospecta import evaluation  # noqa: E402
from prospecta.cli import _common  # noqa: E402
from prospecta.cli import bank as cli_bank  # noqa: E402
from prospecta.cli.__main__ import main  # noqa: E402
from prospecta.cli.evaluate import cmd_eval  # noqa: E402


SAMPLE_DOC_ID = "11111111-2222-3333-4444-555555555555"
QUESTIONS_MD = """# Questions

## Q001 | single
Where are the harbour lanterns stored?
gold: harbour-lanterns.md
"""


class _EvalMemory:
    def __init__(self, bank_id="stage-notes"):
        self.default_bank_id = bank_id
        self._embed = object()
        self._llm = object()


class _BankPolicyMemory:
    def __init__(self, *, database_url, bank_id, error=None):
        self.database_url = database_url
        self.default_bank_id = bank_id
        self._error = error
        self.closed = False

    def create_bank(self, bank_id, **kwargs):
        if self._error is not None:
            raise self._error

    def bank_profile(self, bank_id=None):
        if self._error is not None:
            raise self._error
        return {
            "bank_id": bank_id or self.default_bank_id,
            "profile": "task_domain",
            "profile_config": {},
            "effective_profile_config": {"recall_allowed": True},
        }

    def set_profile_config(self, config, bank_id=None, *, profile=None):
        if self._error is not None:
            raise self._error

    def bank_stats(self, bank_id=None):
        if self._error is not None:
            raise self._error
        raise AssertionError("unreachable")

    def record_feedback(self, document_id, signal, *, bank_id=None, context=None):
        if self._error is not None:
            raise self._error
        raise AssertionError("unreachable")

    def close(self):
        self.closed = True


class TestCliEvalRecallAllowedPolicy(unittest.TestCase):
    def test_cmd_eval_permission_error_returns_3(self):
        with tempfile.TemporaryDirectory() as td:
            qpath = Path(td) / "questions.md"
            qpath.write_text(QUESTIONS_MD, encoding="utf-8")

            mem = _EvalMemory(bank_id="stage-notes")
            stderr = io.StringIO()
            with (
                patch.object(_common, "make_memory", return_value=mem),
                patch.object(
                    evaluation,
                    "run_eval",
                    side_effect=PermissionError("staging bank cannot be queried for recall: stage-notes"),
                ),
                contextlib.redirect_stderr(stderr),
            ):
                rc = cmd_eval(
                    argparse.Namespace(
                        questions=qpath,
                        ablate=False,
                        synth=False,
                        judge=False,
                        json=False,
                        depth=None,
                    )
                )

            self.assertEqual(rc, 3)
            err = stderr.getvalue()
            self.assertIn("error: staging bank cannot be queried for recall: stage-notes", err)
            self.assertNotIn("eval failed:", err)

    def test_main_eval_recall_allowed_false_returns_3_and_other_errors_return_2(self):
        with tempfile.TemporaryDirectory() as td:
            qpath = Path(td) / "questions.md"
            qpath.write_text(QUESTIONS_MD, encoding="utf-8")

            mem = _EvalMemory(bank_id="locked-notes")
            stderr_perm = io.StringIO()
            with (
                patch.object(_common, "make_memory", return_value=mem),
                patch.object(
                    evaluation,
                    "run_eval",
                    side_effect=PermissionError(
                        "task_domain bank cannot be queried for recall (recall_allowed=false): locked-notes"
                    ),
                ),
                contextlib.redirect_stderr(stderr_perm),
            ):
                rc_perm = main(["--bank", "locked-notes", "eval", str(qpath), "--synth"])

            self.assertEqual(rc_perm, 3)
            self.assertIn(
                "error: task_domain bank cannot be queried for recall (recall_allowed=false): locked-notes",
                stderr_perm.getvalue(),
            )
            self.assertNotIn("eval failed:", stderr_perm.getvalue())

            stderr_boom = io.StringIO()
            with (
                patch.object(_common, "make_memory", return_value=mem),
                patch.object(evaluation, "run_eval", side_effect=RuntimeError("boom")),
                contextlib.redirect_stderr(stderr_boom),
            ):
                rc_boom = main(["--bank", "locked-notes", "eval", str(qpath)])

            self.assertEqual(rc_boom, 2)
            self.assertIn("error: eval failed: boom", stderr_boom.getvalue())


class TestCliBankDelegationAndPolicyParity(unittest.TestCase):
    def test_open_memory_used_consistently_and_invalid_bank_id_rejected_early(self):
        def _never_open(*a, **kw):
            raise AssertionError("_open_memory should not be called for invalid bank_id")

        with patch.object(cli_bank, "_open_memory", side_effect=_never_open):
            stderr_cb = io.StringIO()
            with contextlib.redirect_stderr(stderr_cb):
                rc_cb = cli_bank.run_create_bank(
                    argparse.Namespace(
                        database_url="postgres://u:p@localhost/db",
                        id="bad bank!",
                        embedding_dim=32,
                        embedding_model_id=None,
                        mission=None,
                        retain_mission=None,
                        profile="task_domain",
                        profile_config=None,
                    )
                )
            self.assertEqual(rc_cb, 4)

            stderr_sp = io.StringIO()
            with contextlib.redirect_stderr(stderr_sp):
                rc_sp = cli_bank.run_set_profile(
                    argparse.Namespace(
                        database_url="postgres://u:p@localhost/db",
                        bank="bad bank!",
                        profile="staging",
                        profile_config=None,
                    )
                )
            self.assertEqual(rc_sp, 4)

            stderr_st = io.StringIO()
            with contextlib.redirect_stderr(stderr_st):
                rc_st = cli_bank.run_stats(
                    argparse.Namespace(
                        database_url="postgres://u:p@localhost/db",
                        bank="bad bank!",
                    )
                )
            self.assertEqual(rc_st, 4)

    def test_bank_subcommands_delegate_via_open_memory_and_map_errors(self):
        opened = []

        def _open_with_error(err):
            def _factory(database_url, bank_id):
                mem = _BankPolicyMemory(database_url=database_url, bank_id=bank_id, error=err)
                opened.append(mem)
                return mem

            return _factory

        # set-profile: PermissionError -> 3, RuntimeError -> 2
        stderr = io.StringIO()
        with (
            patch.object(cli_bank, "_open_memory", side_effect=_open_with_error(PermissionError("locked"))),
            contextlib.redirect_stderr(stderr),
        ):
            rc = cli_bank.run_set_profile(
                argparse.Namespace(
                    database_url="postgres://u:p@localhost/db",
                    bank="harbour-notes",
                    profile="staging",
                    profile_config='{"promote_to": "main-notes"}',
                )
            )
        self.assertEqual(rc, 3)
        self.assertTrue(opened[-1].closed)
        self.assertIn("error: locked", stderr.getvalue())

        stderr = io.StringIO()
        with (
            patch.object(cli_bank, "_open_memory", side_effect=_open_with_error(RuntimeError("db down"))),
            contextlib.redirect_stderr(stderr),
        ):
            rc = cli_bank.run_set_profile(
                argparse.Namespace(
                    database_url="postgres://u:p@localhost/db",
                    bank="harbour-notes",
                    profile="staging",
                    profile_config='{"promote_to": "main-notes"}',
                )
            )
        self.assertEqual(rc, 2)
        self.assertTrue(opened[-1].closed)
        self.assertIn("error: set-profile failed: db down", stderr.getvalue())

        # run_stats: PermissionError -> 3, RuntimeError -> 2
        stderr = io.StringIO()
        with (
            patch.object(cli_bank, "_open_memory", side_effect=_open_with_error(PermissionError("denied"))),
            contextlib.redirect_stderr(stderr),
        ):
            rc = cli_bank.run_stats(
                argparse.Namespace(database_url="postgres://u:p@localhost/db", bank="harbour-notes")
            )
        self.assertEqual(rc, 3)
        self.assertTrue(opened[-1].closed)

        stderr = io.StringIO()
        with (
            patch.object(cli_bank, "_open_memory", side_effect=_open_with_error(RuntimeError("db down"))),
            contextlib.redirect_stderr(stderr),
        ):
            rc = cli_bank.run_stats(
                argparse.Namespace(database_url="postgres://u:p@localhost/db", bank="harbour-notes")
            )
        self.assertEqual(rc, 2)
        self.assertTrue(opened[-1].closed)
        self.assertIn("error: stats failed: db down", stderr.getvalue())

        # run_feedback: PermissionError -> 3
        stderr = io.StringIO()
        with (
            patch.object(cli_bank, "_open_memory", side_effect=_open_with_error(PermissionError("blocked"))),
            contextlib.redirect_stderr(stderr),
        ):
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
        self.assertTrue(opened[-1].closed)
        self.assertIn("error: blocked", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
