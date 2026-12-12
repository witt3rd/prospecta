"""Unit + Postgres integration tests for product-agnostic extensions and PROSPECTA_SCHEMA=prospecta."""

from __future__ import annotations

import json
import os
import unittest

import psycopg

from prospecta.db.migrate import run_migrations
from prospecta.db.schema import scoped_url
from prospecta.extensions import (
    AclFilter,
    PromotionAttestation,
    VisibilityScope,
    advance_dream_watermark,
    can_read,
    is_visible,
    merge_entity_records,
    promote_overlay_doc,
    query_closed_subgraph,
    query_visible_documents,
    soft_retract_source,
    strict_scope_meet,
)


class TestExtensionsUnit(unittest.TestCase):
    def test_acl_confined_noninterference(self) -> None:
        alice = AclFilter(principal="alice", authorized_scopes=("scope-a",), allow_shared=True)
        bob = AclFilter(principal="bob", authorized_scopes=("scope-a",), allow_shared=True)
        private = VisibilityScope("confined", principals=("alice",))
        self.assertTrue(can_read(alice, private))
        self.assertFalse(can_read(bob, private))

    def test_strict_scope_meet_never_escalates(self) -> None:
        s1 = VisibilityScope("confined", principals=("alice", "carol"))
        s2 = VisibilityScope("confined", principals=("alice", "bob"))
        meet = strict_scope_meet(s1, s2)
        self.assertEqual(meet, VisibilityScope("confined", principals=("alice",)))
        self.assertEqual(
            strict_scope_meet(
                VisibilityScope("scoped", scope_id="a"),
                VisibilityScope("scoped", scope_id="b"),
            ),
            VisibilityScope("confined", principals=()),
        )

    def test_provenance_soft_retraction(self) -> None:
        prov = [{"source_key": "src-1", "content_hash": "abc"}]
        self.assertTrue(is_visible("active", prov, set()))
        self.assertFalse(is_visible("active", prov, {"src-1"}))
        self.assertFalse(is_visible("disputed", prov, set()))
        self.assertFalse(is_visible("retracted", prov, set()))

    def test_promotion_requires_all_four_gates(self) -> None:
        ok = PromotionAttestation(True, True, True, True)
        bad = PromotionAttestation(True, True, False, True)
        self.assertTrue(ok.is_valid())
        self.assertFalse(bad.is_valid())


@unittest.skipUnless(
    os.environ.get("PROSPECTA_TEST_PG_URL") and not os.environ.get("PROSPECTA_TIER1"),
    "requires PROSPECTA_TEST_PG_URL and non-tier1 mode",
)
class TestExtensionsSharedSchemaPostgres(unittest.TestCase):
    def setUp(self) -> None:
        self.dsn = os.environ["PROSPECTA_TEST_PG_URL"]
        self.schema = os.environ.get("PROSPECTA_SCHEMA", "prospecta")
        run_migrations(self.dsn, schema=self.schema)
        self.conn = psycopg.connect(scoped_url(self.dsn, self.schema))

    def tearDown(self) -> None:
        self.conn.close()

    def test_shared_schema_and_all_four_extensions(self) -> None:
        bank = "test_ext_bank"
        with self.conn.cursor() as cur:
            # Verify tables landed in the dedicated schema, not public
            cur.execute(
                """
                SELECT table_schema FROM information_schema.tables
                WHERE table_name = 'retracted_sources'
                """
            )
            schemas = [r[0] for r in cur.fetchall()]
            self.assertIn(self.schema, schemas)

            cur.execute("DELETE FROM banks WHERE bank_id = %s", (bank,))
            cur.execute(
                "INSERT INTO banks (bank_id, embedding_dim) VALUES (%s, %s)",
                (bank, 4),
            )

            # 1 & 2: Documents with ACL + provenance + soft-retraction
            cur.execute(
                """
                INSERT INTO documents (bank_id, source, original_text, content_hash, visibility_scope, acl_principals, scope_id, standing, provenance_refs)
                VALUES
                  (%s, 'd-shared', 'Shared text', 'hash-shared', 'shared', '{}', NULL, 'active', %s::jsonb),
                  (%s, 'd-private', 'Private text', 'hash-private', 'confined', ARRAY['alice'], NULL, 'active', %s::jsonb),
                  (%s, 'd-scoped', 'Scoped text', 'hash-scoped', 'scoped', '{}', 'proj-1', 'active', %s::jsonb)
                RETURNING id::text
                """,
                (
                    bank,
                    json.dumps([{"source_key": "k-shared", "content_hash": "h1"}]),
                    bank,
                    json.dumps([{"source_key": "k-priv", "content_hash": "h2"}]),
                    bank,
                    json.dumps([{"source_key": "k-scoped", "content_hash": "h3"}]),
                ),
            )
            shared_doc_id = cur.fetchone()[0]
            self.conn.commit()

        alice = AclFilter(principal="alice", authorized_scopes=("proj-1",), allow_shared=True)
        bob = AclFilter(principal="bob", authorized_scopes=(), allow_shared=True)

        self.assertEqual(
            [d["source"] for d in query_visible_documents(self.conn, bank, alice)],
            ["d-private", "d-scoped", "d-shared"],
        )
        self.assertEqual(
            [d["source"] for d in query_visible_documents(self.conn, bank, bob)],
            ["d-shared"],
        )

        # Soft-retract k-shared: hides d-shared without hard-deleting it
        soft_retract_source(self.conn, bank, "k-shared", reason="superseded")
        self.assertEqual([d["source"] for d in query_visible_documents(self.conn, bank, bob)], [])

        # 3: Closed-subgraph KG + scope-meet entity merge
        with self.conn.cursor() as cur:
            cur.execute(
                """
                INSERT INTO memory_entities (bank_id, name, norm, etype, visibility_scope, acl_principals, provenance_refs)
                VALUES
                  (%s, 'Team Alpha', 'team alpha', 'team', 'shared', '{}', %s::jsonb),
                  (%s, 'Alice Private', 'alice private', 'person', 'confined', ARRAY['alice'], %s::jsonb)
                RETURNING id::text
                """,
                (
                    bank,
                    json.dumps([{"source_key": "e1", "content_hash": "he1"}]),
                    bank,
                    json.dumps([{"source_key": "e2", "content_hash": "he2"}]),
                ),
            )
            n1_id = cur.fetchone()[0]
            cur.execute(
                "SELECT id::text FROM memory_entities WHERE bank_id = %s AND norm = 'alice private'",
                (bank,),
            )
            n2_id = cur.fetchone()[0]
            cur.execute(
                """
                INSERT INTO entity_links (bank_id, src_entity_id, dst_entity_id, relation, visibility_scope)
                VALUES (%s, %s::uuid, %s::uuid, 'member_of', 'shared')
                """,
                (bank, n1_id, n2_id),
            )
            self.conn.commit()

        # Bob sees n1 only, and ZERO dangling edges to hidden n2
        bob_sub = query_closed_subgraph(self.conn, bank, bob)
        self.assertEqual(len(bob_sub["nodes"]), 1)
        self.assertEqual(len(bob_sub["edges"]), 0)

        # Alice sees both nodes and the edge
        alice_sub = query_closed_subgraph(self.conn, bank, alice)
        self.assertEqual(len(alice_sub["nodes"]), 2)
        self.assertEqual(len(alice_sub["edges"]), 1)

        # Merging n2 (confined ['alice']) into n1 (shared) yields confined ['alice'] + unioned provenance
        merged = merge_entity_records(self.conn, bank, n1_id, n2_id)
        self.assertEqual(merged["visibility_scope"], "confined")
        self.assertEqual(merged["acl_principals"], ["alice"])
        self.assertEqual(len(merged["provenance_refs"]), 2)

        # 4: CoW 4-gate promotion & watermarked dream rollup
        with self.conn.cursor() as cur:
            cur.execute(
                """
                INSERT INTO doc_heads (bank_id, source, document_id, head_rev, content_hash, size_bytes)
                VALUES (%s, 'POLICY.md', %s::uuid, 1, repeat('a', 64), 8)
                """,
                (bank, shared_doc_id),
            )
            self.conn.commit()

        self.assertFalse(
            promote_overlay_doc(
                self.conn, bank, "POLICY.md", "base_bank", "POLICY.md",
                PromotionAttestation(True, True, False, True),
            )
        )
        self.assertTrue(
            promote_overlay_doc(
                self.conn, bank, "POLICY.md", "base_bank", "POLICY.md",
                PromotionAttestation(True, True, True, True),
            )
        )

        wm1, elig1 = advance_dream_watermark(self.conn, bank, "child_bank", [10, 25, 40])
        self.assertEqual(wm1, 40)
        self.assertEqual(elig1, [10, 25, 40])
        # Watermark idempotence: re-running with same seqs is a no-op
        wm2, elig2 = advance_dream_watermark(self.conn, bank, "child_bank", [10, 25, 40])
        self.assertEqual(wm2, 40)
        self.assertEqual(elig2, [])


if __name__ == "__main__":
    unittest.main()
