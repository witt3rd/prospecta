"""Tests for Lean 4.36 EpochSkeletal FFI wrapper."""

from __future__ import annotations

import pytest

from prospecta._epoch_skeletal import skeletonize_epoch


def test_skeletonize_strips_compaction_summary_and_preserves_prose() -> None:
    res = skeletonize_epoch(
        agent_id="agent-alpha",
        session_id="sess-001",
        epoch_seq=2,
        raw_wire_uri="file:///archive/sess-001/wire.jsonl",
        max_tool_chars=20,
        turns=[
            {"turn_index": 0, "role": "compaction_summary", "content": "inherited rumor"},
            {"turn_index": 1, "role": "user", "content": "Investigate cache miss"},
            {"turn_index": 2, "role": "assistant", "content": "Checking index scan"},
            {"turn_index": 3, "role": "tool_call", "content": "run_sql(EXPLAIN ...)"},
            {
                "turn_index": 4,
                "role": "tool_result",
                "content": "A" * 50,
                "wire_uri": "file:///archive/sess-001/wire.jsonl",
                "byte_start": 120,
                "byte_end": 420,
                "sha256": "abc123",
            },
        ],
    )
    assert res["status"] == "ok"
    assert res["epoch_id"] == {
        "agent_id": "agent-alpha",
        "session_id": "sess-001",
        "epoch_seq": 2,
    }
    roles = [t["role"] for t in res["turns"]]
    assert "compaction_summary" not in roles
    assert roles == ["user", "assistant", "tool_call", "tool_result"]
    assert res["turns"][0]["content"] == "Investigate cache miss"
    assert res["turns"][1]["content"] == "Checking index scan"
    assert res["turns"][2]["content"] == "run_sql(EXPLAIN ...)"
    assert res["turns"][3]["trimmed"] is True
    assert "...[trimmed]..." in res["turns"][3]["content"]
    assert res["turns"][3]["escape_pointer"] == {
        "wire_uri": "file:///archive/sess-001/wire.jsonl",
        "byte_start": 120,
        "byte_end": 420,
        "sha256": "abc123",
    }
    assert len(res["escape_pointers"]) == 1


def test_skeletonize_rejects_invalid_role() -> None:
    with pytest.raises(ValueError, match="invalid turn role"):
        skeletonize_epoch(
            agent_id="agent-alpha",
            session_id="sess-001",
            epoch_seq=0,
            turns=[{"turn_index": 0, "role": "bogus", "content": "x"}],
        )
