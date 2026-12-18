"""Unit tests for Memory.dream(...) in prospecta/memory.py.

Offline unit tests (Tier 1, no Postgres required) using unittest + in-memory
fakes to verify:
  1. `Memory.dream` signature, defaults (`dry_run=True`, `bank_id=None`,
     `target_bank_id=None`, `cosine_threshold=0.90`, `jaccard_threshold=0.85`,
     `promote_used_min=1`, `limit=500`, `include_superseded=False`,
     `include_harmful=True`, `as_of_date=None`).
  2. Dry-run default rolls back the transaction and does not mutate state,
     while `dry_run=False` commits applied proposals and preserves provenance.
  3. Promotion receives the same connection as the source and never retargets
     the Memory instance. PostgreSQL rollback and origin metadata are covered
     by test_dream_transaction.py. Missing `_embed` must roll back.
  4. Parameter validation (`bank_id`, `target_bank_id`, `dry_run`,
     `include_superseded`, `include_harmful`, `cosine_threshold`,
     `jaccard_threshold`, `promote_used_min`, `limit`, `as_of_date`) and
     `as_of_date` forwarding (ISO string, `date`, `datetime`) for windowed
     dreaming passes.

Invented examples only.
"""
from __future__ import annotations

import datetime
import inspect
import sys
import types
import unittest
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

from prospecta.dream import DreamReport  # noqa: E402
from prospecta.memory import Memory  # noqa: E402
from tests.test_dream import _FakeDreamCursor, _sample_state  # noqa: E402


class _TrackedDreamConn:
    def __init__(self, state: dict):
        self._state = state
        self.commits = 0
        self.rollbacks = 0

    def cursor(self):
        return _FakeDreamCursor(self._state)

    def commit(self):
        self.commits += 1

    def rollback(self):
        self.rollbacks += 1


class _FakePool:
    def __init__(self, state: dict):
        self._state = state
        self.conns: list[_TrackedDreamConn] = []

    @contextmanager
    def connection(self):
        conn = _TrackedDreamConn(self._state)
        self.conns.append(conn)
        yield conn


class _TestableMemory(Memory):
    def __init__(self, state: dict, default_bank_id: str = "harbour-notes", *, with_embed: bool = True):
        self._pool = _FakePool(state)
        self._default_bank_id = default_bank_id
        self._shadow_bank_id = "shadow-harbour"
        self._shadow_embed = lambda texts: [[0.0, 1.0] for _ in texts]
        self._embed = (lambda texts: [[1.0, 0.0] for _ in texts]) if with_embed else None


def _make_stub_memory(default_bank_id='harbour-notes', *, with_embed=True):
    """Shared CLI fixture; use the same transaction-tracking pool as the API tests."""
    state = _sample_state()
    mem = _TestableMemory(state, default_bank_id, with_embed=with_embed)
    return mem, state, mem._pool, []


class TestMemoryDream(unittest.TestCase):
    def test_signature_and_defaults(self):
        sig = inspect.signature(Memory.dream)
        params = sig.parameters
        self.assertIn("bank_id", params)
        self.assertIsNone(params["bank_id"].default)

        expected_kw = {
            "target_bank_id": None,
            "dry_run": True,
            "cosine_threshold": 0.90,
            "jaccard_threshold": 0.85,
            "promote_used_min": 1,
            "limit": 500,
            "include_superseded": False,
            "include_harmful": True,
            "as_of_date": None,
        }
        for name, default in expected_kw.items():
            self.assertIn(name, params)
            self.assertEqual(params[name].kind, inspect.Parameter.KEYWORD_ONLY)
            self.assertEqual(params[name].default, default)

    def test_dry_run_default_rolls_back_and_returns_dream_report(self):
        state = _sample_state()
        mem = _TestableMemory(state, default_bank_id="harbour-notes")

        report = mem.dream()
        self.assertIsInstance(report, DreamReport)
        self.assertTrue(report.dry_run)
        self.assertEqual(report.bank_id, "harbour-notes")
        self.assertEqual(report.notes_scanned, 4)
        self.assertEqual(report.clusters_found, 1)
        self.assertTrue(all(not p.applied for p in report.proposals))
        self.assertEqual(state["feedback"], [])
        self.assertEqual(mem._pool.conns[-1].rollbacks, 1)
        self.assertEqual(mem._pool.conns[-1].commits, 0)

    def test_apply_staging_promotion_commits_and_isolates_target_memory(self):
        state = _sample_state()
        mem = _TestableMemory(state, default_bank_id="harbour-notes")

        from unittest.mock import patch
        with patch('prospecta._retain.promote', return_value='promoted-0001') as promote:
            report = mem.dream("inbox-staging", dry_run=False)
        self.assertFalse(report.dry_run)
        self.assertEqual(report.bank_id, "inbox-staging")
        self.assertEqual(report.target_bank_id, "harbour-notes")
        self.assertEqual(len(report.proposals), 1)
        p = report.proposals[0]
        self.assertEqual(p.kind, "promote_from_staging")
        self.assertTrue(p.applied)
        self.assertEqual(p.provenance["promoted_document_id"], "promoted-0001")

        # Transaction committed, not rolled back.
        self.assertEqual(mem._pool.conns[-1].commits, 1)
        self.assertEqual(mem._pool.conns[-1].rollbacks, 0)

        promote.assert_called_once()
        owner, conn, note, target, _ = promote.call_args.args
        self.assertIs(owner, mem)
        self.assertEqual(mem._pool.conns, [conn])
        self.assertEqual(target, 'harbour-notes')
        self.assertEqual(note.source, 'staging/verified-tip.md')
        self.assertEqual(note.tags, ['relay', 'verified'])
        self.assertEqual(note.bank_id, 'inbox-staging')
        self.assertEqual(note.document_id, '66666666-6666-6666-6666-666666666666')

        # Original Memory instance was not mutated.
        self.assertEqual(mem._default_bank_id, "harbour-notes")
        self.assertEqual(mem._shadow_bank_id, "shadow-harbour")
        self.assertIsNotNone(mem._shadow_embed)

    def test_apply_staging_without_embed_raises_and_rolls_back(self):
        state = _sample_state()
        mem = _TestableMemory(state, default_bank_id="inbox-staging", with_embed=False)

        with self.assertRaises(RuntimeError):
            mem.dream(dry_run=False)
        self.assertEqual(mem._pool.conns[-1].rollbacks, 1)
        self.assertEqual(mem._pool.conns[-1].commits, 0)

    def test_as_of_date_window_filtering_and_date_types(self):
        state = _sample_state()
        state["banks"]["harbour-notes"]["profile_config"] = {"window": 7}
        for doc in state["documents"]:
            if doc["bank_id"] == "harbour-notes":
                doc["metadata"] = {"created_on": "2026-04-02"}
        mem = _TestableMemory(state, default_bank_id="harbour-notes")

        # With as_of_date far in the future, all 4 notes fall outside the 7-day window.
        rep_str = mem.dream(as_of_date="2026-06-01")
        self.assertEqual(rep_str.clusters_found, 0)
        self.assertEqual(rep_str.proposals, [])

        # With as_of_date=date(2026, 4, 6), all 4 notes are within 7 days.
        rep_date = mem.dream(as_of_date=datetime.date(2026, 4, 6))
        self.assertEqual(rep_date.clusters_found, 1)
        self.assertEqual(len(rep_date.proposals), 3)

        # datetime is also accepted and coerced to date.
        rep_dt = mem.dream(as_of_date=datetime.datetime(2026, 4, 6, 15, 30))
        self.assertEqual(rep_dt.clusters_found, 1)

    def test_promote_used_min_forwarding(self):
        state = _sample_state()
        mem = _TestableMemory(state, default_bank_id="inbox-staging")
        key = ("inbox-staging", "66666666-6666-6666-6666-666666666666")
        state["accounting"][key]["verification_status"] = "unverified"
        rep_low = mem.dream(promote_used_min=2)
        self.assertEqual(len(rep_low.proposals), 1)
        rep_high = mem.dream(promote_used_min=5)
        self.assertEqual(rep_high.proposals, [])

    def test_validation_errors(self):
        state = _sample_state()
        mem = _TestableMemory(state, default_bank_id="harbour-notes")

        with self.assertRaises(ValueError):
            mem.dream("bad bank!")
        with self.assertRaises(ValueError):
            mem.dream(target_bank_id="")
        with self.assertRaises(ValueError):
            mem.dream(target_bank_id="bad bank!")
        with self.assertRaises(ValueError):
            mem.dream(target_bank_id="harbour-notes")
        with self.assertRaises(ValueError):
            mem.dream(dry_run="yes")  # type: ignore[arg-type]
        with self.assertRaises(ValueError):
            mem.dream(include_superseded="no")  # type: ignore[arg-type]
        with self.assertRaises(ValueError):
            mem.dream(include_harmful=1)  # type: ignore[arg-type]
        with self.assertRaises(ValueError):
            mem.dream(cosine_threshold=0.0)
        with self.assertRaises(ValueError):
            mem.dream(cosine_threshold=1.5)
        with self.assertRaises(ValueError):
            mem.dream(cosine_threshold=True)  # type: ignore[arg-type]
        with self.assertRaises(ValueError):
            mem.dream(jaccard_threshold=0.0)
        with self.assertRaises(ValueError):
            mem.dream(jaccard_threshold=False)  # type: ignore[arg-type]
        with self.assertRaises(ValueError):
            mem.dream(promote_used_min=0)
        with self.assertRaises(ValueError):
            mem.dream(promote_used_min=True)  # type: ignore[arg-type]
        with self.assertRaises(ValueError):
            mem.dream(limit=0)
        with self.assertRaises(ValueError):
            mem.dream(limit=5001)
        with self.assertRaises(ValueError):
            mem.dream(limit=True)  # type: ignore[arg-type]
        with self.assertRaises(ValueError):
            mem.dream(as_of_date="not-a-date")
        with self.assertRaises(ValueError):
            mem.dream(as_of_date=12345)  # type: ignore[arg-type]

        # Unknown bank from run_dream rolls back cleanly.
        with self.assertRaises(ValueError):
            mem.dream("no-such-bank")
        self.assertEqual(mem._pool.conns[-1].rollbacks, 1)
        self.assertEqual(mem._pool.conns[-1].commits, 0)


if __name__ == "__main__":
    unittest.main()
