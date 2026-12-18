"""Policy tests for effective_profile_config window enforcement in prospecta/dream.py.

Covers:
  - window=N scopes clustering (merge) and proposals (retire, promote_from_staging)
    to notes dated within [as_of - N, as_of] (inclusive boundary)
  - notes older than window (age == window + 1) and undated notes are excluded
    from the windowed dreaming pass, while age == window and age == 0 are included
  - future-dated notes (age < 0) are excluded from the trailing window
  - lived_experience with window=N scopes clustering to the window while still
    preserving auto_retire=False protection
  - staging with window=N and promote_to scopes promote_from_staging to the window
  - no window configured (default {}) processes all notes regardless of age or date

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


class _FakeWindowCursor:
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
        elif "update documents" in s:
            self.rowcount = 1
            self._state["document_updates"].append(params)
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


class _FakeWindowConn:
    def __init__(self, state: dict):
        self.state = state

    def cursor(self):
        return _FakeWindowCursor(self.state)


def _window_state() -> dict:
    return {
        "banks": {
            "task-win-7": {
                "profile": "task_domain",
                "profile_config": {"window": 7},
            },
            "task-no-win": {
                "profile": "task_domain",
                "profile_config": {},
            },
            "staging-win-7": {
                "profile": "staging",
                "profile_config": {"window": 7, "promote_to": "task-no-win"},
            },
            "diary-win-7": {
                "profile": "lived_experience",
                "profile_config": {"window": 7, "auto_retire": True},
            },
        },
        "documents": [
            # task-win-7: two in-window duplicates (age 0 and age 7), one outside-window duplicate (age 8),
            # one outside-window harmful note (age 10), one undated harmful note
            {
                "bank_id": "task-win-7",
                "id": "11111111-1111-1111-1111-111111111111",
                "source": "task/in-today.md",
                "text": "Pump relay check procedure alpha",
                "embedding": [1.0, 0.0, 0.0, 0.0],
                "exact_tsv": "'pump':1 'relay':2 'check':3 'alpha':5",
                "created_on": datetime.date(2026, 4, 15),  # age 0
            },
            {
                "bank_id": "task-win-7",
                "id": "22222222-2222-2222-2222-222222222222",
                "source": "task/in-boundary.md",
                "text": "Pump relay check procedure alpha copy",
                "embedding": [0.99, 0.05, 0.0, 0.0],
                "exact_tsv": "'pump':1 'relay':2 'check':3 'alpha':5",
                "created_on": datetime.date(2026, 4, 8),  # age 7 (inclusive)
            },
            {
                "bank_id": "task-win-7",
                "id": "33333333-3333-3333-3333-333333333333",
                "source": "task/out-dup.md",
                "text": "Pump relay check procedure alpha old",
                "embedding": [0.99, 0.04, 0.0, 0.0],
                "exact_tsv": "'pump':1 'relay':2 'check':3 'alpha':5",
                "created_on": datetime.date(2026, 4, 7),  # age 8 (outside window=7)
            },
            {
                "bank_id": "task-win-7",
                "id": "44444444-4444-4444-4444-444444444444",
                "source": "task/out-harmful.md",
                "text": "Old harmful jumper note outside window",
                "embedding": [0.0, 1.0, 0.0, 0.0],
                "exact_tsv": "'harmful':2 'jumper':3",
                "created_on": datetime.date(2026, 4, 5),  # age 10
            },
            {
                "bank_id": "task-win-7",
                "id": "55555555-5555-5555-5555-555555555555",
                "source": "task/undated-harmful.md",
                "text": "Undated harmful note",
                "embedding": [0.0, 0.0, 1.0, 0.0],
                "exact_tsv": "'undated':1 'harmful':2",
            },
            # staging-win-7: one in-window verified note, one out-of-window verified note
            {
                "bank_id": "staging-win-7",
                "id": "66666666-6666-6666-6666-666666666666",
                "source": "staging/recent-verified.md",
                "text": "Recent verified staging note",
                "embedding": [1.0, 0.0, 0.0, 0.0],
                "exact_tsv": "'recent':1 'verified':2",
                "created_on": None,
                "created_at": datetime.datetime(2026, 4, 12, 9, 0, tzinfo=datetime.timezone.utc),  # age 3
            },
            {
                "bank_id": "staging-win-7",
                "id": "77777777-7777-7777-7777-777777777777",
                "source": "staging/old-verified.md",
                "text": "Old verified staging note outside window",
                "embedding": [0.0, 1.0, 0.0, 0.0],
                "exact_tsv": "'old':1 'verified':2",
                "created_on": datetime.date(2026, 3, 20),  # age 26
            },
            # diary-win-7: in-window harmful note (must still be protected from auto-retire)
            {
                "bank_id": "diary-win-7",
                "id": "88888888-8888-8888-8888-888888888888",
                "source": "diary/recent-entry.md",
                "text": "Recent diary entry with harmful flag",
                "embedding": [0.0, 0.0, 0.0, 1.0],
                "exact_tsv": "'recent':1 'diary':2",
                "created_on": datetime.date(2026, 4, 14),  # age 1
            },
            {
                "bank_id": "diary-win-7",
                "id": "99999999-9999-9999-9999-999999999999",
                "source": "diary/old-entry.md",
                "text": "Old diary entry outside window",
                "embedding": [0.0, 0.0, 1.0, 0.0],
                "exact_tsv": "'old':1 'diary':2",
                "created_on": datetime.date(2026, 3, 1),  # age 45
            },
        ],
        "accounting": {
            ("task-win-7", "11111111-1111-1111-1111-111111111111"): {
                "considered": 5,
                "recalled": 4,
                "used": 3,
                "harmful": 0,
                "verification_status": "verified",
            },
            ("task-win-7", "44444444-4444-4444-4444-444444444444"): {
                "considered": 3,
                "recalled": 3,
                "used": 0,
                "harmful": 2,
                "verification_status": "harmful",
            },
            ("task-win-7", "55555555-5555-5555-5555-555555555555"): {
                "considered": 2,
                "recalled": 2,
                "used": 0,
                "harmful": 1,
                "verification_status": "harmful",
            },
            ("staging-win-7", "66666666-6666-6666-6666-666666666666"): {
                "considered": 4,
                "recalled": 2,
                "used": 2,
                "harmful": 0,
                "verification_status": "verified",
            },
            ("staging-win-7", "77777777-7777-7777-7777-777777777777"): {
                "considered": 4,
                "recalled": 2,
                "used": 2,
                "harmful": 0,
                "verification_status": "verified",
            },
            ("diary-win-7", "88888888-8888-8888-8888-888888888888"): {
                "considered": 3,
                "recalled": 3,
                "used": 0,
                "harmful": 2,
                "verification_status": "harmful",
            },
            ("diary-win-7", "99999999-9999-9999-9999-999999999999"): {
                "considered": 3,
                "recalled": 3,
                "used": 0,
                "harmful": 2,
                "verification_status": "harmful",
            },
        },
        "feedback": [],
        "document_updates": [],
    }


class TestDreamWindowPolicy(unittest.TestCase):
    def test_task_domain_window_scopes_clusters_and_retirements(self):
        state = _window_state()
        conn = _FakeWindowConn(state)

        rep = run_dream(conn, bank_id="task-win-7", dry_run=False, as_of_date=AS_OF)
        # Only the 2 in-window duplicates cluster (age 8 duplicate and age 10/undated harmful notes excluded)
        self.assertEqual(rep.clusters_found, 1)
        self.assertEqual(len(rep.proposals), 1)
        p = rep.proposals[0]
        self.assertEqual(p.kind, "merge")
        self.assertTrue(p.applied)
        self.assertEqual(
            p.provenance["source_document_ids"],
            [
                "11111111-1111-1111-1111-111111111111",
                "22222222-2222-2222-2222-222222222222",
            ],
        )
        self.assertEqual(
            [f["document_id"] for f in state["feedback"]],
            ["22222222-2222-2222-2222-222222222222"],
        )

    def test_staging_window_scopes_promotions_using_created_at_fallback(self):
        state = _window_state()
        conn = _FakeWindowConn(state)
        promoted: list[str] = []

        rep = run_dream(
            conn,
            bank_id="staging-win-7",
            dry_run=False,
            as_of_date=AS_OF,
            promote_fn=lambda note, tgt: promoted.append(note.document_id) or "promoted-1",
        )
        self.assertEqual(len(rep.proposals), 1)
        p = rep.proposals[0]
        self.assertEqual(p.kind, "promote_from_staging")
        self.assertTrue(p.applied)
        self.assertEqual(promoted, ["66666666-6666-6666-6666-666666666666"])

    def test_lived_experience_window_scopes_notes_and_still_blocks_auto_retire(self):
        state = _window_state()
        conn = _FakeWindowConn(state)

        rep = run_dream(conn, bank_id="diary-win-7", dry_run=False, as_of_date=AS_OF)
        self.assertEqual(rep.profile, "lived_experience")
        # Only the in-window harmful note (8888...) is considered; 9999... is outside window=7.
        self.assertEqual(len(rep.proposals), 1)
        p = rep.proposals[0]
        self.assertEqual(p.kind, "retire")
        self.assertEqual(p.provenance["source_document_ids"], ["88888888-8888-8888-8888-888888888888"])
        self.assertFalse(p.auto_apply_allowed)
        self.assertFalse(p.applied)
        self.assertEqual(p.blocked_reason, "lived_experience_protected")
        self.assertEqual(state["feedback"], [])

    def test_plan_dream_window_boundaries_future_and_unset(self):
        in_today = NoteSnapshot(
            bank_id="b",
            document_id="d-today",
            source="s-today.md",
            content="Beacon spec alpha",
            embedding=[1.0, 0.0],
            exact_tokens=frozenset({"beacon", "spec", "alpha"}),
            created_on=AS_OF,
        )
        in_edge = NoteSnapshot(
            bank_id="b",
            document_id="d-edge",
            source="s-edge.md",
            content="Beacon spec alpha copy",
            embedding=[0.99, 0.05],
            exact_tokens=frozenset({"beacon", "spec", "alpha"}),
            metadata={"created": "2026-04-10"},  # 5 days before 2026-04-15
        )
        out_old = NoteSnapshot(
            bank_id="b",
            document_id="d-old",
            source="s-old.md",
            content="Beacon spec alpha old",
            embedding=[0.99, 0.04],
            exact_tokens=frozenset({"beacon", "spec", "alpha"}),
            created_on=datetime.date(2026, 4, 9),  # 6 days before 2026-04-15
        )
        out_future = NoteSnapshot(
            bank_id="b",
            document_id="d-future",
            source="s-future.md",
            content="Beacon spec alpha future",
            embedding=[0.99, 0.03],
            exact_tokens=frozenset({"beacon", "spec", "alpha"}),
            created_on=datetime.date(2026, 4, 16),  # future relative to AS_OF
        )
        out_undated = NoteSnapshot(
            bank_id="b",
            document_id="d-undated",
            source="s-undated.md",
            content="Beacon spec alpha undated",
            embedding=[0.99, 0.02],
            exact_tokens=frozenset({"beacon", "spec", "alpha"}),
        )

        notes = [in_today, in_edge, out_old, out_future, out_undated]

        clusters_win, props_win = plan_dream(
            notes,
            bank_id="b",
            profile="task_domain",
            profile_config={"window": 5},
            dry_run=True,
            as_of_date=AS_OF,
        )
        self.assertEqual(len(clusters_win), 1)
        self.assertEqual(
            sorted(n.document_id for n in clusters_win[0].notes),
            ["d-edge", "d-today"],
        )
        self.assertEqual(len(props_win), 1)

        # Without window, all 5 cluster together.
        clusters_all, props_all = plan_dream(
            notes,
            bank_id="b",
            profile="task_domain",
            profile_config={},
            dry_run=True,
            as_of_date=AS_OF,
        )
        self.assertEqual(len(clusters_all), 1)
        self.assertEqual(len(clusters_all[0].notes), 5)
        self.assertEqual(len(props_all), 1)


if __name__ == "__main__":
    unittest.main()
