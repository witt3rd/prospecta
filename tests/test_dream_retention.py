"""Policy tests for effective_profile_config retention_days enforcement in prospecta/dream.py.

Covers:
  - task_domain with retention_days expires old notes (age >= retention_days) and keeps fresh notes
  - staging with retention_days expires old notes when not auto-promoted, and respects auto_retire=False
  - lived_experience never retires on retention_days even if retention_days is set in profile_config
  - dry_run=True vs dry_run=False for retention_expired proposals (auto_retire=True applies, False blocks)
  - date resolution via created_on, metadata created_on/created/date, and created_at fallback
  - boundary check: age == retention_days - 1 is kept, age == retention_days is retired

Uses unittest + invented examples only (also pytest-compatible).
"""
from __future__ import annotations

import datetime
import sys
import types
import unittest


def _ensure_dream_importable():
    """Allow importing prospecta.dream in minimal environments without psycopg."""
    try:
        import prospecta.dream  # noqa: F401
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


_ensure_dream_importable()

from prospecta.dream import NoteSnapshot, plan_dream, run_dream  # noqa: E402


AS_OF = datetime.date(2026, 4, 15)


class _FakeRetentionCursor:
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

        if "select bank_id, profile, profile_config from banks where bank_id = %s" in s:
            b = params[0]
            if b in self._state["banks"]:
                info = self._state["banks"][b]
                self._one = (b, info["profile"], info.get("profile_config", {}))
        elif "select bank_id, profile from banks where bank_id = %s" in s:
            b = params[0]
            if b in self._state["banks"]:
                self._one = (b, self._state["banks"][b]["profile"])
        elif "from documents d" in s and "left join lateral" in s:
            b = params["bank_id"]
            limit = int(params.get("limit", 500))
            rows = []
            for doc in self._state["documents"]:
                if doc["bank_id"] != b:
                    continue
                acc = self._state["accounting"].get((b, doc["id"]), {})
                rows.append(
                    (
                        doc["id"],
                        doc["source"],
                        doc["text"],
                        doc.get("metadata", {}),
                        doc.get("tags", []),
                        doc.get("embedding"),
                        doc.get("exact_tsv"),
                        acc.get("considered", 0),
                        acc.get("recalled", 0),
                        acc.get("used", 0),
                        acc.get("harmful", 0),
                        acc.get("verification_status", "unverified"),
                        doc.get("created_on"),
                        doc.get("created_at"),
                    )
                )
            self._all = rows[:limit]
        elif "insert into recall_feedback" in s:
            self._state["feedback"].append(
                {
                    "bank_id": params["bank_id"],
                    "document_id": params["document_id"],
                    "signal": params["signal"],
                }
            )
            self._one = (
                len(self._state["feedback"]),
                datetime.datetime(2026, 4, 15, tzinfo=datetime.timezone.utc),
            )
        elif "insert into note_accounting" in s or "update note_accounting" in s:
            self._one = ("doc", 1, 1, 1, 0, 0, "superseded", None)

    def fetchone(self):
        return self._one

    def fetchall(self):
        return list(self._all)


class _FakeRetentionConn:
    def __init__(self, state: dict):
        self.state = state

    def cursor(self):
        return _FakeRetentionCursor(self.state)


def _retention_state() -> dict:
    return {
        "banks": {
            "task-ret-30": {
                "profile": "task_domain",
                "profile_config": {"retention_days": 30},
            },
            "staging-ret-14": {
                "profile": "staging",
                "profile_config": {"retention_days": 14},
            },
            "staging-ret-no-auto": {
                "profile": "staging",
                "profile_config": {"retention_days": 14, "auto_retire": False},
            },
            "diary-ret-7": {
                "profile": "lived_experience",
                "profile_config": {"retention_days": 7},
            },
        },
        "documents": [
            # task-ret-30: one expired (30 days old), one fresh (29 days old), one undated
            {
                "bank_id": "task-ret-30",
                "id": "11111111-1111-1111-1111-111111111111",
                "source": "task/expired-boundary.md",
                "text": "Old calibration reading from thirty days ago.",
                "embedding": [1.0, 0.0, 0.0, 0.0],
                "exact_tsv": "'old':1 'calibration':2",
                "created_on": datetime.date(2026, 3, 16),  # exactly 30 days before 2026-04-15
            },
            {
                "bank_id": "task-ret-30",
                "id": "22222222-2222-2222-2222-222222222222",
                "source": "task/fresh-boundary.md",
                "text": "Recent pump check from twenty-nine days ago.",
                "embedding": [0.0, 1.0, 0.0, 0.0],
                "exact_tsv": "'recent':1 'pump':2",
                "created_on": datetime.date(2026, 3, 17),  # 29 days before 2026-04-15
            },
            {
                "bank_id": "task-ret-30",
                "id": "33333333-3333-3333-3333-333333333333",
                "source": "task/undated.md",
                "text": "Undated reference note.",
                "embedding": [0.0, 0.0, 1.0, 0.0],
                "exact_tsv": "'undated':1 'reference':2",
            },
            # staging-ret-14: one expired via created_at fallback (20 days old), one fresh
            {
                "bank_id": "staging-ret-14",
                "id": "44444444-4444-4444-4444-444444444444",
                "source": "staging/old-note.md",
                "text": "Old staging scratch note.",
                "embedding": [1.0, 0.0, 0.0, 0.0],
                "exact_tsv": "'staging':2 'scratch':3",
                "created_on": None,
                "created_at": datetime.datetime(2026, 3, 26, 12, 0, tzinfo=datetime.timezone.utc),
            },
            {
                "bank_id": "staging-ret-14",
                "id": "55555555-5555-5555-5555-555555555555",
                "source": "staging/fresh-note.md",
                "text": "Fresh staging scratch note.",
                "embedding": [0.0, 1.0, 0.0, 0.0],
                "exact_tsv": "'fresh':1 'scratch':3",
                "created_on": datetime.date(2026, 4, 10),
            },
            # staging-ret-no-auto: expired note with auto_retire=False
            {
                "bank_id": "staging-ret-no-auto",
                "id": "66666666-6666-6666-6666-666666666666",
                "source": "staging/blocked-old.md",
                "text": "Old staging note when auto_retire is disabled.",
                "embedding": [0.0, 0.0, 1.0, 0.0],
                "exact_tsv": "'blocked':1 'old':2",
                "created_on": datetime.date(2026, 3, 1),
            },
            # diary-ret-7: 40 days old lived_experience note must never retire on retention_days
            {
                "bank_id": "diary-ret-7",
                "id": "77777777-7777-7777-7777-777777777777",
                "source": "diary/old-entry.md",
                "text": "Personal reflection from last month.",
                "embedding": [0.0, 0.0, 0.0, 1.0],
                "exact_tsv": "'personal':1 'reflection':2",
                "created_on": datetime.date(2026, 3, 5),
            },
        ],
        "accounting": {},
        "feedback": [],
    }


class TestDreamRetentionPolicy(unittest.TestCase):
    def test_task_domain_retention_days_boundary_and_apply(self):
        state = _retention_state()
        conn = _FakeRetentionConn(state)

        dry = run_dream(conn, bank_id="task-ret-30", dry_run=True, as_of_date=AS_OF)
        self.assertEqual(len(dry.proposals), 1)
        p = dry.proposals[0]
        self.assertEqual(p.kind, "retire")
        self.assertEqual(p.reason, "retention_expired")
        self.assertTrue(p.auto_apply_allowed)
        self.assertFalse(p.applied)
        self.assertEqual(p.provenance["source_document_ids"], ["11111111-1111-1111-1111-111111111111"])
        self.assertEqual(p.evidence["retention_days"], 30)
        self.assertEqual(p.evidence["age_days"], 30)
        self.assertEqual(p.evidence["note_date"], "2026-03-16")
        self.assertEqual(state["feedback"], [])

        applied = run_dream(conn, bank_id="task-ret-30", dry_run=False, as_of_date=AS_OF)
        self.assertEqual(len(applied.proposals), 1)
        self.assertTrue(applied.proposals[0].applied)
        self.assertEqual(
            state["feedback"],
            [
                {
                    "bank_id": "task-ret-30",
                    "document_id": "11111111-1111-1111-1111-111111111111",
                    "signal": "superseded",
                }
            ],
        )

    def test_staging_retention_days_uses_created_at_fallback_and_respects_auto_retire(self):
        state = _retention_state()
        conn = _FakeRetentionConn(state)

        rep = run_dream(conn, bank_id="staging-ret-14", dry_run=False, as_of_date=AS_OF)
        self.assertEqual(len(rep.proposals), 1)
        p = rep.proposals[0]
        self.assertEqual(p.kind, "retire")
        self.assertEqual(p.reason, "retention_expired")
        self.assertTrue(p.applied)
        self.assertEqual(p.evidence["age_days"], 20)
        self.assertEqual(p.evidence["note_date"], "2026-03-26")

        rep_blocked = run_dream(conn, bank_id="staging-ret-no-auto", dry_run=False, as_of_date=AS_OF)
        self.assertEqual(len(rep_blocked.proposals), 1)
        bp = rep_blocked.proposals[0]
        self.assertEqual(bp.kind, "retire")
        self.assertEqual(bp.reason, "retention_expired")
        self.assertFalse(bp.auto_apply_allowed)
        self.assertFalse(bp.applied)
        self.assertEqual(bp.blocked_reason, "auto_retire_disabled")

    def test_lived_experience_never_retires_on_retention_days(self):
        state = _retention_state()
        conn = _FakeRetentionConn(state)

        rep = run_dream(conn, bank_id="diary-ret-7", dry_run=False, as_of_date=AS_OF)
        self.assertEqual(rep.profile, "lived_experience")
        self.assertEqual(rep.proposals, [])
        self.assertEqual(state["feedback"], [])

    def test_plan_dream_metadata_date_fallback_and_no_retention_configured(self):
        old_meta_note = NoteSnapshot(
            bank_id="task-bank",
            document_id="aaaa1111-1111-1111-1111-111111111111",
            source="meta-old.md",
            content="Old note dated in metadata",
            metadata={"created": "2026-03-01"},
        )
        _, proposals_with_ret = plan_dream(
            [old_meta_note],
            bank_id="task-bank",
            profile="task_domain",
            profile_config={"retention_days": 15},
            dry_run=True,
            as_of_date=AS_OF,
        )
        self.assertEqual(len(proposals_with_ret), 1)
        self.assertEqual(proposals_with_ret[0].reason, "retention_expired")
        self.assertEqual(proposals_with_ret[0].evidence["note_date"], "2026-03-01")

        _, proposals_without_ret = plan_dream(
            [old_meta_note],
            bank_id="task-bank",
            profile="task_domain",
            profile_config={},
            dry_run=True,
            as_of_date=AS_OF,
        )
        self.assertEqual(proposals_without_ret, [])


if __name__ == "__main__":
    unittest.main()
