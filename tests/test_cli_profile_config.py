"""CLI --profile-config on create-bank and bank profile display in stats CLI.

Covers:
  - `prospecta create-bank --profile-config '<json>'` parser wiring
  - `run_create_bank` JSON parsing, dict-type check, validate_profile_config enforcement,
    and forwarding `profile_config` to `Memory.create_bank`
  - `run_stats` outputting `profile` and `profile_config` alongside bank stats

Uses unittest + invented examples only (also pytest-compatible without Postgres).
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

from prospecta.cli import bank as cli_bank  # noqa: E402
from prospecta.cli.__main__ import _build_parser  # noqa: E402
from prospecta.memory import BankStats  # noqa: E402


class TestCreateBankProfileConfigCLI(unittest.TestCase):
    def test_parser_exposes_profile_config_option(self):
        parser = _build_parser()
        default_args = parser.parse_args(
            ["create-bank", "--id", "harbour-notes", "--embedding-dim", "32"]
        )
        self.assertIsNone(default_args.profile_config)

        raw = '{"promote_to": "main-notes", "retention_days": 14}'
        parsed = parser.parse_args(
            [
                "create-bank",
                "--id",
                "stage-notes",
                "--embedding-dim",
                "32",
                "--profile",
                "staging",
                "--profile-config",
                raw,
            ]
        )
        self.assertEqual(parsed.profile, "staging")
        self.assertEqual(parsed.profile_config, raw)

    def test_run_create_bank_parses_and_passes_profile_config(self):
        calls = []

        class FakeMemory:
            def __init__(self, *, database_url, bank_id):
                self.database_url = database_url
                self.bank_id = bank_id

            def create_bank(self, bank_id, **kwargs):
                calls.append((bank_id, kwargs))

            def close(self):
                pass

        args = argparse.Namespace(
            database_url="postgres://u:p@localhost/db",
            id="stage-notes",
            embedding_dim=32,
            embedding_model_id=None,
            mission=None,
            retain_mission=None,
            profile="staging",
            profile_config='{"promote_to": "harbour-notes", "window": 7}',
        )
        stdout = io.StringIO()
        with patch.object(cli_bank, "Memory", FakeMemory), contextlib.redirect_stdout(stdout):
            rc = cli_bank.run_create_bank(args)

        self.assertEqual(rc, 0)
        self.assertEqual(
            calls,
            [
                (
                    "stage-notes",
                    {
                        "embedding_dim": 32,
                        "embedding_model_id": None,
                        "mission": None,
                        "retain_mission": None,
                        "profile": "staging",
                        "profile_config": {"promote_to": "harbour-notes", "window": 7},
                    },
                )
            ],
        )
        self.assertIn("profile=staging", stdout.getvalue())

    def test_run_create_bank_rejects_invalid_profile_config_json(self):
        class NeverCalledMemory:
            def __init__(self, **kwargs):
                raise AssertionError("Memory should not be constructed on invalid --profile-config")

        for bad_raw in ("{not-json", '["a", "b"]', '{"unknown_key": 1}', '{"auto_retire": true}'):
            args = argparse.Namespace(
                database_url="postgres://u:p@localhost/db",
                id="diary-bank",
                embedding_dim=32,
                embedding_model_id=None,
                mission=None,
                retain_mission=None,
                profile="lived_experience",
                profile_config=bad_raw,
            )
            stderr = io.StringIO()
            with patch.object(cli_bank, "Memory", NeverCalledMemory), contextlib.redirect_stderr(stderr):
                rc = cli_bank.run_create_bank(args)
            self.assertEqual(rc, 4, f"expected rc=4 for {bad_raw!r}")
            self.assertIn("error:", stderr.getvalue())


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


class TestRunStatsDisplaysBankProfile(unittest.TestCase):
    def test_run_stats_includes_profile_and_profile_config(self):
        now = datetime.datetime(2026, 2, 1, 12, 0, tzinfo=datetime.timezone.utc)
        rows = {
            "stage-notes": (
                "stage-notes",
                32,
                None,
                None,
                None,
                now,
                now,
                "staging",
                {"promote_to": "harbour-notes"},
            )
        }

        class FakeMemory:
            def __init__(self, *, database_url, bank_id):
                self._pool = _FakePool(rows)
                self.closed = False

            def bank_stats(self, bank_id):
                return BankStats(
                    bank_id=bank_id,
                    documents=3,
                    memory_items=9,
                    last_retain_at=now,
                )

            def close(self):
                self.closed = True

        args = argparse.Namespace(
            database_url="postgres://u:p@localhost/db",
            bank="stage-notes",
        )
        stdout = io.StringIO()
        with patch.object(cli_bank, "Memory", FakeMemory), contextlib.redirect_stdout(stdout):
            rc = cli_bank.run_stats(args)

        self.assertEqual(rc, 0)
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["bank_id"], "stage-notes")
        self.assertEqual(payload["profile"], "staging")
        self.assertEqual(payload["profile_config"], {"promote_to": "harbour-notes"})
        self.assertEqual(payload["documents"], 3)
        self.assertEqual(payload["memory_items"], 9)
        self.assertEqual(payload["last_retain_at"], now.isoformat())


if __name__ == "__main__":
    unittest.main()
