"""Unit tests for `create-bank` and `retain` CLI error/exit-code parity.

Covers:
  - `prospecta.cli.bank.run_create_bank`:
    - `BankConfigConflict` -> exit 3
    - `PermissionError` -> exit 3
    - `ValueError` -> exit 4
    - unexpected `Exception` (e.g. `RuntimeError`) -> exit 2 with `create-bank failed:`
    - `mem.close()` called in `finally` on all paths
  - `prospecta.cli.retain.cmd_retain`:
    - `PermissionError` -> exit 3
    - `ValueError("No such ...")` -> exit 3
    - `ValueError` (other validation) -> exit 4
    - unexpected `Exception` (e.g. `RuntimeError`) -> exit 2 with `retain failed:`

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
from prospecta.cli.retain import cmd_retain  # noqa: E402
from prospecta.memory import BankConfigConflict  # noqa: E402


class TestCreateBankExitCodeParity(unittest.TestCase):
    def test_create_bank_maps_conflict_permission_value_and_unexpected_errors(self):
        cases = [
            (BankConfigConflict("dim mismatch"), 3, "error: dim mismatch"),
            (PermissionError("bank creation locked"), 3, "error: bank creation locked"),
            (ValueError("invalid embedding_dim"), 4, "error: invalid embedding_dim"),
            (RuntimeError("db down"), 2, "error: create-bank failed: db down"),
        ]

        for err, expected_rc, expected_err in cases:
            opened = []

            class _ErrMem:
                def __init__(self, *, database_url, bank_id):
                    self.closed = False
                    opened.append(self)

                def create_bank(self, bank_id, **kwargs):
                    raise err

                def close(self):
                    self.closed = True

            args = argparse.Namespace(
                database_url="postgres://u:p@localhost/db",
                id="harbour-notes",
                embedding_dim=32,
                embedding_model_id=None,
                mission=None,
                retain_mission=None,
                profile="task_domain",
                profile_config=None,
            )
            stderr = io.StringIO()
            with (
                patch.object(cli_bank, "_open_memory", side_effect=lambda **kw: _ErrMem(**kw)),
                contextlib.redirect_stderr(stderr),
            ):
                rc = cli_bank.run_create_bank(args)

            self.assertEqual(rc, expected_rc, f"expected rc={expected_rc} for {err!r}")
            self.assertTrue(opened and opened[-1].closed)
            self.assertIn(expected_err, stderr.getvalue())


class TestRetainExitCodeParity(unittest.TestCase):
    def test_retain_maps_permission_value_missing_bank_and_unexpected_errors(self):
        cases = [
            (PermissionError("bank read-only"), 3, "error: bank read-only"),
            (ValueError("No such bank: 'missing-bank'"), 3, "error: No such bank: 'missing-bank'"),
            (ValueError("invalid tag format"), 4, "error: invalid tag format"),
            (RuntimeError("db down"), 2, "error: retain failed: db down"),
        ]

        for err, expected_rc, expected_err in cases:
            class _ErrMem:
                def retain(self, *a, **kw):
                    raise err

            args = argparse.Namespace(
                content="harbour lantern inventory note",
                source="harbour.md",
                path=None,
                tags=None,
            )
            stderr = io.StringIO()
            with (
                patch.object(_common, "make_memory", return_value=_ErrMem()),
                contextlib.redirect_stderr(stderr),
            ):
                rc = cmd_retain(args)

            self.assertEqual(rc, expected_rc, f"expected rc={expected_rc} for {err!r}")
            self.assertIn(expected_err, stderr.getvalue())

    def test_main_retain_dispatches_and_preserves_exit_codes(self):
        class _ErrMem:
            def __init__(self, err):
                self._err = err

            def retain(self, *a, **kw):
                raise self._err

        for err, expected_rc in (
            (PermissionError("locked"), 3),
            (ValueError("bad content"), 4),
            (RuntimeError("boom"), 2),
        ):
            stderr = io.StringIO()
            with (
                patch.object(_common, "make_memory", return_value=_ErrMem(err)),
                contextlib.redirect_stderr(stderr),
            ):
                rc = main(["retain", "lantern note", "--source", "lantern.md"])
            self.assertEqual(rc, expected_rc)
            self.assertIn("error:", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
