"""Service tests for POST /banks/profile backed by Memory.set_profile_config.

Uses in-memory fakes with unittest (also pytest-compatible, no Postgres required).
Invented examples only.
"""
from __future__ import annotations

import datetime
import json
import sys
import threading
import types
import unittest
import urllib.error
import urllib.request
from contextlib import contextmanager


def _ensure_service_importable():
    """Allow importing prospecta.service in minimal environments without psycopg/pgvector."""
    try:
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


_ensure_service_importable()

from prospecta.bank_defaults import validate_bank_profile, validate_profile_config  # noqa: E402
from prospecta.service import ApiError, Server, Service, make_handler  # noqa: E402


class _FakeCursor:
    def __init__(self, rows_map: dict[str, tuple]):
        self._rows = rows_map
        self._one = None
        self._all = []

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        s = " ".join(sql.split()).lower()
        self._one = None
        self._all = []
        if "from banks where bank_id =" in s:
            key = params["bank_id"] if isinstance(params, dict) else params[0]
            self._one = self._rows.get(key)
            self._result = [self._one] if self._one is not None else []
        elif "from banks order by bank_id" in s:
            self._all = [self._rows[k] for k in sorted(self._rows)]
        else:
            raise AssertionError(f"unexpected SQL in fake cursor: {sql}")

    def fetchone(self):
        return self._one

    def fetchall(self):
        return list(self._all)


class _FakeConn:
    def __init__(self, rows_map: dict[str, tuple]):
        self._rows = rows_map

    def cursor(self):
        return _FakeCursor(self._rows)

    def commit(self):
        pass

    def rollback(self):
        pass


class _FakePool:
    def __init__(self, rows_map: dict[str, tuple]):
        self._rows = rows_map

    @contextmanager
    def connection(self):
        yield _FakeConn(self._rows)


class _FakeMemory:
    def __init__(self, initial: dict[str, tuple[str, dict]] | None = None):
        self.default_bank_id = "main"
        self._default_bank_id = "main"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 32 for _ in texts]
        now = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)
        self.rows: dict[str, tuple] = {}
        for bid, (profile, cfg) in (initial or {"main": ("task_domain", {})}).items():
            self.rows[bid] = (bid, 32, None, None, None, now, now, profile, dict(cfg))
        self._pool = _FakePool(self.rows)
        self.set_profile_calls: list[tuple[dict, str | None, str | None]] = []

    def set_profile_config(
        self,
        config: dict,
        bank_id: str | None = None,
        *,
        profile: str | None = None,
    ) -> None:
        self.set_profile_calls.append((dict(config), bank_id, profile))
        target = bank_id or self.default_bank_id
        if target not in self.rows:
            raise ValueError(f"No such bank: {target!r}")
        row = self.rows[target]
        eff_profile = profile if profile is not None else row[7]
        if profile is not None:
            validate_bank_profile(profile)
        validated = validate_profile_config(config, profile=eff_profile)
        now = datetime.datetime(2026, 1, 2, tzinfo=datetime.timezone.utc)
        self.rows[target] = (
            row[0], row[1], row[2], row[3], row[4], row[5], now, eff_profile, validated
        )


def _post(base: str, path: str, body: dict) -> tuple[int, dict]:
    req = urllib.request.Request(
        base + path,
        data=json.dumps(body).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read().decode("utf-8"))
        finally:
            e.close()


class TestServiceSetProfile(unittest.TestCase):
    def test_set_profile_config_only_and_default_bank(self):
        mem = _FakeMemory({
            "main": ("task_domain", {}),
            "harbour": ("task_domain", {"window": 7}),
        })
        svc = Service(mem, None)

        # Default bank when bank/bank_id omitted
        out = svc.set_bank_profile({"profile_config": {"auto_retire": False, "window": 14}})
        self.assertEqual(out["bank"]["bank_id"], "main")
        self.assertEqual(out["bank"]["profile"], "task_domain")
        self.assertEqual(out["bank"]["profile_config"], {"auto_retire": False, "window": 14})
        self.assertEqual(mem.set_profile_calls[-1], ({"auto_retire": False, "window": 14}, "main", None))

        # Explicit bank_id with profile only preserves existing profile_config
        out2 = svc.set_bank_profile({"bank_id": "harbour", "profile": "staging"})
        self.assertEqual(out2["bank"]["bank_id"], "harbour")
        self.assertEqual(out2["bank"]["profile"], "staging")
        self.assertEqual(out2["bank"]["profile_config"], {"window": 7})
        self.assertEqual(mem.set_profile_calls[-1], ({"window": 7}, "harbour", "staging"))

        # Switching both profile and profile_config using `bank` key
        out3 = svc.set_bank_profile({
            "bank": "harbour",
            "profile": "lived_experience",
            "profile_config": {"retention_days": 30},
        })
        self.assertEqual(out3["bank"]["profile"], "lived_experience")
        self.assertEqual(out3["bank"]["profile_config"], {"retention_days": 30})

    def test_validation_and_error_statuses(self):
        mem = _FakeMemory({
            "main": ("task_domain", {}),
            "diary": ("lived_experience", {}),
        })
        svc = Service(mem, None)

        # Missing both profile and profile_config -> 400
        with self.assertRaises(ApiError) as ctx:
            svc.set_bank_profile({"bank": "main"})
        self.assertEqual(ctx.exception.status, 400)

        # Conflicting bank and bank_id -> 400
        with self.assertRaises(ApiError) as ctx:
            svc.set_bank_profile({"bank": "main", "bank_id": "diary", "profile": "staging"})
        self.assertEqual(ctx.exception.status, 400)

        # Unknown bank -> 404
        with self.assertRaises(ApiError) as ctx:
            svc.set_bank_profile({"bank_id": "no-such-bank", "profile_config": {"window": 7}})
        self.assertEqual(ctx.exception.status, 404)

        # Invalid bank_id -> 400
        with self.assertRaises(ApiError) as ctx:
            svc.set_bank_profile({"bank_id": "bad bank!", "profile": "staging"})
        self.assertEqual(ctx.exception.status, 400)

        # Invalid profile -> 400
        with self.assertRaises(ApiError) as ctx:
            svc.set_bank_profile({"bank_id": "main", "profile": "bogus"})
        self.assertEqual(ctx.exception.status, 400)

        # Non-dict profile_config -> 400
        with self.assertRaises(ApiError) as ctx:
            svc.set_bank_profile({"bank_id": "main", "profile_config": []})
        self.assertEqual(ctx.exception.status, 400)

        # Profile-level invariant: lived_experience cannot enable auto_retire -> 400
        with self.assertRaises(ApiError) as ctx:
            svc.set_bank_profile({"bank_id": "diary", "profile_config": {"auto_retire": True}})
        self.assertEqual(ctx.exception.status, 400)
        self.assertIn("auto_retire", ctx.exception.message)

    def test_http_post_banks_profile(self):
        mem = _FakeMemory({
            "main": ("task_domain", {}),
            "diary": ("lived_experience", {}),
        })
        svc = Service(mem, None)
        srv = Server(("127.0.0.1", 0), make_handler(svc, None))
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            base = f"http://127.0.0.1:{srv.server_address[1]}"

            st, out = _post(base, "/banks/profile", {
                "bank_id": "main",
                "profile": "staging",
                "profile_config": {"promote_to": "diary", "retention_days": 14},
            })
            self.assertEqual(st, 200)
            self.assertEqual(out["bank"]["bank_id"], "main")
            self.assertEqual(out["bank"]["profile"], "staging")
            self.assertEqual(out["bank"]["profile_config"], {"promote_to": "diary", "retention_days": 14})

            st_404, err_404 = _post(base, "/banks/profile", {
                "bank_id": "missing-bank",
                "profile": "staging",
            })
            self.assertEqual(st_404, 404)
            self.assertIn("missing-bank", err_404["error"])

            st_400, err_400 = _post(base, "/banks/profile", {
                "bank_id": "diary",
                "profile_config": {"auto_retire": True},
            })
            self.assertEqual(st_400, 400)
            self.assertIn("auto_retire", err_400["error"])
        finally:
            srv.shutdown()
            srv.server_close()


if __name__ == "__main__":
    unittest.main()
