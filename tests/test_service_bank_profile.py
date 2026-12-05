"""Service tests for GET /banks/profile backed by Memory.bank_profile and
_enforce_lookup_recall_allowed delegation.

Uses in-memory fakes with unittest (pytest-compatible, no Postgres required).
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

from prospecta.bank_defaults import effective_profile_config  # noqa: E402
from prospecta.db.queries import validate_bank_id  # noqa: E402
from prospecta.service import ApiError, Server, Service, make_handler  # noqa: E402


class _FakeCursor:
    def __init__(self, banks: dict[str, tuple[str, dict]]):
        self._banks = banks
        self._one = None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        s = " ".join(sql.split()).lower()
        self._one = None
        if "from banks where bank_id =" in s or "where bank_id = %(bank_id)s" in s:
            key = params["bank_id"] if isinstance(params, dict) else params[0]
            if key in self._banks:
                now = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)
                profile, cfg = self._banks[key]
                self._one = (key, 32, None, None, None, now, now, profile, cfg)
        else:
            raise AssertionError(f"unexpected SQL in fake cursor: {sql}")

    def fetchone(self):
        return self._one


class _FakeConn:
    def __init__(self, banks: dict[str, tuple[str, dict]]):
        self._banks = banks

    def cursor(self):
        return _FakeCursor(self._banks)

    def commit(self):
        pass

    def rollback(self):
        pass


class _FakePool:
    def __init__(self, banks: dict[str, tuple[str, dict]]):
        self._banks = banks

    @contextmanager
    def connection(self):
        yield _FakeConn(self._banks)


class _NoPool:
    @contextmanager
    def connection(self):
        raise AssertionError("raw _pool SQL query should not run when Memory.bank_profile is present")
        yield  # pragma: no cover


class _FakeMemoryWithBankProfile:
    def __init__(
        self,
        banks: dict[str, tuple[str, dict]] | None = None,
        *,
        default_bank_id: str = "main",
    ):
        self.default_bank_id = default_bank_id
        self._default_bank_id = default_bank_id
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 32 for _ in texts]
        self.banks = dict(banks or {default_bank_id: ("task_domain", {})})
        self._pool = _FakePool(self.banks)
        self.bank_profile_calls: list[str] = []
        self.recall_calls: list[tuple[str, list[str]]] = []

    def bank_profile(self, bank_id: str | None = None) -> dict:
        target = self._default_bank_id if bank_id is None else bank_id
        validate_bank_id(target)
        self.bank_profile_calls.append(target)
        if target not in self.banks:
            raise ValueError(f"No such bank: {target!r}")
        profile, cfg = self.banks[target]
        return {
            "bank_id": target,
            "profile": profile,
            "profile_config": dict(cfg),
            "effective_profile_config": effective_profile_config(profile, cfg),
        }

    def recall(self, queries, *, limit=10, metadata_filter=None, **options):
        self.recall_calls.append((self._default_bank_id, list(queries)))
        return []


class _FakeMemoryWithoutBankProfile:
    def __init__(self, banks: dict[str, tuple[str, dict]]):
        self.default_bank_id = "main"
        self._default_bank_id = "main"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 32 for _ in texts]
        self.banks = dict(banks)
        self._pool = _FakePool(self.banks)


def _get(base: str, path: str, *, token: str | None = None) -> tuple[int, dict]:
    headers = {"Authorization": f"Bearer {token}"} if token else {}
    req = urllib.request.Request(base + path, headers=headers, method="GET")
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read().decode("utf-8"))
        finally:
            e.close()


class TestServiceGetBankProfile(unittest.TestCase):
    def test_get_bank_profile_delegates_to_memory_bank_profile(self):
        mem = _FakeMemoryWithBankProfile({
            "main": ("task_domain", {"window": 14}),
            "harbour": ("staging", {"promote_to": "main"}),
        })
        # Ensure get_bank_profile uses Memory.bank_profile rather than raw _pool SQL
        mem._pool = _NoPool()
        svc = Service(mem, None)

        out_default = svc.get_bank_profile()
        self.assertEqual(out_default["bank_id"], "main")
        self.assertEqual(out_default["profile"], "task_domain")
        self.assertEqual(out_default["profile_config"], {"window": 14})
        self.assertEqual(
            out_default["effective_profile_config"],
            effective_profile_config("task_domain", {"window": 14}),
        )

        out_harbour = svc.get_bank_profile("harbour")
        self.assertEqual(out_harbour["bank_id"], "harbour")
        self.assertEqual(out_harbour["profile"], "staging")
        self.assertEqual(out_harbour["profile_config"], {"promote_to": "main"})
        self.assertFalse(out_harbour["effective_profile_config"]["recall_allowed"])
        self.assertEqual(out_harbour["effective_profile_config"]["promote_to"], "main")
        self.assertEqual(mem.bank_profile_calls, ["main", "harbour"])

    def test_get_bank_profile_fallback_without_memory_method(self):
        mem = _FakeMemoryWithoutBankProfile({
            "main": ("lived_experience", {"retention_days": 30}),
        })
        svc = Service(mem, None)

        out = svc.get_bank_profile()
        self.assertEqual(out["bank_id"], "main")
        self.assertEqual(out["profile"], "lived_experience")
        self.assertEqual(out["profile_config"], {"retention_days": 30})
        self.assertEqual(
            out["effective_profile_config"],
            effective_profile_config("lived_experience", {"retention_days": 30}),
        )

        with self.assertRaises(ApiError) as ctx:
            svc.get_bank_profile("no-such-bank")
        self.assertEqual(ctx.exception.status, 404)

    def test_get_bank_profile_validation_and_errors(self):
        mem = _FakeMemoryWithBankProfile({"main": ("task_domain", {})})
        svc = Service(mem, None)

        for bad in ("", "bad bank!"):
            with self.assertRaises(ApiError) as ctx:
                svc.get_bank_profile(bad)
            self.assertEqual(ctx.exception.status, 400)

        with self.assertRaises(ApiError) as ctx:
            svc.get_bank_profile("missing-bank")
        self.assertEqual(ctx.exception.status, 404)
        self.assertIn("missing-bank", ctx.exception.message)

    def test_enforce_lookup_recall_allowed_delegates_to_bank_profile(self):
        mem = _FakeMemoryWithBankProfile({
            "main": ("task_domain", {}),
            "stage-default": ("staging", {}),
            "domain-disabled": ("task_domain", {"recall_allowed": False}),
            "stage-override": ("staging", {"recall_allowed": True}),
        })
        # Default bank lookup never calls _bank's SQL, so _NoPool proves _enforce_lookup_recall_allowed
        # did not query SELECT_BANK directly.
        mem._pool = _NoPool()
        svc = Service(mem, None)

        res = svc.lookup({"questions": ["harbor crane"]})
        self.assertEqual(len(res["results"]), 1)
        self.assertEqual(mem.bank_profile_calls, ["main"])
        self.assertEqual(mem.recall_calls, [("main", ["harbor crane"])])

        # Restore _FakePool for _bank("stage-default") lookup, and test 403 via bank_profile
        mem._pool = _FakePool(mem.banks)
        with self.assertRaises(ApiError) as ctx1:
            svc.lookup({"bank": "stage-default", "questions": ["harbor crane"]})
        self.assertEqual(ctx1.exception.status, 403)
        self.assertIn("stage-default", ctx1.exception.message)

        with self.assertRaises(ApiError) as ctx2:
            svc.lookup({"bank": "domain-disabled", "questions": ["harbor crane"]})
        self.assertEqual(ctx2.exception.status, 403)
        self.assertIn("recall_allowed=false", ctx2.exception.message)

        res2 = svc.lookup({"bank": "stage-override", "questions": ["harbor crane"]})
        self.assertEqual(len(res2["results"]), 1)
        self.assertEqual(
            mem.bank_profile_calls,
            ["main", "stage-default", "domain-disabled", "stage-override"],
        )

    def test_http_get_banks_profile_and_auth(self):
        mem = _FakeMemoryWithBankProfile({
            "main": ("task_domain", {}),
            "harbour": ("staging", {"promote_to": "main"}),
        })
        svc = Service(mem, None)
        srv = Server(("127.0.0.1", 0), make_handler(svc, "tok-123"))
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            base = f"http://127.0.0.1:{srv.server_address[1]}"

            # Unauthenticated -> 401
            st_unauth, _ = _get(base, "/banks/profile")
            self.assertEqual(st_unauth, 401)

            # Default bank
            st_def, body_def = _get(base, "/banks/profile", token="tok-123")
            self.assertEqual(st_def, 200)
            self.assertEqual(body_def["bank_id"], "main")
            self.assertEqual(body_def["profile"], "task_domain")
            self.assertEqual(body_def["profile_config"], {})
            self.assertTrue(body_def["effective_profile_config"]["recall_allowed"])

            # Explicit ?bank=harbour
            st_h, body_h = _get(base, "/banks/profile?bank=harbour", token="tok-123")
            self.assertEqual(st_h, 200)
            self.assertEqual(body_h["bank_id"], "harbour")
            self.assertEqual(body_h["profile"], "staging")
            self.assertEqual(body_h["profile_config"], {"promote_to": "main"})
            self.assertFalse(body_h["effective_profile_config"]["recall_allowed"])

            # Empty ?bank= -> 400
            st_empty, err_empty = _get(base, "/banks/profile?bank=", token="tok-123")
            self.assertEqual(st_empty, 400)
            self.assertIn("non-empty", err_empty["error"])

            # Invalid ?bank=bad%20bank! -> 400
            st_bad, _ = _get(base, "/banks/profile?bank=bad%20bank!", token="tok-123")
            self.assertEqual(st_bad, 400)

            # Unknown ?bank=missing -> 404
            st_404, err_404 = _get(base, "/banks/profile?bank=missing", token="tok-123")
            self.assertEqual(st_404, 404)
            self.assertIn("missing", err_404["error"])
        finally:
            srv.shutdown()
            srv.server_close()


if __name__ == "__main__":
    unittest.main()
