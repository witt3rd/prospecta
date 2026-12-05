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

from prospecta.cli.__main__ import _build_parser, main as cli_main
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
    def test_cli_parser_defaults_and_flags(self):
        parser = _build_parser()
        args_default = parser.parse_args(["dream"])
        self.assertFalse(args_default.include_superseded)
        self.assertTrue(args_default.include_harmful)

        args_inc_sup = parser.parse_args(["dream", "--include-superseded"])
        self.assertTrue(args_inc_sup.include_superseded)
        self.assertTrue(args_inc_sup.include_harmful)

        args_no_harm = parser.parse_args(["dream", "--no-include-harmful"])
        self.assertFalse(args_no_harm.include_superseded)
        self.assertFalse(args_no_harm.include_harmful)

        args_explicit_harm = parser.parse_args(["dream", "--include-harmful"])
        self.assertTrue(args_explicit_harm.include_harmful)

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

    def test_cli_dream_json_and_text_summary_counts(self):
        state = _guardrail_state()
        mem = _FakeMemory(state, bank_id="harbour-notes")

        buf_json = io.StringIO()
        with patch("prospecta.cli._common.make_memory", return_value=mem):
            with redirect_stdout(buf_json):
                rc = cli_main(["dream", "--include-superseded", "--no-include-harmful", "--json"])
        self.assertEqual(rc, 0)
        payload = json.loads(buf_json.getvalue())
        self.assertTrue(payload["include_superseded"])
        self.assertFalse(payload["include_harmful"])
        self.assertEqual(payload["summary"]["notes_scanned"], 4)
        self.assertEqual(payload["summary"]["notes_active"], 3)
        self.assertEqual(payload["summary"]["notes_superseded"], 1)
        self.assertEqual(payload["summary"]["notes_harmful"], 2)
        self.assertEqual(payload["summary"]["superseded_excluded"], 0)
        self.assertEqual(payload["summary"]["harmful_excluded"], 2)
        self.assertEqual(payload["summary"]["clusters_found"], 1)

        buf_txt = io.StringIO()
        with patch("prospecta.cli._common.make_memory", return_value=mem):
            with redirect_stdout(buf_txt):
                rc2 = cli_main(["dream", "--no-include-harmful"])
        self.assertEqual(rc2, 0)
        out = buf_txt.getvalue()
        self.assertIn("notes=4", out)
        self.assertIn("active=3", out)
        self.assertIn("superseded=1", out)
        self.assertIn("harmful=2", out)
        self.assertIn("excluded_superseded=1", out)
        self.assertIn("excluded_harmful=2", out)


if __name__ == "__main__":
    unittest.main()
