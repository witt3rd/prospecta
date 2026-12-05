"""Per-profile policy defaults and profile_config validation in bank_defaults and Memory.

Covers:
  - PROFILE_POLICY_DEFAULTS, PROFILE_CONFIG_KEYS, default_profile_config, effective_profile_config
  - validate_profile_config (allowed keys, types, lived_experience auto_retire=True guard)
  - Memory.create_bank validation of profile_config (without Postgres via mocked pool)
  - Memory.set_profile_config validation, profile-invariant enforcement, and unknown bank error

Uses unittest + invented examples only (also pytest-compatible).
"""
from __future__ import annotations

import copy
import json
import sys
import types
import unittest
from contextlib import contextmanager


def _ensure_memory_importable():
    """Allow importing prospecta.memory in minimal environments without psycopg/pgvector."""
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


_ensure_memory_importable()

from prospecta import bank_defaults  # noqa: E402
from prospecta.memory import Memory  # noqa: E402


class _FakeCursor:
    def __init__(self, banks: dict[str, dict]):
        self._banks = banks
        self._one = None
        self.rowcount = 0

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql: str, params=None):
        s = " ".join(sql.split()).lower()
        if "select bank_id, embedding_dim" in s and "from banks" in s:
            key = params["bank_id"]
            b = self._banks.get(key)
            if b is None:
                self._one = None
            else:
                self._one = (key, b["embedding_dim"], None, None, None, None, None, b["profile"], b["profile_config"])
        elif "select profile from banks where bank_id = %s" in s:
            key = params[0]
            b = self._banks.get(key)
            self._one = (b["profile"],) if b is not None else None
        elif "insert into banks" in s:
            key = params["bank_id"]
            if key not in self._banks:
                self._banks[key] = {
                    "embedding_dim": params["embedding_dim"],
                    "profile": params["profile"],
                    "profile_config": json.loads(params["profile_config"]),
                }
                self.rowcount = 1
            else:
                self.rowcount = 0
        elif "update banks set profile = %s, profile_config = %s::jsonb" in s:
            profile, cfg_json, key = params
            if key in self._banks:
                self._banks[key]["profile"] = profile
                self._banks[key]["profile_config"] = json.loads(cfg_json)
                self.rowcount = 1
            else:
                self.rowcount = 0
        elif "update banks set profile_config = %s::jsonb" in s:
            cfg_json, key = params
            if key in self._banks:
                self._banks[key]["profile_config"] = json.loads(cfg_json)
                self.rowcount = 1
            else:
                self.rowcount = 0
        else:
            raise AssertionError(f"unexpected SQL in fake cursor: {sql}")

    def fetchone(self):
        return self._one


class _FakeConn:
    def __init__(self, banks: dict[str, dict]):
        self._banks = banks
        self.committed = False

    def cursor(self):
        return _FakeCursor(self._banks)

    def commit(self):
        self.committed = True


class _FakePool:
    def __init__(self, banks: dict[str, dict] | None = None):
        self.banks: dict[str, dict] = dict(banks or {})
        self.last_conn: _FakeConn | None = None

    @contextmanager
    def cursor(self):
        yield _FakeCursor(self.banks)

    @contextmanager
    def connection(self):
        conn = _FakeConn(self.banks)
        self.last_conn = conn
        yield conn

    def close(self):
        pass


def _make_fake_memory(banks: dict[str, dict] | None = None) -> tuple[Memory, _FakePool]:
    mem = Memory.__new__(Memory)
    pool = _FakePool(banks)
    mem._pool = pool
    mem._default_bank_id = "harbour-notes"
    mem._database_url = "postgres://stub/db"
    mem._create_hnsw_index = lambda bank_id, embedding_dim: None
    return mem, pool


class TestProfilePolicyDefaults(unittest.TestCase):
    def test_defaults_exist_for_every_bank_profile(self):
        self.assertEqual(
            set(bank_defaults.PROFILE_POLICY_DEFAULTS),
            set(bank_defaults.BANK_PROFILES),
        )
        self.assertEqual(
            bank_defaults.default_profile_config("task_domain"),
            {"recall_allowed": True, "auto_retire": True},
        )
        self.assertEqual(
            bank_defaults.default_profile_config("lived_experience"),
            {"recall_allowed": True, "auto_retire": False},
        )
        self.assertEqual(
            bank_defaults.default_profile_config("staging"),
            {"recall_allowed": False, "auto_retire": True},
        )

    def test_default_profile_config_returns_fresh_copy(self):
        cfg = bank_defaults.default_profile_config("task_domain")
        cfg["recall_allowed"] = False
        self.assertTrue(bank_defaults.default_profile_config("task_domain")["recall_allowed"])

    def test_default_profile_config_rejects_invalid_profile(self):
        for bad in ("unknown", "", None):
            with self.assertRaises(ValueError):
                bank_defaults.default_profile_config(bad)  # type: ignore[arg-type]

    def test_effective_profile_config_merges_and_protects_lived_experience(self):
        eff = bank_defaults.effective_profile_config("staging", {"promote_to": "harbour-notes"})
        self.assertEqual(
            eff,
            {"recall_allowed": False, "auto_retire": True, "promote_to": "harbour-notes"},
        )
        # Even if stored JSONB somehow has auto_retire=True, lived_experience keeps it False
        eff_le = bank_defaults.effective_profile_config("lived_experience", {"auto_retire": True, "window": 7})
        self.assertEqual(
            eff_le,
            {"recall_allowed": True, "auto_retire": False, "window": 7},
        )

    def test_validate_profile_config_accepts_valid_configs(self):
        valid = [
            {},
            {"recall_allowed": True, "auto_retire": False},
            {"promote_to": "harbour-notes"},
            {"retention_days": 30, "window": 7},
        ]
        for cfg in valid:
            snapshot = copy.deepcopy(cfg)
            out = bank_defaults.validate_profile_config(cfg, profile="task_domain")
            self.assertEqual(out, snapshot)
            self.assertIsNot(out, cfg)

    def test_validate_profile_config_rejects_unknown_keys_and_bad_types(self):
        bad_cases = [
            [],
            "not-a-dict",
            {"unknown_flag": True},
            {"recall_allowed": "yes"},
            {"auto_retire": 1},
            {"promote_to": ""},
            {"promote_to": "   "},
            {"promote_to": 123},
            {"retention_days": 0},
            {"retention_days": -5},
            {"retention_days": True},
            {"window": 0},
            {"window": False},
        ]
        for bad in bad_cases:
            with self.assertRaises(ValueError, msg=f"expected ValueError for {bad!r}"):
                bank_defaults.validate_profile_config(bad)  # type: ignore[arg-type]

    def test_validate_profile_config_blocks_auto_retire_for_lived_experience(self):
        with self.assertRaises(ValueError):
            bank_defaults.validate_profile_config({"auto_retire": True}, profile="lived_experience")
        out = bank_defaults.validate_profile_config({"auto_retire": False}, profile="lived_experience")
        self.assertEqual(out, {"auto_retire": False})


class TestMemoryProfileConfigValidation(unittest.TestCase):
    def test_create_bank_validates_profile_config(self):
        mem, pool = _make_fake_memory()
        mem.create_bank(
            "stage-notes",
            embedding_dim=32,
            profile="staging",
            profile_config={"promote_to": "harbour-notes"},
        )
        self.assertEqual(pool.banks["stage-notes"]["profile"], "staging")
        self.assertEqual(pool.banks["stage-notes"]["profile_config"], {"promote_to": "harbour-notes"})

        with self.assertRaises(ValueError):
            mem.create_bank("bad-key", embedding_dim=32, profile_config={"bogus": 1})
        with self.assertRaises(ValueError):
            mem.create_bank(
                "diary-bad",
                embedding_dim=32,
                profile="lived_experience",
                profile_config={"auto_retire": True},
            )
        self.assertNotIn("bad-key", pool.banks)
        self.assertNotIn("diary-bad", pool.banks)

    def test_set_profile_config_updates_and_validates(self):
        mem, pool = _make_fake_memory({
            "harbour-notes": {"embedding_dim": 32, "profile": "task_domain", "profile_config": {}},
            "diary-bank": {"embedding_dim": 32, "profile": "lived_experience", "profile_config": {}},
        })
        mem.set_profile_config({"auto_retire": False, "window": 14}, bank_id="harbour-notes")
        self.assertEqual(
            pool.banks["harbour-notes"]["profile_config"],
            {"auto_retire": False, "window": 14},
        )
        self.assertTrue(pool.last_conn is not None and pool.last_conn.committed)

        # Stored profile is lived_experience -> auto_retire=True is rejected even without profile arg
        with self.assertRaises(ValueError):
            mem.set_profile_config({"auto_retire": True}, bank_id="diary-bank")

        # Switching profile + setting config atomically
        mem.set_profile_config(
            {"promote_to": "harbour-notes"},
            bank_id="harbour-notes",
            profile="staging",
        )
        self.assertEqual(pool.banks["harbour-notes"]["profile"], "staging")
        self.assertEqual(pool.banks["harbour-notes"]["profile_config"], {"promote_to": "harbour-notes"})

        # Missing bank raises ValueError
        with self.assertRaises(ValueError):
            mem.set_profile_config({"window": 7}, bank_id="no-such-bank")


if __name__ == "__main__":
    unittest.main()
