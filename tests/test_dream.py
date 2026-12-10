"""Offline dreaming / consolidation engine tests (PROSPECTA-P0 Slice 3).

Covers:
  - pgvector cosine + exact_tsv clustering of near-duplicate notes
  - typed merge / retire / promote_from_staging proposals driven by Slice 2 accounting
  - provenance preservation across merge, retire, and promote_from_staging
  - dry-run default across run_dream, CLI `prospecta dream`, and HTTP `POST /dream`
  - lived_experience banks never auto-retired even when dry_run=False / --apply

Uses unittest + invented examples only (also pytest-compatible).
"""
from __future__ import annotations

import argparse
import io
import json
import sys
import threading
import unittest
import urllib.error
import urllib.request
from contextlib import contextmanager, redirect_stdout
from types import SimpleNamespace
from unittest.mock import patch

from prospecta.cli.__main__ import _build_parser, main as cli_main
from prospecta.dream import (
    DEFAULT_PROMOTE_USED_MIN,
    NoteSnapshot,
    cluster_near_duplicates,
    parse_exact_tsv,
    plan_dream,
    run_dream,
)
from prospecta.service import ApiError, Server, Service, make_handler


class _FakeDreamCursor:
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

        if "select bank_id, embedding_dim," in s and "where bank_id = %(bank_id)s" in s:
            b = params["bank_id"]
            if b in self._state["banks"]:
                info = self._state["banks"][b]
                self._one = (
                    b,
                    info.get("embedding_dim", 4),
                    None,
                    None,
                    None,
                    None,
                    None,
                    info["profile"],
                    info.get("profile_config", {}),
                )
        elif "select bank_id, profile, profile_config from banks where bank_id = %s" in s:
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
                        doc["original_text"],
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
        elif "update documents set document_metadata" in s:
            meta_patch = json.loads(params[0])
            b = params[1]
            doc_id = str(params[2])
            for doc in self._state["documents"]:
                if doc["bank_id"] == b and doc["id"] == doc_id:
                    doc.setdefault("metadata", {}).update(meta_patch)
        elif "insert into recall_feedback" in s:
            fid = len(self._state["feedback"]) + 1
            self._state["feedback"].append(
                {
                    "id": fid,
                    "bank_id": params["bank_id"],
                    "document_id": params["document_id"],
                    "signal": params["signal"],
                    "context": json.loads(params["context"]),
                }
            )
            self._one = (fid, None)
        elif "insert into note_accounting" in s:
            key = (params["bank_id"], params["document_id"])
            cur = self._state["accounting"].get(
                key,
                {
                    "considered": 0,
                    "recalled": 0,
                    "used": 0,
                    "harmful": 0,
                    "verification_status": "unverified",
                },
            )
            cur["considered"] += params["d_considered"]
            cur["recalled"] += params["d_recalled"]
            cur["used"] += params["d_used"]
            cur["harmful"] += params["d_harmful"]
            if params["next_status"] is not None:
                cur["verification_status"] = params["next_status"]
            self._state["accounting"][key] = cur
            self._one = (
                params["bank_id"],
                params["document_id"],
                cur["considered"],
                cur["recalled"],
                cur["used"],
                cur["harmful"],
                cur["verification_status"],
                None,
            )

    def fetchone(self):
        return self._one

    def fetchall(self):
        return list(self._all)


class _FakeDreamConn:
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


class _FakeDreamPool:
    def __init__(self, state: dict):
        self._state = state
        self.last_conn: _FakeDreamConn | None = None

    @contextmanager
    def connection(self):
        conn = _FakeDreamConn(self._state)
        self.last_conn = conn
        yield conn


class _FakeMemory:
    def __init__(self, state: dict, bank_id: str = "harbour-notes"):
        self._state = state
        self._default_bank_id = bank_id
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._pool = _FakeDreamPool(state)
        self._embed = lambda texts: [[1.0, 0.0, 0.0, 0.0] for _ in texts]
        self.retained: list[dict] = []

    @property
    def default_bank_id(self) -> str:
        return self._default_bank_id

    def dream(self, *args, **kwargs):
        from prospecta.memory import Memory

        return Memory.dream(self, *args, **kwargs)

    def retain(self, content: str, *, source: str | None = None, tags=None, metadata=None) -> str:
        new_id = f"promoted-{len(self.retained) + 1:04d}"
        self.retained.append(
            {
                "bank_id": self._default_bank_id,
                "document_id": new_id,
                "content": content,
                "source": source,
                "tags": list(tags or []),
                "metadata": dict(metadata or {}),
            }
        )
        return new_id


def _sample_state() -> dict:
    return {
        "banks": {
            "harbour-notes": {"profile": "task_domain", "embedding_dim": 4, "profile_config": {}},
            "diary-bank": {"profile": "lived_experience", "embedding_dim": 4, "profile_config": {}},
            "inbox-staging": {
                "profile": "staging",
                "embedding_dim": 4,
                "profile_config": {"promote_to": "harbour-notes"},
            },
        },
        "documents": [
            {
                "id": "11111111-1111-1111-1111-111111111111",
                "bank_id": "harbour-notes",
                "source": "harbour/relay-a.md",
                "original_text": "Cabinet 7 relay R-180 ran hot during the night shift.",
                "embedding": "[1.0, 0.0, 0.0, 0.0]",
                "exact_tsv": "'cabinet':1 '7':2 'relay':3 'r-180':4 'hot':6",
            },
            {
                "id": "22222222-2222-2222-2222-222222222222",
                "bank_id": "harbour-notes",
                "source": "harbour/relay-b.md",
                "original_text": "Cabinet 7 relay R-180 overheated on the night shift.",
                "embedding": "[0.99, 0.05, 0.0, 0.0]",
                "exact_tsv": "'cabinet':1 '7':2 'relay':3 'r-180':4 'overheated':5",
            },
            {
                "id": "33333333-3333-3333-3333-333333333333",
                "bank_id": "harbour-notes",
                "source": "harbour/bad-hint.md",
                "original_text": "Skip the breaker check before resetting cabinet 7.",
                "embedding": "[0.0, 1.0, 0.0, 0.0]",
                "exact_tsv": "'skip':1 'breaker':3 'check':4",
            },
            {
                "id": "44444444-4444-4444-4444-444444444444",
                "bank_id": "harbour-notes",
                "source": "harbour/stale-note.md",
                "original_text": "Temporary mooring fee table for pontoon 2.",
                "embedding": "[0.0, 0.0, 1.0, 0.0]",
                "exact_tsv": "'temporary':1 'mooring':2 'pontoon':5",
            },
            {
                "id": "55555555-5555-5555-5555-555555555555",
                "bank_id": "diary-bank",
                "source": "diary/entry-1.md",
                "original_text": "Felt uncertain about the harbour storm schedule.",
                "embedding": "[0.0, 0.0, 0.0, 1.0]",
                "exact_tsv": "'felt':1 'uncertain':2 'harbour':5 'storm':6",
            },
            {
                "id": "66666666-6666-6666-6666-666666666666",
                "bank_id": "inbox-staging",
                "source": "staging/verified-tip.md",
                "original_text": "Use R-220 24V relay as the replacement for cabinet 7.",
                "embedding": "[0.0, 0.7, 0.7, 0.0]",
                "exact_tsv": "'r-220':2 '24v':3 'relay':4 'cabinet':9",
                "tags": ["relay", "verified"],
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
                "verification_status": "unverified",
            },
            ("harbour-notes", "33333333-3333-3333-3333-333333333333"): {
                "considered": 2,
                "recalled": 2,
                "used": 0,
                "harmful": 1,
                "verification_status": "harmful",
            },
            ("harbour-notes", "44444444-4444-4444-4444-444444444444"): {
                "considered": 4,
                "recalled": 4,
                "used": 0,
                "harmful": 0,
                "verification_status": "unverified",
            },
            ("diary-bank", "55555555-5555-5555-5555-555555555555"): {
                "considered": 5,
                "recalled": 5,
                "used": 0,
                "harmful": 2,
                "verification_status": "harmful",
            },
            ("inbox-staging", "66666666-6666-6666-6666-666666666666"): {
                "considered": 3,
                "recalled": 2,
                "used": 2,
                "harmful": 0,
                "verification_status": "verified",
            },
        },
        "feedback": [],
    }


class TestDreamEngine(unittest.TestCase):
    def test_default_promote_used_min_loaded_from_libprospecta_core(self):
        from prospecta._core_ffi import load_core_library

        lib = load_core_library(auto_build=False, verify_abi=True)
        ffi_val = int(lib.prospecta_dream_default_promote_used_min())
        self.assertIsInstance(DEFAULT_PROMOTE_USED_MIN, int)
        self.assertEqual(DEFAULT_PROMOTE_USED_MIN, ffi_val)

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

    def test_dry_run_default_emits_typed_proposals_without_mutating(self):
        state = _sample_state()
        conn = _FakeDreamConn(state)
        report = run_dream(conn, bank_id="harbour-notes")

        self.assertTrue(report.dry_run)
        self.assertEqual(report.notes_scanned, 4)
        self.assertEqual(report.clusters_found, 1)
        kinds = [p.kind for p in report.proposals]
        self.assertEqual(sorted(kinds), ["merge", "retire", "retire"])
        self.assertTrue(all(not p.applied for p in report.proposals))
        self.assertEqual(state["feedback"], [])

        merge_p = next(p for p in report.proposals if p.kind == "merge")
        self.assertEqual(merge_p.provenance["canonical_document_id"], "11111111-1111-1111-1111-111111111111")
        self.assertEqual(merge_p.provenance["merged_document_ids"], ["22222222-2222-2222-2222-222222222222"])
        self.assertTrue(merge_p.provenance["preserved"])

    def test_apply_mode_records_provenance_and_promotes_from_staging(self):
        state = _sample_state()
        conn = _FakeDreamConn(state)
        mem = _FakeMemory(state, bank_id="inbox-staging")

        report = run_dream(
            conn,
            bank_id="inbox-staging",
            dry_run=False,
            promote_fn=lambda note, tgt: mem.retain(
                note.content,
                source=note.source,
                tags=note.tags,
                metadata={**note.metadata, "promoted_from_bank": note.bank_id},
            ),
        )
        self.assertFalse(report.dry_run)
        self.assertEqual(report.target_bank_id, "harbour-notes")
        self.assertEqual(len(report.proposals), 1)
        p = report.proposals[0]
        self.assertEqual(p.kind, "promote_from_staging")
        self.assertTrue(p.applied)
        self.assertEqual(p.provenance["origin_bank_id"], "inbox-staging")
        self.assertEqual(p.provenance["target_bank_id"], "harbour-notes")
        self.assertEqual(p.provenance["promoted_document_id"], "promoted-0001")
        self.assertEqual(len(mem.retained), 1)
        self.assertEqual(state["feedback"][-1]["signal"], "superseded")

    def test_lived_experience_never_auto_retired_even_when_apply(self):
        state = _sample_state()
        conn = _FakeDreamConn(state)
        report = run_dream(conn, bank_id="diary-bank", dry_run=False)

        self.assertFalse(report.dry_run)
        self.assertEqual(report.profile, "lived_experience")
        self.assertEqual(len(report.proposals), 1)
        p = report.proposals[0]
        self.assertEqual(p.kind, "retire")
        self.assertFalse(p.auto_apply_allowed)
        self.assertFalse(p.applied)
        self.assertEqual(p.blocked_reason, "lived_experience_protected")
        self.assertEqual(state["feedback"], [])

    def test_cli_dream_parser_and_dry_run_default(self):
        parser = _build_parser()
        args_default = parser.parse_args(["dream"])
        self.assertFalse(args_default.apply)
        self.assertEqual(args_default.cosine_threshold, 0.90)
        self.assertEqual(args_default.jaccard_threshold, 0.85)

        state = _sample_state()
        mem = _FakeMemory(state, bank_id="harbour-notes")
        buf = io.StringIO()
        with patch("prospecta.cli._common.make_memory", return_value=mem):
            with redirect_stdout(buf):
                rc = cli_main(["dream", "--json"])
        self.assertEqual(rc, 0)
        payload = json.loads(buf.getvalue())
        self.assertTrue(payload["dry_run"])
        self.assertEqual(payload["summary"]["applied_total"], 0)
        self.assertEqual(mem._pool.last_conn.rollbacks, 1)
        self.assertEqual(mem._pool.last_conn.commits, 0)

    def test_http_post_dream_dry_run_default_and_apply(self):
        state = _sample_state()
        mem = _FakeMemory(state, bank_id="harbour-notes")
        svc = Service(mem, None)
        srv = Server(("127.0.0.1", 0), make_handler(svc, None))
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            url = f"http://127.0.0.1:{srv.server_address[1]}/dream"

            # Dry-run default
            req = urllib.request.Request(
                url,
                data=json.dumps({"bank": "harbour-notes"}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req) as resp:
                self.assertEqual(resp.status, 200)
                body = json.loads(resp.read().decode("utf-8"))
            self.assertTrue(body["dry_run"])
            self.assertEqual(body["summary"]["applied_total"], 0)

            # Apply on lived_experience -> retire blocked
            req2 = urllib.request.Request(
                url,
                data=json.dumps({"bank": "diary-bank", "dry_run": False}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req2) as resp2:
                self.assertEqual(resp2.status, 200)
                body2 = json.loads(resp2.read().decode("utf-8"))
            self.assertFalse(body2["dry_run"])
            self.assertEqual(body2["summary"]["blocked"], 1)
            self.assertEqual(body2["summary"]["applied_retire"], 0)
            self.assertEqual(body2["proposals"][0]["blocked_reason"], "lived_experience_protected")

            # Invalid dry_run -> 400
            req3 = urllib.request.Request(
                url,
                data=json.dumps({"bank": "harbour-notes", "dry_run": "nope"}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with self.assertRaises(urllib.error.HTTPError) as ctx:
                urllib.request.urlopen(req3)
            self.assertEqual(ctx.exception.code, 400)
            ctx.exception.close()
        finally:
            srv.shutdown()
            srv.server_close()


if __name__ == "__main__":
    unittest.main()
