"""Tests for Queryable Memory Phase 2: GhostProbe FFI, 0026_ghost_probe_trace.sql, Approaches C & A."""

from __future__ import annotations

from pathlib import Path


def test_migration_0026_exists() -> None:
    mig = Path(__file__).resolve().parents[1] / "db/migrations/0026_ghost_probe_trace.sql"
    sql = mig.read_text()
    assert "CREATE TABLE IF NOT EXISTS ghost_probe_runs" in sql
    assert "degraded BOOLEAN" in sql


def test_compile_probe_and_escalation_ffi():
    from prospecta._core_ffi import call_lean_json, load_core_library
    lib = load_core_library()
    cp = call_lean_json(lib, 'prospecta_lean_ghost_probe_compile_json', {
        'questions': [{'id': 'q1', 'prompt': 'Was index used?', 'options': ['yes', 'no']}]})
    assert cp["has_unlisted_clue"] is True
    assert "UNMENTIONED" in cp["questions"][0]["options"]
    assert "NEEDS_ANALYSIS" in cp["questions"][0]["options"]

    esc = call_lean_json(lib, 'prospecta_lean_ghost_probe_escalate_json', {'epoch_answers': [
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
    ]})['escalated']
    by_key = {e["epoch_key"]: set(e["reasons"]) for e in esc}
    assert "unlisted_clue" in by_key["ep-1"]
    assert "contradiction" in by_key["ep-1"]
    assert "contradiction" in by_key["ep-2"]
