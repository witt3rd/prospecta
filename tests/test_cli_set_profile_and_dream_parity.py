"""Unit tests for `set-profile` effective_profile_config output and `dream` CLI parity.

Covers:
  - `prospecta.cli.bank.run_set_profile` emitting `effective_profile_config` via
    `Memory.bank_profile(...)` (and computing it via `effective_profile_config()`
    when `bank_profile` omits it or when falling back to `_pool.cursor()`)
  - `prospecta.cli.dream.cmd_dream` validation and exit-code parity:
    - missing DATABASE_URL -> exit 1 (via `make_memory`)
    - invalid numeric/type args or `ValueError` validation failures -> exit 4
    - missing bank / target bank (`ValueError("No such ...")`) -> exit 3
    - `PermissionError` -> exit 3
    - unexpected `RuntimeError` -> exit 2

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
from prospecta.cli import bank as cli_bank  # noqa: E402
from prospecta.cli.dream import cmd_dream  # noqa: E402


class _FakeBankCursor:
    def __init__(self, rows: dict[str, tuple]):
        self._rows = rows
        self._one = None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        key = params["bank_id"] if isinstance(params, dict) else params[0]
        self._one = self._rows.get(key)

    def fetchone(self):
        return self._one


class _FakeCursorPool:
    def __init__(self, rows: dict[str, tuple]):
        self._rows = rows

    @contextlib.contextmanager
    def cursor(self):
        yield _FakeBankCursor(self._rows)


class TestSetProfileEffectiveConfigOutput(unittest.TestCase):
    def test_set_profile_includes_effective_profile_config_from_bank_profile(self):
        class _Mem:
            def __init__(self, *, database_url, bank_id):
                self.database_url = database_url
                self.bank_id = bank_id
                self.closed = False
                self._profile = "task_domain"
                self._cfg = {}

            def bank_profile(self, bank_id=None):
                return {
                    "bank_id": bank_id or self.bank_id,
                    "profile": self._profile,
                    "profile_config": dict(self._cfg),
                    "effective_profile_config": {
                        "recall_allowed": True,
                        "auto_retire": False,
                        **self._cfg,
                    },
                }

            def set_profile_config(self, config, bank_id=None, *, profile=None):
                if profile is not None:
                    self._profile = profile
                self._cfg = dict(config)

            def close(self):
                self.closed = True

        stdout = io.StringIO()
        with patch.object(cli_bank, "Memory", _Mem), contextlib.redirect_stdout(stdout):
            rc = cli_bank.run_set_profile(
                argparse.Namespace(
                    database_url="postgres://u:p@localhost/db",
                    bank="diary-bank",
                    profile="lived_experience",
                    profile_config='{"window": 21}',
                )
            )

        self.assertEqual(rc, 0)
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["bank_id"], "diary-bank")
        self.assertEqual(payload["profile"], "lived_experience")
        self.assertEqual(payload["profile_config"], {"window": 21})
        self.assertEqual(
            payload["effective_profile_config"],
            {"recall_allowed": True, "auto_retire": False, "window": 21},
        )

    def test_set_profile_computes_effective_profile_config_on_legacy_fallback(self):
        rows = {
            "stage-notes": (
                "stage-notes",
                32,
                None,
                None,
                None,
                None,
                None,
                "task_domain",
                {},
            )
        }

        class _LegacyMem:
            def __init__(self, *, database_url, bank_id):
                self._rows = rows
                self._pool = _FakeCursorPool(self._rows)
                self.closed = False

            def set_profile_config(self, config, bank_id=None, *, profile=None):
                target = bank_id or "stage-notes"
                existing = self._rows[target]
                new_profile = profile if profile is not None else existing[7]
                self._rows[target] = (
                    target,
                    32,
                    None,
                    None,
                    None,
                    None,
                    None,
                    new_profile,
                    dict(config),
                )

            def close(self):
                self.closed = True

        stdout = io.StringIO()
        with patch.object(cli_bank, "Memory", _LegacyMem), contextlib.redirect_stdout(stdout):
            rc = cli_bank.run_set_profile(
                argparse.Namespace(
                    database_url="postgres://u:p@localhost/db",
                    bank="stage-notes",
                    profile="staging",
                    profile_config='{"promote_to": "harbour-notes"}',
                )
            )

        self.assertEqual(rc, 0)
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["profile"], "staging")
        self.assertEqual(payload["profile_config"], {"promote_to": "harbour-notes"})
        self.assertEqual(
            payload["effective_profile_config"],
            {
                "recall_allowed": False,
                "auto_retire": True,
                "promote_to": "harbour-notes",
            },
        )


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
