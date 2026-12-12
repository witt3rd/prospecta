"""Tests for Queryable Memory Phase 2: GhostProbe FFI, 0026_ghost_probe_trace.sql, Approaches C & A."""

from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest

from prospecta._ghost_probe import (
    ambient_ghost_enabled,
    can_ghost_see_epoch,
    compile_probe,
    evaluate_escalation,
    run_ghost_probe,
)
from prospecta.extensions import AclFilter


def test_migration_0026_exists() -> None:
    mig = Path(__file__).resolve().parents[1] / "prospecta/db/migrations/0026_ghost_probe_trace.sql"
    sql = mig.read_text()
    assert "CREATE TABLE IF NOT EXISTS ghost_probe_runs" in sql
    assert "degraded BOOLEAN" in sql


def test_ambient_ghost_default_off() -> None:
    assert ambient_ghost_enabled(None) is False
    assert ambient_ghost_enabled({}) is False
    assert ambient_ghost_enabled({"ambient_ghost": {}}) is False
    assert ambient_ghost_enabled({"ambient_ghost": {"enabled": False}}) is False
    assert ambient_ghost_enabled({"ambient_ghost": {"enabled": True}}) is True


def test_compile_probe_and_escalation_ffi() -> None:
    cp = compile_probe([{"id": "q1", "prompt": "Was index used?", "options": ["yes", "no"]}])
    assert cp["has_unlisted_clue"] is True
    assert "UNMENTIONED" in cp["questions"][0]["options"]
    assert "NEEDS_ANALYSIS" in cp["questions"][0]["options"]

    esc = evaluate_escalation([
        {
            "epoch_key": "ep-1",
            "answers": [
                {
                    "question_id": "q1",
                    "chosen_option": "yes",
                    "confidence_pct": 95,
                    "needs_analysis_pct": 1,
                    "entropy_pct": 5,
                }
            ],
            "unlisted_clue": "ESCALATE",
        },
        {
            "epoch_key": "ep-2",
            "answers": [
                {
                    "question_id": "q1",
                    "chosen_option": "no",
                    "confidence_pct": 92,
                    "needs_analysis_pct": 2,
                    "entropy_pct": 4,
                }
            ],
            "unlisted_clue": "NONE",
        },
    ])
    by_key = {e["epoch_key"]: set(e["reasons"]) for e in esc}
    assert "unlisted_clue" in by_key["ep-1"]
    assert "contradiction" in by_key["ep-1"]
    assert "contradiction" in by_key["ep-2"]


def test_ghost_probe_blocks_acl_and_retracted_before_model(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("PROSPECTA_QUERYABLE_MEMORY", "1")
    seen: list[str] = []

    def decision_fn(ep: dict[str, Any], _compiled: dict[str, Any]) -> dict[str, Any]:
        seen.append(ep["epoch_key"])
        return {
            "epoch_key": ep["epoch_key"],
            "answers": [
                {
                    "question_id": "q1",
                    "chosen_option": "yes",
                    "confidence_pct": 95,
                    "needs_analysis_pct": 0,
                    "entropy_pct": 0,
                }
            ],
            "unlisted_clue": "NONE",
        }

    epochs = [
        {"epoch_key": "allowed", "visibility_scope": "confined", "acl_principals": ["agent-1"], "standing": "active"},
        {"epoch_key": "forbidden", "visibility_scope": "confined", "acl_principals": ["agent-2"], "standing": "active"},
        {
            "epoch_key": "retracted",
            "visibility_scope": "shared",
            "standing": "active",
            "provenance_refs": [{"source_key": "bad-src", "content_hash": "h"}],
        },
    ]
    res = run_ghost_probe(
        bank_id="bank-1",
        query="did cache work?",
        epochs=epochs,
        acl=AclFilter(principal="agent-1", authorized_scopes=()),
        retracted_sources=["bad-src"],
        questions=[{"id": "q1", "prompt": "Cache?", "options": ["yes", "no"]}],
        decision_fn=decision_fn,
    )
    assert res["engine"] == "C"
    assert res["degraded"] is False
    assert seen == ["allowed"]


def test_ghost_probe_approach_a_fallback_and_timeout_degradation(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("PROSPECTA_QUERYABLE_MEMORY", "1")

    # Approach A fallback when questions is empty
    res_a = run_ghost_probe(
        bank_id="bank-1",
        query="what happened last week?",
        epochs=[{"epoch_key": "ep-1", "visibility_scope": "shared", "standing": "active"}],
        acl=AclFilter(principal="agent-1", authorized_scopes=()),
        witness_fn=lambda ep, _q: {"summary": f"witness:{ep['epoch_key']}"},
    )
    assert res_a["engine"] == "A"
    assert res_a["degraded"] is False
    assert res_a["clues"] == [{"epoch_key": "ep-1", "summary": "witness:ep-1"}]

    # Timeout degrades cleanly with degraded=True (never raises)
    def slow_witness(_ep: dict[str, Any], _q: str) -> dict[str, Any]:
        raise TimeoutError("provider timeout")

    res_t = run_ghost_probe(
        bank_id="bank-1",
        query="what happened?",
        epochs=[{"epoch_key": "ep-1", "visibility_scope": "shared", "standing": "active"}],
        acl=AclFilter(principal="agent-1", authorized_scopes=()),
        witness_fn=slow_witness,
    )
    assert res_t["degraded"] is True
