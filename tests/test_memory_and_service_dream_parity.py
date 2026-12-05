"""Unit tests for explicit bank_id validation in Memory.set_profile_config and
Memory.bank_stats, and unified profile-lookup + dream error parity in Service.

Offline unit tests (Tier 1, no Postgres required) using unittest + in-memory
fakes. Invented examples only.
"""
from __future__ import annotations

import datetime
import sys
import types
import unittest
from contextlib import contextmanager


def _ensure_importable():
    """Allow importing prospecta.memory/service in minimal environments."""
    try:
        import prospecta.memory  # noqa: F401
        import prospecta.service  # noqa: F401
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
    if "litellm" not in sys.modules:
        litellm_stub = types.ModuleType("litellm")
        sys.modules["litellm"] = litellm_stub
    if "jinja2" not in sys.modules:
        jinja2_stub = types.ModuleType("jinja2")
        jinja2_stub.Environment = object
        jinja2_stub.FileSystemLoader = object
        sys.modules["jinja2"] = jinja2_stub


_ensure_importable()

from prospecta.memory import Memory  # noqa: E402
from prospecta.service import ApiError, Service  # noqa: E402


class _NoDbCursor:
    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        raise AssertionError(f"database should not be queried for invalid bank_id: {sql}")


class _NoDbPool:
    def __init__(self):
        self.calls = 0

    @contextmanager
    def connection(self):
        self.calls += 1
        yield self

    @contextmanager
    def cursor(self):
        self.calls += 1
        yield _NoDbCursor()


class _FakeBankCursor:
    def __init__(self, rows_by_bank: dict[str, tuple]):
        self._rows_by_bank = rows_by_bank
        self._one = None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        s = " ".join(sql.split()).lower()
        self._one = None
        if "from banks" in s:
            key = params["bank_id"] if isinstance(params, dict) else params[0]
            self._one = self._rows_by_bank.get(key)
        else:
            raise AssertionError(f"unexpected SQL: {sql}")

    def fetchone(self):
        return self._one


class _FakeConn:
    def __init__(self, rows_by_bank: dict[str, tuple]):
        self._rows_by_bank = rows_by_bank

    def cursor(self):
        return _FakeBankCursor(self._rows_by_bank)

    def commit(self):
        pass

    def rollback(self):
        pass


class _FakePool:
    def __init__(self, rows_by_bank: dict[str, tuple]):
        self._rows_by_bank = rows_by_bank
        self.conn_calls = 0

    @contextmanager
    def connection(self):
        self.conn_calls += 1
        yield _FakeConn(self._rows_by_bank)


class _FakeDreamMemory:
    def __init__(self, *, error: Exception):
        self.default_bank_id = "harbour"
        self._default_bank_id = "harbour"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 4 for _ in texts]
        now = datetime.datetime(2026, 3, 1, tzinfo=datetime.timezone.utc)
        self._pool = _FakePool({
            "harbour": ("harbour", 4, None, None, None, now, now, "task_domain", {}),
        })
        self._error = error

    def dream(self, *args, **kwargs):
        raise self._error


class _FakeProfileMemory:
    def __init__(self, banks: dict[str, tuple[str, dict]]):
        self.default_bank_id = "main"
        self._default_bank_id = "main"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 4 for _ in texts]
        now = datetime.datetime(2026, 3, 1, tzinfo=datetime.timezone.utc)
        self.rows = {
            k: (k, 4, None, None, None, now, now, prof, dict(cfg))
            for k, (prof, cfg) in banks.items()
        }
        self._pool = _FakePool(self.rows)
        self.bank_profile_calls: list[str] = []

    def bank_profile(self, bank_id: str | None = None) -> dict:
        target = self._default_bank_id if bank_id is None else bank_id
        self.bank_profile_calls.append(target)
        if target not in self.rows:
            raise ValueError(f"No such bank: {target!r}")
        row = self.rows[target]
        return {
            "bank_id": target,
            "profile": row[7],
            "profile_config": dict(row[8]),
            "effective_profile_config": {"recall_allowed": row[7] != "staging", **row[8]},
        }

    def set_profile_config(self, config: dict, bank_id: str | None = None, *, profile: str | None = None) -> None:
        target = self._default_bank_id if bank_id is None else bank_id
        row = self.rows[target]
        self.rows[target] = (
            row[0], row[1], row[2], row[3], row[4], row[5], row[6],
            profile if profile is not None else row[7],
            dict(config),
        )


class TestMemoryAndServiceDreamParity(unittest.TestCase):
    def test_memory_set_profile_config_rejects_empty_bank_id_before_db(self):
        mem = object.__new__(Memory)
        pool = _NoDbPool()
        mem._pool = pool
        mem._default_bank_id = "harbour"

        with self.assertRaises(ValueError):
            mem.set_profile_config({"window": 7}, bank_id="")
        self.assertEqual(pool.calls, 0)

    def test_memory_bank_stats_rejects_empty_bank_id_before_db(self):
        mem = object.__new__(Memory)
        pool = _NoDbPool()
        mem._pool = pool
        mem._default_bank_id = "harbour"

        with self.assertRaises(ValueError):
            mem.bank_stats(bank_id="")
        self.assertEqual(pool.calls, 0)

    def test_service_read_bank_profile_info_shared_by_get_and_set(self):
        mem = _FakeProfileMemory({"main": ("task_domain", {"window": 14})})
        svc = Service(mem, None)

        info = svc._read_bank_profile_info("main")
        self.assertEqual(info["profile"], "task_domain")
        self.assertEqual(info["profile_config"], {"window": 14})

        got = svc.get_bank_profile("main")
        self.assertEqual(got["profile_config"], {"window": 14})

        updated = svc.set_bank_profile({"bank": "main", "profile": "lived_experience"})
        self.assertEqual(updated["bank"]["profile"], "lived_experience")
        self.assertEqual(updated["bank"]["profile_config"], {"window": 14})
        self.assertEqual(mem.bank_profile_calls, ["main", "main", "main"])

        with self.assertRaises(ApiError) as ctx_404:
            svc._read_bank_profile_info("missing")
        self.assertEqual(ctx_404.exception.status, 404)

    def test_service_dream_maps_permission_error_to_403(self):
        mem = _FakeDreamMemory(error=PermissionError("staging bank cannot be dreamed: inbox"))
        svc = Service(mem, None)

        with self.assertRaises(ApiError) as ctx:
            svc.dream({"bank": "harbour"})
        self.assertEqual(ctx.exception.status, 403)
        self.assertIn("staging bank", ctx.exception.message)

    def test_service_dream_maps_missing_target_bank_to_404(self):
        mem = _FakeDreamMemory(error=ValueError("no such target bank: missing-target"))
        svc = Service(mem, None)

        with self.assertRaises(ApiError) as ctx:
            svc.dream({"bank": "harbour", "target_bank": "missing-target"})
        self.assertEqual(ctx.exception.status, 404)
        self.assertIn("no such target bank", ctx.exception.message)

    def test_service_dream_keeps_validation_value_error_as_400(self):
        mem = _FakeDreamMemory(error=ValueError("target_bank_id must differ from bank_id"))
        svc = Service(mem, None)

        with self.assertRaises(ApiError) as ctx:
            svc.dream({"bank": "harbour", "target_bank": "harbour"})
        self.assertEqual(ctx.exception.status, 400)
        self.assertIn("target_bank_id must differ", ctx.exception.message)


if __name__ == "__main__":
    unittest.main()
