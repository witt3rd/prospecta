"""Stage 1 superseded note filter (PROSPECTA-P0).

Notes marked verification_status = 'superseded' in note_accounting are excluded from
Stage 1 retrieval by default (both the three-retriever hybrid SQL and the date-only
listing), and included when include_superseded=True.

Uses unittest + fake cursor for Tier 1 (offline, no Postgres required) plus
Postgres-backed tests that run in Tier 2 (skipped under PROSPECTA_TIER1=1 via
fresh_db fixture). Invented examples only.
"""
from __future__ import annotations

import datetime
import re
import unittest
from contextlib import contextmanager

import pytest

from prospecta.db.queries import (
    _stage1_date_statement,
    _stage1_statement,
    record_recall_feedback,
    stage1_search,
)
from tests._stub_embedder import EMBED_DIM, stub_embed


# ---------------------------------------------------------------------------
# Tier 1: SQL shape, parameter binding, and fake-cursor end-to-end tests
# ---------------------------------------------------------------------------

def test_stage1_statement_excludes_superseded_by_default():
    sql, params = _stage1_statement(
        bank_id="test",
        query_text="harbour lamps",
        query_embedding=[0.1] * 4,
    )
    assert params["include_superseded"] is False
    norm = " ".join(sql.split()).lower()
    assert "note_accounting" in norm
    assert "verification_status = 'superseded'" in norm
    assert "%(include_superseded)s::boolean" in norm
    # Pushed into all three retrievers (semantic_hits, stemmed_hits, exact_hits)
    assert sql.count("verification_status = 'superseded'") == 3


def test_stage1_statement_opt_in_include_superseded():
    sql, params = _stage1_statement(
        bank_id="test",
        query_text="harbour lamps",
        query_embedding=[0.1] * 4,
        include_superseded=True,
    )
    assert params["include_superseded"] is True
    assert "%(include_superseded)s::boolean" in sql


def test_stage1_date_statement_excludes_superseded_by_default_and_opts_in():
    sql_default, params_default = _stage1_date_statement(
        bank_id="test",
        date_from="2024-03-01",
        date_to="2024-03-31",
    )
    assert params_default["include_superseded"] is False
    assert sql_default.count("verification_status = 'superseded'") == 1

    sql_opt, params_opt = _stage1_date_statement(
        bank_id="test",
        date_from="2024-03-01",
        date_to="2024-03-31",
        include_superseded=True,
    )
    assert params_opt["include_superseded"] is True
    assert sql_opt.count("verification_status = 'superseded'") == 1


class _FakeCol:
    def __init__(self, name: str):
        self.name = name


class _FakeStage1Cursor:
    def __init__(self, state: dict):
        self._state = state
        self._one = None
        self._all = []
        self.description = []

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None, prepare=True):
        s = " ".join(sql.split()).lower()
        self._one = None
        self._all = []
        self.description = []

        if s.startswith("set local "):
            return
        if "numnode(websearch_to_tsquery(" in s:
            qt = (params.get("qt") or "").strip()
            qx = (params.get("qx") or "").strip()
            no_qt = len(re.findall(r"[a-z0-9]+", qt.lower())) == 0
            no_qx = len(re.findall(r"[a-z0-9]+", qx.lower())) == 0
            self._one = (no_qt, no_qt, no_qx)
            return

        # Both _STAGE1_SQL and _STAGE1_DATE_SQL filter on bank_id + include_superseded.
        bank_id = params["bank_id"]
        include_superseded = bool(params["include_superseded"])
        superseded_docs = self._state["superseded"]

        rows = []
        for idx, doc in enumerate(self._state["docs"], start=1):
            if doc["bank_id"] != bank_id:
                continue
            if not include_superseded and (bank_id, doc["document_id"]) in superseded_docs:
                continue
            rows.append((
                doc["item_id"],
                doc["document_id"],
                doc["source"],
                doc["content"],
                doc["content"],
                {},
                doc["created_on"],
                None if "with win as" in s else idx,
                None if "with win as" in s else idx,
                None if "with win as" in s else idx,
                1.0 / (60 + idx),
                None,
                idx if "with win as" in s else None,
            ))

        cols = [
            "id", "document_id", "source", "content", "original_chunk",
            "metadata", "created_on", "sem_rank", "stem_rank", "exact_rank",
            "rrf_score", "exact_snippet", "date_rank",
        ]
        self.description = [_FakeCol(c) for c in cols]
        self._all = rows

    def fetchone(self):
        return self._one

    def fetchall(self):
        return list(self._all)


class _FakeStage1Conn:
    def __init__(self, state: dict):
        self._state = state

    @contextmanager
    def transaction(self):
        yield self

    def cursor(self):
        return _FakeStage1Cursor(self._state)


class Stage1SupersededFilterUnitTests(unittest.TestCase):
    def _state(self):
        return {
            "docs": [
                {
                    "bank_id": "test",
                    "item_id": "item-1",
                    "document_id": "doc-active",
                    "source": "active.md",
                    "content": "The harbour lamps stay lit.",
                    "created_on": datetime.date(2024, 3, 5),
                },
                {
                    "bank_id": "test",
                    "item_id": "item-2",
                    "document_id": "doc-old",
                    "source": "old.md",
                    "content": "The harbour lamps were retired.",
                    "created_on": datetime.date(2024, 3, 6),
                },
            ],
            "superseded": {("test", "doc-old")},
        }

    def test_stage1_search_excludes_superseded_by_default_and_allows_opt_in(self):
        conn = _FakeStage1Conn(self._state())
        default_rows = stage1_search(
            conn,
            bank_id="test",
            query_text="harbour lamps",
            query_embedding=[0.1] * 4,
        )
        self.assertEqual([r["source"] for r in default_rows], ["active.md"])

        opt_in_rows = stage1_search(
            conn,
            bank_id="test",
            query_text="harbour lamps",
            query_embedding=[0.1] * 4,
            include_superseded=True,
        )
        self.assertEqual([r["source"] for r in opt_in_rows], ["active.md", "old.md"])

    def test_stage1_date_mode_excludes_superseded_by_default_and_allows_opt_in(self):
        conn = _FakeStage1Conn(self._state())
        default_rows = stage1_search(
            conn,
            bank_id="test",
            query_text="",
            query_embedding=[0.1] * 4,
            date_from="2024-03-01",
            date_to="2024-03-31",
        )
        self.assertEqual([r["source"] for r in default_rows], ["active.md"])

        opt_in_rows = stage1_search(
            conn,
            bank_id="test",
            query_text="",
            query_embedding=[0.1] * 4,
            date_from="2024-03-01",
            date_to="2024-03-31",
            include_superseded=True,
        )
        self.assertEqual([r["source"] for r in opt_in_rows], ["active.md", "old.md"])


# ---------------------------------------------------------------------------
# Tier 2: Real Postgres integration tests (skipped when PROSPECTA_TIER1=1)
# ---------------------------------------------------------------------------

def test_pg_stage1_excludes_superseded_notes_by_default(memory_with_bank):
    import psycopg

    mem = memory_with_bank
    mem.retain("Harbour lamps guide the night ferry.", source="active.md", metadata={"created_on": "2024-03-05"})
    mem.retain("Harbour lamps use oil burners.", source="superseded.md", metadata={"created_on": "2024-03-06"})
    mem.retain("Harbour lamps were checked in winter.", source="harmful.md", metadata={"created_on": "2024-03-07"})

    with psycopg.connect(mem.database_url) as conn:
        sup_id = conn.execute("SELECT id FROM documents WHERE source = 'superseded.md'").fetchone()[0]
        harm_id = conn.execute("SELECT id FROM documents WHERE source = 'harmful.md'").fetchone()[0]
        record_recall_feedback(conn, bank_id="test", document_id=str(sup_id), signal="superseded")
        record_recall_feedback(conn, bank_id="test", document_id=str(harm_id), signal="harmful")
        conn.commit()

        # Default: superseded.md is excluded; active.md and harmful.md remain.
        rows = stage1_search(
            conn,
            bank_id="test",
            query_text="harbour lamps",
            query_embedding=stub_embed(["harbour lamps"])[0],
        )
        assert {r["source"] for r in rows} == {"active.md", "harmful.md"}

        # Opt-in: include_superseded=True brings superseded.md back.
        rows_all = stage1_search(
            conn,
            bank_id="test",
            query_text="harbour lamps",
            query_embedding=stub_embed(["harbour lamps"])[0],
            include_superseded=True,
        )
        assert {r["source"] for r in rows_all} == {"active.md", "superseded.md", "harmful.md"}

        # Date-only mode also excludes superseded.md by default and includes on opt-in.
        date_rows = stage1_search(
            conn,
            bank_id="test",
            query_text="",
            query_embedding=stub_embed([""])[0],
            date_from="2024-03-01",
            date_to="2024-03-31",
        )
        assert {r["source"] for r in date_rows} == {"active.md", "harmful.md"}

        date_rows_all = stage1_search(
            conn,
            bank_id="test",
            query_text="",
            query_embedding=stub_embed([""])[0],
            date_from="2024-03-01",
            date_to="2024-03-31",
            include_superseded=True,
        )
        assert {r["source"] for r in date_rows_all} == {"active.md", "superseded.md", "harmful.md"}
