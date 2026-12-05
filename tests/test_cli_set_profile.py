"""Tests for `prospecta set-profile` CLI subcommand backed by Memory.set_profile_config.

Covers:
  - `_build_parser()` wiring for `set-profile` (`--profile`, `--profile-config`, `--bank`)
  - `main(["set-profile", ...])` dispatch to `run_set_profile`
  - `run_set_profile` updating both `profile` and `profile_config`
  - `run_set_profile` updating only `--profile` (preserving existing `profile_config`)
  - `run_set_profile` updating only `--profile-config` (passing `profile=None`)
  - Validation and error exit codes: missing DATABASE_URL (2), neither flag (4),
    invalid JSON / non-object / unknown key / `lived_experience` + `auto_retire=true` (4),
    unknown bank / `ValueError` from `Memory.set_profile_config` (4)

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


class _FakePool:
    def __init__(self, rows: dict[str, tuple]):
        self._rows = rows

    @contextlib.contextmanager
    def cursor(self):
        yield _FakeBankCursor(self._rows)


class _FakeMemory:
    def __init__(self, *, database_url, bank_id, rows=None, error=None):
        self.database_url = database_url
        self.bank_id = bank_id
        self._rows = rows if rows is not None else {}
        self._pool = _FakePool(self._rows)
        self._error = error
        self.calls = []
        self.closed = False

    def set_profile_config(self, config, bank_id=None, *, profile=None):
        self.calls.append((config, bank_id, profile))
        if self._error is not None:
            raise self._error
        target = bank_id or self.bank_id
        existing = self._rows.get(target)
        current_profile = existing[7] if existing and len(existing) > 7 else "task_domain"
        new_profile = profile if profile is not None else current_profile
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


class TestSetProfileCLI(unittest.TestCase):
    def test_parser_exposes_set_profile_flags(self):
        parser = _build_parser()
        args = parser.parse_args(
            [
                "--bank",
                "harbour-notes",
                "set-profile",
                "--profile",
                "staging",
                "--profile-config",
                '{"promote_to": "main-notes", "window": 7}',
            ]
        )
        self.assertEqual(args.command, "set-profile")
        self.assertEqual(args.bank, "harbour-notes")
        self.assertEqual(args.profile, "staging")
        self.assertEqual(
            args.profile_config, '{"promote_to": "main-notes", "window": 7}'
        )

        with self.assertRaises(SystemExit):
            parser.parse_args(["set-profile", "--profile", "bogus"])

    def test_main_dispatches_set_profile_with_both_flags(self):
        created = []

        def _make_fake_memory(*, database_url, bank_id):
            mem = _FakeMemory(database_url=database_url, bank_id=bank_id)
            created.append(mem)
            return mem

        stdout = io.StringIO()
        with patch.object(cli_bank, "Memory", _make_fake_memory), contextlib.redirect_stdout(stdout):
            rc = main(
                [
                    "--database-url",
                    "postgres://u:p@localhost/db",
                    "--bank",
                    "stage-notes",
                    "set-profile",
                    "--profile",
                    "staging",
                    "--profile-config",
                    '{"promote_to": "harbour-notes", "retention_days": 14}',
                ]
            )

        self.assertEqual(rc, 0)
        self.assertEqual(len(created), 1)
        self.assertTrue(created[0].closed)
        self.assertEqual(
            created[0].calls,
            [
                (
                    {"promote_to": "harbour-notes", "retention_days": 14},
                    "stage-notes",
                    "staging",
                )
            ],
        )
        payload = json.loads(stdout.getvalue())
        self.assertEqual(
            payload,
            {
                "bank_id": "stage-notes",
                "profile": "staging",
                "profile_config": {"promote_to": "harbour-notes", "retention_days": 14},
                "effective_profile_config": {
                    "recall_allowed": False,
                    "auto_retire": True,
                    "promote_to": "harbour-notes",
                    "retention_days": 14,
                },
            },
        )

    def test_run_set_profile_only_profile_preserves_existing_config(self):
        rows = {
            "harbour-notes": (
                "harbour-notes",
                32,
                None,
                None,
                None,
                None,
                None,
                "task_domain",
                {"window": 14},
            )
        }
        created = []

        def _make_fake_memory(*, database_url, bank_id):
            mem = _FakeMemory(database_url=database_url, bank_id=bank_id, rows=rows)
            created.append(mem)
            return mem

        args = argparse.Namespace(
            database_url="postgres://u:p@localhost/db",
            bank="harbour-notes",
            profile="lived_experience",
            profile_config=None,
        )
        stdout = io.StringIO()
        with patch.object(cli_bank, "Memory", _make_fake_memory), contextlib.redirect_stdout(stdout):
            rc = cli_bank.run_set_profile(args)

        self.assertEqual(rc, 0)
        self.assertEqual(created[0].calls, [({"window": 14}, "harbour-notes", "lived_experience")])
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["profile"], "lived_experience")
        self.assertEqual(payload["profile_config"], {"window": 14})

    def test_run_set_profile_only_profile_config_passes_profile_none(self):
        rows = {
            "harbour-notes": (
                "harbour-notes",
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
        created = []

        def _make_fake_memory(*, database_url, bank_id):
            mem = _FakeMemory(database_url=database_url, bank_id=bank_id, rows=rows)
            created.append(mem)
            return mem

        args = argparse.Namespace(
            database_url="postgres://u:p@localhost/db",
            bank="harbour-notes",
            profile=None,
            profile_config='{"auto_retire": false, "window": 30}',
        )
        stdout = io.StringIO()
        with patch.object(cli_bank, "Memory", _make_fake_memory), contextlib.redirect_stdout(stdout):
            rc = cli_bank.run_set_profile(args)

        self.assertEqual(rc, 0)
        self.assertEqual(
            created[0].calls,
            [({"auto_retire": False, "window": 30}, "harbour-notes", None)],
        )
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["profile"], "task_domain")
        self.assertEqual(payload["profile_config"], {"auto_retire": False, "window": 30})

    def test_run_set_profile_validation_and_error_codes(self):
        class NeverCalledMemory:
            def __init__(self, **kwargs):
                raise AssertionError("Memory should not be constructed on CLI validation error")

        # Missing database_url -> rc=2
        stderr = io.StringIO()
        with patch.object(cli_bank, "Memory", NeverCalledMemory), contextlib.redirect_stderr(stderr):
            rc = cli_bank.run_set_profile(
                argparse.Namespace(
                    database_url=None,
                    bank="harbour-notes",
                    profile="staging",
                    profile_config=None,
                )
            )
        self.assertEqual(rc, 2)
        self.assertIn("error:", stderr.getvalue())

        # Neither --profile nor --profile-config -> rc=4
        stderr = io.StringIO()
        with patch.object(cli_bank, "Memory", NeverCalledMemory), contextlib.redirect_stderr(stderr):
            rc = cli_bank.run_set_profile(
                argparse.Namespace(
                    database_url="postgres://u:p@localhost/db",
                    bank="harbour-notes",
                    profile=None,
                    profile_config=None,
                )
            )
        self.assertEqual(rc, 4)
        self.assertIn("error:", stderr.getvalue())

        # Invalid JSON / non-object / unknown key / lived_experience + auto_retire=true -> rc=4
        for bad_raw in ("{not-json", '["a"]', '{"unknown_key": 1}', '{"auto_retire": true}'):
            stderr = io.StringIO()
            with patch.object(cli_bank, "Memory", NeverCalledMemory), contextlib.redirect_stderr(stderr):
                rc = cli_bank.run_set_profile(
                    argparse.Namespace(
                        database_url="postgres://u:p@localhost/db",
                        bank="diary-bank",
                        profile="lived_experience",
                        profile_config=bad_raw,
                    )
                )
            self.assertEqual(rc, 4, f"expected rc=4 for {bad_raw!r}")
            self.assertIn("error:", stderr.getvalue())

    def test_run_set_profile_surfaces_memory_value_error(self):
        created = []

        def _make_failing_memory(*, database_url, bank_id):
            mem = _FakeMemory(
                database_url=database_url,
                bank_id=bank_id,
                error=ValueError("No such bank: 'missing-bank'"),
            )
            created.append(mem)
            return mem

        stderr = io.StringIO()
        with patch.object(cli_bank, "Memory", _make_failing_memory), contextlib.redirect_stderr(stderr):
            rc = cli_bank.run_set_profile(
                argparse.Namespace(
                    database_url="postgres://u:p@localhost/db",
                    bank="missing-bank",
                    profile="staging",
                    profile_config=None,
                )
            )

        self.assertEqual(rc, 4)
        self.assertTrue(created[0].closed)
        self.assertIn("No such bank", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
