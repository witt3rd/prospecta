"""Wiring tests for `include_superseded` on Memory.ask.

Offline unit tests (Tier 1, no Postgres required) using unittest + mocked
pool/channel/LLM helpers to verify that:
  1. `Memory.ask` exposes `include_superseded: bool = False` as a keyword-only
     parameter.
  2. `Memory.ask` forwards `include_superseded` (both False and True) to
     `Memory.recall` (initial call and Stage 3 sufficiency retry) and into
     `RecallState.include_superseded`.
  3. End-to-end through `Memory.ask` with `HybridChunks` + fake Stage 1
     connection, superseded notes are excluded by default and included in the
     answer/citations when `include_superseded=True` is passed.

Invented examples only.
"""
from __future__ import annotations

import datetime
import inspect
import re
import unittest
from contextlib import contextmanager
from unittest.mock import patch

from prospecta._types import RecalledMemory
from prospecta.channels.base import RecallState
from prospecta.memory import Memory
from prospecta.stages import JevScore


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


def _make_stub_memory(state: dict | None = None, *, llm=None, jev=None) -> Memory:
    mem = Memory.__new__(Memory)
    mem._pool = _FakePool(state)
    mem._embed = lambda texts: [[0.1, 0.2, 0.3, 0.4] for _ in texts]
    mem._llm = llm or (lambda messages: "The harbour lamps stay lit [1].")
    mem._synth_llm = None
    mem._default_bank_id = "harbour-notes"
    mem._shadow_bank_id = None
    mem._tracer = lambda *args, **kwargs: None
    mem._jev = jev
    mem._rerank_transport = None
    mem._reranker_model = None
    mem._decision_model = None
    mem._emit_stage_calls = lambda traces: None
    mem._emit_calls = lambda calls: None
    return mem


class MemoryAskSupersededTests(unittest.TestCase):
    def test_memory_ask_signature_exposes_include_superseded_default_false(self):
        sig = inspect.signature(Memory.ask)
        self.assertIn("include_superseded", sig.parameters)
        param = sig.parameters["include_superseded"]
        self.assertIs(param.default, False)
        self.assertEqual(param.kind, inspect.Parameter.KEYWORD_ONLY)

    def test_memory_ask_forwards_include_superseded_into_recall_state_and_retry(self):
        # 1) Verify RecallState receives include_superseded=False and True through Memory.ask -> recall
        mem = _make_stub_memory()
        captured_states: list[RecallState] = []

        def fake_run_channels(state, plan, config, k=60):
            captured_states.append(state)
            return [], {
                "plan": plan,
                "channels": [{"name": "hybrid_chunk"}],
                "fusion": {},
                "candidates": [],
            }

        with (
            patch("prospecta.stages.read_recall_config", return_value={}),
            patch("prospecta._index.read_channel_config", return_value=[]),
            patch("prospecta._index.read_recall_config", return_value={}),
            patch("prospecta._index.run_channels", side_effect=fake_run_channels),
        ):
            res_default = mem.ask("harbour lamps")
            res_opt_in = mem.ask("harbour lamps", include_superseded=True)

        self.assertEqual(res_default.answer, "not in memory")
        self.assertEqual(res_opt_in.answer, "not in memory")
        self.assertEqual(len(captured_states), 2)
        self.assertIs(captured_states[0].include_superseded, False)
        self.assertIs(captured_states[1].include_superseded, True)

        # 2) Verify Stage 3 sufficiency retry also forwards include_superseded=True
        recall_kwargs: list[dict] = []

        def fake_recall(queries, **kwargs):
            recall_kwargs.append(kwargs)
            return [
                RecalledMemory(
                    content="The harbour lamps stay lit.",
                    original_chunk="The harbour lamps stay lit.",
                    source="active.md",
                    score=1.0,
                    scores={"hybrid_chunk": 1.0, "rrf": 1.0},
                    metadata={},
                    bank_id="harbour-notes",
                    document_id="doc-1",
                    created_on="2024-03-05",
                    kind="note",
                    match_kind="hybrid",
                )
            ]

        def fake_jev_transport(req, timeout):
            # First call returns low score (0.0 -> insufficient -> triggers retry);
            # second call returns high score (3.0 -> sufficient).
            score = 0.0 if len(recall_kwargs) == 1 else 3.0
            answers = {qid: {"score": score} for qid in req["questions"]}
            return {"answers": answers}

        mem_stage3 = _make_stub_memory(jev=JevScore(transport=fake_jev_transport, model="test/jev"))
        with (
            patch("prospecta.stages.read_recall_config", return_value={}),
            patch.object(mem_stage3, "recall", side_effect=fake_recall),
        ):
            res_retry = mem_stage3.ask("harbour lamps", sufficiency=True, include_superseded=True)

        self.assertTrue(res_retry.retried)
        self.assertIs(res_retry.sufficient, True)
        self.assertEqual(len(recall_kwargs), 2)
        self.assertIs(recall_kwargs[0]["include_superseded"], True)
        self.assertIs(recall_kwargs[1]["include_superseded"], True)

    def test_memory_ask_with_fake_conn_excludes_superseded_unless_opted_in(self):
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
        prompts: list[str] = []

        def fake_llm(messages):
            prompts.append(messages[0]["content"])
            return "Active note [1]."

        mem = _make_stub_memory(state_data, llm=fake_llm)
        citations = {
            "doc-active": (datetime.date(2024, 3, 5), "note"),
            "doc-superseded": (datetime.date(2024, 3, 6), "note"),
        }

        with (
            patch("prospecta.stages.read_recall_config", return_value={}),
            patch(
                "prospecta._index.read_channel_config",
                return_value=[{"name": "hybrid_chunk", "enabled": True, "weight": 1, "params": {}}],
            ),
            patch("prospecta._index.read_recall_config", return_value={}),
            patch("prospecta._index.document_citations", side_effect=lambda conn, ids: citations),
        ):
            default_res = mem.ask("harbour lamps")
            opt_in_res = mem.ask("harbour lamps", include_superseded=True)

        self.assertEqual([it.document_id for it in default_res.items], ["doc-active"])
        self.assertEqual(
            sorted(it.document_id for it in opt_in_res.items),
            ["doc-active", "doc-superseded"],
        )
        self.assertNotIn("superseded.md", prompts[0])
        self.assertIn("superseded.md", prompts[1])


if __name__ == "__main__":
    unittest.main()
