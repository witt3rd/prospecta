"""FFI wrapper for Lean 4.36 ProspectaSpec.EpochSkeletal (zero duplicate policy logic)."""

from __future__ import annotations

from typing import Any

from prospecta._core_ffi import call_lean_json, load_core_library


def skeletonize_epoch(
    *,
    agent_id: str,
    session_id: str,
    epoch_seq: int,
    turns: list[dict[str, Any]],
    raw_wire_uri: str = "",
    max_tool_chars: int = 2000,
) -> dict[str, Any]:
    """Deterministically skeletonize raw turns via Lean 4.36 `libprospecta_core.so` (0 LLM calls)."""
    lib = load_core_library()
    payload = {
        "agent_id": agent_id,
        "session_id": session_id,
        "epoch_seq": int(epoch_seq),
        "raw_wire_uri": raw_wire_uri,
        "max_tool_chars": int(max_tool_chars),
        "turns": turns,
    }
    resp = call_lean_json(lib, "prospecta_lean_epoch_skeletonize_json", payload)
    if resp.get("status") != "ok":
        raise ValueError(f"epoch_skeletonize failed: {resp.get("error", "unknown error")}")
    return resp
