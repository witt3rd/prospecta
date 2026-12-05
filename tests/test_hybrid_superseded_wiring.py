"""Wiring tests for forwarding `include_superseded` through RecallState and HybridChunks.

Offline unit tests (Tier 1, no Postgres required) using unittest + a stubbed
`stage1_search` / fake cursor to verify that:
  1. `RecallState.include_superseded` defaults to `False` and can be set to `True`.
  2. `HybridChunks.retrieve` forwards `state.include_superseded` (both False and True)
     to `prospecta.db.queries.stage1_search` along with the other `RecallState` fields.
  3. End-to-end through `HybridChunks.retrieve` + `stage1_search` against a fake
     Postgres connection, superseded notes are excluded by default and included when
     `RecallState(..., include_superseded=True)` is passed.

Invented examples only.
"""
from __future__ import annotations

import datetime
import re
import unittest
from contextlib import contextmanager
from unittest.mock import patch

from prospecta.channels.base import QueryPlan, RecallState
from prospecta.channels.hybrid import HybridChunks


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
                idx,
                idx,
                idx,
                1.0 / (60 + idx),
                None,
                None,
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


class HybridSupersededWiringTests(unittest.TestCase):
    def test_recall_state_include_superseded_defaults_false(self):
        state = RecallState(conn=None, bank_id="harbour-notes")
        self.assertIs(state.include_superseded, False)

        state_true = RecallState(conn=None, bank_id="harbour-notes", include_superseded=True)
        self.assertIs(state_true.include_superseded, True)

    def test_hybrid_retrieve_forwards_include_superseded_to_stage1_search(self):
        channel = HybridChunks()
        plan = QueryPlan(text="harbour lamps", exact_text='"harbour lamps"')

        for flag in (False, True):
            state = RecallState(
                conn=object(),
                bank_id="harbour-notes",
                embed=lambda texts: [[0.1, 0.2, 0.3, 0.4] for _ in texts],
                metadata_filter={"topic": "lighting"},
                date_from="2024-03-01",
                date_to="2024-03-31",
                excluded_sources=["echo.md"],
                include_superseded=flag,
            )
            with patch("prospecta.channels.hybrid.stage1_search", return_value=[]) as mock_search:
                candidates = channel.retrieve(plan, state)

            self.assertEqual(candidates, [])
            mock_search.assert_called_once()
            _, kwargs = mock_search.call_args
            self.assertIs(kwargs["include_superseded"], flag)
            self.assertEqual(kwargs["bank_id"], "harbour-notes")
            self.assertEqual(kwargs["query_text"], "harbour lamps")
            self.assertEqual(kwargs["exact_text"], '"harbour lamps"')
            self.assertEqual(kwargs["date_from"], "2024-03-01")
            self.assertEqual(kwargs["date_to"], "2024-03-31")
            self.assertEqual(kwargs["excluded_sources"], ["echo.md"])
            self.assertEqual(kwargs["metadata_filter"], {"topic": "lighting"})

    def test_hybrid_retrieve_with_fake_conn_excludes_superseded_unless_opted_in(self):
        state_data = {
            "docs": [
                {
                    "bank_id": "harbour-notes",
                    "item_id": "item-1",
                    "document_id": "doc-active",
                    "source": "active.md",
                    "content": "The harbour lamps stay lit.",
                    "created_on": datetime.date(2024, 3, 5),
                },
                {
                    "bank_id": "harbour-notes",
                    "item_id": "item-2",
                    "document_id": "doc-old",
                    "source": "old.md",
                    "content": "The harbour lamps were retired.",
                    "created_on": datetime.date(2024, 3, 6),
                },
            ],
            "superseded": {("harbour-notes", "doc-old")},
        }
        conn = _FakeStage1Conn(state_data)
        channel = HybridChunks()
        plan = QueryPlan(text="harbour lamps")
        embed = lambda texts: [[0.1, 0.2, 0.3, 0.4] for _ in texts]

        default_state = RecallState(conn=conn, bank_id="harbour-notes", embed=embed)
        default_candidates = channel.retrieve(plan, default_state)
        self.assertEqual([c.source for c in default_candidates], ["active.md"])

        opt_in_state = RecallState(
            conn=conn, bank_id="harbour-notes", embed=embed, include_superseded=True,
        )
        opt_in_candidates = channel.retrieve(plan, opt_in_state)
        self.assertEqual([c.source for c in opt_in_candidates], ["active.md", "old.md"])


if __name__ == "__main__":
    unittest.main()
