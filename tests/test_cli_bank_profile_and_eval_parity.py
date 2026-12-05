"""Unit tests for profile/bank-id validation and exit-code parity in
`create-bank`, `migrate-bank`, `feedback`, and `eval` CLI subcommands.

Covers:
  - `prospecta.cli.bank.run_create_bank`:
    - empty `""` or invalid `--profile` rejected with exit code 4 before `_open_memory`
    - omitted / `None` `--profile` still defaults to `DEFAULT_BANK_PROFILE` (`"task_domain"`)
  - `prospecta.cli.bank.run_migrate_bank`:
    - invalid `--source-bank` or `--target-bank` rejected with exit code 4 before `_open_memory`
    - `BankConfigConflict` / `PermissionError` -> exit 3
    - `ValueError("source bank ... does not exist")` / `"No such ..."` -> exit 3
    - other `ValueError` (e.g. `target bank must differ`, `batch_size must be positive`) -> exit 4
    - unexpected `Exception` (e.g. `RuntimeError`) -> exit 2
    - `mem.close()` called in `finally` on all paths
  - `prospecta.cli.bank.run_feedback`:
    - `ValueError("No such bank: ...")` -> exit 3 (parity with `No such document ...`)
    - other `ValueError` -> exit 4
  - `prospecta.cli.evaluate.cmd_eval` and `main(["eval", ...])`:
    - `ValueError` (e.g. invalid `depth`) -> exit 4 with `error: ...` (not `eval failed:`)
    - `ValueError("No such bank: ...")` -> exit 3
    - `PermissionError` -> exit 3
    - unexpected `Exception` -> exit 2 with `eval failed:`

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
    """Allow importing prospecta.cli.* in minimal environments without psycopg/pgvector/jinja2."""
    try:
        import prospecta.memory  # noqa: F401
    except ModuleNotFoundError:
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
import prospecta._embed_migrate as embed_migrate  # noqa: E402
from prospecta.cli import _common  # noqa: E402
from prospecta.cli import bank as cli_bank  # noqa: E402
from prospecta.cli.__main__ import main  # noqa: E402
from prospecta.cli.evaluate import cmd_eval  # noqa: E402
from prospecta.memory import BankConfigConflict  # noqa: E402


SAMPLE_DOC_ID = "11111111-2222-3333-4444-555555555555"
QUESTIONS_MD = """# Questions

## Q001 | single
Where are the harbour lanterns stored?
gold: harbour-lanterns.md
"""


class TestCreateBankProfileValidation(unittest.TestCase):
    def test_empty_and_invalid_profile_rejected_early_with_exit_4(self):
        def _never_open(*a, **kw):
            raise AssertionError("_open_memory should not be called on invalid profile")

        for bad_profile in ("", "   ", "bogus_profile"):
            args = argparse.Namespace(
                database_url="postgres://u:p@localhost/db",
                id="harbour-notes",
                embedding_dim=32,
                embedding_model_id=None,
                mission=None,
                retain_mission=None,
                profile=bad_profile,
                profile_config=None,
            )
            stderr = io.StringIO()
            with (
                patch.object(cli_bank, "_open_memory", side_effect=_never_open),
                contextlib.redirect_stderr(stderr),
            ):
                rc = cli_bank.run_create_bank(args)
            self.assertEqual(rc, 4, f"expected rc=4 for profile={bad_profile!r}")
            self.assertIn("Invalid bank profile", stderr.getvalue())

    def test_none_profile_still_defaults_to_task_domain(self):
        calls = []

        class _FakeMem:
            def __init__(self, *, database_url, bank_id):
                self.closed = False

            def create_bank(self, bank_id, **kwargs):
                calls.append((bank_id, kwargs))

            def close(self):
                self.closed = True

        args = argparse.Namespace(
            database_url="postgres://u:p@localhost/db",
            id="harbour-notes",
            embedding_dim=32,
            embedding_model_id=None,
            mission=None,
            retain_mission=None,
            profile=None,
            profile_config=None,
        )
        stdout = io.StringIO()
        with (
            patch.object(cli_bank, "_open_memory", side_effect=lambda **kw: _FakeMem(**kw)),
            contextlib.redirect_stdout(stdout),
        ):
            rc = cli_bank.run_create_bank(args)
        self.assertEqual(rc, 0)
        self.assertEqual(calls[0][1]["profile"], "task_domain")


class TestMigrateBankValidationAndExitParity(unittest.TestCase):
    def test_invalid_source_or_target_bank_id_rejected_before_open_memory(self):
        def _never_open(*a, **kw):
            raise AssertionError("_open_memory should not be called for invalid bank_id")

        cases = [
            ("bad bank!", None),
            ("", None),
            ("harbour-notes", "bad target!"),
            ("harbour-notes", ""),
            ("harbour-notes", "   "),
        ]
        for source_bank, target_bank in cases:
            args = argparse.Namespace(
                database_url="postgres://u:p@localhost/db",
                source_bank=source_bank,
                target_bank=target_bank,
                embedding_dim=32,
                embedding_model_id="stub/model",
                embed_model="stub/model",
                batch_size=16,
                max_documents=None,
            )
            stderr = io.StringIO()
            with (
                patch.object(cli_bank, "_open_memory", side_effect=_never_open),
                contextlib.redirect_stderr(stderr),
            ):
                rc = cli_bank.run_migrate_bank(args)
            self.assertEqual(rc, 4, f"expected rc=4 for {source_bank!r} -> {target_bank!r}")
            self.assertIn("Invalid bank_id", stderr.getvalue())

    def test_migrate_bank_maps_conflict_permission_missing_value_and_unexpected(self):
        cases = [
            (BankConfigConflict("target dim mismatch"), 3, "error: target dim mismatch"),
            (PermissionError("migration locked"), 3, "error: migration locked"),
            (ValueError("source bank 'missing-bank' does not exist"), 3, "does not exist"),
            (ValueError("No such bank: 'missing-bank'"), 3, "No such bank"),
            (ValueError("target bank must differ from the source bank"), 4, "must differ"),
            (ValueError("batch_size must be positive"), 4, "batch_size must be positive"),
            (RuntimeError("embedder timeout"), 2, "re-run the same command to resume"),
        ]

        defaults_stub = types.ModuleType("prospecta.defaults")
        defaults_stub.make_default_embedder = lambda *a, **kw: (lambda texts: [[0.0] * 32 for _ in texts])

        for err, expected_rc, expected_err in cases:
            opened = []

            class _FakeMem:
                def __init__(self, *, database_url, bank_id):
                    self.closed = False
                    opened.append(self)

                def close(self):
                    self.closed = True

            args = argparse.Namespace(
                database_url="postgres://u:p@localhost/db",
                source_bank="harbour-notes",
                target_bank="harbour-notes-v2",
                embedding_dim=32,
                embedding_model_id="stub/model",
                embed_model="stub/model",
                batch_size=16,
                max_documents=None,
            )
            stderr = io.StringIO()
            with (
                patch.dict(sys.modules, {"prospecta.defaults": defaults_stub}),
                patch.object(cli_bank, "_open_memory", side_effect=lambda **kw: _FakeMem(**kw)),
                patch.object(embed_migrate, "migrate_bank", side_effect=err),
                contextlib.redirect_stderr(stderr),
            ):
                rc = cli_bank.run_migrate_bank(args)

            self.assertEqual(rc, expected_rc, f"expected rc={expected_rc} for {err!r}")
            self.assertTrue(opened and opened[-1].closed)
            self.assertIn(expected_err, stderr.getvalue())


class TestFeedbackNoSuchBankExitParity(unittest.TestCase):
    def test_feedback_no_such_bank_returns_3_and_other_value_error_returns_4(self):
        for err, expected_rc in (
            (ValueError("No such bank: 'ghost-bank'"), 3),
            (ValueError("invalid context field"), 4),
        ):
            opened = []

            class _ErrMem:
                def __init__(self, *, database_url, bank_id):
                    self.closed = False
                    opened.append(self)

                def record_feedback(self, *a, **kw):
                    raise err

                def close(self):
                    self.closed = True

            args = argparse.Namespace(
                database_url="postgres://u:p@localhost/db",
                bank="ghost-bank",
                document_id=SAMPLE_DOC_ID,
                signal="used",
                context=None,
                json=False,
            )
            stderr = io.StringIO()
            with (
                patch.object(cli_bank, "_open_memory", side_effect=lambda **kw: _ErrMem(**kw)),
                contextlib.redirect_stderr(stderr),
            ):
                rc = cli_bank.run_feedback(args)

            self.assertEqual(rc, expected_rc, f"expected rc={expected_rc} for {err!r}")
            self.assertTrue(opened and opened[-1].closed)
            self.assertIn("error:", stderr.getvalue())


class TestEvalExitCodeParity(unittest.TestCase):
    def test_eval_maps_value_error_missing_bank_permission_and_unexpected(self):
        class _EvalMem:
            def __init__(self):
                self.default_bank_id = "harbour-notes"
                self._embed = object()
                self._llm = object()

        cases = [
            (ValueError("depth must be one of ['deep', 'standard'], got 'wide'"), 4, "error: depth must be one of"),
            (ValueError("No such bank: 'missing-bank'"), 3, "error: No such bank: 'missing-bank'"),
            (PermissionError("staging bank cannot be queried for recall"), 3, "error: staging bank cannot be queried"),
            (RuntimeError("db down"), 2, "error: eval failed: db down"),
        ]

        with tempfile.TemporaryDirectory() as td:
            qpath = Path(td) / "questions.md"
            qpath.write_text(QUESTIONS_MD, encoding="utf-8")

            mem = _EvalMem()
            for err, expected_rc, expected_err in cases:
                stderr = io.StringIO()
                with (
                    patch.object(_common, "make_memory", return_value=mem),
                    patch.object(evaluation, "run_eval", side_effect=err),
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
                self.assertEqual(rc, expected_rc, f"expected rc={expected_rc} for {err!r}")
                self.assertIn(expected_err, stderr.getvalue())
                if expected_rc != 2:
                    self.assertNotIn("eval failed:", stderr.getvalue())

            # End-to-end via main(["eval", ...])
            stderr_val = io.StringIO()
            with (
                patch.object(_common, "make_memory", return_value=mem),
                patch.object(evaluation, "run_eval", side_effect=ValueError("bad depth")),
                contextlib.redirect_stderr(stderr_val),
            ):
                rc_val = main(["--bank", "harbour-notes", "eval", str(qpath)])
            self.assertEqual(rc_val, 4)
            self.assertIn("error: bad depth", stderr_val.getvalue())
            self.assertNotIn("eval failed:", stderr_val.getvalue())


if __name__ == "__main__":
    unittest.main()
