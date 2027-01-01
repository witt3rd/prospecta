"""Migration 0005 and the filter fields: the note's date, person and kind, filled at retain and index
time from frontmatter or the `metadata=` kwarg, and the date window of Stage 1."""
from __future__ import annotations

import datetime as dt
import json

import psycopg
import pytest

from prospecta.db.migrate import finish_0005, run_migrations


def rows(url):
    with psycopg.connect(url) as conn:
        return {s: r for s, *r in conn.execute(
            "SELECT source, created_on, person, source_kind FROM documents ORDER BY source")}


def test_0005_backfill_and_indexes_are_idempotent(fresh_db):
    with psycopg.connect(fresh_db, autocommit=True) as conn:
        conn.execute("INSERT INTO banks (bank_id, embedding_dim) VALUES ('b', 32)")
        for i, meta in enumerate([
            {"person": "Zed", "created": "2022-02-03"}, {"created": "2022-13-45"},
            {"other": 1}, {"date": "2021-05-06T10:00:00", "type": "log"}]):
            conn.execute(
                "INSERT INTO documents (bank_id, source, original_text, content_hash, document_metadata) "
                "VALUES ('b', %s, 't', %s, %s::jsonb)", (f"s{i}", f"h{i}", json.dumps(meta)))
    out = finish_0005(fresh_db, batch_size=1)
    assert out["backfilled"] == 2
    assert finish_0005(fresh_db)["backfilled"] == 0
    r = rows(fresh_db)
    assert r["s0"] == [dt.date(2022, 2, 3), "Zed", None]
    assert r["s1"] == [None, None, None] and r["s2"] == [None, None, None]
    assert r["s3"] == [dt.date(2021, 5, 6), None, "log"]
    with psycopg.connect(fresh_db) as conn:
        idx = {n for (n,) in conn.execute(
            "SELECT indexname FROM pg_indexes WHERE tablename='documents'")}
        assert {"documents_bank_created_on_idx", "documents_bank_person_idx"} <= idx
    assert run_migrations(fresh_db)["applied"] == []
