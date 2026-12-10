"""Tests for `prospecta sync-docs` CLI subcommand backed by versioned docs_store."""
from __future__ import annotations

import datetime
import json
import uuid
from pathlib import Path

import pytest

from prospecta.cli.__main__ import main
from prospecta.cli.sync_docs import parse_extensions, sync_docs
from prospecta.docs_store import doc_get, doc_history, doc_list


class _FakeSyncCursor:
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
            now = datetime.datetime(2026, 3, 1, 12, 0, rev, tzinfo=datetime.timezone.utc)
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
    def __init__(self, state: dict | None = None):
        self.state = state if state is not None else {
            "documents": {},
            "doc_heads": {},
            "document_revisions": {},
        }
        self.commits = 0

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def cursor(self):
        return _FakeSyncCursor(self.state)

    def commit(self):
        self.commits += 1


def test_sync_docs_help_lists_subcommand(capsys):
    with pytest.raises(SystemExit) as exc:
        main(["--help"])
    assert exc.value.code == 0
    assert "sync-docs" in capsys.readouterr().out


def test_parse_extensions_normalizes_and_supports_wildcard():
    assert parse_extensions(None) == frozenset({".md", ".markdown", ".txt", ".rst"})
    assert parse_extensions("md, .TXT") == frozenset({".md", ".txt"})
    assert parse_extensions("*") is None
    assert parse_extensions("all") is None


def test_sync_docs_one_way_create_unchanged_update_and_history(tmp_path):
    docs_dir = tmp_path / "docs"
    nested = docs_dir / "guides"
    nested.mkdir(parents=True)
    (docs_dir / "intro.md").write_text("# Intro\nhello\n", encoding="utf-8")
    (nested / "setup.txt").write_text("step 1\n", encoding="utf-8")
    (docs_dir / "ignored.png").write_bytes(b"\x89PNG\r\n\x1a\n")

    conn = _FakeConn()
    r1 = sync_docs(
        conn,
        docs_dir,
        bank_id="main",
        source_prefix="repo/docs",
        tags=["docs", "sync"],
        author="ci-bot",
        message="initial sync",
    )
    assert r1.files_scanned == 2
    assert r1.created == 2
    assert r1.updated == 0
    assert r1.unchanged == 0
    assert r1.errors == 0

    # Re-running with identical content is idempotent (unchanged, no rev bump)
    r2 = sync_docs(
        conn,
        docs_dir,
        bank_id="main",
        source_prefix="repo/docs",
        tags=["docs", "sync"],
    )
    assert r2.created == 0
    assert r2.updated == 0
    assert r2.unchanged == 2

    # Modify one file -> rev 2, other remains rev 1; one-way sync does not delete extra heads
    (docs_dir / "intro.md").write_text("# Intro\nhello v2\n", encoding="utf-8")
    r3 = sync_docs(
        conn,
        docs_dir,
        bank_id="main",
        source_prefix="repo/docs",
        tags=["docs", "sync"],
        author="ci-bot",
        message="update intro",
    )
    assert r3.created == 0
    assert r3.updated == 1
    assert r3.unchanged == 1

    head = doc_get(conn, bank_id="main", source="repo/docs/intro.md")
    assert head.rev == 2
    assert head.content == "# Intro\nhello v2\n"
    rev1 = doc_get(conn, bank_id="main", source="repo/docs/intro.md", rev=1)
    assert rev1.content == "# Intro\nhello\n"
    hist = doc_history(conn, bank_id="main", source="repo/docs/intro.md")
    assert [h.rev for h in hist] == [2, 1]
    assert hist[0].author == "ci-bot"
    assert hist[0].message == "update intro"

    heads = doc_list(conn, bank_id="main", prefix="repo/docs/")
    assert [h.source for h in heads] == ["repo/docs/guides/setup.txt", "repo/docs/intro.md"]


def test_sync_docs_dry_run_previews_without_mutating(tmp_path):
    docs_dir = tmp_path / "docs"
    docs_dir.mkdir()
    f = docs_dir / "a.md"
    f.write_text("v1\n", encoding="utf-8")

    conn = _FakeConn()
    dry1 = sync_docs(conn, docs_dir, bank_id="main", dry_run=True)
    assert dry1.created == 1
    assert dry1.items[0].status == "would_create"
    assert conn.state["doc_heads"] == {}

    sync_docs(conn, docs_dir, bank_id="main", dry_run=False)
    f.write_text("v2\n", encoding="utf-8")
    dry2 = sync_docs(conn, docs_dir, bank_id="main", dry_run=True)
    assert dry2.updated == 1
    assert dry2.items[0].status == "would_update"
    assert doc_get(conn, bank_id="main", source="a.md").rev == 1


def test_sync_docs_skips_binary_when_all_extensions_enabled(tmp_path):
    docs_dir = tmp_path / "docs"
    docs_dir.mkdir()
    (docs_dir / "good.txt").write_text("ok\n", encoding="utf-8")
    (docs_dir / "bin.dat").write_bytes(b"abc\x00def")

    conn = _FakeConn()
    report = sync_docs(conn, docs_dir, bank_id="main", extensions=None)
    assert report.files_scanned == 2
    assert report.created == 1
    assert report.skipped == 1


def test_cli_sync_docs_json_and_commit(tmp_path, capsys, monkeypatch):
    from prospecta.cli import sync_docs as sync_docs_mod

    docs_dir = tmp_path / "docs"
    docs_dir.mkdir()
    (docs_dir / "guide.md").write_text("hello\n", encoding="utf-8")

    conn = _FakeConn()
    monkeypatch.setattr(sync_docs_mod, "_open_conn", lambda url: conn)

    rc = main(
        [
            "--database-url",
            "postgres://localhost/test",
            "--bank",
            "main",
            "sync-docs",
            str(docs_dir),
            "--source-prefix",
            "kb",
            "--tags",
            "a,b",
            "--author",
            "alice",
            "--message",
            "sync",
            "--json",
        ]
    )
    assert rc == 0
    assert conn.commits == 1
    payload = json.loads(capsys.readouterr().out)
    assert payload["bank_id"] == "main"
    assert payload["created"] == 1
    assert payload["items"][0]["source"] == "kb/guide.md"
    assert payload["items"][0]["rev"] == 1


def test_cli_sync_docs_missing_database_url_returns_2(tmp_path, capsys, monkeypatch):
    monkeypatch.delenv("DATABASE_URL", raising=False)
    rc = main(["sync-docs", str(tmp_path)])
    assert rc == 2
    assert "DATABASE_URL" in capsys.readouterr().err
