from __future__ import annotations

import unittest

from prospecta.dream import (
    DEFAULT_PROMOTE_USED_MIN,
    NoteSnapshot,
    cluster_near_duplicates,
    parse_exact_tsv,
)


class TestDreamEngine(unittest.TestCase):
    def test_default_promote_used_min_loaded_from_libprospecta_core(self):
        from prospecta._core_ffi import load_core_library

        lib = load_core_library(auto_build=False, verify_abi=True)
        ffi_val = int(lib.prospecta_dream_default_promote_used_min())
        self.assertIsInstance(DEFAULT_PROMOTE_USED_MIN, int)
        self.assertEqual(DEFAULT_PROMOTE_USED_MIN, ffi_val)

    def test_decimal_embedding_and_positive_threshold(self):
        def note(key, vec):
            return NoteSnapshot(bank_id='b', document_id=key, source=key, content=key,
                                embedding=vec, exact_tokens=frozenset({key}))

        a = note('a', [1e-7, 0.0])
        b = note('b', [0.0, -0.125])
        self.assertEqual(cluster_near_duplicates([a, b], cosine_threshold=1e-12,
                                                 jaccard_threshold=1e-12), [])
        c = note('c', [0.3, -0.4])
        cluster, = cluster_near_duplicates([a, c], cosine_threshold=0.6)
        self.assertEqual(cluster.max_cosine, 0.6)
        self.assertEqual(cluster.max_exact_jaccard, 0)

    def test_parse_exact_tsv_and_hybrid_clustering(self):
        toks = parse_exact_tsv("'cabinet':1 '7':2 'r-180':4 'it''s':5")
        self.assertEqual(toks, frozenset({"cabinet", "7", "r-180", "it's"}))

        n1 = NoteSnapshot(
            bank_id="b",
            document_id="d1",
            source="s1",
            content="a",
            embedding=[1.0, 0.0],
            exact_tokens=frozenset({"alpha", "beta"}),
            used=3,
            verification_status="verified",
        )
        n2 = NoteSnapshot(
            bank_id="b",
            document_id="d2",
            source="s2",
            content="a2",
            embedding=[0.99, 0.05],
            exact_tokens=frozenset({"alpha", "gamma"}),
            used=0,
        )
        n3 = NoteSnapshot(
            bank_id="b",
            document_id="d3",
            source="s3",
            content="a3",
            embedding=[0.0, 1.0],
            exact_tokens=frozenset({"alpha", "gamma"}),
            used=1,
        )
        clusters = cluster_near_duplicates([n2, n1, n3], cosine_threshold=0.90, jaccard_threshold=0.85)
        self.assertEqual(len(clusters), 1)
        c = clusters[0]
        self.assertEqual(c.canonical.document_id, "d1")
        self.assertEqual({d.document_id for d in c.duplicates}, {"d2", "d3"})
        self.assertEqual(c.match_signals, ("exact_tsv", "pgvector"))

    def test_preview_of_apply_has_no_effects(self):
        from prospecta.dream import _call_dream_json, plan_dream

        note = NoteSnapshot(bank_id='trial', document_id='lamp', source='a', content='lamp', harmful=1)
        _, proposals = plan_dream([note], bank_id='trial', profile='task_domain', dry_run=False)
        self.assertTrue(proposals[0].auto_apply_allowed)
        self.assertFalse(proposals[0].dry_run)
        self.assertFalse(proposals[0].applied)
        payload = dict(bank_id='trial', profile='task_domain', stored={}, dry_run=False,
                       include_superseded=False, include_harmful=True, as_of=1,
                       cosine_threshold=0.9, jaccard_threshold=0.85,
                       notes=[dict(document_id='lamp', harmful=1)])
        for preview, expected in [(True, []), (False, ['feedback'])]:
            wire = _call_dream_json('prospecta_lean_dream_python', dict(payload, preview=preview))
            self.assertEqual([step['op'] for step in wire['steps']], expected)

if __name__ == "__main__":
    unittest.main()
