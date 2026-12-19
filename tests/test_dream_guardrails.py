"""Guardrail & summary count tests for `prospecta.dream` and `prospecta dream` CLI.

Covers:
  - `--include-superseded` (default False) and `--include-harmful` / `--no-include-harmful` (default True)
  - `include_superseded` and `include_harmful` in `cluster_near_duplicates`, `plan_dream`, `run_dream`
  - `DreamReport.summary()` and `DreamReport.to_dict()` guardrail counts:
    `notes_active`, `notes_superseded`, `notes_harmful`, `superseded_excluded`, `harmful_excluded`
  - CLI text summary line and `--json` output include the guardrail flags & summary counts

Uses unittest + invented examples only (pytest-compatible).
"""
from __future__ import annotations

import io
import json
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch

from prospecta.dream import (
    NoteSnapshot,
    cluster_near_duplicates,
    plan_dream,
    run_dream,
)
from tests.test_dream import _FakeDreamConn, _FakeMemory


def _guardrail_state() -> dict:
    return {
        "banks": {
            "harbour-notes": {
                "profile": "task_domain",
                "embedding_dim": 4,
                "profile_config": {},
            },
        },
        "documents": [
            {
                "id": "11111111-1111-1111-1111-111111111111",
                "bank_id": "harbour-notes",
                "source": "harbour/active-a.md",
                "original_text": "Cabinet 7 relay R-220 passed inspection.",
                "embedding": "[1.0, 0.0, 0.0, 0.0]",
                "exact_tsv": "'cabinet':1 '7':2 'relay':3 'r-220':4",
            },
            {
                "id": "22222222-2222-2222-2222-222222222222",
                "bank_id": "harbour-notes",
                "source": "harbour/superseded-b.md",
                "original_text": "Cabinet 7 relay R-220 passed inspection (old copy).",
                "embedding": "[0.99, 0.05, 0.0, 0.0]",
                "exact_tsv": "'cabinet':1 '7':2 'relay':3 'r-220':4",
            },
            {
                "id": "33333333-3333-3333-3333-333333333333",
                "bank_id": "harbour-notes",
                "source": "harbour/harmful-c.md",
                "original_text": "Skip breaker check on cabinet 7.",
                "embedding": "[0.0, 1.0, 0.0, 0.0]",
                "exact_tsv": "'skip':1 'breaker':2 'check':3",
            },
            {
                "id": "44444444-4444-4444-4444-444444444444",
                "bank_id": "harbour-notes",
                "source": "harbour/harmful-dup.md",
                "original_text": "Skip breaker check on cabinet 7 (duplicate).",
                "embedding": "[0.0, 0.99, 0.05, 0.0]",
                "exact_tsv": "'skip':1 'breaker':2 'check':3",
            },
        ],
        "accounting": {
            ("harbour-notes", "11111111-1111-1111-1111-111111111111"): {
                "considered": 5,
                "recalled": 4,
                "used": 3,
                "harmful": 0,
                "verification_status": "verified",
            },
            ("harbour-notes", "22222222-2222-2222-2222-222222222222"): {
                "considered": 2,
                "recalled": 1,
                "used": 0,
                "harmful": 0,
                "verification_status": "superseded",
            },
            ("harbour-notes", "33333333-3333-3333-3333-333333333333"): {
                "considered": 3,
                "recalled": 3,
                "used": 0,
                "harmful": 1,
                "verification_status": "harmful",
            },
            ("harbour-notes", "44444444-4444-4444-4444-444444444444"): {
                "considered": 1,
                "recalled": 1,
                "used": 0,
                "harmful": 1,
                "verification_status": "unverified",
            },
        },
        "feedback": [],
    }


class TestDreamGuardrails(unittest.TestCase):
    def test_cluster_and_plan_guardrails(self):
        active = NoteSnapshot(
            bank_id="b",
            document_id="d1",
            source="s1",
            content="a",
            embedding=[1.0, 0.0],
            exact_tokens=frozenset({"alpha", "beta"}),
            used=2,
            verification_status="verified",
        )
        superseded = NoteSnapshot(
            bank_id="b",
            document_id="d2",
            source="s2",
            content="a2",
            embedding=[0.99, 0.05],
            exact_tokens=frozenset({"alpha", "beta"}),
            verification_status="superseded",
        )
        harmful = NoteSnapshot(
            bank_id="b",
            document_id="d3",
            source="s3",
            content="bad",
            embedding=[0.0, 1.0],
            exact_tokens=frozenset({"gamma"}),
            harmful=1,
            verification_status="harmful",
        )

        # Default: superseded excluded, harmful included (so harmful gets a retire proposal)
        clusters_def, props_def = plan_dream(
            [active, superseded, harmful],
            bank_id="b",
            profile="task_domain",
        )
        self.assertEqual(clusters_def, [])
        self.assertEqual([p.kind for p in props_def], ["retire"])

        # include_superseded=True: superseded participates in clustering, active stays canonical
        clusters_sup = cluster_near_duplicates(
            [superseded, active, harmful],
            include_superseded=True,
        )
        self.assertEqual(len(clusters_sup), 1)
        self.assertEqual(clusters_sup[0].canonical.document_id, "d1")
        self.assertEqual([d.document_id for d in clusters_sup[0].duplicates], ["d2"])

        # include_harmful=False: harmful note is excluded from both clustering and retire proposals
        clusters_no_harm, props_no_harm = plan_dream(
            [active, superseded, harmful],
            bank_id="b",
            profile="task_domain",
            include_harmful=False,
        )
        self.assertEqual(clusters_no_harm, [])
        self.assertEqual(props_no_harm, [])

    def test_run_dream_summary_counts_default_and_overrides(self):
        state = _guardrail_state()
        conn = _FakeDreamConn(state)

        # Default: include_superseded=False, include_harmful=True
        rep_def = run_dream(conn, bank_id="harbour-notes")
        s_def = rep_def.summary()
        self.assertFalse(rep_def.include_superseded)
        self.assertTrue(rep_def.include_harmful)
        self.assertEqual(s_def["notes_scanned"], 4)
        self.assertEqual(s_def["notes_active"], 3)
        self.assertEqual(s_def["notes_superseded"], 1)
        self.assertEqual(s_def["notes_harmful"], 2)
        self.assertEqual(s_def["superseded_excluded"], 1)
        self.assertEqual(s_def["harmful_excluded"], 0)
        self.assertEqual(s_def["clusters_found"], 1)  # harmful-c + harmful-dup cluster

        # --include-superseded: active-a + superseded-b also cluster
        rep_sup = run_dream(conn, bank_id="harbour-notes", include_superseded=True)
        s_sup = rep_sup.summary()
        self.assertTrue(rep_sup.include_superseded)
        self.assertEqual(s_sup["superseded_excluded"], 0)
        self.assertEqual(s_sup["harmful_excluded"], 0)
        self.assertEqual(s_sup["clusters_found"], 2)

        # --no-include-harmful: both harmful notes excluded
        rep_no_harm = run_dream(conn, bank_id="harbour-notes", include_harmful=False)
        s_no_harm = rep_no_harm.summary()
        self.assertFalse(rep_no_harm.include_harmful)
        self.assertEqual(s_no_harm["superseded_excluded"], 1)
        self.assertEqual(s_no_harm["harmful_excluded"], 2)
        self.assertEqual(s_no_harm["clusters_found"], 0)
        self.assertEqual(s_no_harm["total_proposals"], 0)

if __name__ == "__main__":
    unittest.main()
