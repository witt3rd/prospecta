"""Policy tests for effective_profile_config auto_retire enforcement in prospecta/dream.py.

Covers:
  - task_domain with auto_retire=False blocks retire proposals (`auto_retire_disabled`)
    even when dry_run=False, while still allowing merge proposals
  - staging with auto_retire=False blocks retire proposals (`auto_retire_disabled`)
    while still allowing promote_from_staging
  - lived_experience with stored auto_retire=True still blocks retire proposals
    (`lived_experience_protected`) because effective_profile_config enforces the invariant
  - task_domain with default profile_config ({}) allows auto-retire when dry_run=False
  - belt-and-suspenders guard in _apply_proposals blocks retire even if auto_apply_allowed=True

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

from prospecta.dream import (  # noqa: E402
    DreamProposal,
    NoteSnapshot,
    _apply_proposals,
    plan_dream,
    run_dream,
)


class _FakePolicyCursor:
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
                    )
                )
            self._all = rows[:limit]
        elif "update documents" in s:
            self._state["document_updates"].append(params)
        elif "insert into recall_feedback" in s:
            self._state["feedback"].append(
                {
                    "bank_id": params["bank_id"],
                    "document_id": params["document_id"],
                    "signal": params["signal"],
                }
            )
            self._one = (len(self._state["feedback"]), datetime.datetime(2026, 4, 1, tzinfo=datetime.timezone.utc))
        elif "insert into note_accounting" in s or "update note_accounting" in s:
            self._state["accounting_updates"].append(params)
            self._one = ("doc", 1, 1, 1, 0, 0, "superseded", None)
        elif "update note_accounting" in s or "insert into note_accounting" in s:
            self._state["accounting_updates"].append(params)

    def fetchone(self):
        return self._one

    def fetchall(self):
        return list(self._all)


class _FakePolicyConn:
    def __init__(self, state: dict):
        self.state = state

    def cursor(self):
        return _FakePolicyCursor(self.state)


def _policy_state() -> dict:
    return {
        "banks": {
            "task-no-retire": {
                "profile": "task_domain",
                "profile_config": {"auto_retire": False},
            },
            "task-default": {
                "profile": "task_domain",
                "profile_config": {},
            },
            "staging-no-retire": {
                "profile": "staging",
                "profile_config": {"auto_retire": False, "promote_to": "task-default"},
            },
            "diary-corrupt-cfg": {
                "profile": "lived_experience",
                "profile_config": {"auto_retire": True},
            },
        },
        "documents": [
            # task-no-retire: 1 near-duplicate pair + 1 harmful note + 1 recalled-without-use note
            {
                "bank_id": "task-no-retire",
                "id": "11111111-1111-1111-1111-111111111111",
                "source": "note-a",
                "text": "Calibration step one for beacon unit alpha",
                "embedding": [1.0, 0.0, 0.0, 0.0],
                "exact_tsv": "'calibration':1 'beacon':4 'alpha':6",
            },
            {
                "bank_id": "task-no-retire",
                "id": "22222222-2222-2222-2222-222222222222",
                "source": "note-b",
                "text": "Calibration step one for beacon unit alpha duplicate",
                "embedding": [0.99, 0.05, 0.0, 0.0],
                "exact_tsv": "'calibration':1 'beacon':4 'alpha':6 'duplicate':7",
            },
            {
                "bank_id": "task-no-retire",
                "id": "33333333-3333-3333-3333-333333333333",
                "source": "note-harmful",
                "text": "Deprecated voltage jumper setting",
                "embedding": [0.0, 1.0, 0.0, 0.0],
                "exact_tsv": "'deprecated':1 'voltage':2",
            },
            {
                "bank_id": "task-no-retire",
                "id": "44444444-4444-4444-4444-444444444444",
                "source": "note-stale",
                "text": "Unused relay check note",
                "embedding": [0.0, 0.0, 1.0, 0.0],
                "exact_tsv": "'unused':1 'relay':2",
            },
            # task-default: 1 harmful note
            {
                "bank_id": "task-default",
                "id": "55555555-5555-5555-5555-555555555555",
                "source": "note-default-harmful",
                "text": "Bad default note",
                "embedding": [0.0, 0.0, 0.0, 1.0],
                "exact_tsv": "'bad':1 'default':2",
            },
            # staging-no-retire: 1 harmful note + 1 verified note for promotion
            {
                "bank_id": "staging-no-retire",
                "id": "66666666-6666-6666-6666-666666666666",
                "source": "staging-harmful",
                "text": "Harmful staging note",
                "embedding": [1.0, 0.0, 0.0, 0.0],
                "exact_tsv": "'harmful':1 'staging':2",
            },
            {
                "bank_id": "staging-no-retire",
                "id": "77777777-7777-7777-7777-777777777777",
                "source": "staging-verified",
                "text": "Verified staging note",
                "embedding": [0.0, 1.0, 0.0, 0.0],
                "exact_tsv": "'verified':1 'staging':2",
            },
            # diary-corrupt-cfg: 1 harmful note
            {
                "bank_id": "diary-corrupt-cfg",
                "id": "88888888-8888-8888-8888-888888888888",
                "source": "diary-harmful",
                "text": "Personal reflection entry",
                "embedding": [0.0, 0.0, 1.0, 0.0],
                "exact_tsv": "'personal':1 'reflection':2",
            },
        ],
        "accounting": {
            ("task-no-retire", "11111111-1111-1111-1111-111111111111"): {
                "considered": 5,
                "recalled": 4,
                "used": 3,
                "harmful": 0,
                "verification_status": "verified",
            },
            ("task-no-retire", "22222222-2222-2222-2222-222222222222"): {
                "considered": 2,
                "recalled": 1,
                "used": 0,
                "harmful": 0,
                "verification_status": "unverified",
            },
            ("task-no-retire", "33333333-3333-3333-3333-333333333333"): {
                "considered": 3,
                "recalled": 3,
                "used": 0,
                "harmful": 2,
                "verification_status": "harmful",
            },
            ("task-no-retire", "44444444-4444-4444-4444-444444444444"): {
                "considered": 5,
                "recalled": 4,
                "used": 0,
                "harmful": 0,
                "verification_status": "unverified",
            },
            ("task-default", "55555555-5555-5555-5555-555555555555"): {
                "considered": 4,
                "recalled": 3,
                "used": 0,
                "harmful": 1,
                "verification_status": "harmful",
            },
            ("staging-no-retire", "66666666-6666-6666-6666-666666666666"): {
                "considered": 3,
                "recalled": 3,
                "used": 0,
                "harmful": 1,
                "verification_status": "harmful",
            },
            ("staging-no-retire", "77777777-7777-7777-7777-777777777777"): {
                "considered": 4,
                "recalled": 2,
                "used": 2,
                "harmful": 0,
                "verification_status": "verified",
            },
            ("diary-corrupt-cfg", "88888888-8888-8888-8888-888888888888"): {
                "considered": 5,
                "recalled": 5,
                "used": 0,
                "harmful": 2,
                "verification_status": "harmful",
            },
        },
        "feedback": [],
        "document_updates": [],
        "accounting_updates": [],
    }


class TestDreamAutoRetirePolicy(unittest.TestCase):
    def test_task_domain_auto_retire_false_blocks_retire_but_applies_merge(self):
        state = _policy_state()
        conn = _FakePolicyConn(state)
        report = run_dream(conn, bank_id="task-no-retire", dry_run=False)

        self.assertFalse(report.dry_run)
        self.assertEqual(report.profile, "task_domain")
        merges = [p for p in report.proposals if p.kind == "merge"]
        retires = [p for p in report.proposals if p.kind == "retire"]
        self.assertEqual(len(merges), 1)
        self.assertTrue(merges[0].applied)
        self.assertEqual(len(retires), 2)
        for p in retires:
            self.assertFalse(p.auto_apply_allowed)
            self.assertFalse(p.applied)
            self.assertEqual(p.blocked_reason, "auto_retire_disabled")

        summary = report.summary()
        self.assertEqual(summary["applied_merge"], 1)
        self.assertEqual(summary["applied_retire"], 0)
        self.assertEqual(summary["blocked"], 2)
        # Only the merge duplicate was marked superseded; neither retire note was.
        superseded_ids = {f["document_id"] for f in state["feedback"]}
        self.assertEqual(superseded_ids, {"22222222-2222-2222-2222-222222222222"})

    def test_staging_auto_retire_false_blocks_retire_but_promotes(self):
        state = _policy_state()
        conn = _FakePolicyConn(state)
        promoted: list[str] = []
        report = run_dream(
            conn,
            bank_id="staging-no-retire",
            dry_run=False,
            promote_fn=lambda note, tgt: promoted.append(note.document_id) or "promoted-1",
        )

        self.assertEqual(report.profile, "staging")
        self.assertEqual(report.target_bank_id, "task-default")
        retires = [p for p in report.proposals if p.kind == "retire"]
        promotes = [p for p in report.proposals if p.kind == "promote_from_staging"]
        self.assertEqual(len(retires), 1)
        self.assertFalse(retires[0].auto_apply_allowed)
        self.assertFalse(retires[0].applied)
        self.assertEqual(retires[0].blocked_reason, "auto_retire_disabled")
        self.assertEqual(len(promotes), 1)
        self.assertTrue(promotes[0].applied)
        self.assertEqual(promoted, ["77777777-7777-7777-7777-777777777777"])

    def test_lived_experience_blocks_retire_even_if_stored_config_has_auto_retire_true(self):
        state = _policy_state()
        conn = _FakePolicyConn(state)
        report = run_dream(conn, bank_id="diary-corrupt-cfg", dry_run=False)

        self.assertEqual(report.profile, "lived_experience")
        self.assertEqual(len(report.proposals), 1)
        p = report.proposals[0]
        self.assertEqual(p.kind, "retire")
        self.assertFalse(p.auto_apply_allowed)
        self.assertFalse(p.applied)
        self.assertEqual(p.blocked_reason, "lived_experience_protected")
        self.assertEqual(state["feedback"], [])

    def test_task_domain_default_profile_config_allows_auto_retire(self):
        state = _policy_state()
        conn = _FakePolicyConn(state)
        report = run_dream(conn, bank_id="task-default", dry_run=False)

        self.assertEqual(len(report.proposals), 1)
        p = report.proposals[0]
        self.assertEqual(p.kind, "retire")
        self.assertTrue(p.auto_apply_allowed)
        self.assertTrue(p.applied)
        self.assertIsNone(p.blocked_reason)
        self.assertEqual(
            state["feedback"],
            [
                {
                    "bank_id": "task-default",
                    "document_id": "55555555-5555-5555-5555-555555555555",
                    "signal": "superseded",
                }
            ],
        )

    def test_plan_dream_and_apply_belt_and_suspenders(self):
        note = NoteSnapshot(
            bank_id="task-no-retire",
            document_id="99999999-9999-9999-9999-999999999999",
            source="s-harmful",
            content="bad",
            harmful=2,
            verification_status="harmful",
        )
        _, proposals = plan_dream(
            [note],
            bank_id="task-no-retire",
            profile="task_domain",
            profile_config={"auto_retire": False},
            dry_run=False,
        )
        self.assertEqual(len(proposals), 1)
        self.assertFalse(proposals[0].auto_apply_allowed)
        self.assertEqual(proposals[0].blocked_reason, "auto_retire_disabled")

        # Simulate a proposal forged with auto_apply_allowed=True: _apply_proposals still blocks it.
        forged = DreamProposal(
            proposal_id="forged-1",
            kind="retire",
            bank_id="task-no-retire",
            target_bank_id=None,
            action="retire_note",
            reason="harmful_feedback",
            dry_run=False,
            applied=False,
            auto_apply_allowed=True,
            blocked_reason=None,
            evidence={},
            provenance={"source_document_ids": [note.document_id]},
        )
        state = _policy_state()
        conn = _FakePolicyConn(state)
        _apply_proposals(
            conn,
            bank_id="task-no-retire",
            profile="task_domain",
            profile_config={"auto_retire": False},
            proposals=[forged],
            notes_by_id={note.document_id: note},
        )
        self.assertFalse(forged.auto_apply_allowed)
        self.assertFalse(forged.applied)
        self.assertEqual(forged.blocked_reason, "auto_retire_disabled")
        self.assertEqual(state["feedback"], [])

    def test_review_thresholds_match_libprospecta_core(self):
        from prospecta._core_ffi import load_core_library
        from prospecta.db.queries import REVIEW_HARMFUL_MIN, REVIEW_RECALLED_WITHOUT_USE_MIN

        lib = load_core_library(auto_build=True, verify_abi=True)
        self.assertIsInstance(REVIEW_HARMFUL_MIN, int)
        self.assertIsInstance(REVIEW_RECALLED_WITHOUT_USE_MIN, int)
        self.assertEqual(REVIEW_HARMFUL_MIN, int(lib.prospecta_dream_review_harmful_min()))
        self.assertEqual(
            REVIEW_RECALLED_WITHOUT_USE_MIN,
            int(lib.prospecta_dream_review_recalled_without_use_min()),
        )
        self.assertGreater(REVIEW_HARMFUL_MIN, 0)
        self.assertGreater(REVIEW_RECALLED_WITHOUT_USE_MIN, 0)


if __name__ == "__main__":
    unittest.main()
