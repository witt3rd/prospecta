"""Service tests for PermissionError -> 403 mapping in Service.lookup and
unified recall_allowed checking in prospecta/service.py.

Uses in-memory fakes (unittest + invented examples only, no Postgres required).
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
from types import SimpleNamespace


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

from prospecta.service import ApiError, Server, Service, make_handler  # noqa: E402


class _FakeCursor:
    def __init__(self, banks: dict[str, tuple[str, dict]]):
        self._banks = banks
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
        if "from banks where bank_id = any" in s:
            names = params[0]
            self._all = [
                (b, self._banks[b][0], self._banks[b][1])
                for b in names
                if b in self._banks
            ]
        elif "from banks where bank_id =" in s or "where bank_id = %(bank_id)s" in s:
            key = params["bank_id"] if isinstance(params, dict) else params[0]
            if key in self._banks:
                now = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)
                profile, cfg = self._banks[key]
                self._one = (key, 32, None, None, None, now, now, profile, cfg)
        else:
            raise AssertionError(f"unexpected SQL in fake cursor: {sql}")

    def fetchone(self):
        return self._one

    def fetchall(self):
        return list(self._all)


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


class _PermissionRaisingMemory:
    """Fake Memory whose bank_profile says recall_allowed=True (or unknown),
    while recall() / recall_for_task() raise PermissionError directly."""

    def __init__(
        self,
        *,
        default_bank_id: str = "main",
        recall_error: str | None = None,
        task_error: str | None = None,
    ):
        self.default_bank_id = default_bank_id
        self._default_bank_id = default_bank_id
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 32 for _ in texts]
        self._pool = _FakePool({default_bank_id: ("task_domain", {})})
        self._recall_error = recall_error
        self._task_error = task_error

    def bank_profile(self, bank_id=None):
        bid = bank_id or self._default_bank_id
        return {
            "bank_id": bid,
            "profile": "task_domain",
            "profile_config": {},
            "effective_profile_config": {"recall_allowed": True, "auto_retire": True},
        }

    def recall(self, queries, *, limit=10, metadata_filter=None, **options):
        if self._recall_error is not None:
            raise PermissionError(self._recall_error)
        return []

    def recall_for_task(self, *, title: str, ask: str, done=None, project=None, max_tokens=0, **options):
        if self._task_error is not None:
            raise PermissionError(self._task_error)
        return SimpleNamespace(
            queries=[ask],
            block="",
            searches=[],
            items=[],
            fallbacks=[],
            error=None,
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


class TestServiceRecallAllowedParity(unittest.TestCase):
    def test_lookup_questions_maps_memory_permission_error_to_403(self):
        msg = "staging bank cannot be queried for recall: inbox-stage"
        mem = _PermissionRaisingMemory(default_bank_id="inbox-stage", recall_error=msg)
        svc = Service(mem, None)

        with self.assertRaises(ApiError) as ctx:
            svc.lookup({"questions": ["harbor crane"]})
        self.assertEqual(ctx.exception.status, 403)
        self.assertEqual(ctx.exception.message, msg)

    def test_lookup_task_maps_memory_permission_error_to_403(self):
        msg = "task_domain bank cannot be queried for recall (recall_allowed=false): locked-notes"
        mem = _PermissionRaisingMemory(default_bank_id="locked-notes", task_error=msg)
        svc = Service(mem, None)

        with self.assertRaises(ApiError) as ctx:
            svc.lookup({"task": {"title": "Check lamps", "ask": "Which lamps need fuel?"}})
        self.assertEqual(ctx.exception.status, 403)
        self.assertEqual(ctx.exception.message, msg)

    def test_http_post_lookup_returns_403_on_memory_permission_error(self):
        q_msg = "staging bank cannot be queried for recall: inbox-stage"
        t_msg = "lived_experience bank cannot be queried for recall (recall_allowed=false): diary-lock"
        mem = _PermissionRaisingMemory(
            default_bank_id="main",
            recall_error=q_msg,
            task_error=t_msg,
        )
        svc = Service(mem, None)
        srv = Server(("127.0.0.1", 0), make_handler(svc, None))
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            base = f"http://127.0.0.1:{srv.server_address[1]}"
            st_q, body_q = _post(base, "/lookup", {"questions": ["harbor crane"]})
            self.assertEqual(st_q, 403)
            self.assertEqual(body_q["error"], q_msg)

            st_t, body_t = _post(
                base,
                "/lookup",
                {"task": {"title": "Check lamps", "ask": "Which lamps need fuel?"}},
            )
            self.assertEqual(st_t, 403)
            self.assertEqual(body_t["error"], t_msg)
        finally:
            srv.shutdown()
            srv.server_close()

    def test_unified_recall_allowed_error_message_matches_lookup_and_lung(self):
        # Verify _recall_allowed_error_message produces the exact expected messages
        # for both lookup ("queried") and lung-memory/1 ("attached").
        self.assertIsNone(
            Service._recall_allowed_error_message("main", "task_domain", {"recall_allowed": True})
        )
        self.assertEqual(
            Service._recall_allowed_error_message(
                "inbox", "staging", {"recall_allowed": False}, action="queried"
            ),
            "staging bank cannot be queried for recall: inbox",
        )
        self.assertEqual(
            Service._recall_allowed_error_message(
                "inbox", "staging", {"recall_allowed": False}, action="attached"
            ),
            "staging bank cannot be attached for recall: inbox",
        )
        self.assertEqual(
            Service._recall_allowed_error_message(
                "locked", "task_domain", {"recall_allowed": False}, action="queried"
            ),
            "task_domain bank cannot be queried for recall (recall_allowed=false): locked",
        )
        self.assertEqual(
            Service._recall_allowed_error_message(
                "locked", "lived_experience", {"recall_allowed": False}, action="attached"
            ),
            "lived_experience bank cannot be attached for recall (recall_allowed=false): locked",
        )


if __name__ == "__main__":
    unittest.main()
