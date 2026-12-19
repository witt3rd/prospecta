"""Dream validation and exit codes."""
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
from prospecta.cli.dream import cmd_dream  # noqa: E402


class TestDreamCliValidationAndExitParity(unittest.TestCase):
    def test_dream_maps_validation_missing_bank_permission_and_runtime_errors(self):
        class _ErrMem:
            def __init__(self, err):
                self._err = err

            def dream(self, **kwargs):
                raise self._err

        cases = [
            (ValueError("as_of_date must be an ISO YYYY-MM-DD date"), 4),
            (ValueError("cosine_threshold must be a number in (0, 1]"), 4),
            (ValueError("No such bank: 'missing-bank'"), 3),
            (ValueError("no such target bank: missing-target"), 3),
            (PermissionError("bank locked"), 3),
            (RuntimeError("db down"), 2),
        ]

        for err, expected_rc in cases:
            stderr = io.StringIO()
            with (
                patch.object(_common, "make_memory", return_value=_ErrMem(err)),
                contextlib.redirect_stderr(stderr),
            ):
                rc = cmd_dream(argparse.Namespace(apply=False, json=False))
            self.assertEqual(rc, expected_rc, f"expected rc={expected_rc} for {err!r}")
            self.assertIn("error:", stderr.getvalue())

    def test_dream_rejects_bad_cli_numeric_or_bool_args_with_exit_4(self):
        class _NeverDreamMem:
            def dream(self, **kwargs):
                raise AssertionError("dream() should not be called on malformed CLI args")

        bad_namespaces = [
            argparse.Namespace(cosine_threshold="not-a-float"),
            argparse.Namespace(limit="not-an-int"),
            argparse.Namespace(limit=True),
        ]
        for ns in bad_namespaces:
            stderr = io.StringIO()
            with (
                patch.object(_common, "make_memory", return_value=_NeverDreamMem()),
                contextlib.redirect_stderr(stderr),
            ):
                rc = cmd_dream(ns)
            self.assertEqual(rc, 4)
            self.assertIn("error:", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
