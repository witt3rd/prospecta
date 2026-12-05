"""Automatic considered/recalled accounting on POST /lung-memory/1 recall and search (PROSPECTA-P0).

Tier 1 tests use an in-memory fake DB pool and unittest/pytest-compatible assertions so they run
offline without Postgres. Postgres-backed tests run in Tier 2 via the `fresh_db` fixture.
Invented examples only."""
from __future__ import annotations

import datetime
import json
import threading
import unittest
import urllib.error
import urllib.request
import uuid
from contextlib import contextmanager
from types import SimpleNamespace

from prospecta.service import Server, Service, make_handler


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
        if "select bank_id, profile from banks where bank_id = any" in s:
            names = params[0]
            self._all = [(b, self._state["banks"][b]) for b in names if b in self._state["banks"]]
        elif "from banks where bank_id =" in s:
            key = params["bank_id"] if isinstance(params, dict) else params[0]
            if key in self._state["banks"]:
                now = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)
                self._one = (key, 32, None, None, None, now, now, self._state["banks"][key], {})
        elif "insert into recall_feedback" in s:
            if self._state.get("fail_accounting"):
                raise RuntimeError("simulated accounting db failure")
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
            self._all = []
            for (b_id, doc_id), c in self._state["accounting"].items():
                if bank_filter is not None and b_id != bank_filter:
                    continue
                if c["harmful"] >= params["harm_min"] or (
                    c["recalled"] >= params["rec_min"]
                    and c["used"] == 0
                    and c["verification_status"] == "unverified"
                ):
                    self._all.append((
                        b_id,
                        doc_id,
                        self._state["documents"].get((b_id, doc_id), "src"),
                        c["considered"],
                        c["recalled"],
                        c["used"],
                        c["harmful"],
                        c["verification_status"],
                        c["last_feedback_at"],
                    ))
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
        elif s.startswith("select count(*) from "):
            self._one = (0,)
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
        self.default_bank_id = "main"
        self._default_bank_id = "main"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 32 for _ in texts]
        self.state = {
            "banks": {"main": "task_domain", "ops": "lived_experience"},
            "documents": {},
            "feedback": [],
            "accounting": {},
            "fail_accounting": False,
        }
        self._pool = _FakePool(self.state)
        self.recall_hits_by_bank: dict[str, list] = {}
        self.expand_items_by_bank: dict[str, list] = {}

    def recall(self, queries, *, limit=10):
        return list(self.recall_hits_by_bank.get(self._default_bank_id, []))

    def expand_and_recall(self, task: str, *, kind: str = "task"):
        return SimpleNamespace(
            error=None,
            deadline_hit=False,
            items=list(self.expand_items_by_bank.get(self._default_bank_id, [])),
        )


def _hit(doc_id: str, source: str, chunk: str, *, score: float = 0.9,
         created_on: str | None = "2025-01-15", collapsed_ids=None):
    return SimpleNamespace(
        document_id=doc_id,
        source=source,
        created_on=created_on,
        original_chunk=chunk,
        score=score,
        collapsed_ids=collapsed_ids,
    )


def _http_call(base: str, path: str, body: dict):
    req = urllib.request.Request(base + path, data=json.dumps(body).encode(), method="POST")
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, json.loads(resp.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


# ------------------------------------------------------------------ Tier 1 tests

class TestServiceRecallAccounting(unittest.TestCase):
    def test_lung_search_emits_considered_and_recalled(self):
        mem = _FakeMemory()
        doc_a = str(uuid.uuid4())
        doc_b = str(uuid.uuid4())
        doc_dropped = str(uuid.uuid4())
        mem.state["documents"][("main", doc_a)] = "harbor/crane"
        mem.state["documents"][("main", doc_b)] = "harbor/tide"
        mem.state["documents"][("main", doc_dropped)] = ""

        # doc_a has two chunks; doc_dropped has missing source so it is considered but not recalled
        mem.recall_hits_by_bank["main"] = [
            _hit(doc_a, "harbor/crane", "Crane painted orange.", score=0.95),
            _hit(doc_a, "harbor/crane", "Crane inspected May.", score=0.70),
            _hit(doc_b, "harbor/tide", "Tide table posted.", score=0.80),
            _hit(doc_dropped, "", "Missing source chunk.", score=0.60),
        ]

        svc = Service(mem, None)
        out = svc.lung_memory({"op": "search", "query": "crane", "banks": ["main"]})
        self.assertEqual(out["status"], "ok")
        self.assertEqual([r["id"] for r in out["records"]], [doc_a, doc_b])

        acct = mem.state["accounting"]
        self.assertEqual(acct[("main", doc_a)]["considered"], 1)
        self.assertEqual(acct[("main", doc_a)]["recalled"], 1)
        self.assertEqual(acct[("main", doc_b)]["considered"], 1)
        self.assertEqual(acct[("main", doc_b)]["recalled"], 1)
        self.assertEqual(acct[("main", doc_dropped)]["considered"], 1)
        self.assertEqual(acct[("main", doc_dropped)]["recalled"], 0)

        signals = [(f["document_id"], f["signal"], f["context"]) for f in mem.state["feedback"]]
        self.assertEqual(
            signals,
            [
                (doc_a, "considered", {"op": "search", "source": "lung-memory/1"}),
                (doc_b, "considered", {"op": "search", "source": "lung-memory/1"}),
                (doc_dropped, "considered", {"op": "search", "source": "lung-memory/1"}),
                (doc_a, "recalled", {"op": "search", "source": "lung-memory/1"}),
                (doc_b, "recalled", {"op": "search", "source": "lung-memory/1"}),
            ],
        )

    def test_lung_recall_emits_considered_for_collapsed_and_recalled_for_returned(self):
        mem = _FakeMemory()
        doc_kept = str(uuid.uuid4())
        doc_collapsed = str(uuid.uuid4())
        doc_ops = str(uuid.uuid4())

        mem.expand_items_by_bank["main"] = [
            _hit(doc_kept, "notes/lamp", "Harbor lamp fuel log.", collapsed_ids=(doc_collapsed,)),
        ]
        mem.expand_items_by_bank["ops"] = [
            _hit(doc_ops, "ops/shift", "Night shift buoy check."),
        ]

        svc = Service(mem, None)
        srv = Server(("127.0.0.1", 0), make_handler(svc, None))
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        base = f"http://127.0.0.1:{srv.server_address[1]}"
        try:
            st, reply = _http_call(base, "/lung-memory/1", {
                "op": "recall",
                "task": "check harbor lamps",
                "banks": ["main", "ops"],
            })
            self.assertEqual(st, 200)
            self.assertEqual(reply["status"], "ok")
            self.assertEqual([r["id"] for r in reply["records"]], [doc_kept, doc_ops])

            acct = mem.state["accounting"]
            self.assertEqual(acct[("main", doc_kept)]["considered"], 1)
            self.assertEqual(acct[("main", doc_kept)]["recalled"], 1)
            self.assertEqual(acct[("main", doc_collapsed)]["considered"], 1)
            self.assertEqual(acct[("main", doc_collapsed)]["recalled"], 0)
            self.assertEqual(acct[("ops", doc_ops)]["considered"], 1)
            self.assertEqual(acct[("ops", doc_ops)]["recalled"], 1)

            st_acc, acc_reply = _http_call(base, "/lung-memory/1", {"op": "accounting"})
            self.assertEqual(st_acc, 200)
            self.assertEqual(acc_reply["accounting"]["considered"], 3)
            self.assertEqual(acc_reply["accounting"]["recalled"], 2)
        finally:
            srv.shutdown()
            srv.server_close()

    def test_accounting_failure_never_breaks_recall_or_search(self):
        mem = _FakeMemory()
        doc_a = str(uuid.uuid4())
        mem.recall_hits_by_bank["main"] = [_hit(doc_a, "harbor/crane", "Crane painted orange.")]
        mem.state["fail_accounting"] = True

        svc = Service(mem, None)
        with self.assertLogs("prospecta.service", level="WARNING") as cm:
            out = svc.lung_memory({"op": "search", "query": "crane", "banks": ["main"]})
        self.assertEqual(out["status"], "ok")
        self.assertEqual([r["id"] for r in out["records"]], [doc_a])
        self.assertTrue(any("recall accounting" in m for m in cm.output))


# ------------------------------------------------------------------ Tier 2 Postgres test

def test_db_lung_memory_auto_emits_considered_and_recalled(fresh_db):
    from prospecta.memory import Memory
    from tests._stub_embedder import EMBED_DIM, stub_embed

    m = Memory(database_url=fresh_db, bank_id="auto-acct", embed=stub_embed)
    try:
        m.create_bank("auto-acct", embedding_dim=EMBED_DIM)
        doc_id = m.retain(
            "Orange harbor crane painted before the regatta.",
            source="notes/crane-1",
            metadata={"created_on": "2025-03-01"},
        )
        svc = Service(m, None)
        out = svc.lung_memory({
            "op": "search",
            "query": "orange harbor crane",
            "banks": ["auto-acct"],
        })
        assert out["status"] == "ok"
        assert [r["id"] for r in out["records"]] == [doc_id]

        acc = svc.lung_memory({"op": "accounting", "banks": ["auto-acct"]})
        assert acc["status"] == "ok"
        assert acc["accounting"]["considered"] >= 1
        assert acc["accounting"]["recalled"] >= 1
    finally:
        m.close()
