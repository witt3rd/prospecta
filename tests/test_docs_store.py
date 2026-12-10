"""Migration 0023 (doc_heads, document_revisions, scoped content_hash) and reverse-delta docs_store."""
from __future__ import annotations

import datetime
import json
import re
import uuid
from pathlib import Path

import pytest

from prospecta.docs_store import (
    DocumentNotFoundError,
    RevisionConflictError,
    RevisionIntegrityError,
    apply_reverse_delta,
    compute_reverse_delta,
    doc_get,
    doc_history,
    doc_list,
    doc_put,
    sha256_text,
)

MIGRATION_0023 = (
    Path(__file__).resolve().parent.parent
    / "prospecta"
    / "db"
    / "migrations"
    / "0023_versioned_docs.sql"
)


# ------------------------------------------------------------------ Migration 0023 (Tier 1)


def test_migration_0023_defines_doc_heads_revisions_and_scoped_content_hash():
    sql = MIGRATION_0023.read_text(encoding="utf-8")
    norm = " ".join(re.sub(r"--[^\n]*", "", sql).split()).lower()
    assert "add column if not exists versioned boolean not null default false" in norm
    assert "drop constraint if exists documents_bank_id_content_hash_key" in norm
    assert "create unique index if not exists documents_bank_unversioned_content_hash_uidx" in norm
    assert "where versioned = false" in norm
    assert "create unique index if not exists documents_bank_versioned_source_uidx" in norm
    assert "where versioned = true" in norm
    assert "create table if not exists doc_heads" in norm
    assert "create table if not exists document_revisions" in norm
    assert "reverse_delta" in norm
    assert "content_sha256" in norm


# ------------------------------------------------------------------ Pure-Python reverse-delta (Tier 1)


@pytest.mark.parametrize(
    "old_text,new_text",
    [
        ("", ""),
        ("", "hello\nworld\n"),
        ("hello\nworld\n", ""),
        ("line 1\nline 2\nline 3\n", "line 1\nline TWO\nline 3\n"),
        ("no trailing newline", "no trailing newline\nadded line"),
        ("alpha\nbeta\ngamma", "alpha\ndelta\nepsilon\ngamma\nzeta"),
        ("unicode: café ☕\nemoji: 🚀", "unicode: café ☕\nemoji: 🛰️\nextra"),
        ("only\nidentical\nlines", "only\nidentical\nlines"),
    ],
)
def test_reverse_delta_round_trips_losslessly(old_text, new_text):
    delta = compute_reverse_delta(new_text, old_text)
    reconstructed = apply_reverse_delta(new_text, delta)
    assert reconstructed == old_text
    assert sha256_text(reconstructed) == sha256_text(old_text)


def test_reverse_delta_multi_revision_chain_round_trip():
    revs = [
        "v1: initial draft\nline a\nline b\n",
        "v2: initial draft\nline a modified\nline b\nline c\n",
        "v3: header\nline a modified\nline c\n",
        "v4: completely rewritten",
        "v5: ",
        "v6: restored\nline a modified\nline c\n",
    ]
    deltas = [compute_reverse_delta(revs[i + 1], revs[i]) for i in range(len(revs) - 1)]
    cur = revs[-1]
    for i in range(len(deltas) - 1, -1, -1):
        cur = apply_reverse_delta(cur, deltas[i])
        assert cur == revs[i]
        assert sha256_text(cur) == sha256_text(revs[i])


# ------------------------------------------------------------------ In-memory fake Postgres DB (Tier 1)


class _FakeDocStoreCursor:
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

        if "pg_advisory_xact_lock" in s:
            return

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
            # Enforce scoped content_hash uniqueness for unversioned docs, and (bank_id, source) for versioned docs
            bank_id = params["bank_id"]
            source = params["source"]
            content_hash = params["content_hash"]
            for existing in self._state["documents"].values():
                if existing["bank_id"] == bank_id and existing["versioned"] and existing["source"] == source:
                    raise RuntimeError("duplicate versioned (bank_id, source)")
                if not existing["versioned"] and existing["bank_id"] == bank_id and existing["content_hash"] == content_hash:
                    raise RuntimeError("duplicate unversioned (bank_id, content_hash)")
            doc_id = str(uuid.uuid4())
            now = datetime.datetime(2026, 3, 1, 12, 0, 0, tzinfo=datetime.timezone.utc)
            self._state["documents"][doc_id] = {
                "id": doc_id,
                "bank_id": bank_id,
                "source": source,
                "original_text": params["original_text"],
                "content_hash": content_hash,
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
            now = datetime.datetime(2026, 3, 1, 12, 0, params.get("rev", 1), tzinfo=datetime.timezone.utc)
            rev = params.get("rev", 1)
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

        raise AssertionError(f"Unhandled SQL in fake cursor: {sql}")

    def fetchone(self):
        return self._one

    def fetchall(self):
        return self._all


class _FakeConn:
    def __init__(self, state: dict):
        self._state = state

    def cursor(self):
        return _FakeDocStoreCursor(self._state)


@pytest.fixture
def fake_conn():
    state = {"documents": {}, "doc_heads": {}, "document_revisions": {}}
    return _FakeConn(state), state


def test_doc_put_get_history_and_cas_in_fake_db(fake_conn):
    conn, state = fake_conn

    # Create rev 1 (expected_rev=0 allowed on initial create)
    r1 = doc_put(
        conn,
        bank_id="ctx",
        source="notes/guide.md",
        content="line 1\nline 2\n",
        expected_rev=0,
        metadata={"author": "tester"},
        tags=["guide"],
        author="agent-a",
        message="initial",
    )
    assert r1.status == "created"
    assert r1.rev == 1
    assert r1.versioned is True

    # Identical put is unchanged (no rev bump)
    r1_same = doc_put(
        conn,
        bank_id="ctx",
        source="notes/guide.md",
        content="line 1\nline 2\n",
        metadata={"author": "tester"},
        tags=["guide"],
    )
    assert r1_same.status == "unchanged"
    assert r1_same.rev == 1

    # CAS mismatch raises RevisionConflictError
    with pytest.raises(RevisionConflictError) as exc:
        doc_put(
            conn,
            bank_id="ctx",
            source="notes/guide.md",
            content="stale write",
            expected_rev=99,
        )
    assert exc.value.expected_rev == 99
    assert exc.value.actual_rev == 1

    # Creating a missing doc with expected_rev != 0 raises RevisionConflictError(actual_rev=0)
    with pytest.raises(RevisionConflictError) as exc2:
        doc_put(conn, bank_id="ctx", source="notes/missing.md", content="x", expected_rev=1)
    assert exc2.value.actual_rev == 0

    # Update to rev 2 and rev 3
    r2 = doc_put(
        conn,
        bank_id="ctx",
        source="notes/guide.md",
        content="line 1\nline TWO\nline 3\n",
        expected_rev=1,
        author="agent-b",
        message="rev 2",
    )
    assert r2.status == "updated"
    assert r2.rev == 2

    r3 = doc_put(
        conn,
        bank_id="ctx",
        source="notes/guide.md",
        content="header\nline TWO\n",
        expected_rev=2,
        author="agent-c",
        message="rev 3",
    )
    assert r3.status == "updated"
    assert r3.rev == 3

    # O(1) HEAD read
    head = doc_get(conn, bank_id="ctx", source="notes/guide.md")
    assert head.rev == 3
    assert head.head_rev == 3
    assert head.content == "header\nline TWO\n"

    # Historical reads reconstruct rev 2 and rev 1 via reverse deltas
    g2 = doc_get(conn, bank_id="ctx", source="notes/guide.md", rev=2)
    assert g2.rev == 2
    assert g2.head_rev == 3
    assert g2.content == "line 1\nline TWO\nline 3\n"

    g1 = doc_get(conn, bank_id="ctx", source="notes/guide.md", rev=1)
    assert g1.rev == 1
    assert g1.content == "line 1\nline 2\n"

    # Tampered delta triggers RevisionIntegrityError
    state["document_revisions"][("ctx", "notes/guide.md", 1)]["content_sha256"] = "0" * 64
    with pytest.raises(RevisionIntegrityError):
        doc_get(conn, bank_id="ctx", source="notes/guide.md", rev=1)

    # Identical content at a second versioned source in the same bank succeeds (scoped content_hash)
    other = doc_put(conn, bank_id="ctx", source="notes/copy.md", content="header\nline TWO\n")
    assert other.status == "created"
    assert other.document_id != r3.document_id

    # List & history
    listed = doc_list(conn, bank_id="ctx", prefix="notes/")
    assert [h.source for h in listed] == ["notes/copy.md", "notes/guide.md"]

    hist = doc_history(conn, bank_id="ctx", source="notes/guide.md")
    assert [e.rev for e in hist] == [3, 2, 1]
    assert hist[0].author == "agent-c"

    with pytest.raises(DocumentNotFoundError):
        doc_get(conn, bank_id="ctx", source="notes/does-not-exist.md")
    with pytest.raises(DocumentNotFoundError):
        doc_get(conn, bank_id="ctx", source="notes/guide.md", rev=99)


# ------------------------------------------------------------------ Postgres integration (Tier 2)


def test_versioned_docs_end_to_end_postgres(fresh_db):
    import psycopg
    from prospecta.memory import Memory
    from tests._stub_embedder import EMBED_DIM, stub_embed

    mem = Memory(database_url=fresh_db, bank_id="ctx-bank", embed=stub_embed)
    try:
        mem.create_bank("ctx-bank", embedding_dim=EMBED_DIM)
        with psycopg.connect(fresh_db) as conn:
            r1 = doc_put(conn, bank_id="ctx-bank", source="a/b.md", content="hello\nv1\n", author="u1", message="init")
            r2 = doc_put(conn, bank_id="ctx-bank", source="a/b.md", content="hello\nv2\n", expected_rev=1, author="u2", message="edit")
            # Scoped content_hash allows same text at another versioned source
            r_dup = doc_put(conn, bank_id="ctx-bank", source="a/c.md", content="hello\nv2\n")
            conn.commit()

            assert r1.rev == 1 and r2.rev == 2 and r_dup.rev == 1
            assert doc_get(conn, bank_id="ctx-bank", source="a/b.md").content == "hello\nv2\n"
            assert doc_get(conn, bank_id="ctx-bank", source="a/b.md", rev=1).content == "hello\nv1\n"
            assert [h.source for h in doc_list(conn, bank_id="ctx-bank")] == ["a/b.md", "a/c.md"]
            assert [e.rev for e in doc_history(conn, bank_id="ctx-bank", source="a/b.md")] == [2, 1]
    finally:
        mem.close()
