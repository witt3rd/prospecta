"""Tests for Queryable Memory Phase 1: 0025_queryable_epochs.sql + epoch_put/epoch_get."""

from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest

from prospecta._epochs import epoch_get, epoch_put, queryable_memory_enabled
from prospecta.extensions import AclFilter


class _FakeCursor:
    def __init__(self, store: dict[tuple[str, str, str, int], tuple[Any, ...]]) -> None:
        self._store = store
        self._last: tuple[Any, ...] | None = None

    def __enter__(self) -> "_FakeCursor":
        return self

    def __exit__(self, *args: Any) -> None:
        return None

    def execute(self, sql: str, params: tuple[Any, ...]) -> None:
        if "INSERT INTO skeletal_epochs" in sql:
            key = (params[0], params[1], params[2], params[3])
            self._store[key] = params
            self._last = None
        elif "FROM skeletal_epochs" in sql:
            self._last = self._store.get((params[0], params[1], params[2], params[3]))

    def fetchone(self) -> tuple[Any, ...] | None:
        return self._last


class _FakeConn:
    def __init__(self) -> None:
        self.store: dict[tuple[str, str, str, int], tuple[Any, ...]] = {}

    def cursor(self) -> _FakeCursor:
        return _FakeCursor(self.store)


def test_migration_0025_exists_and_is_additive() -> None:
    mig = Path(__file__).resolve().parents[1] / "prospecta/db/migrations/0025_queryable_epochs.sql"
    sql = mig.read_text()
    assert "CREATE TABLE IF NOT EXISTS skeletal_epochs" in sql
    assert "escape_pointers JSONB" in sql
    assert "ALTER TABLE memory_items" in sql
    assert "idx_memory_items_lineage" in sql


def test_queryable_memory_flag_default_off(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("PROSPECTA_QUERYABLE_MEMORY", raising=False)
    assert queryable_memory_enabled() is False
    monkeypatch.setenv("PROSPECTA_QUERYABLE_MEMORY", "1")
    assert queryable_memory_enabled() is True


def test_epoch_put_and_get_enforces_acl_and_retraction() -> None:
    conn = _FakeConn()
    stored = epoch_put(
        conn,
        "bank-1",
        agent_id="agent-1",
        session_id="sess-9",
        epoch_seq=1,
        raw_wire_uri="file:///wire/sess-9.jsonl",
        max_tool_chars=16,
        visibility_scope="confined",
        acl_principals=["agent-1"],
        provenance_refs=[{"source_key": "src-a", "content_hash": "h1"}],
        turns=[
            {"turn_index": 0, "role": "compaction_summary", "content": "drop me"},
            {"turn_index": 1, "role": "user", "content": "check dead-end hypothesis"},
            {
                "turn_index": 2,
                "role": "tool_result",
                "content": "X" * 40,
                "wire_uri": "file:///wire/sess-9.jsonl",
                "byte_start": 10,
                "byte_end": 90,
                "sha256": "deadbeef",
            },
        ],
    )
    assert "drop me" not in stored["skeletal_text"]
    assert "check dead-end hypothesis" in stored["skeletal_text"]
    assert len(stored["escape_pointers"]) == 1

    # Authorized principal sees the epoch
    ok = epoch_get(
        conn,
        "bank-1",
        agent_id="agent-1",
        session_id="sess-9",
        epoch_seq=1,
        acl=AclFilter(principal="agent-1", authorized_scopes=()),
    )
    assert ok is not None
    assert ok["content_sha256"] == stored["content_sha256"]

    # Unauthorized principal gets None (no leak)
    denied = epoch_get(
        conn,
        "bank-1",
        agent_id="agent-1",
        session_id="sess-9",
        epoch_seq=1,
        acl=AclFilter(principal="agent-other", authorized_scopes=()),
    )
    assert denied is None

    # Retracted provenance source hides the epoch even for authorized principal
    retracted = epoch_get(
        conn,
        "bank-1",
        agent_id="agent-1",
        session_id="sess-9",
        epoch_seq=1,
        acl=AclFilter(principal="agent-1", authorized_scopes=()),
        retracted_sources=["src-a"],
    )
    assert retracted is None
