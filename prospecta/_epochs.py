"""Queryable Memory Phase 1: epoch_put and epoch_get backed by Lean EpochSkeletal FFI."""

from __future__ import annotations

import hashlib
import json
import os
from typing import Any, Sequence

from prospecta._epoch_skeletal import skeletonize_epoch
from prospecta.extensions import (
    AclFilter,
    VisibilityScope,
    can_read,
    is_visible,
)


def queryable_memory_enabled() -> bool:
    """Feature flag PROSPECTA_QUERYABLE_MEMORY (default OFF per VBM)."""
    val = os.environ.get("PROSPECTA_QUERYABLE_MEMORY", "0").strip().lower()
    return val in ("1", "true", "yes", "on")


def render_skeletal_text(turns: Sequence[dict[str, Any]]) -> str:
    """Render normalized skeletal turns into a deterministic plain-text transcript."""
    lines = [f"[{t['role']}#{t['turn_index']}] {t['content']}" for t in turns]
    return "\n".join(lines)


def estimate_tokens(text: str) -> int:
    """Deterministic coarse token estimate (~4 chars/token)."""
    if not text:
        return 0
    return max(1, (len(text) + 3) // 4)


def epoch_put(
    conn: Any,
    bank_id: str,
    *,
    agent_id: str,
    session_id: str,
    epoch_seq: int,
    turns: list[dict[str, Any]],
    raw_wire_uri: str = "",
    max_tool_chars: int = 2000,
    visibility_scope: str = "shared",
    acl_principals: Sequence[str] = (),
    scope_id: str | None = None,
    standing: str = "active",
    provenance_refs: Sequence[dict[str, str]] = (),
) -> dict[str, Any]:
    """Skeletonize turns via Lean FFI (0 LLM calls) and store in skeletal_epochs."""
    skel = skeletonize_epoch(
        agent_id=agent_id,
        session_id=session_id,
        epoch_seq=epoch_seq,
        turns=turns,
        raw_wire_uri=raw_wire_uri,
        max_tool_chars=max_tool_chars,
    )
    skeletal_text = render_skeletal_text(skel["turns"])
    token_estimate = estimate_tokens(skeletal_text)
    content_sha256 = hashlib.sha256(skeletal_text.encode("utf-8")).hexdigest()
    escape_pointers = skel["escape_pointers"]

    with conn.cursor() as cur:
        cur.execute(
            """
            INSERT INTO skeletal_epochs (
                bank_id, agent_id, session_id, epoch_seq,
                skeletal_text, token_estimate, escape_pointers, raw_wire_uri,
                content_sha256, visibility_scope, acl_principals, scope_id,
                standing, provenance_refs
            ) VALUES (
                %s, %s, %s, %s,
                %s, %s, %s::jsonb, %s,
                %s, %s, %s, %s,
                %s, %s::jsonb
            )
            ON CONFLICT (bank_id, agent_id, session_id, epoch_seq) DO UPDATE SET
                skeletal_text = EXCLUDED.skeletal_text,
                token_estimate = EXCLUDED.token_estimate,
                escape_pointers = EXCLUDED.escape_pointers,
                raw_wire_uri = EXCLUDED.raw_wire_uri,
                content_sha256 = EXCLUDED.content_sha256,
                visibility_scope = EXCLUDED.visibility_scope,
                acl_principals = EXCLUDED.acl_principals,
                scope_id = EXCLUDED.scope_id,
                standing = EXCLUDED.standing,
                provenance_refs = EXCLUDED.provenance_refs
            """,
            (
                bank_id,
                agent_id,
                session_id,
                int(epoch_seq),
                skeletal_text,
                token_estimate,
                json.dumps(escape_pointers),
                raw_wire_uri or None,
                content_sha256,
                visibility_scope,
                list(acl_principals),
                scope_id,
                standing,
                json.dumps(list(provenance_refs)),
            ),
        )

    return {
        "bank_id": bank_id,
        "agent_id": agent_id,
        "session_id": session_id,
        "epoch_seq": int(epoch_seq),
        "skeletal_text": skeletal_text,
        "token_estimate": token_estimate,
        "escape_pointers": escape_pointers,
        "raw_wire_uri": raw_wire_uri or None,
        "content_sha256": content_sha256,
        "visibility_scope": visibility_scope,
        "acl_principals": list(acl_principals),
        "scope_id": scope_id,
        "standing": standing,
        "provenance_refs": list(provenance_refs),
    }


def epoch_get(
    conn: Any,
    bank_id: str,
    *,
    agent_id: str,
    session_id: str,
    epoch_seq: int,
    acl: AclFilter | None = None,
    retracted_sources: Sequence[str] = (),
) -> dict[str, Any] | None:
    """Fetch a skeletal epoch, enforcing Lean ACL + Provenance visibility gates."""
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT bank_id, agent_id, session_id, epoch_seq,
                   skeletal_text, token_estimate, escape_pointers, raw_wire_uri,
                   content_sha256, visibility_scope, acl_principals, scope_id,
                   standing, provenance_refs
            FROM skeletal_epochs
            WHERE bank_id = %s AND agent_id = %s AND session_id = %s AND epoch_seq = %s
            """,
            (bank_id, agent_id, session_id, int(epoch_seq)),
        )
        row = cur.fetchone()
    if row is None:
        return None

    esc = json.loads(row[6]) if isinstance(row[6], str) else (row[6] or [])
    prov_raw = json.loads(row[13]) if isinstance(row[13], str) else (row[13] or [])

    if acl is not None:
        scope = VisibilityScope(
            kind=row[9],
            principals=tuple(row[10] or ()),
            scope_id=row[11],
        )
        if not can_read(acl, scope):
            return None

    if not is_visible(row[12], prov_raw, set(retracted_sources)):
        return None

    return {
        "bank_id": row[0],
        "agent_id": row[1],
        "session_id": row[2],
        "epoch_seq": row[3],
        "skeletal_text": row[4],
        "token_estimate": row[5],
        "escape_pointers": esc,
        "raw_wire_uri": row[7],
        "content_sha256": row[8],
        "visibility_scope": row[9],
        "acl_principals": list(row[10] or ()),
        "scope_id": row[11],
        "standing": row[12],
        "provenance_refs": prov_raw,
    }
