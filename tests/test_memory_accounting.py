"""Unit tests for Memory.record_feedback and Memory.recall_accounting.

Offline unit tests (Tier 1, no Postgres required) using unittest + in-memory
fakes to verify:
  1. `Memory.record_feedback` validates `document_id`, `signal`, `bank_id`,
     and `context`, checks document existence (raising ValueError and rolling
     back when missing), calls `record_recall_feedback`, commits, and returns
     the updated accounting dict.
  2. `Memory.recall_accounting` validates `review_limit` and `bank_id` /
     `all_banks`, calls `recall_accounting_summary`, rolls back the read
     transaction, and returns the summary dict.

Invented examples only.
"""
from __future__ import annotations

import datetime
import inspect
import json
import sys
import types
import unittest
import uuid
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

from prospecta.memory import Memory  # noqa: E402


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
        if "select 1 from documents where bank_id = %s and id = %s::uuid" in s:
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
        self.conns: list[_FakeConn] = []

    @contextmanager
    def connection(self):
        conn = _FakeConn(self._state)
        self.conns.append(conn)
        yield conn


def _make_stub_memory(default_bank_id: str = "harbour-notes") -> tuple[Memory, dict, _FakePool]:
    state = {
        "documents": {},
        "feedback": [],
        "accounting": {},
    }
    pool = _FakePool(state)
    mem = Memory.__new__(Memory)
    mem._pool = pool
    mem._default_bank_id = default_bank_id
    return mem, state, pool


class MemoryAccountingTests(unittest.TestCase):
    def test_method_signatures(self):
        rf_sig = inspect.signature(Memory.record_feedback)
        self.assertIn("document_id", rf_sig.parameters)
        self.assertIn("signal", rf_sig.parameters)
        self.assertEqual(rf_sig.parameters["bank_id"].kind, inspect.Parameter.KEYWORD_ONLY)
        self.assertIsNone(rf_sig.parameters["bank_id"].default)
        self.assertEqual(rf_sig.parameters["context"].kind, inspect.Parameter.KEYWORD_ONLY)
        self.assertIsNone(rf_sig.parameters["context"].default)

        ra_sig = inspect.signature(Memory.recall_accounting)
        self.assertIn("bank_id", ra_sig.parameters)
        self.assertIsNone(ra_sig.parameters["bank_id"].default)
        self.assertEqual(ra_sig.parameters["review_limit"].kind, inspect.Parameter.KEYWORD_ONLY)
        self.assertEqual(ra_sig.parameters["review_limit"].default, 50)
        self.assertEqual(ra_sig.parameters["all_banks"].kind, inspect.Parameter.KEYWORD_ONLY)
        self.assertIs(ra_sig.parameters["all_banks"].default, False)

    def test_record_feedback_and_recall_accounting_roundtrip(self):
        mem, state, pool = _make_stub_memory("harbour-notes")
        doc_used = str(uuid.uuid4())
        doc_harm = str(uuid.uuid4())
        doc_other_bank = str(uuid.uuid4())
        state["documents"] = {
            ("harbour-notes", doc_used): "lanterns.md",
            ("harbour-notes", doc_harm): "tide-table.md",
            ("ops-log", doc_other_bank): "watch-shift.md",
        }

        acc1 = mem.record_feedback(doc_used, "recalled", context={"query": "lanterns"})
        self.assertEqual(acc1["bank_id"], "harbour-notes")
        self.assertEqual(acc1["document_id"], doc_used)
        self.assertEqual(acc1["recalled"], 1)
        self.assertEqual(acc1["verification_status"], "unverified")
        self.assertEqual(pool.conns[-1].commits, 1)
        self.assertEqual(pool.conns[-1].rollbacks, 0)

        acc2 = mem.record_feedback(doc_used, "used")
        self.assertEqual(acc2["recalled"], 1)
        self.assertEqual(acc2["used"], 1)

        acc3 = mem.record_feedback(doc_harm, "harmful", context={"reason": "outdated"})
        self.assertEqual(acc3["harmful"], 1)
        self.assertEqual(acc3["verification_status"], "harmful")

        acc_other = mem.record_feedback(
            uuid.UUID(doc_other_bank), "verified", bank_id="ops-log"
        )
        self.assertEqual(acc_other["bank_id"], "ops-log")
        self.assertEqual(acc_other["verification_status"], "verified")

        # Default bank summary excludes ops-log
        default_summary = mem.recall_accounting()
        self.assertEqual(pool.conns[-1].rollbacks, 1)
        self.assertEqual(pool.conns[-1].commits, 0)
        self.assertEqual(default_summary["notes_tracked"], 2)
        self.assertEqual(default_summary["recalled"], 1)
        self.assertEqual(default_summary["used"], 1)
        self.assertEqual(default_summary["harmful"], 1)
        self.assertEqual(default_summary["by_status"]["harmful"], 1)
        self.assertEqual(default_summary["by_status"]["verified"], 0)
        self.assertEqual(len(default_summary["review_candidates"]), 1)
        self.assertEqual(default_summary["review_candidates"][0]["document_id"], doc_harm)
        self.assertEqual(
            default_summary["review_candidates"][0]["reasons"],
            ["harmful_feedback"],
        )

        # Explicit bank_id summary
        ops_summary = mem.recall_accounting("ops-log")
        self.assertEqual(ops_summary["notes_tracked"], 1)
        self.assertEqual(ops_summary["by_status"]["verified"], 1)
        self.assertEqual(ops_summary["review_candidates"], [])

        # Cross-bank summary with all_banks=True
        all_summary = mem.recall_accounting(all_banks=True, review_limit=10)
        self.assertEqual(all_summary["notes_tracked"], 3)
        self.assertEqual(all_summary["by_status"]["verified"], 1)
        self.assertEqual(all_summary["by_status"]["harmful"], 1)
        self.assertEqual(len(all_summary["review_candidates"]), 1)

    def test_record_feedback_validation_and_missing_document(self):
        mem, state, pool = _make_stub_memory("harbour-notes")
        known_doc = str(uuid.uuid4())
        state["documents"] = {("harbour-notes", known_doc): "lanterns.md"}

        with self.assertRaises(ValueError):
            mem.record_feedback("not-a-uuid", "used")
        with self.assertRaises(ValueError):
            mem.record_feedback("", "used")
        with self.assertRaises(ValueError):
            mem.record_feedback(known_doc, "bogus")
        with self.assertRaises(ValueError):
            mem.record_feedback(known_doc, "used", context=["not", "a", "dict"])  # type: ignore[arg-type]
        with self.assertRaises(ValueError):
            mem.record_feedback(known_doc, "used", bank_id="bad bank!")

        # Unknown document in bank -> ValueError + rollback, no commit
        missing_doc = str(uuid.uuid4())
        with self.assertRaises(ValueError):
            mem.record_feedback(missing_doc, "used")
        self.assertEqual(pool.conns[-1].rollbacks, 1)
        self.assertEqual(pool.conns[-1].commits, 0)
        self.assertEqual(state["feedback"], [])

    def test_recall_accounting_validation(self):
        mem, _, _ = _make_stub_memory("harbour-notes")

        with self.assertRaises(ValueError):
            mem.recall_accounting(review_limit=0)
        with self.assertRaises(ValueError):
            mem.recall_accounting(review_limit=501)
        with self.assertRaises(ValueError):
            mem.recall_accounting(review_limit=True)
        with self.assertRaises(ValueError):
            mem.recall_accounting("harbour-notes", all_banks=True)
        with self.assertRaises(ValueError):
            mem.recall_accounting("bad bank!")


if __name__ == "__main__":
    unittest.main()
