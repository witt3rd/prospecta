"""Tests for Queryable Memory Phase 2: GhostProbe FFI, 0026_ghost_probe_trace.sql, Approaches C & A."""

from __future__ import annotations

from pathlib import Path
import hashlib

from tests.engine_steps import Steps


def test_migration_0026_exists() -> None:
    mig = Path(__file__).resolve().parents[1] / "prospecta/db/migrations/0026_ghost_probe_trace.sql"
    sql = mig.read_text()
    assert "CREATE TABLE IF NOT EXISTS ghost_probe_runs" in sql
    assert "degraded BOOLEAN" in sql


def test_ambient_ghost_default_off():
    # A client cannot opt itself in by supplying a feature flag.
    with Steps('ghost.probe', {'query': 'lamp', 'ambient_ghost': {'enabled': True}}) as p:
        p.advance('archive')
        assert p.reply()['reason'] == 'feature_disabled'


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


def _discover(p, standing='active', scope='shared'):
    p.advance('archive', tag='1')
    p.advance('connect')
    p.advance('sql', rows=[['task_domain', '{}', '1']])
    body = '[user#0] lamp'
    p.advance('sql', rows=[['trial', 'unit', 'session', '0', body, '4', '[]', None,
                            hashlib.sha256(body.encode()).hexdigest(), scope, '["other"]', None,
                            standing, '[]', '1']])


def test_ghost_probe_blocks_acl_and_retracted_before_model():
    # Even a faulty SELECT that returned a forbidden row must not prompt a model.
    for standing, scope in [('active', 'confined'), ('retracted', 'shared'), ('disputed', 'shared')]:
        with Steps('ghost.probe', {'query': 'lamp'}) as p:
            _discover(p, standing, scope)
            assert 'INSERT INTO ghost_probe_runs' in p.advance('sql', rows=[['t']])['text']
            assert p.reply()['degraded']


def test_ghost_probe_approach_a_fallback_and_timeout_degradation():
    with Steps('ghost.probe', {'query': 'lamp', 'deadline_ms': 100}) as p:
        _discover(p)
        assert p.advance('model', tag='fixture')['service'] == 'witness'
        p.advance('elapsed', value=101)
        assert 'INSERT INTO ghost_probe_runs' in p.advance('sql', rows=[['t']])['text']
        failure = p.reply()
        assert failure['engine'] == 'A' and failure['reason'] == 'deadline_exceeded'
        assert failure['degraded'] and not failure['clues']
