"""Unit tests for empty `--bank` rejection in `prospecta.cli.bank` and `ValueError` exit 4 in `prospecta.cli.search`.

Covers:
  - `prospecta.cli.bank.run_set_profile`, `run_stats`, and `run_feedback`:
    - empty `--bank ""` (and whitespace-only `--bank "  "`) is NOT silently defaulted
      to `"prospecta"`; rejected by `validate_bank_id` with exit code 4 before `_open_memory`
    - omitted `bank` (or `bank=None`) still defaults to `"prospecta"`
    - `main(["--bank", "", ...])` end-to-end rejection with exit code 4
  - `prospecta.cli.search.cmd_search` and `main(["search", ...])`:
    - `ValueError` (e.g. invalid depth or query validation) -> exit 4 with `error: ...`
      (not `search failed:`)
    - `PermissionError` -> exit 3
    - unexpected `Exception` -> exit 2 with `search failed:`

Uses unittest + invented examples only (pytest-compatible without Postgres).
"""
from __future__ import annotations

import argparse
import contextlib
import io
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
from prospecta.cli import bank as cli_bank  # noqa: E402
from prospecta.cli.__main__ import main  # noqa: E402
from prospecta.cli.search import cmd_search  # noqa: E402


SAMPLE_DOC_ID = "11111111-2222-3333-4444-555555555555"


class TestBankEmptyFlagRejected(unittest.TestCase):
    def test_empty_and_whitespace_bank_rejected_without_opening_memory(self):
        def _never_open(*a, **kw):
            raise AssertionError("_open_memory should not be called for empty --bank")

        for bad_bank in ("", "   "):
            with patch.object(cli_bank, "_open_memory", side_effect=_never_open):
                stderr_sp = io.StringIO()
                with contextlib.redirect_stderr(stderr_sp):
                    rc_sp = cli_bank.run_set_profile(
                        argparse.Namespace(
                            database_url="postgres://u:p@localhost/db",
                            bank=bad_bank,
                            profile="staging",
                            profile_config=None,
                        )
                    )
                self.assertEqual(rc_sp, 4)
                self.assertIn("Invalid bank_id", stderr_sp.getvalue())

                stderr_st = io.StringIO()
                with contextlib.redirect_stderr(stderr_st):
                    rc_st = cli_bank.run_stats(
                        argparse.Namespace(
                            database_url="postgres://u:p@localhost/db",
                            bank=bad_bank,
                        )
                    )
                self.assertEqual(rc_st, 4)
                self.assertIn("Invalid bank_id", stderr_st.getvalue())

                stderr_fb = io.StringIO()
                with contextlib.redirect_stderr(stderr_fb):
                    rc_fb = cli_bank.run_feedback(
                        argparse.Namespace(
                            database_url="postgres://u:p@localhost/db",
                            bank=bad_bank,
                            document_id=SAMPLE_DOC_ID,
                            signal="used",
                            context=None,
                            json=False,
                        )
                    )
                self.assertEqual(rc_fb, 4)
                self.assertIn("Invalid bank_id", stderr_fb.getvalue())

    def test_main_empty_bank_rejected_end_to_end(self):
        def _never_open(*a, **kw):
            raise AssertionError("_open_memory should not be called for --bank ''")

        with patch.object(cli_bank, "_open_memory", side_effect=_never_open):
            for argv in (
                [
                    "--database-url",
                    "postgres://u:p@localhost/db",
                    "--bank",
                    "",
                    "set-profile",
                    "--profile",
                    "staging",
                ],
                [
                    "--database-url",
                    "postgres://u:p@localhost/db",
                    "--bank",
                    "",
                    "feedback",
                    "--document-id",
                    SAMPLE_DOC_ID,
                    "--signal",
                    "used",
                ],
            ):
                stderr = io.StringIO()
                with contextlib.redirect_stderr(stderr):
                    rc = main(argv)
                self.assertEqual(rc, 4, f"expected rc=4 for {argv!r}")
                self.assertIn("Invalid bank_id", stderr.getvalue())

    def test_none_or_omitted_bank_still_defaults_to_prospecta(self):
        seen_banks: list[str] = []

        class _Mem:
            def __init__(self, *, database_url, bank_id):
                seen_banks.append(bank_id)

            def bank_stats(self, bank_id):
                return types.SimpleNamespace(
                    bank_id=bank_id,
                    documents=0,
                    memory_items=0,
                    last_retain_at=None,
                )

            def bank_profile(self, bank_id=None):
                return {
                    "bank_id": bank_id,
                    "profile": "task_domain",
                    "profile_config": {},
                    "effective_profile_config": {"recall_allowed": True, "auto_retire": True},
                }

            def close(self):
                pass

        with patch.object(cli_bank, "_open_memory", side_effect=lambda **kw: _Mem(**kw)):
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                rc_none = cli_bank.run_stats(
                    argparse.Namespace(database_url="postgres://u:p@localhost/db", bank=None)
                )
            self.assertEqual(rc_none, 0)

            stdout2 = io.StringIO()
            with contextlib.redirect_stdout(stdout2):
                rc_omitted = cli_bank.run_stats(
                    argparse.Namespace(database_url="postgres://u:p@localhost/db")
                )
            self.assertEqual(rc_omitted, 0)

        self.assertEqual(seen_banks, ["prospecta", "prospecta"])


class TestSearchValueErrorExitParity(unittest.TestCase):
    def test_cmd_search_maps_permission_value_and_unexpected_errors(self):
        cases = [
            (PermissionError("staging bank cannot be queried"), 3, "error: staging bank cannot be queried"),
            (ValueError("depth must be 'standard' or 'deep'"), 4, "error: depth must be 'standard' or 'deep'"),
            (RuntimeError("db down"), 2, "error: search failed: db down"),
        ]

        for err, expected_rc, expected_msg in cases:
            class _ErrMem:
                def search(self, *a, **kw):
                    raise err

            args = argparse.Namespace(
                query="harbour lanterns",
                limit=10,
                rrf_k=60,
                depth=None,
                include_superseded=False,
                json=False,
            )
            stderr = io.StringIO()
            with (
                patch.object(_common, "make_memory", return_value=_ErrMem()),
                contextlib.redirect_stderr(stderr),
            ):
                rc = cmd_search(args)

            self.assertEqual(rc, expected_rc, f"expected rc={expected_rc} for {err!r}")
            self.assertIn(expected_msg, stderr.getvalue())
            if expected_rc != 2:
                self.assertNotIn("search failed:", stderr.getvalue())

    def test_main_search_value_error_returns_4(self):
        class _ErrMem:
            def search(self, *a, **kw):
                raise ValueError("invalid search parameter")

        stderr = io.StringIO()
        with (
            patch.object(_common, "make_memory", return_value=_ErrMem()),
            contextlib.redirect_stderr(stderr),
        ):
            rc = main(["search", "harbour lanterns"])

        self.assertEqual(rc, 4)
        self.assertIn("error: invalid search parameter", stderr.getvalue())
        self.assertNotIn("search failed:", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
