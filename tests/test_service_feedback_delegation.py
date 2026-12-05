"""Unit tests for Service.feedback and /lung-memory/1 feedback/accounting delegation
to Memory.record_feedback and Memory.recall_accounting.

Offline unit tests (Tier 1, no Postgres required) using unittest + in-memory fakes.
Invented examples only.
"""
from __future__ import annotations

import datetime
import sys
import types
import unittest
import uuid
from contextlib import contextmanager
from types import SimpleNamespace


def _ensure_service_importable():
    """Allow importing prospecta.service in minimal environments without optional DB deps."""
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

from prospecta.db.queries import RECALL_FEEDBACK_SIGNALS, validate_bank_id  # noqa: E402
from prospecta.service import ApiError, Service  # noqa: E402


class _BankLookupOnlyPool:
    """Pool that allows bank existence/profile lookups but forbids raw feedback or
    accounting SQL that should be handled by Memory helpers."""

    def __init__(self, banks: dict[str, tuple[str, dict]]):
        self._banks = banks

    @contextmanager
    def connection(self):
        banks = self._banks
        now = datetime.datetime(2026, 2, 1, tzinfo=datetime.timezone.utc)

        class _Cursor:
            def __init__(self):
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
                        (b, banks[b][0], dict(banks[b][1]))
                        for b in names
                        if b in banks
                    ]
                    return
                if "from banks where bank_id =" in s:
                    key = params["bank_id"] if isinstance(params, dict) else params[0]
                    if key in banks:
                        profile, cfg = banks[key]
                        self._one = (key, 4, None, None, None, now, now, profile, dict(cfg))
                    return
                raise AssertionError(
                    f"Service should delegate to Memory helper instead of SQL: {sql}"
                )

            def fetchone(self):
                return self._one

            def fetchall(self):
                return list(self._all)

        class _Conn:
            def cursor(self):
                return _Cursor()

            def commit(self):
                pass

            def rollback(self):
                pass

        yield _Conn()


class _DelegatingFeedbackMemory:
    def __init__(self):
        self._default_bank_id = "harbour-main"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 4 for _ in texts]
        self.banks: dict[str, tuple[str, dict]] = {
            "harbour-main": ("task_domain", {}),
            "harbour-ops": ("lived_experience", {}),
        }
        self.docs: set[tuple[str, str]] = set()
        self._pool = _BankLookupOnlyPool(self.banks)

        self.feedback_calls: list[dict] = []
        self.accounting_calls: list[dict] = []
        self.feedback_error: Exception | None = None
        self.accounting_error: Exception | None = None
        self.accounting_by_bank: dict[str | None, dict] = {}
        self.recall_hits_by_bank: dict[str, list] = {}
        self.expand_items_by_bank: dict[str, list] = {}

    @property
    def default_bank_id(self) -> str:
        return self._default_bank_id

    def add_doc(self, bank_id: str) -> str:
        doc_id = str(uuid.uuid4())
        self.docs.add((bank_id, doc_id))
        return doc_id

    def record_feedback(
        self,
        document_id: str,
        signal: str,
        *,
        bank_id: str | None = None,
        context: dict | None = None,
    ) -> dict:
        target_bank = self._default_bank_id if bank_id is None else bank_id
        self.feedback_calls.append({
            "document_id": document_id,
            "signal": signal,
            "bank_id": bank_id,
            "context": dict(context) if context is not None else None,
        })
        if self.feedback_error is not None:
            raise self.feedback_error
        validate_bank_id(target_bank)
        doc_uuid = str(uuid.UUID(document_id))
        if signal not in RECALL_FEEDBACK_SIGNALS:
            raise ValueError(f"invalid feedback signal {signal!r}")
        if (target_bank, doc_uuid) not in self.docs:
            raise ValueError(f"No such document {doc_uuid!r} in bank {target_bank!r}")
        return {
            "feedback_id": len(self.feedback_calls),
            "feedback_at": "2026-02-01T12:00:00+00:00",
            "bank_id": target_bank,
            "document_id": doc_uuid,
            "considered": 1 if signal == "considered" else 0,
            "recalled": 1 if signal == "recalled" else 0,
            "used": 1 if signal == "used" else 0,
            "harmful": 1 if signal == "harmful" else 0,
            "verification_status": "verified" if signal == "verified" else "unverified",
            "last_feedback_at": "2026-02-01T12:00:00+00:00",
        }

    def recall_accounting(
        self,
        bank_id: str | None = None,
        *,
        review_limit: int = 50,
        all_banks: bool = False,
    ) -> dict:
        self.accounting_calls.append({
            "bank_id": bank_id,
            "review_limit": review_limit,
            "all_banks": all_banks,
        })
        if self.accounting_error is not None:
            raise self.accounting_error
        key = None if all_banks else (bank_id or self._default_bank_id)
        if key in self.accounting_by_bank:
            return self.accounting_by_bank[key]
        return {
            "notes_tracked": 1,
            "considered": 2,
            "recalled": 1,
            "used": 1,
            "harmful": 0,
            "by_status": {"unverified": 0, "verified": 1, "harmful": 0, "superseded": 0},
            "review_candidates": [],
        }

    def recall(self, queries, *, limit=10):
        return list(self.recall_hits_by_bank.get(self._default_bank_id, []))

    def expand_and_recall(self, task: str, *, kind: str = "task"):
        return SimpleNamespace(
            error=None,
            deadline_hit=False,
            items=list(self.expand_items_by_bank.get(self._default_bank_id, [])),
        )


def _hit(doc_id: str, source: str, chunk: str, *, collapsed_ids=None):
    return SimpleNamespace(
        document_id=doc_id,
        source=source,
        created_on="2026-02-01",
        original_chunk=chunk,
        score=0.9,
        collapsed_ids=collapsed_ids,
    )


class TestServiceFeedbackDelegation(unittest.TestCase):
    def test_service_feedback_delegates_to_memory_record_feedback(self):
        mem = _DelegatingFeedbackMemory()
        doc_id = mem.add_doc("harbour-ops")
        svc = Service(mem, None)

        out = svc.feedback({
            "bank": "harbour-ops",
            "document_id": doc_id,
            "signal": "used",
            "context": {"query": "tide table"},
        })

        self.assertEqual(out["status"], "ok")
        self.assertEqual(out["accounting"]["bank_id"], "harbour-ops")
        self.assertEqual(out["accounting"]["document_id"], doc_id)
        self.assertEqual(out["accounting"]["used"], 1)
        self.assertEqual(
            mem.feedback_calls,
            [{
                "document_id": doc_id,
                "signal": "used",
                "bank_id": "harbour-ops",
                "context": {"query": "tide table"},
            }],
        )

    def test_service_feedback_maps_missing_document_to_404_and_value_error_to_400(self):
        mem = _DelegatingFeedbackMemory()
        svc = Service(mem, None)
        missing_doc = str(uuid.uuid4())

        with self.assertRaises(ApiError) as not_found:
            svc.feedback({"document_id": missing_doc, "signal": "used"})
        self.assertEqual(not_found.exception.status, 404)
        self.assertIn(missing_doc, not_found.exception.message)

        mem.feedback_error = ValueError("context must be a dict")
        with self.assertRaises(ApiError) as bad_req:
            svc.feedback({"document_id": missing_doc, "signal": "used"})
        self.assertEqual(bad_req.exception.status, 400)
        self.assertIn("context must be a dict", bad_req.exception.message)


class TestLungFeedbackAndAccountingDelegation(unittest.TestCase):
    def test_lung_record_feedback_delegates_to_memory_record_feedback(self):
        mem = _DelegatingFeedbackMemory()
        doc_id = mem.add_doc("harbour-ops")
        svc = Service(mem, None)

        out = svc.lung_memory({
            "op": "record_feedback",
            "bank": "harbour-ops",
            "document_id": doc_id,
            "signal": "verified",
            "context": {"ticket": "OPS-42"},
        })

        self.assertEqual(out["status"], "ok")
        self.assertEqual(out["accounting"]["bank_id"], "harbour-ops")
        self.assertEqual(out["accounting"]["verification_status"], "verified")
        self.assertEqual(
            mem.feedback_calls,
            [{
                "document_id": doc_id,
                "signal": "verified",
                "bank_id": "harbour-ops",
                "context": {"ticket": "OPS-42"},
            }],
        )

    def test_lung_record_feedback_maps_missing_document_to_scope_unavailable(self):
        mem = _DelegatingFeedbackMemory()
        svc = Service(mem, None)
        missing_doc = str(uuid.uuid4())

        out = svc.lung_memory({
            "op": "record_feedback",
            "bank": "harbour-main",
            "document_id": missing_doc,
            "signal": "used",
        })

        self.assertEqual(out["status"], "unavailable")
        self.assertEqual(out["reason"], "scope")
        self.assertIn(missing_doc, out["detail"])

    def test_lung_search_and_recall_emit_accounting_via_memory_record_feedback(self):
        mem = _DelegatingFeedbackMemory()
        doc_a = mem.add_doc("harbour-main")
        doc_collapsed = mem.add_doc("harbour-main")
        mem.recall_hits_by_bank["harbour-main"] = [
            _hit(doc_a, "harbor/crane", "Crane inspected."),
        ]
        mem.expand_items_by_bank["harbour-main"] = [
            _hit(doc_a, "harbor/crane", "Crane inspected.", collapsed_ids=(doc_collapsed,)),
        ]
        svc = Service(mem, None)

        search_out = svc.lung_memory({"op": "search", "query": "crane", "banks": ["harbour-main"]})
        self.assertEqual(search_out["status"], "ok")
        self.assertEqual(
            [(c["bank_id"], c["document_id"], c["signal"], c["context"]) for c in mem.feedback_calls],
            [
                ("harbour-main", doc_a, "considered", {"op": "search", "source": "lung-memory/1"}),
                ("harbour-main", doc_a, "recalled", {"op": "search", "source": "lung-memory/1"}),
            ],
        )

        mem.feedback_calls.clear()
        recall_out = svc.lung_memory({"op": "recall", "task": "check crane", "banks": ["harbour-main"]})
        self.assertEqual(recall_out["status"], "ok")
        self.assertEqual(
            [(c["bank_id"], c["document_id"], c["signal"], c["context"]) for c in mem.feedback_calls],
            [
                ("harbour-main", doc_a, "considered", {"op": "recall", "source": "lung-memory/1"}),
                ("harbour-main", doc_collapsed, "considered", {"op": "recall", "source": "lung-memory/1"}),
                ("harbour-main", doc_a, "recalled", {"op": "recall", "source": "lung-memory/1"}),
            ],
        )

    def test_lung_accounting_delegates_all_single_and_multi_bank(self):
        mem = _DelegatingFeedbackMemory()
        doc_main = str(uuid.uuid4())
        doc_ops = str(uuid.uuid4())
        mem.accounting_by_bank[None] = {
            "notes_tracked": 5,
            "considered": 10,
            "recalled": 7,
            "used": 3,
            "harmful": 1,
            "by_status": {"unverified": 2, "verified": 2, "harmful": 1, "superseded": 0},
            "review_candidates": [],
        }
        mem.accounting_by_bank["harbour-main"] = {
            "notes_tracked": 2,
            "considered": 4,
            "recalled": 3,
            "used": 1,
            "harmful": 0,
            "by_status": {"unverified": 1, "verified": 1, "harmful": 0, "superseded": 0},
            "review_candidates": [
                {
                    "bank_id": "harbour-main",
                    "document_id": doc_main,
                    "source": "harbor/a",
                    "considered": 4,
                    "recalled": 3,
                    "used": 0,
                    "harmful": 0,
                    "verification_status": "unverified",
                    "last_feedback_at": None,
                    "reasons": ["recalled_without_use"],
                },
            ],
        }
        mem.accounting_by_bank["harbour-ops"] = {
            "notes_tracked": 3,
            "considered": 6,
            "recalled": 4,
            "used": 2,
            "harmful": 1,
            "by_status": {"unverified": 1, "verified": 1, "harmful": 1, "superseded": 0},
            "review_candidates": [
                {
                    "bank_id": "harbour-ops",
                    "document_id": doc_ops,
                    "source": "ops/b",
                    "considered": 6,
                    "recalled": 4,
                    "used": 0,
                    "harmful": 1,
                    "verification_status": "harmful",
                    "last_feedback_at": None,
                    "reasons": ["harmful_feedback"],
                },
            ],
        }
        svc = Service(mem, None)

        all_out = svc.lung_memory({"op": "accounting", "limit": 15})
        self.assertEqual(all_out["status"], "ok")
        self.assertEqual(all_out["accounting"]["notes_tracked"], 5)
        self.assertEqual(
            mem.accounting_calls[-1],
            {"bank_id": None, "review_limit": 15, "all_banks": True},
        )

        one_out = svc.lung_memory({"op": "accounting", "banks": ["harbour-main"], "limit": 20})
        self.assertEqual(one_out["status"], "ok")
        self.assertEqual(one_out["accounting"]["notes_tracked"], 2)
        self.assertEqual(
            mem.accounting_calls[-1],
            {"bank_id": "harbour-main", "review_limit": 20, "all_banks": False},
        )

        multi_out = svc.lung_memory({
            "op": "accounting",
            "banks": ["harbour-main", "harbour-ops", "harbour-main"],
            "limit": 1,
        })
        self.assertEqual(multi_out["status"], "ok")
        self.assertEqual(multi_out["accounting"]["notes_tracked"], 5)
        self.assertEqual(multi_out["accounting"]["considered"], 10)
        self.assertEqual(multi_out["accounting"]["harmful"], 1)
        self.assertEqual(
            [c["document_id"] for c in multi_out["accounting"]["review_candidates"]],
            [doc_ops],
        )
        self.assertEqual(
            mem.accounting_calls[-2:],
            [
                {"bank_id": "harbour-main", "review_limit": 1, "all_banks": False},
                {"bank_id": "harbour-ops", "review_limit": 1, "all_banks": False},
            ],
        )


if __name__ == "__main__":
    unittest.main()
