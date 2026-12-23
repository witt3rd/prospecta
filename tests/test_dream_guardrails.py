from __future__ import annotations

import unittest

from prospecta.dream import (
    NoteSnapshot,
    cluster_near_duplicates,
    plan_dream,
)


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


if __name__ == "__main__":
    unittest.main()
