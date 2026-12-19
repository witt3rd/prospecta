"""Evaluation policy refusal."""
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


if __name__ == "__main__":
    unittest.main()
