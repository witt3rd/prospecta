"""Recall depth: standard (rerank pool cut 0.15) vs deep (0.05)."""
from __future__ import annotations


import pytest

from prospecta import _scorecut, stages
from prospecta.stages import validate_recall_config
from tests.test_stages import QUERY, cross_encoder_transport, last_event, mem  # noqa: F401  (fixture)


def test_pool_cut_precedence():
    assert _scorecut.DEPTHS == {"standard": 0.15, "deep": 0.05}
    assert _scorecut.pool_min_rel(None, {}) == 0.15
    assert _scorecut.pool_min_rel("deep", {}) == 0.05
    assert _scorecut.pool_min_rel(None, {"depth": "deep"}) == 0.05
    assert _scorecut.pool_min_rel("standard", {"depth": "deep"}) == 0.15      # per call wins
    assert _scorecut.pool_min_rel(None, {"rerank": {"min_rel_score": 0.3}}) == 0.3
    assert _scorecut.pool_min_rel("deep", {"rerank": {"min_rel_score": 0.3}}) == 0.05
    with pytest.raises(ValueError):
        _scorecut.check_depth("shallow")


def test_validate_depth_in_recall_config():
    validate_recall_config({"depth": "deep"})
    with pytest.raises(ValueError):
        validate_recall_config({"depth": "medium"})


@pytest.fixture
def cuts(monkeypatch):
    seen = []
    real = stages.rel_cut
    monkeypatch.setattr(stages, "rel_cut", lambda items, score, rel: (
        seen.append(rel) or real(items, score, rel)))
    return seen


def test_recall_depth_per_call_bank_default_and_trace(mem, cuts):
    mem._rerank_transport = cross_encoder_transport({"alpha": 0.9})
    mem.set_recall_config({"rerank": {"enabled": True, "stage": "cross_encoder"}})
    mem.recall([QUERY], limit=5)
    assert cuts[-1] == 0.15 and last_event(mem, "depth")[0] == "standard"
    mem.recall([QUERY], limit=5, depth="deep")
    assert cuts[-1] == 0.05 and last_event(mem, "depth")[0] == "deep"
    mem.set_recall_config({"depth": "deep", "rerank": {"enabled": True, "stage": "cross_encoder"}})
    mem.recall([QUERY], limit=5)
    assert cuts[-1] == 0.05 and last_event(mem, "depth")[0] == "deep"
    mem.recall([QUERY], limit=5, depth="standard")
    assert cuts[-1] == 0.15 and last_event(mem, "depth")[0] == "standard"
    with pytest.raises(ValueError):
        mem.recall([QUERY], depth="shallow")


def test_search_accepts_depth(mem, cuts):
    mem._rerank_transport = cross_encoder_transport({"alpha": 0.9})
    mem.set_recall_config({"rerank": {"enabled": True, "stage": "cross_encoder"}})
    mem.search(QUERY, limit=5, depth="deep")
    assert cuts[-1] == 0.05


def test_ask_takes_depth(mem, cuts):
    mem._rerank_transport = cross_encoder_transport({"alpha": 0.9})
    mem._llm = lambda *a, **k: "an answer [1]"
    mem.set_recall_config({"rerank": {"enabled": True, "stage": "cross_encoder"}})
    mem.ask(QUERY, depth="deep")
    assert cuts[-1] == 0.05
    mem.ask(QUERY)
    assert cuts[-1] == 0.15
