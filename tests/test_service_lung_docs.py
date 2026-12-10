"""Unit tests for POST /lung-memory/1 doc_get, doc_put (expected_rev CAS), doc_list, and doc_history.

Offline unit tests (Tier 1, no Postgres required). Invented examples only.
"""
from __future__ import annotations

import datetime
import json
import sys
import types
import unittest
import uuid
from contextlib import contextmanager


def _ensure_service_importable():
    """Allow importing prospecta.service in minimal environments without optional DB deps."""
    try:
        import prospecta.service  # noqa: F401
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


_ensure_service_importable()

from prospecta.docs_store import (  # noqa: E402
    DocumentNotFoundError,
    RevisionConflictError,
    RevisionIntegrityError,
    compute_reverse_delta,
    sha256_text,
)
from prospecta.service import ApiError, Service  # noqa: E402


class _FakeDocStoreMemory:
    """In-memory fake supporting doc_heads + document_revisions SQL via _pool."""

    def __init__(self):
        self._default_bank_id = "harbour-main"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 4 for _ in texts]
        self.banks = {
            "harbour-main": ("task_domain", {}),
            "harbour-ops": ("lived_experience", {}),
        }
        self.documents: dict[str, dict] = {}
        self.doc_heads: dict[tuple[str, str], dict] = {}
        self.revisions: dict[tuple[str, str, int], dict] = {}
        self.commits = 0
        self.rollbacks = 0

    @property
    def default_bank_id(self) -> str:
        return self._default_bank_id

    @property
    def _pool(self):
        mem = self
        now = datetime.datetime(2026, 3, 1, 12, 0, tzinfo=datetime.timezone.utc)

        class _Cursor:
            def __init__(self):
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
                if "from banks where bank_id = any" in s:
                    self._all = [
                        (b, mem.banks[b][0], dict(mem.banks[b][1]))
                        for b in params[0]
                        if b in mem.banks
                    ]
                elif "pg_advisory_xact_lock" in s:
                    pass
                elif "from doc_heads h join documents d on d.id = h.document_id" in s:
                    key = (params["bank_id"], params["source"])
                    head = mem.doc_heads.get(key)
                    if head is not None:
                        doc = mem.documents[head["document_id"]]
                        if "h.created_at" in s:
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
                elif s.startswith("insert into documents"):
                    doc_id = str(uuid.uuid4())
                    mem.documents[doc_id] = {
                        "id": doc_id,
                        "bank_id": params["bank_id"],
                        "source": params["source"],
                        "original_text": params["original_text"],
                        "content_hash": params["content_hash"],
                        "tags": list(params["tags"]),
                        "metadata": json.loads(params["metadata"]),
                        "versioned": True,
                    }
                    self._one = (doc_id,)
                elif s.startswith("insert into doc_heads"):
                    key = (params["bank_id"], params["source"])
                    mem.doc_heads[key] = {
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
                elif s.startswith("insert into document_revisions"):
                    rev = params.get("rev", 1)
                    key = (params["bank_id"], params["source"], rev)
                    mem.revisions[key] = {
                        "bank_id": params["bank_id"],
                        "source": params["source"],
                        "rev": rev,
                        "document_id": params["doc_id"],
                        "content_sha256": params["content_sha256"],
                        "size_bytes": params["size_bytes"],
                        "reverse_delta": "",
                        "author": params["author"],
                        "message": params["message"],
                        "metadata": json.loads(params["metadata"]),
                        "created_at": now,
                    }
                elif s.startswith("update document_revisions set reverse_delta"):
                    key = (params["bank_id"], params["source"], params["prev_rev"])
                    mem.revisions[key]["reverse_delta"] = params["reverse_delta"]
                elif s.startswith("update documents set original_text"):
                    doc = mem.documents[params["doc_id"]]
                    doc["original_text"] = params["original_text"]
                    doc["content_hash"] = params["content_hash"]
                    doc["tags"] = list(params["tags"])
                    doc["metadata"] = json.loads(params["metadata"])
                elif s.startswith("update doc_heads set head_rev"):
                    key = (params["bank_id"], params["source"])
                    head = mem.doc_heads[key]
                    head["head_rev"] = params["head_rev"]
                    head["content_hash"] = params["content_hash"]
                    head["size_bytes"] = params["size_bytes"]
                    head["metadata"] = json.loads(params["metadata"])
                    head["tags"] = list(params["tags"])
                    head["updated_at"] = now
                elif "from document_revisions where bank_id = %(bank_id)s and source = %(source)s and rev >=" in s:
                    rows = [
                        (
                            r["rev"],
                            r["content_sha256"],
                            r["size_bytes"],
                            r["reverse_delta"],
                            r["metadata"],
                            r["created_at"],
                        )
                        for (b, src, rv), r in mem.revisions.items()
                        if b == params["bank_id"]
                        and src == params["source"]
                        and params["target_rev"] <= rv < params["head_rev"]
                    ]
                    rows.sort(key=lambda x: x[0], reverse=True)
                    self._all = rows
                elif "from doc_heads where bank_id =" in s:
                    prefix = params.get("prefix")
                    if prefix is not None:
                        raw_prefix = prefix[:-1].replace("\\_", "_").replace("\\%", "%").replace("\\\\", "\\")
                        items = [
                            h for (b, src), h in mem.doc_heads.items()
                            if b == params["bank_id"] and src.startswith(raw_prefix)
                        ]
                    else:
                        items = [
                            h for (b, _), h in mem.doc_heads.items()
                            if b == params["bank_id"]
                        ]
                    items.sort(key=lambda h: h["source"])
                    off = params["offset"]
                    lim = params["limit"]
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
                        for h in items[off: off + lim]
                    ]
                elif "from document_revisions where bank_id = %(bank_id)s and source = %(source)s order by rev desc" in s:
                    items = [
                        r for (b, src, _), r in mem.revisions.items()
                        if b == params["bank_id"] and src == params["source"]
                    ]
                    items.sort(key=lambda r: r["rev"], reverse=True)
                    off = params["offset"]
                    lim = params["limit"]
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
                        for r in items[off: off + lim]
                    ]
                else:
                    raise AssertionError(f"Unexpected SQL in test fake: {sql}")

            def fetchone(self):
                return self._one

            def fetchall(self):
                return self._all

        class _Conn:
            def cursor(self):
                return _Cursor()

            def commit(self):
                mem.commits += 1

            def rollback(self):
                mem.rollbacks += 1

        class _Pool:
            @contextmanager
            def connection(self):
                yield _Conn()

        return _Pool()


class TestLungMemoryDocOps(unittest.TestCase):
    def test_lung_parse_validation(self):
        with self.assertRaises(ApiError) as ctx:
            Service.lung_parse({"op": "doc_get", "bank": "", "source": "a.md"})
        self.assertEqual(ctx.exception.status, 400)

        with self.assertRaises(ApiError):
            Service.lung_parse({"op": "doc_get", "bank": "harbour-main", "source": "a.md", "rev": 0})

        with self.assertRaises(ApiError):
            Service.lung_parse({"op": "doc_get", "bank": "harbour-main", "source": "a.md", "rev": True})

        with self.assertRaises(ApiError):
            Service.lung_parse({
                "op": "doc_put", "bank": "harbour-main", "source": "a.md", "content": "hi", "expected_rev": -1
            })

        with self.assertRaises(ApiError):
            Service.lung_parse({
                "op": "doc_put", "bank": "harbour-main", "source": "a.md", "content": "hi", "tags": [123]
            })

        with self.assertRaises(ApiError):
            Service.lung_parse({"op": "doc_list", "bank": "harbour-main", "limit": 0})

        with self.assertRaises(ApiError):
            Service.lung_parse({"op": "doc_list", "bank": "harbour-main", "offset": -1})

        with self.assertRaises(ApiError):
            Service.lung_parse({"op": "doc_history", "bank": "harbour-main", "source": ""})

    def test_doc_put_get_list_history_and_cas_conflict(self):
        mem = _FakeDocStoreMemory()
        svc = Service(mem, None, zdr_attested=True)

        # Create rev 1 with expected_rev=0
        r1 = svc.lung_memory({
            "op": "doc_put",
            "bank": "harbour-main",
            "source": "notes/plan.md",
            "content": "line 1\nline 2\n",
            "expected_rev": 0,
            "metadata": {"kind": "plan"},
            "tags": ["v1"],
            "author": "agent-a",
            "message": "initial",
        })
        self.assertEqual(r1["status"], "ok")
        self.assertEqual(r1["retention"], "attested")
        self.assertEqual(r1["result"]["rev"], 1)
        self.assertEqual(r1["result"]["status"], "created")
        self.assertEqual(r1["result"]["content_hash"], sha256_text("line 1\nline 2\n"))

        # Idempotent unchanged put does not bump rev
        r_same = svc.lung_memory({
            "op": "doc_put",
            "bank": "harbour-main",
            "source": "notes/plan.md",
            "content": "line 1\nline 2\n",
            "expected_rev": 1,
            "metadata": {"kind": "plan"},
            "tags": ["v1"],
        })
        self.assertEqual(r_same["status"], "ok")
        self.assertEqual(r_same["result"]["rev"], 1)
        self.assertEqual(r_same["result"]["status"], "unchanged")

        # Update to rev 2 with expected_rev=1
        r2 = svc.lung_memory({
            "op": "doc_put",
            "bank": "harbour-main",
            "source": "notes/plan.md",
            "content": "line 1\nline 2 edited\nline 3\n",
            "expected_rev": 1,
            "author": "agent-b",
            "message": "edit",
        })
        self.assertEqual(r2["status"], "ok")
        self.assertEqual(r2["result"]["rev"], 2)
        self.assertEqual(r2["result"]["status"], "updated")

        # Stale expected_rev=1 returns conflict with actual_rev=2
        r_conflict = svc.lung_memory({
            "op": "doc_put",
            "bank": "harbour-main",
            "source": "notes/plan.md",
            "content": "stale write",
            "expected_rev": 1,
        })
        self.assertEqual(r_conflict["status"], "conflict")
        self.assertEqual(r_conflict["expected_rev"], 1)
        self.assertEqual(r_conflict["actual_rev"], 2)
        self.assertEqual(r_conflict["retention"], "attested")

        # doc_get HEAD and historical rev=1
        g_head = svc.lung_memory({
            "op": "doc_get",
            "bank": "harbour-main",
            "source": "notes/plan.md",
        })
        self.assertEqual(g_head["status"], "ok")
        self.assertEqual(g_head["doc"]["rev"], 2)
        self.assertEqual(g_head["doc"]["head_rev"], 2)
        self.assertEqual(g_head["doc"]["content"], "line 1\nline 2 edited\nline 3\n")

        g_v1 = svc.lung_memory({
            "op": "doc_get",
            "bank": "harbour-main",
            "source": "notes/plan.md",
            "rev": 1,
        })
        self.assertEqual(g_v1["status"], "ok")
        self.assertEqual(g_v1["doc"]["rev"], 1)
        self.assertEqual(g_v1["doc"]["head_rev"], 2)
        self.assertEqual(g_v1["doc"]["content"], "line 1\nline 2\n")

        # Add a second doc and test doc_list with prefix
        svc.lung_memory({
            "op": "doc_put",
            "bank": "harbour-main",
            "source": "other/readme.md",
            "content": "hello",
        })
        lst = svc.lung_memory({
            "op": "doc_list",
            "bank": "harbour-main",
            "prefix": "notes/",
        })
        self.assertEqual(lst["status"], "ok")
        self.assertEqual([d["source"] for d in lst["docs"]], ["notes/plan.md"])

        # doc_history returns newest-first
        hist = svc.lung_memory({
            "op": "doc_history",
            "bank": "harbour-main",
            "source": "notes/plan.md",
        })
        self.assertEqual(hist["status"], "ok")
        self.assertEqual([e["rev"] for e in hist["history"]], [2, 1])
        self.assertEqual(hist["history"][0]["author"], "agent-b")
        self.assertEqual(hist["history"][1]["author"], "agent-a")

    def test_unknown_bank_and_missing_doc_scope_errors(self):
        mem = _FakeDocStoreMemory()
        svc = Service(mem, None, zdr_attested=False)

        for op_body in (
            {"op": "doc_get", "bank": "no-such-bank", "source": "a.md"},
            {"op": "doc_put", "bank": "no-such-bank", "source": "a.md", "content": "x"},
            {"op": "doc_list", "bank": "no-such-bank"},
            {"op": "doc_history", "bank": "no-such-bank", "source": "a.md"},
        ):
            res = svc.lung_memory(op_body)
            self.assertEqual(res["status"], "unavailable")
            self.assertEqual(res["reason"], "scope")
            self.assertEqual(res["retention"], "unattested")

        res_missing = svc.lung_memory({"op": "doc_get", "bank": "harbour-main", "source": "missing.md"})
        self.assertEqual(res_missing["status"], "unavailable")
        self.assertEqual(res_missing["reason"], "scope")

        res_hist_missing = svc.lung_memory({"op": "doc_history", "bank": "harbour-main", "source": "missing.md"})
        self.assertEqual(res_hist_missing["status"], "unavailable")
        self.assertEqual(res_hist_missing["reason"], "scope")

    def test_delegation_to_memory_methods_and_integrity_error(self):
        calls = []

        class _DelegatingMemory:
            _default_bank_id = "harbour-main"

            @property
            def _pool(self):
                class _Cursor:
                    def __enter__(self):
                        return self
                    def __exit__(self, *exc):
                        return False
                    def execute(self, sql, params=None):
                        self._all = [("harbour-main", "task_domain", {})]
                    def fetchall(self):
                        return self._all
                class _Conn:
                    def cursor(self):
                        return _Cursor()
                    def rollback(self):
                        pass
                class _Pool:
                    @contextmanager
                    def connection(self):
                        yield _Conn()
                return _Pool()

            def doc_get(self, *, source, rev=None, bank_id=None):
                calls.append(("doc_get", bank_id, source, rev))
                raise RevisionIntegrityError(
                    bank_id, source, rev or 1, expected_sha256="aaa", actual_sha256="bbb"
                )

            def doc_put(self, *, source, content, expected_rev=None, metadata=None, tags=None,
                        author=None, message=None, bank_id=None):
                calls.append(("doc_put", bank_id, source, expected_rev))
                raise RevisionConflictError(bank_id, source, expected_rev=expected_rev, actual_rev=4)

        svc = Service(_DelegatingMemory(), None)
        res_get = svc.lung_memory({"op": "doc_get", "bank": "harbour-main", "source": "a.md", "rev": 1})
        self.assertEqual(res_get["status"], "unavailable")
        self.assertEqual(res_get["reason"], "provider")

        res_put = svc.lung_memory({
            "op": "doc_put", "bank": "harbour-main", "source": "a.md", "content": "x", "expected_rev": 2
        })
        self.assertEqual(res_put["status"], "conflict")
        self.assertEqual(res_put["actual_rev"], 4)
        self.assertEqual(calls, [
            ("doc_get", "harbour-main", "a.md", 1),
            ("doc_put", "harbour-main", "a.md", 2),
        ])


if __name__ == "__main__":
    unittest.main()
