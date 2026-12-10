"""Unit and integration tests for configurable docs re-indexing and Memory.doc_* API."""
from __future__ import annotations

import datetime
import json
import os
import sys
import threading
import time
import types
import unittest
import uuid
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

from prospecta.docs_reindex import (  # noqa: E402
    DocsReindexer,
    ReindexResult,
    resolve_reindex_mode,
)
from prospecta.docs_store import (  # noqa: E402
    DocumentNotFoundError,
    RevisionConflictError,
)
from prospecta.memory import Memory  # noqa: E402


class _FakeDocsReindexCursor:
    def __init__(self, state: dict, lock: threading.Lock):
        self._state = state
        self._lock = lock
        self._one = None
        self._all = []
        self.rowcount = 0

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        s = " ".join(sql.split()).lower()
        self._one = None
        self._all = []
        self.rowcount = 0

        if "pg_advisory_xact_lock" in s:
            return

        with self._lock:
            if "from doc_heads h join documents d on d.id = h.document_id" in s:
                key = (params["bank_id"], params["source"])
                head = self._state["doc_heads"].get(key)
                if head is None:
                    self._one = None
                    return
                doc = self._state["documents"][head["document_id"]]
                if "h.created_at, h.updated_at" in s:
                    self._one = (
                        head["document_id"],
                        head["head_rev"],
                        head["content_hash"],
                        head["size_bytes"],
                        head["metadata"],
                        head["tags"],
                        head["created_at"],
                        head["updated_at"],
                        doc["original_text"],
                        doc["versioned"],
                    )
                else:
                    self._one = (
                        head["document_id"],
                        head["head_rev"],
                        head["content_hash"],
                        head["metadata"],
                        head["tags"],
                        doc["original_text"],
                    )
                return

            if s.startswith("insert into documents"):
                doc_id = str(uuid.uuid4())
                now = datetime.datetime(2026, 3, 1, 12, 0, 0, tzinfo=datetime.timezone.utc)
                self._state["documents"][doc_id] = {
                    "id": doc_id,
                    "bank_id": params["bank_id"],
                    "source": params["source"],
                    "original_text": params["original_text"],
                    "content_hash": params["content_hash"],
                    "tags": list(params["tags"]),
                    "document_metadata": json.loads(params["metadata"]),
                    "versioned": True,
                    "created_at": now,
                    "updated_at": now,
                }
                self._one = (doc_id,)
                return

            if s.startswith("insert into doc_heads"):
                now = datetime.datetime(2026, 3, 1, 12, 0, 0, tzinfo=datetime.timezone.utc)
                key = (params["bank_id"], params["source"])
                self._state["doc_heads"][key] = {
                    "bank_id": params["bank_id"],
                    "source": params["source"],
                    "document_id": params["doc_id"],
                    "head_rev": 1,
                    "content_hash": params["content_hash"],
                    "size_bytes": params["size_bytes"],
                    "metadata": json.loads(params["metadata"]),
                    "tags": list(params["tags"]),
                    "created_at": now,
                    "updated_at": now,
                }
                return

            if s.startswith("insert into document_revisions"):
                rev = params.get("rev", 1)
                now = datetime.datetime(2026, 3, 1, 12, 0, rev % 60, tzinfo=datetime.timezone.utc)
                key = (params["bank_id"], params["source"], rev)
                self._state["document_revisions"][key] = {
                    "bank_id": params["bank_id"],
                    "source": params["source"],
                    "rev": rev,
                    "document_id": params["doc_id"],
                    "content_sha256": params["content_sha256"],
                    "size_bytes": params["size_bytes"],
                    "reverse_delta": params.get("reverse_delta", ""),
                    "author": params["author"],
                    "message": params["message"],
                    "metadata": json.loads(params["metadata"]),
                    "created_at": now,
                }
                return

            if s.startswith("update document_revisions set reverse_delta"):
                key = (params["bank_id"], params["source"], params["prev_rev"])
                self._state["document_revisions"][key]["reverse_delta"] = params["reverse_delta"]
                return

            if s.startswith("update documents set original_text"):
                doc = self._state["documents"][params["doc_id"]]
                doc["original_text"] = params["original_text"]
                doc["content_hash"] = params["content_hash"]
                doc["tags"] = list(params["tags"])
                doc["document_metadata"] = json.loads(params["metadata"])
                doc["updated_at"] = datetime.datetime(2026, 3, 1, 12, 1, 0, tzinfo=datetime.timezone.utc)
                return

            if s.startswith("update doc_heads set head_rev"):
                key = (params["bank_id"], params["source"])
                head = self._state["doc_heads"][key]
                head["head_rev"] = params["head_rev"]
                head["content_hash"] = params["content_hash"]
                head["size_bytes"] = params["size_bytes"]
                head["metadata"] = json.loads(params["metadata"])
                head["tags"] = list(params["tags"])
                head["updated_at"] = datetime.datetime(2026, 3, 1, 12, 1, 0, tzinfo=datetime.timezone.utc)
                return

            if "from document_revisions" in s and "rev >= %(target_rev)s" in s:
                rows = [
                    r
                    for r in self._state["document_revisions"].values()
                    if r["bank_id"] == params["bank_id"]
                    and r["source"] == params["source"]
                    and params["target_rev"] <= r["rev"] < params["head_rev"]
                ]
                rows.sort(key=lambda r: r["rev"], reverse=True)
                self._all = [
                    (r["rev"], r["content_sha256"], r["size_bytes"], r["reverse_delta"], r["metadata"], r["created_at"])
                    for r in rows
                ]
                return

            if "from doc_heads" in s and "order by source asc" in s:
                rows = [h for h in self._state["doc_heads"].values() if h["bank_id"] == params["bank_id"]]
                if "prefix" in params:
                    raw_prefix = params["prefix"][:-1].replace("\\_", "_").replace("\\%", "%").replace("\\\\", "\\")
                    rows = [h for h in rows if h["source"].startswith(raw_prefix)]
                rows.sort(key=lambda h: h["source"])
                rows = rows[params["offset"] : params["offset"] + params["limit"]]
                self._all = [
                    (
                        h["bank_id"],
                        h["source"],
                        h["document_id"],
                        h["head_rev"],
                        h["content_hash"],
                        h["size_bytes"],
                        h["metadata"],
                        h["tags"],
                        h["created_at"],
                        h["updated_at"],
                    )
                    for h in rows
                ]
                return

            if "from document_revisions" in s and "order by rev desc" in s:
                rows = [
                    r
                    for r in self._state["document_revisions"].values()
                    if r["bank_id"] == params["bank_id"] and r["source"] == params["source"]
                ]
                rows.sort(key=lambda r: r["rev"], reverse=True)
                rows = rows[params["offset"] : params["offset"] + params["limit"]]
                self._all = [
                    (
                        r["bank_id"],
                        r["source"],
                        r["rev"],
                        r["document_id"],
                        r["content_sha256"],
                        r["size_bytes"],
                        r["author"],
                        r["message"],
                        r["metadata"],
                        r["created_at"],
                    )
                    for r in rows
                ]
                return

            if s.startswith("delete from memory_items where document_id"):
                doc_id = params["doc"]
                before = len(self._state["memory_items"])
                self._state["memory_items"] = [
                    it for it in self._state["memory_items"] if it["document_id"] != doc_id
                ]
                self.rowcount = before - len(self._state["memory_items"])
                return

            if s.startswith("insert into memory_items"):
                self._state["memory_items"].append(
                    {
                        "bank_id": params["bank_id"],
                        "document_id": params["doc"],
                        "content": params["content"],
                        "original_chunk": params["orig"],
                        "kind": params["kind"],
                        "ordinal": params["ordinal"],
                        "tags": list(params["tags"]),
                        "metadata": json.loads(params["metadata"]),
                    }
                )
                self.rowcount = 1
                return

        raise AssertionError(f"Unhandled SQL in fake cursor: {sql}")

    def fetchone(self):
        return self._one

    def fetchall(self):
        return self._all


class _FakePool:
    def __init__(self):
        self.state = {
            "documents": {},
            "doc_heads": {},
            "document_revisions": {},
            "memory_items": [],
        }
        self._lock = threading.Lock()
        self.commits = 0
        self.rollbacks = 0
        self.closed = False

    @contextmanager
    def connection(self):
        pool = self

        class _Conn:
            def cursor(self):
                return _FakeDocsReindexCursor(pool.state, pool._lock)

            def commit(self):
                pool.commits += 1

            def rollback(self):
                pool.rollbacks += 1

        yield _Conn()

    def close(self):
        self.closed = True


def _make_memory(*, embed=None, docs_reindex_mode="sync"):
    mem = Memory.__new__(Memory)
    mem._default_bank_id = "ctx"
    mem._embed = embed
    mem._pool = _FakePool()
    mem._sweeper_thread = None
    mem._sweeper_config = None
    mem._tracer = None
    mem._docs_reindex_mode = resolve_reindex_mode(docs_reindex_mode)
    mem._docs_reindexer = None
    return mem


def _stub_embed(texts: list[str]) -> list[list[float]]:
    return [[float(len(t)), 1.0, 0.0, 0.0] for t in texts]


class DocsReindexTests(unittest.TestCase):
    def test_resolve_reindex_mode_defaults_env_and_validation(self):
        old = os.environ.pop("PROSPECTA_DOCS_REINDEX_MODE", None)
        try:
            self.assertEqual(resolve_reindex_mode(None), "sync")
            self.assertEqual(resolve_reindex_mode("  ASYNC "), "async")
            self.assertEqual(resolve_reindex_mode("none"), "none")

            os.environ["PROSPECTA_DOCS_REINDEX_MODE"] = "async"
            self.assertEqual(resolve_reindex_mode(None), "async")
            self.assertEqual(resolve_reindex_mode("none"), "none")

            self.assertEqual(resolve_reindex_mode("   "), "sync")

            os.environ["PROSPECTA_DOCS_REINDEX_MODE"] = "   "
            self.assertEqual(resolve_reindex_mode(None), "sync")

            os.environ["PROSPECTA_DOCS_REINDEX_MODE"] = "bogus"
            with self.assertRaises(ValueError):
                resolve_reindex_mode(None)

            with self.assertRaises(ValueError):
                resolve_reindex_mode("invalid")
            with self.assertRaises(ValueError):
                resolve_reindex_mode(123)  # type: ignore[arg-type]
        finally:
            if old is None:
                os.environ.pop("PROSPECTA_DOCS_REINDEX_MODE", None)
            else:
                os.environ["PROSPECTA_DOCS_REINDEX_MODE"] = old

    def test_doc_put_sync_reindexes_memory_items_and_supports_get_list_history(self):
        embed_calls = []

        def tracking_embed(texts):
            embed_calls.append(list(texts))
            return _stub_embed(texts)

        mem = _make_memory(embed=tracking_embed, docs_reindex_mode="sync")
        try:
            r1 = mem.doc_put(
                "notes/alpha.md",
                "first paragraph\n\nsecond paragraph",
                tags=["t1"],
                metadata={"project": "p1"},
                author="agent-a",
                message="init",
            )
            self.assertEqual(r1.status, "created")
            self.assertEqual(r1.rev, 1)
            self.assertEqual(len(embed_calls), 1)
            self.assertEqual(len(mem._pool.state["memory_items"]), 1)

            # Unchanged put does not re-embed or bump revision
            r1_same = mem.doc_put(
                "notes/alpha.md",
                "first paragraph\n\nsecond paragraph",
                tags=["t1"],
                metadata={"project": "p1"},
            )
            self.assertEqual(r1_same.status, "unchanged")
            self.assertEqual(len(embed_calls), 1)

            # Update replaces memory_items for the document
            r2 = mem.doc_put(
                "notes/alpha.md",
                "updated body content",
                expected_rev=1,
                author="agent-b",
                message="update",
            )
            self.assertEqual(r2.status, "updated")
            self.assertEqual(r2.rev, 2)
            self.assertEqual(len(embed_calls), 2)
            items = mem._pool.state["memory_items"]
            self.assertEqual(len(items), 1)
            self.assertEqual(items[0]["content"], "updated body content")

            # doc_get HEAD and historical rev
            self.assertEqual(mem.doc_get("notes/alpha.md").content, "updated body content")
            self.assertEqual(
                mem.doc_get("notes/alpha.md", rev=1).content,
                "first paragraph\n\nsecond paragraph",
            )

            # doc_list & doc_history
            self.assertEqual([h.source for h in mem.doc_list(prefix="notes/")], ["notes/alpha.md"])
            self.assertEqual([e.rev for e in mem.doc_history("notes/alpha.md")], [2, 1])

            with self.assertRaises(RevisionConflictError):
                mem.doc_put("notes/alpha.md", "stale", expected_rev=1)
            with self.assertRaises(DocumentNotFoundError):
                mem.doc_get("notes/missing.md")
        finally:
            mem.close()
        self.assertTrue(mem._pool.closed)

    def test_doc_put_none_mode_skips_embedding_and_memory_items(self):
        mem = _make_memory(embed=None, docs_reindex_mode="none")
        try:
            r = mem.doc_put("notes/no-index.md", "hello world")
            self.assertEqual(r.status, "created")
            self.assertEqual(r.rev, 1)
            self.assertEqual(mem._pool.state["memory_items"], [])
            self.assertEqual(mem.doc_get("notes/no-index.md").content, "hello world")
        finally:
            mem.close()

    def test_doc_put_sync_or_async_without_embed_raises(self):
        mem = _make_memory(embed=None, docs_reindex_mode="sync")
        try:
            with self.assertRaises(RuntimeError):
                mem.doc_put("notes/err.md", "hello")
            with self.assertRaises(RuntimeError):
                mem.doc_put("notes/err.md", "hello", reindex="async")
        finally:
            mem.close()

    def test_doc_put_async_reindexes_in_background_and_coalesces(self):
        gate = threading.Event()
        seen_texts = []

        def slow_first_embed(texts):
            seen_texts.append(list(texts))
            if len(seen_texts) == 1:
                gate.wait(timeout=2.0)
            return _stub_embed(texts)

        mem = _make_memory(embed=slow_first_embed, docs_reindex_mode="async")
        try:
            r1 = mem.doc_put("notes/async.md", "rev one")
            self.assertEqual(r1.status, "created")
            # Immediately queue rev 2 and rev 3 while rev 1 is running or queued
            r2 = mem.doc_put("notes/async.md", "rev two", expected_rev=1)
            r3 = mem.doc_put("notes/async.md", "rev three", expected_rev=2)
            self.assertEqual(r2.rev, 2)
            self.assertEqual(r3.rev, 3)

            gate.set()
            results = mem.flush_docs_reindex(timeout=5.0)
            statuses = [res.status for res in results]
            # rev 3 may already have finished before flush() snapshotted _pending;
            # either flush saw an "indexed" result or stats()["completed"] >= 1.
            reindexer_stats = mem._get_docs_reindexer().stats()
            self.assertTrue(
                "indexed" in statuses or reindexer_stats["completed"] >= 1,
                f"expected indexed result or completed>=1, got statuses={statuses!r}, stats={reindexer_stats!r}",
            )
            # Final memory_items must reflect rev 3
            items = mem._pool.state["memory_items"]
            self.assertEqual(len(items), 1)
            self.assertEqual(items[0]["content"], "rev three")
        finally:
            mem.shutdown()

    def test_async_reindexer_isolates_worker_errors(self):
        def failing_embed(texts):
            raise RuntimeError("embedder down")

        mem = _make_memory(embed=failing_embed, docs_reindex_mode="async")
        try:
            mem.doc_put("notes/fail.md", "body")
            results = mem.flush_docs_reindex(timeout=5.0)
            self.assertEqual(len(results), 1)
            self.assertEqual(results[0].status, "failed")
            self.assertIn("embedder down", results[0].error or "")
            self.assertEqual(mem._get_docs_reindexer().stats()["failed"], 1)
        finally:
            mem.close()

    def test_invalid_bank_id_rejected(self):
        mem = _make_memory(embed=_stub_embed, docs_reindex_mode="none")
        try:
            with self.assertRaises(ValueError):
                mem.doc_put("a.md", "x", bank_id="bad bank!")
            with self.assertRaises(ValueError):
                mem.doc_get("a.md", bank_id="bad bank!")
            with self.assertRaises(ValueError):
                mem.doc_list(bank_id="bad bank!")
            with self.assertRaises(ValueError):
                mem.doc_history("a.md", bank_id="bad bank!")
        finally:
            mem.close()


# ------------------------------------------------------------------ Postgres integration (Tier 2)


def test_memory_docs_and_reindex_postgres(fresh_db):
    import psycopg
    from tests._stub_embedder import EMBED_DIM, stub_embed

    mem = Memory(
        database_url=fresh_db,
        bank_id="ctx-bank",
        embed=stub_embed,
        docs_reindex_mode="sync",
    )
    try:
        mem.create_bank("ctx-bank", embedding_dim=EMBED_DIM)
        r1 = mem.doc_put("guides/intro.md", "hello world v1", author="u1", message="init")
        assert r1.status == "created"
        assert r1.rev == 1

        with psycopg.connect(fresh_db) as conn:
            cnt = conn.execute(
                "SELECT COUNT(*) FROM memory_items WHERE document_id = %s::uuid",
                (r1.document_id,),
            ).fetchone()[0]
            assert cnt == 1

        r2 = mem.doc_put(
            "guides/intro.md",
            "hello world v2",
            expected_rev=1,
            reindex="async",
        )
        assert r2.status == "updated"
        assert r2.rev == 2
        mem.flush_docs_reindex(timeout=5.0)

        assert mem.doc_get("guides/intro.md").content == "hello world v2"
        assert mem.doc_get("guides/intro.md", rev=1).content == "hello world v1"
        assert [h.source for h in mem.doc_list(prefix="guides/")] == ["guides/intro.md"]
        assert [e.rev for e in mem.doc_history("guides/intro.md")] == [2, 1]

        r3 = mem.doc_put(
            "guides/other.md",
            "unindexed doc",
            reindex="none",
        )
        assert r3.status == "created"
        with psycopg.connect(fresh_db) as conn:
            cnt3 = conn.execute(
                "SELECT COUNT(*) FROM memory_items WHERE document_id = %s::uuid",
                (r3.document_id,),
            ).fetchone()[0]
            assert cnt3 == 0
    finally:
        mem.shutdown()
