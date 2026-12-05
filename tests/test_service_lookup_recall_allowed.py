"""Service tests for effective_profile_config recall_allowed on POST /lookup.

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


class _FakeMemory:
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
        self.recall_calls: list[tuple[str, list[str], dict]] = []
        self.task_calls: list[tuple[str, dict]] = []

    def recall(self, queries, *, limit=10, metadata_filter=None, **options):
        self.recall_calls.append((self._default_bank_id, list(queries), dict(options)))
        return [
            SimpleNamespace(
                document_id="doc-1",
                source="notes/harbor",
                original_chunk="Harbor crane active note.",
                score=0.9,
                created_on="2026-01-10",
                match_kind="hybrid",
                exact_snippet=None,
                relevance_score=0.9,
                metadata={"kind": "note", "record_id": "rec-1", "revision": 1},
            )
        ]

    def recall_for_task(self, *, title: str, ask: str, done=None, project=None, max_tokens=0, **options):
        self.task_calls.append((self._default_bank_id, dict(options)))
        return SimpleNamespace(
            queries=[ask],
            block="1. Harbor crane context.",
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


class TestServiceLookupRecallAllowed(unittest.TestCase):
    def test_lookup_questions_enforces_effective_recall_allowed(self):
        mem = _FakeMemory({
            "main": ("task_domain", {}),
            "domain-disabled": ("task_domain", {"recall_allowed": False}),
            "exp-disabled": ("lived_experience", {"recall_allowed": False}),
            "stage-default": ("staging", {}),
            "stage-override": ("staging", {"recall_allowed": True}),
        })
        svc = Service(mem, None)

        for bank, expected_fragment in (
            ("stage-default", "staging bank cannot be queried for recall"),
            ("domain-disabled", "recall_allowed=false"),
            ("exp-disabled", "recall_allowed=false"),
        ):
            with self.assertRaises(ApiError) as ctx:
                svc.lookup({"bank": bank, "questions": ["harbor crane"]})
            self.assertEqual(ctx.exception.status, 403)
            self.assertIn(bank, ctx.exception.message)
            self.assertIn(expected_fragment, ctx.exception.message)

        self.assertEqual(mem.recall_calls, [])

        # Allowed banks: default task_domain and staging with recall_allowed=True override
        res_main = svc.lookup({"questions": ["harbor crane"]})
        self.assertEqual(len(res_main["results"][0]["results"]), 1)
        res_stage = svc.lookup({"bank": "stage-override", "questions": ["harbor crane"]})
        self.assertEqual(len(res_stage["results"][0]["results"]), 1)
        self.assertEqual([c[0] for c in mem.recall_calls], ["main", "stage-override"])

    def test_lookup_task_enforces_effective_recall_allowed(self):
        mem = _FakeMemory({
            "main": ("task_domain", {}),
            "stage-default": ("staging", {}),
            "domain-disabled": ("task_domain", {"recall_allowed": False}),
            "stage-override": ("staging", {"recall_allowed": True}),
        })
        svc = Service(mem, None)
        task = {"title": "Check lamps", "ask": "Which lamps need fuel?"}

        for bank in ("stage-default", "domain-disabled"):
            with self.assertRaises(ApiError) as ctx:
                svc.lookup({"bank": bank, "task": task})
            self.assertEqual(ctx.exception.status, 403)
            self.assertIn(bank, ctx.exception.message)

        self.assertEqual(mem.task_calls, [])

        out = svc.lookup({"bank": "stage-override", "task": task})
        self.assertIn("task", out)
        self.assertEqual([c[0] for c in mem.task_calls], ["stage-override"])

    def test_default_bank_when_omitted_is_also_enforced(self):
        mem = _FakeMemory({"inbox-staging": ("staging", {})}, default_bank_id="inbox-staging")
        svc = Service(mem, None)

        with self.assertRaises(ApiError) as ctx:
            svc.lookup({"questions": ["harbor crane"]})
        self.assertEqual(ctx.exception.status, 403)
        self.assertIn("inbox-staging", ctx.exception.message)
        self.assertEqual(mem.recall_calls, [])

    def test_http_post_lookup_returns_403_for_disallowed_and_200_for_allowed(self):
        mem = _FakeMemory({
            "main": ("task_domain", {}),
            "stage-default": ("staging", {}),
            "domain-disabled": ("task_domain", {"recall_allowed": False}),
            "stage-override": ("staging", {"recall_allowed": True}),
        })
        svc = Service(mem, None)
        srv = Server(("127.0.0.1", 0), make_handler(svc, None))
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            base = f"http://127.0.0.1:{srv.server_address[1]}"

            st_stage, err_stage = _post(base, "/lookup", {"bank": "stage-default", "questions": ["crane"]})
            self.assertEqual(st_stage, 403)
            self.assertIn("stage-default", err_stage["error"])

            st_task, err_task = _post(
                base,
                "/lookup",
                {"bank": "domain-disabled", "task": {"title": "Lamps", "ask": "Check lamps"}},
            )
            self.assertEqual(st_task, 403)
            self.assertIn("domain-disabled", err_task["error"])

            st_ok, body_ok = _post(base, "/lookup", {"bank": "stage-override", "questions": ["crane"]})
            self.assertEqual(st_ok, 200)
            self.assertEqual(len(body_ok["results"][0]["results"]), 1)
        finally:
            srv.shutdown()
            srv.server_close()


if __name__ == "__main__":
    unittest.main()
