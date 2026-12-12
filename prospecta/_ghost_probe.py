"""Queryable Memory Phase 2: GhostProbe FFI + Approaches C & A behind PROSPECTA_QUERYABLE_MEMORY."""

from __future__ import annotations

import json
import time
from typing import Any, Callable, Sequence

from prospecta._core_ffi import call_lean_json, load_core_library
from prospecta._epochs import queryable_memory_enabled
from prospecta.extensions import AclFilter


def ambient_ghost_enabled(recall_config: dict[str, Any] | None) -> bool:
    """Default-OFF ambient pre-turn trigger gate (recall_config.ambient_ghost.enabled = false)."""
    if not isinstance(recall_config, dict):
        return False
    ag = recall_config.get("ambient_ghost")
    if not isinstance(ag, dict):
        return False
    return bool(ag.get("enabled", False))


def compile_probe(questions: Sequence[dict[str, Any]]) -> dict[str, Any]:
    """Compile MCQ probe via Lean 4.36 FFI (injects UNMENTIONED, NEEDS_ANALYSIS, unlisted_clue)."""
    lib = load_core_library()
    resp = call_lean_json(lib, "prospecta_lean_ghost_probe_compile_json", {"questions": list(questions)})
    if resp.get("status") != "ok":
        raise ValueError(f"compile_probe failed: {resp.get('error', resp)}")
    return resp


def can_ghost_see_epoch(
    *,
    acl: AclFilter,
    visibility_scope: str,
    acl_principals: Sequence[str] = (),
    scope_id: str | None = None,
    standing: str = "active",
    provenance: Sequence[dict[str, str]] = (),
    retracted_sources: Sequence[str] = (),
) -> bool:
    """Enforce Lean AclPolicy.canReadOn .ghostProbe + Provenance.isVisible before any model call."""
    lib = load_core_library()
    payload = {
        "acl": {
            "principal": acl.principal,
            "authorized_scopes": list(acl.authorized_scopes),
            "allow_shared": bool(acl.allow_shared),
        },
        "scope": {
            "kind": visibility_scope,
            "principals": list(acl_principals),
            "scope_id": scope_id,
        },
        "standing": standing,
        "provenance": list(provenance),
        "retracted_sources": list(retracted_sources),
    }
    resp = call_lean_json(lib, "prospecta_lean_ghost_can_see_epoch_json", payload)
    if resp.get("status") != "ok":
        raise ValueError(f"can_ghost_see_epoch failed: {resp.get('error', resp)}")
    return bool(resp["allowed"])


def evaluate_escalation(
    epoch_answers: Sequence[dict[str, Any]],
    *,
    needs_analysis_threshold_pct: int = 20,
    entropy_threshold_pct: int = 50,
) -> list[dict[str, Any]]:
    """Evaluate Pass 2 Witness escalation via Lean 4.36 FFI."""
    lib = load_core_library()
    payload = {
        "needs_analysis_threshold_pct": int(needs_analysis_threshold_pct),
        "entropy_threshold_pct": int(entropy_threshold_pct),
        "epoch_answers": list(epoch_answers),
    }
    resp = call_lean_json(lib, "prospecta_lean_ghost_probe_escalate_json", payload)
    if resp.get("status") != "ok":
        raise ValueError(f"evaluate_escalation failed: {resp.get('error', resp)}")
    return list(resp["escalated"])


def _record_trace(
    conn: Any | None,
    *,
    bank_id: str,
    engine: str,
    candidate_count: int,
    escalated_count: int,
    escalation_reasons: list[dict[str, Any]],
    decision_ms: int,
    witness_ms: int,
    degraded: bool,
) -> None:
    if conn is None:
        return
    with conn.cursor() as cur:
        cur.execute(
            """
            INSERT INTO ghost_probe_runs (
                bank_id, engine, candidate_count, escalated_count,
                escalation_reasons, decision_ms, witness_ms, degraded
            ) VALUES (%s, %s, %s, %s, %s::jsonb, %s, %s, %s)
            """,
            (
                bank_id,
                engine,
                candidate_count,
                escalated_count,
                json.dumps(escalation_reasons),
                decision_ms,
                witness_ms,
                degraded,
            ),
        )


def run_ghost_probe(
    *,
    bank_id: str,
    query: str,
    epochs: Sequence[dict[str, Any]],
    acl: AclFilter,
    retracted_sources: Sequence[str] = (),
    questions: Sequence[dict[str, Any]] = (),
    engine: str = "auto",
    deadline_ms: int = 2000,
    decision_fn: Callable[[dict[str, Any], dict[str, Any]], dict[str, Any]] | None = None,
    witness_fn: Callable[[dict[str, Any], str], dict[str, Any]] | None = None,
    conn: Any | None = None,
) -> dict[str, Any]:
    """Execute Ghost Probe (Approach C for MCQs, Approach A fallback for 0-question queries).

    - Gated by PROSPECTA_QUERYABLE_MEMORY (default OFF).
    - Filters all epochs through Lean `can_ghost_see_epoch` BEFORE any model sees epoch text.
    - Degrades cleanly with `degraded: True` on timeout or provider error (P22).
    """
    chosen_engine = "A" if (engine == "A" or (engine == "auto" and not questions)) else "C"

    if not queryable_memory_enabled():
        return {
            "engine": chosen_engine,
            "answers": [],
            "clues": [],
            "escalated": [],
            "citations": [],
            "degraded": True,
            "reason": "feature_disabled",
        }

    # Hard pre-model ACL + Provenance filter (Lean FFI)
    visible_epochs = [
        ep
        for ep in epochs
        if can_ghost_see_epoch(
            acl=acl,
            visibility_scope=ep.get("visibility_scope", "shared"),
            acl_principals=ep.get("acl_principals", ()),
            scope_id=ep.get("scope_id"),
            standing=ep.get("standing", "active"),
            provenance=ep.get("provenance_refs", ()),
            retracted_sources=retracted_sources,
        )
    ]

    t0 = time.monotonic()
    deadline_s = max(0.001, deadline_ms / 1000.0)
    answers: list[dict[str, Any]] = []
    clues: list[dict[str, Any]] = []
    escalated: list[dict[str, Any]] = []
    citations: list[dict[str, Any]] = []
    degraded = False
    decision_ms = 0
    witness_ms = 0

    try:
        if chosen_engine == "A":
            # Approach A: Unstructured Funnel -> literal Witness summaries
            tw0 = time.monotonic()
            for ep in visible_epochs:
                if (time.monotonic() - t0) > deadline_s:
                    degraded = True
                    break
                if witness_fn is not None:
                    w = witness_fn(ep, query)
                    clues.append({"epoch_key": ep["epoch_key"], "summary": w.get("summary", "")})
                    citations.append({"epoch_key": ep["epoch_key"], "raw_wire_uri": ep.get("raw_wire_uri")})
            witness_ms = int((time.monotonic() - tw0) * 1000)
        else:
            # Approach C: Single-Pass Grammar-Gated Hybrid
            compiled = compile_probe(questions)
            td0 = time.monotonic()
            for ep in visible_epochs:
                if (time.monotonic() - t0) > deadline_s:
                    degraded = True
                    break
                if decision_fn is not None:
                    ans = decision_fn(ep, compiled)
                    answers.append(ans)
            decision_ms = int((time.monotonic() - td0) * 1000)

            if answers and not degraded:
                escalated = evaluate_escalation(answers)
                esc_keys = {e["epoch_key"] for e in escalated}
                tw0 = time.monotonic()
                for ep in visible_epochs:
                    if ep["epoch_key"] not in esc_keys:
                        continue
                    if (time.monotonic() - t0) > deadline_s:
                        degraded = True
                        break
                    if witness_fn is not None:
                        w = witness_fn(ep, query)
                        clues.append({"epoch_key": ep["epoch_key"], "summary": w.get("summary", "")})
                        citations.append({"epoch_key": ep["epoch_key"], "raw_wire_uri": ep.get("raw_wire_uri")})
                witness_ms = int((time.monotonic() - tw0) * 1000)
    except (TimeoutError, Exception):
        degraded = True

    _record_trace(
        conn,
        bank_id=bank_id,
        engine=chosen_engine,
        candidate_count=len(visible_epochs),
        escalated_count=len(escalated),
        escalation_reasons=escalated,
        decision_ms=decision_ms,
        witness_ms=witness_ms,
        degraded=degraded,
    )

    return {
        "engine": chosen_engine,
        "answers": answers,
        "clues": clues,
        "escalated": escalated,
        "citations": citations,
        "degraded": degraded,
    }
