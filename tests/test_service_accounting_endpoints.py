"""Service HTTP tests for POST /feedback and GET /accounting.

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
import uuid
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

from prospecta.service import Server, Service, make_handler  # noqa: E402


class _FakeAccountingCursor:
    def __init__(self, state: dict):
        self._state = state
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
            if key in self._state["banks"]:
                now = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)
                self._one = (key, 32, None, None, None, now, now, self._state["banks"][key], {})
        elif "select 1 from documents where bank_id = %s and id = %s::uuid" in s:
            bank_id, doc_id = params
            ok = (bank_id, str(doc_id)) in self._state["documents"]
            self._one = (1,) if ok else None
        elif "insert into recall_feedback" in s:
            fid = len(self._state["feedback"]) + 1
            now = datetime.datetime(2026, 2, 1, 12, 0, 0, tzinfo=datetime.timezone.utc)
            self._state["feedback"].append({
                "id": fid,
                "bank_id": params["bank_id"],
                "document_id": params["document_id"],
                "signal": params["signal"],
                "context": json.loads(params["context"]),
                "created_at": now,
            })
            self._one = (fid, now)
        elif "insert into note_accounting" in s:
            key = (params["bank_id"], params["document_id"])
            now = datetime.datetime(2026, 2, 1, 12, 0, 0, tzinfo=datetime.timezone.utc)
            cur = self._state["accounting"].get(key, {
                "considered": 0,
                "recalled": 0,
                "used": 0,
                "harmful": 0,
                "verification_status": "unverified",
            })
            cur["considered"] += params["d_considered"]
            cur["recalled"] += params["d_recalled"]
            cur["used"] += params["d_used"]
            cur["harmful"] += params["d_harmful"]
            if params["next_status"] is not None:
                cur["verification_status"] = params["next_status"]
            cur["last_feedback_at"] = now
            self._state["accounting"][key] = cur
            self._one = (
                params["bank_id"],
                params["document_id"],
                cur["considered"],
                cur["recalled"],
                cur["used"],
                cur["harmful"],
                cur["verification_status"],
                cur["last_feedback_at"],
            )
        elif "from note_accounting na join documents d" in s:
            bank_filter = params.get("bank_id") if isinstance(params, dict) else None
            harm_min = params["harm_min"]
            rec_min = params["rec_min"]
            limit = params["limit"]
            rows = []
            for (b_id, doc_id), c in self._state["accounting"].items():
                if bank_filter is not None and b_id != bank_filter:
                    continue
                if (
                    c["harmful"] >= harm_min
                    or c["verification_status"] == "harmful"
                    or (
                        c["recalled"] >= rec_min
                        and c["used"] == 0
                        and c["verification_status"] == "unverified"
                    )
                ):
                    rows.append((
                        b_id,
                        doc_id,
                        self._state["documents"][(b_id, doc_id)],
                        c["considered"],
                        c["recalled"],
                        c["used"],
                        c["harmful"],
                        c["verification_status"],
                        c["last_feedback_at"],
                    ))
            rows.sort(key=lambda r: (-r[6], -r[4], r[0], r[1]))
            self._all = rows[:limit]
        elif "from note_accounting na" in s:
            bank_filter = params.get("bank_id") if isinstance(params, dict) else None
            items = [
                c for (b_id, _), c in self._state["accounting"].items()
                if bank_filter is None or b_id == bank_filter
            ]
            self._one = (
                len(items),
                sum(x["considered"] for x in items),
                sum(x["recalled"] for x in items),
                sum(x["used"] for x in items),
                sum(x["harmful"] for x in items),
                sum(1 for x in items if x["verification_status"] == "unverified"),
                sum(1 for x in items if x["verification_status"] == "verified"),
                sum(1 for x in items if x["verification_status"] == "harmful"),
                sum(1 for x in items if x["verification_status"] == "superseded"),
            )
        else:
            raise AssertionError(f"unexpected SQL in fake accounting cursor: {sql}")

    def fetchone(self):
        return self._one

    def fetchall(self):
        return list(self._all)


class _FakeConn:
    def __init__(self, state: dict):
        self._state = state
        self.commits = 0
        self.rollbacks = 0

    def cursor(self):
        return _FakeAccountingCursor(self._state)

    def commit(self):
        self.commits += 1

    def rollback(self):
        self.rollbacks += 1


class _FakePool:
    def __init__(self, state: dict):
        self._state = state

    @contextmanager
    def connection(self):
        yield _FakeConn(self._state)


class _FakeMemory:
    def __init__(self):
        self._default_bank_id = "main"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 32 for _ in texts]
        self.state = {
            "banks": {"main": "task_domain", "ops": "lived_experience"},
            "documents": {},
            "feedback": [],
            "accounting": {},
        }
        self._pool = _FakePool(self.state)

    @property
    def default_bank_id(self) -> str:
        return self._default_bank_id

    def add_doc(self, bank_id: str, source: str) -> str:
        doc_id = str(uuid.uuid4())
        self.state["documents"][(bank_id, doc_id)] = source
        return doc_id


def _http_call(base: str, method: str, path: str, body: dict | None = None, *, token: str | None = None):
    data = None if body is None else json.dumps(body).encode("utf-8")
    headers = {"Content-Type": "application/json"} if body is not None else {}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(base + path, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read().decode("utf-8"))
        finally:
            e.close()


class TestServiceAccountingEndpoints(unittest.TestCase):
    def setUp(self):
        self.mem = _FakeMemory()
        self.doc_harm = self.mem.add_doc("main", "harbor/crane-1")
        self.doc_stale = self.mem.add_doc("main", "harbor/tide-2")
        self.doc_good = self.mem.add_doc("ops", "ops/lamp-3")
        self.svc = Service(self.mem, None)
        self.srv = Server(("127.0.0.1", 0), make_handler(self.svc, None))
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.base = f"http://127.0.0.1:{self.srv.server_address[1]}"

    def tearDown(self):
        self.srv.shutdown()
        self.srv.server_close()

    def test_post_feedback_and_get_accounting_roundtrip(self):
        # Record feedback on default bank (omitting `bank` defaults to `main`)
        for sig in ("considered", "recalled", "harmful"):
            st, r = _http_call(self.base, "POST", "/feedback", {
                "document_id": self.doc_harm,
                "signal": sig,
                "context": {"source": "http-test"},
            })
            self.assertEqual(st, 200)
            self.assertEqual(r["status"], "ok")

        self.assertEqual(r["accounting"]["bank_id"], "main")
        self.assertEqual(r["accounting"]["considered"], 1)
        self.assertEqual(r["accounting"]["recalled"], 1)
        self.assertEqual(r["accounting"]["harmful"], 1)
        self.assertEqual(r["accounting"]["verification_status"], "harmful")

        for _ in range(3):
            st, _ = _http_call(self.base, "POST", "/feedback", {
                "bank": "main",
                "document_id": self.doc_stale,
                "signal": "recalled",
            })
            self.assertEqual(st, 200)

        for sig in ("recalled", "used", "verified"):
            st, _ = _http_call(self.base, "POST", "/feedback", {
                "bank": "ops",
                "document_id": self.doc_good,
                "signal": sig,
            })
            self.assertEqual(st, 200)

        self.assertEqual(len(self.mem.state["feedback"]), 9)

        # GET /accounting (all banks)
        st, acc = _http_call(self.base, "GET", "/accounting")
        self.assertEqual(st, 200)
        self.assertEqual(acc["status"], "ok")
        a = acc["accounting"]
        self.assertEqual(a["notes_tracked"], 3)
        self.assertEqual(a["considered"], 1)
        self.assertEqual(a["recalled"], 5)
        self.assertEqual(a["used"], 1)
        self.assertEqual(a["harmful"], 1)
        self.assertEqual(a["by_status"], {"unverified": 1, "verified": 1, "harmful": 1, "superseded": 0})
        cands = {c["document_id"]: c for c in a["review_candidates"]}
        self.assertEqual(set(cands), {self.doc_harm, self.doc_stale})
        self.assertEqual(cands[self.doc_harm]["reasons"], ["harmful_feedback"])
        self.assertEqual(cands[self.doc_stale]["reasons"], ["recalled_without_use"])

        # GET /accounting?limit=1 caps review_candidates
        st, acc_lim = _http_call(self.base, "GET", "/accounting?limit=1")
        self.assertEqual(st, 200)
        self.assertEqual(len(acc_lim["accounting"]["review_candidates"]), 1)
        self.assertEqual(acc_lim["accounting"]["review_candidates"][0]["document_id"], self.doc_harm)

        # GET /accounting?bank=ops scopes to ops
        st, acc_ops = _http_call(self.base, "GET", "/accounting?bank=ops")
        self.assertEqual(st, 200)
        self.assertEqual(acc_ops["accounting"]["notes_tracked"], 1)
        self.assertEqual(acc_ops["accounting"]["review_candidates"], [])

    def test_post_feedback_validation_and_not_found(self):
        # Missing/invalid document_id -> 400
        st, err = _http_call(self.base, "POST", "/feedback", {"signal": "used"})
        self.assertEqual(st, 400)
        self.assertIn("document_id", err["error"])

        st, err = _http_call(self.base, "POST", "/feedback", {
            "document_id": "not-a-uuid", "signal": "used",
        })
        self.assertEqual(st, 400)
        self.assertIn("invalid document_id", err["error"])

        # Invalid signal -> 400
        st, err = _http_call(self.base, "POST", "/feedback", {
            "document_id": self.doc_harm, "signal": "bogus",
        })
        self.assertEqual(st, 400)
        self.assertIn("invalid signal", err["error"])

        # Invalid context -> 400
        st, err = _http_call(self.base, "POST", "/feedback", {
            "document_id": self.doc_harm, "signal": "used", "context": ["bad"],
        })
        self.assertEqual(st, 400)
        self.assertIn("context", err["error"])

        # Invalid bank id -> 400
        st, err = _http_call(self.base, "POST", "/feedback", {
            "bank": "bad bank!", "document_id": self.doc_harm, "signal": "used",
        })
        self.assertEqual(st, 400)

        # Unknown bank -> 404
        st, err = _http_call(self.base, "POST", "/feedback", {
            "bank": "missing", "document_id": self.doc_harm, "signal": "used",
        })
        self.assertEqual(st, 404)
        self.assertIn("no such bank", err["error"])

        # Unknown document -> 404
        st, err = _http_call(self.base, "POST", "/feedback", {
            "bank": "main", "document_id": str(uuid.uuid4()), "signal": "used",
        })
        self.assertEqual(st, 404)
        self.assertIn("no such document", err["error"])

    def test_get_accounting_validation_and_not_found(self):
        # Unknown bank -> 404
        st, err = _http_call(self.base, "GET", "/accounting?bank=missing")
        self.assertEqual(st, 404)
        self.assertIn("no such bank", err["error"])

        # Invalid bank id -> 400
        st, err = _http_call(self.base, "GET", "/accounting?bank=bad%20bank!")
        self.assertEqual(st, 400)

        # Invalid limit -> 400
        for q in ("limit=0", "limit=501", "limit=abc"):
            st, err = _http_call(self.base, "GET", f"/accounting?{q}")
            self.assertEqual(st, 400)
            self.assertIn("limit", err["error"])

    def test_auth_token_enforced(self):
        srv = Server(("127.0.0.1", 0), make_handler(self.svc, "secret-tok"))
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        base = f"http://127.0.0.1:{srv.server_address[1]}"
        try:
            st, _ = _http_call(base, "GET", "/accounting")
            self.assertEqual(st, 401)
            st, _ = _http_call(base, "POST", "/feedback", {
                "document_id": self.doc_harm, "signal": "used",
            })
            self.assertEqual(st, 401)
            st, acc = _http_call(base, "GET", "/accounting", token="secret-tok")
            self.assertEqual(st, 200)
            self.assertEqual(acc["status"], "ok")
        finally:
            srv.shutdown()
            srv.server_close()


if __name__ == "__main__":
    unittest.main()
