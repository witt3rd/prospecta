"""Unit tests for shared feedback and accounting helpers in prospecta/service.py.

Verifies that HTTP endpoints (`Service.feedback`, `Service.accounting`) and
`/lung-memory/1` (`record_feedback`, `accounting`) share `_record_feedback_for_bank`
and `_read_recall_accounting` cleanly for both delegating Memory instances and
minimal `_FakeMemory` pool fallbacks.

Offline unit tests (Tier 1, no Postgres required). Invented examples only.
"""
from __future__ import annotations

import datetime
import json
import sys
import types
import unittest
import uuid
from contextlib import contextmanager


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

from prospecta.service import ApiError, Service  # noqa: E402


class _SqlFallbackMemory:
    """Minimal fake without record_feedback / recall_accounting, exercising the SQL fallback."""

    def __init__(self):
        self._default_bank_id = "harbour-main"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 4 for _ in texts]
        self.banks = {
            "harbour-main": ("task_domain", {}),
            "harbour-ops": ("lived_experience", {}),
        }
        self.documents: set[tuple[str, str]] = set()
        self.feedback: list[dict] = []
        self.accounting: dict[tuple[str, str], dict] = {}
        self.commits = 0
        self.rollbacks = 0

    @property
    def default_bank_id(self) -> str:
        return self._default_bank_id

    @property
    def _pool(self):
        mem = self
        now = datetime.datetime(2026, 2, 1, 12, 0, tzinfo=datetime.timezone.utc)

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
                    self._all = [
                        (b, mem.banks[b][0], dict(mem.banks[b][1]))
                        for b in params[0]
                        if b in mem.banks
                    ]
                elif "from banks where bank_id =" in s:
                    key = params["bank_id"] if isinstance(params, dict) else params[0]
                    if key in mem.banks:
                        profile, cfg = mem.banks[key]
                        self._one = (key, 4, None, None, None, now, now, profile, dict(cfg))
                elif "select 1 from documents where bank_id = %s and id = %s::uuid" in s:
                    bank_id, doc_id = params
                    self._one = (1,) if (bank_id, str(doc_id)) in mem.documents else None
                elif "insert into recall_feedback" in s:
                    fid = len(mem.feedback) + 1
                    mem.feedback.append({
                        "id": fid,
                        "bank_id": params["bank_id"],
                        "document_id": params["document_id"],
                        "signal": params["signal"],
                        "context": json.loads(params["context"]),
                    })
                    self._one = (fid, now)
                elif "insert into note_accounting" in s:
                    key = (params["bank_id"], params["document_id"])
                    cur = mem.accounting.get(key, {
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
                    mem.accounting[key] = cur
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
                    self._all = []
                elif "from note_accounting na" in s:
                    bank_filter = params.get("bank_id") if isinstance(params, dict) else None
                    items = [
                        c for (b_id, _), c in mem.accounting.items()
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
                    raise AssertionError(f"Unexpected SQL: {sql}")

            def fetchone(self):
                return self._one

            def fetchall(self):
                return list(self._all)

        class _Conn:
            def cursor(self):
                return _Cursor()

            def commit(self):
                mem.commits += 1

            def rollback(self):
                mem.rollbacks += 1

        class _Pool:
            @contextmanager
            def connection(self):
                yield _Conn()

        return _Pool()


class _DelegatingMemory:
    """Fake with record_feedback / recall_accounting methods."""

    def __init__(self):
        self.default_bank_id = "harbour-main"
        self.calls: list[tuple] = []
        self.accounting_error: Exception | None = None
        self.feedback_error: Exception | None = None

    def record_feedback(self, document_id, signal, *, bank_id=None, context=None):
        self.calls.append(("record_feedback", bank_id, document_id, signal, context))
        if self.feedback_error is not None:
            raise self.feedback_error
        return {
            "bank_id": bank_id or self.default_bank_id,
            "document_id": document_id,
            "considered": 0,
            "recalled": 0,
            "used": 1 if signal == "used" else 0,
            "harmful": 0,
            "verification_status": "unverified",
            "last_feedback_at": None,
        }

    def recall_accounting(self, bank_id=None, *, review_limit=50, all_banks=False):
        self.calls.append(("recall_accounting", bank_id, review_limit, all_banks))
        if self.accounting_error is not None:
            raise self.accounting_error
        return {
            "notes_tracked": 1,
            "considered": 2,
            "recalled": 1,
            "used": 1,
            "harmful": 0,
            "by_status": {"unverified": 0, "verified": 1, "harmful": 0, "superseded": 0},
            "review_candidates": [],
        }


class TestSharedFeedbackAndAccountingHelpers(unittest.TestCase):
    def test_record_feedback_helper_sql_fallback_and_missing_doc_raises_lookup_error(self):
        mem = _SqlFallbackMemory()
        doc_id = str(uuid.uuid4())
        mem.documents.add(("harbour-main", doc_id))

        res = Service._record_feedback_for_bank(
            mem,
            bank_id="harbour-main",
            document_id=doc_id,
            signal="used",
            context={"source": "unit"},
        )
        self.assertEqual(res["bank_id"], "harbour-main")
        self.assertEqual(res["used"], 1)
        self.assertEqual(mem.commits, 1)

        with self.assertRaises(LookupError):
            Service._record_feedback_for_bank(
                mem,
                bank_id="harbour-main",
                document_id=str(uuid.uuid4()),
                signal="used",
                context={},
            )
        self.assertEqual(mem.rollbacks, 1)

    def test_record_feedback_helper_delegates_and_maps_no_such_document_to_lookup_error(self):
        mem = _DelegatingMemory()
        doc_id = str(uuid.uuid4())
        res = Service._record_feedback_for_bank(
            mem,
            bank_id="harbour-ops",
            document_id=doc_id,
            signal="used",
            context={"k": "v"},
        )
        self.assertEqual(res["bank_id"], "harbour-ops")
        self.assertEqual(
            mem.calls,
            [("record_feedback", "harbour-ops", doc_id, "used", {"k": "v"})],
        )

        mem.feedback_error = ValueError(f"No such document {doc_id!r} in bank 'harbour-ops'")
        with self.assertRaises(LookupError):
            Service._record_feedback_for_bank(
                mem,
                bank_id="harbour-ops",
                document_id=doc_id,
                signal="used",
                context={},
            )

        mem.feedback_error = ValueError("context must be a dict")
        with self.assertRaises(ValueError):
            Service._record_feedback_for_bank(
                mem,
                bank_id="harbour-ops",
                document_id=doc_id,
                signal="used",
                context={},
            )

    def test_read_recall_accounting_helper_handles_all_single_multi_and_rollback(self):
        mem = _SqlFallbackMemory()
        doc_a = str(uuid.uuid4())
        doc_b = str(uuid.uuid4())
        mem.documents.add(("harbour-main", doc_a))
        mem.documents.add(("harbour-ops", doc_b))
        Service._record_feedback_for_bank(
            mem, bank_id="harbour-main", document_id=doc_a, signal="used", context={}
        )
        Service._record_feedback_for_bank(
            mem, bank_id="harbour-ops", document_id=doc_b, signal="harmful", context={}
        )

        all_summary = Service._read_recall_accounting(mem, banks=None, limit=10)
        self.assertEqual(all_summary["notes_tracked"], 2)
        self.assertEqual(all_summary["used"], 1)
        self.assertEqual(all_summary["harmful"], 1)

        one_summary = Service._read_recall_accounting(mem, banks=["harbour-main"], limit=10)
        self.assertEqual(one_summary["notes_tracked"], 1)
        self.assertEqual(one_summary["used"], 1)
        self.assertEqual(one_summary["harmful"], 0)

        merged_summary = Service._read_recall_accounting(
            mem, banks=["harbour-main", "harbour-ops", "harbour-main"], limit=10
        )
        self.assertEqual(merged_summary["notes_tracked"], 2)
        self.assertEqual(merged_summary["used"], 1)
        self.assertEqual(merged_summary["harmful"], 1)
        self.assertEqual(mem.rollbacks, 3)

    def test_http_and_lung_surface_value_errors_consistently_via_shared_helpers(self):
        mem = _DelegatingMemory()
        svc = Service(mem, None)

        mem.accounting_error = ValueError("bad review_limit")
        with self.assertRaises(ApiError) as api_err:
            svc.accounting(limit=10)
        self.assertEqual(api_err.exception.status, 400)
        self.assertIn("bad review_limit", api_err.exception.message)

        lung_out = svc.lung_memory({"op": "accounting", "limit": 10})
        self.assertEqual(lung_out["status"], "unavailable")
        self.assertEqual(lung_out["reason"], "malformed")
        self.assertIn("bad review_limit", lung_out["detail"])


if __name__ == "__main__":
    unittest.main()
