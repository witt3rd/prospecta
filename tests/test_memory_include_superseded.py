"""Wiring tests for `include_superseded` on Memory.recall and _index.search.

Offline unit tests (Tier 1, no Postgres required) using unittest + mocked
pool/channel helpers to verify that:
  1. `prospecta._index._search` / `prospecta._index.search` accept
     `include_superseded` (defaulting to False) and pass it into `RecallState`.
  2. `Memory.recall` exposes `include_superseded: bool = False` in its signature
     and forwards both False and True through `self.search` -> `_index.search`
     -> `_index._search_channels` -> `RecallState`.
  3. End-to-end through `Memory.recall` with `HybridChunks` + fake Stage 1
     connection, superseded notes are excluded by default and included when
     `include_superseded=True` is passed.

Invented examples only.
"""
from __future__ import annotations

import datetime
import inspect
import re
import unittest
from contextlib import contextmanager
from unittest.mock import patch

from prospecta import _index
from prospecta.channels.base import RecallState
from prospecta.memory import Memory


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


class _FakeConn:
    def __init__(self, state: dict | None = None):
        self._state = state or {"docs": [], "superseded": set()}

    @contextmanager
    def transaction(self):
        yield self

    def cursor(self):
        return _FakeStage1Cursor(self._state)

    def rollback(self):
        return None


class _FakePool:
    def __init__(self, state: dict | None = None):
        self._state = state or {"docs": [], "superseded": set()}

    @contextmanager
    def connection(self):
        yield _FakeConn(self._state)


def _make_stub_memory(state: dict | None = None) -> Memory:
    mem = Memory.__new__(Memory)
    mem._pool = _FakePool(state)
    mem._embed = lambda texts: [[0.1, 0.2, 0.3, 0.4] for _ in texts]
    mem._default_bank_id = "harbour-notes"
    mem._shadow_bank_id = None
    mem._tracer = lambda *args, **kwargs: None
    mem._jev = None
    mem._rerank_transport = None
    mem._reranker_model = None
    mem._decision_model = None
    mem._emit_stage_calls = lambda traces: None
    return mem


class MemoryIncludeSupersededTests(unittest.TestCase):
    def test_memory_recall_signature_exposes_include_superseded_default_false(self):
        sig = inspect.signature(Memory.recall)
        self.assertIn("include_superseded", sig.parameters)
        param = sig.parameters["include_superseded"]
        self.assertIs(param.default, False)
        self.assertEqual(param.kind, inspect.Parameter.KEYWORD_ONLY)

        search_sig = inspect.signature(_index._search)
        self.assertIn("include_superseded", search_sig.parameters)
        self.assertIs(search_sig.parameters["include_superseded"].default, False)

    def test_index_search_passes_include_superseded_into_recall_state(self):
        mem = _make_stub_memory()
        captured_states: list[RecallState] = []

        def fake_run_channels(state, plan, config, k=60):
            captured_states.append(state)
            return [], {"channels": [{"name": "hybrid_chunk"}], "candidates": []}

        with (
            patch("prospecta._index.read_channel_config", return_value=[]),
            patch("prospecta._index.read_recall_config", return_value={}),
            patch("prospecta._index.run_channels", side_effect=fake_run_channels),
        ):
            _index.search(mem, "harbour lamps")
            _index.search(mem, "harbour lamps", include_superseded=True)

        self.assertEqual(len(captured_states), 2)
        self.assertIs(captured_states[0].include_superseded, False)
        self.assertIs(captured_states[1].include_superseded, True)

    def test_memory_recall_forwards_include_superseded_into_recall_state(self):
        mem = _make_stub_memory()
        captured_states: list[RecallState] = []

        def fake_run_channels(state, plan, config, k=60):
            captured_states.append(state)
            return [], {"channels": [{"name": "hybrid_chunk"}], "candidates": []}

        with (
            patch("prospecta._index.read_channel_config", return_value=[]),
            patch("prospecta._index.read_recall_config", return_value={}),
            patch("prospecta._index.run_channels", side_effect=fake_run_channels),
        ):
            mem.recall(["harbour lamps"])
            mem.recall(["harbour lamps"], include_superseded=True)

        self.assertEqual(len(captured_states), 2)
        self.assertIs(captured_states[0].include_superseded, False)
        self.assertIs(captured_states[1].include_superseded, True)

    def test_memory_recall_with_fake_conn_excludes_superseded_unless_opted_in(self):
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
                    "document_id": "doc-superseded",
                    "source": "superseded.md",
                    "content": "The harbour lamps were retired.",
                    "created_on": datetime.date(2024, 3, 6),
                },
            ],
            "superseded": {("harbour-notes", "doc-superseded")},
        }
        mem = _make_stub_memory(state_data)
        citations = {
            "doc-active": (datetime.date(2024, 3, 5), "note"),
            "doc-superseded": (datetime.date(2024, 3, 6), "note"),
        }

        with (
            patch(
                "prospecta._index.read_channel_config",
                return_value=[{"name": "hybrid_chunk", "enabled": True, "weight": 1, "params": {}}],
            ),
            patch("prospecta._index.read_recall_config", return_value={}),
            patch("prospecta._index.document_citations", side_effect=lambda conn, ids: citations),
        ):
            default_hits = mem.recall(["harbour lamps"])
            opt_in_hits = mem.recall(["harbour lamps"], include_superseded=True)

        self.assertEqual([h.document_id for h in default_hits], ["doc-active"])
        self.assertEqual(
            sorted(h.document_id for h in opt_in_hits),
            ["doc-active", "doc-superseded"],
        )


if __name__ == "__main__":
    unittest.main()
