"""Product-agnostic memory extensions:

1. Grant-scoped ACL visibility filter (``AclFilter``, ``can_read``, ``strict_scope_meet``)
2. Provenance chains & non-destructive soft-retraction (``soft_retract_source``, ``is_visible``)
3. Closed-subgraph knowledge-graph queries & scope-meet entity merges
4. Four-gate copy-on-write overlay promotion & watermarked cross-bank dream rollups

All invariants mirror the machine-checked Lean 4.36.0 proofs in
``spec/ProspectaSpec/{AclPolicy,Provenance,GraphView,OverlayDream}``.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from typing import Any, Literal, Sequence

from prospecta import _core_ffi


def _ext_call(symbol: str, payload: dict[str, Any]) -> dict[str, Any]:
    lib = _core_ffi.load_core_library()
    resp = _core_ffi.call_lean_json(lib, symbol, payload)
    if resp.get("status") != "ok":
        raise ValueError(f"{symbol} failed: {resp.get('error', resp)}")
    return resp


def _acl_dict(acl: "AclFilter") -> dict[str, Any]:
    return {
        "principal": acl.principal,
        "authorized_scopes": list(acl.authorized_scopes),
        "allow_shared": bool(acl.allow_shared),
    }


def _scope_dict(scope: "VisibilityScope") -> dict[str, Any]:
    return {
        "kind": scope.kind,
        "principals": list(scope.principals),
        "scope_id": scope.scope_id,
    }


def _scope_from_dict(d: dict[str, Any]) -> "VisibilityScope":
    return VisibilityScope(
        kind=d["kind"],
        principals=tuple(d.get("principals") or ()),
        scope_id=d.get("scope_id"),
    )

VisibilityKind = Literal["confined", "scoped", "shared"]
StandingKind = Literal["active", "disputed", "retracted"]


@dataclass(frozen=True)
class VisibilityScope:
    kind: VisibilityKind
    principals: tuple[str, ...] = ()
    scope_id: str | None = None


@dataclass(frozen=True)
class AclFilter:
    principal: str
    authorized_scopes: tuple[str, ...] = ()
    allow_shared: bool = True


@dataclass(frozen=True)
class ProvenanceRef:
    source_key: str
    content_hash: str

    def to_dict(self) -> dict[str, str]:
        return {"source_key": self.source_key, "content_hash": self.content_hash}


@dataclass(frozen=True)
class PromotionAttestation:
    sanitized: bool
    floor_preserved: bool
    eval_certified: bool
    grant_recorded: bool

    def is_valid(self) -> bool:
        return bool(_ext_call("prospecta_lean_ext_can_promote_overlay_json", self.to_dict())["allowed"])

    def to_dict(self) -> dict[str, bool]:
        return {
            "sanitized": self.sanitized,
            "floor_preserved": self.floor_preserved,
            "eval_certified": self.eval_certified,
            "grant_recorded": self.grant_recorded,
        }


def can_read(acl: AclFilter, scope: VisibilityScope) -> bool:
    """Unified read gate across recall, dream, overlay promotion, and graph query (Lean->C23 FFI)."""
    return bool(
        _ext_call(
            "prospecta_lean_ext_can_read_json",
            {"acl": _acl_dict(acl), "scope": _scope_dict(scope)},
        )["allowed"]
    )


def strict_scope_meet(s1: VisibilityScope, s2: VisibilityScope) -> VisibilityScope:
    """Most restrictive visibility scope of two scopes (never escalates visibility; Lean->C23 FFI)."""
    resp = _ext_call(
        "prospecta_lean_ext_strict_scope_meet_json",
        {"s1": _scope_dict(s1), "s2": _scope_dict(s2)},
    )
    return _scope_from_dict(resp["scope"])


def is_visible(
    standing: StandingKind,
    provenance: Sequence[dict[str, Any]],
    retracted_keys: set[str],
) -> bool:
    """Active standing and no provenance ref in retracted_keys (Lean->C23 FFI)."""
    prov_norm = [
        {"source_key": str(ref.get("source_key", "")), "content_hash": str(ref.get("content_hash", ""))}
        for ref in provenance
    ]
    return bool(
        _ext_call(
            "prospecta_lean_ext_is_visible_json",
            {"standing": standing, "provenance": prov_norm, "retracted": sorted(retracted_keys)},
        )["visible"]
    )


def soft_retract_source(
    conn: Any,
    bank_id: str,
    source_key: str,
    reason: str | None = None,
) -> None:
    """Record a non-destructive soft-retraction for ``source_key`` in ``bank_id``."""
    with conn.cursor() as cur:
        cur.execute(
            """
            INSERT INTO retracted_sources (bank_id, source_key, reason)
            VALUES (%s, %s, %s)
            ON CONFLICT (bank_id, source_key)
            DO UPDATE SET reason = COALESCE(EXCLUDED.reason, retracted_sources.reason),
                          retracted_at = now()
            """,
            (bank_id, source_key, reason),
        )
    conn.commit()


def list_retracted_sources(conn: Any, bank_id: str) -> set[str]:
    with conn.cursor() as cur:
        cur.execute(
            "SELECT source_key FROM retracted_sources WHERE bank_id = %s",
            (bank_id,),
        )
        return {row[0] for row in cur.fetchall()}


def query_visible_documents(
    conn: Any,
    bank_id: str,
    acl: AclFilter,
) -> list[dict[str, Any]]:
    """Return documents in ``bank_id`` passing both ACL and soft-retraction filters."""
    retracted = list_retracted_sources(conn, bank_id)
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT id::text, source, visibility_scope, acl_principals, scope_id, standing, provenance_refs
            FROM documents
            WHERE bank_id = %s AND standing = 'active'
            ORDER BY source
            """,
            (bank_id,),
        )
        rows = cur.fetchall()
    out: list[dict[str, Any]] = []
    for doc_id, source, vis, principals, scope_id, standing, prov in rows:
        scope = VisibilityScope(vis, tuple(principals or ()), scope_id)
        prov_list = prov if isinstance(prov, list) else json.loads(prov or "[]")
        if can_read(acl, scope) and is_visible(standing, prov_list, retracted):
            out.append(
                {
                    "id": doc_id,
                    "source": source,
                    "visibility_scope": vis,
                    "scope_id": scope_id,
                    "standing": standing,
                    "provenance_refs": prov_list,
                }
            )
    return out


def query_closed_subgraph(
    conn: Any,
    bank_id: str,
    acl: AclFilter,
) -> dict[str, list[dict[str, Any]]]:
    """Return a closed subgraph (no dangling edges) filtered by ACL and soft-retraction."""
    retracted = list_retracted_sources(conn, bank_id)
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT id::text, name, etype, visibility_scope,
                   acl_principals, scope_id, standing, provenance_refs
            FROM memory_entities
            WHERE bank_id = %s AND standing = 'active'
            ORDER BY name
            """,
            (bank_id,),
        )
        node_rows = cur.fetchall()

        cur.execute(
            """
            SELECT id::text, src_entity_id::text, dst_entity_id::text, relation,
                   visibility_scope, acl_principals, scope_id, standing, provenance_refs
            FROM entity_links
            WHERE bank_id = %s AND standing = 'active'
            ORDER BY id
            """,
            (bank_id,),
        )
        edge_rows = cur.fetchall()

    vis_nodes: list[dict[str, Any]] = []
    vis_ids: set[str] = set()
    for nid, name, etype, vis, principals, scope_id, standing, prov in node_rows:
        scope = VisibilityScope(vis, tuple(principals or ()), scope_id)
        prov_list = prov if isinstance(prov, list) else json.loads(prov or "[]")
        if can_read(acl, scope) and is_visible(standing, prov_list, retracted):
            vis_ids.add(nid)
            vis_nodes.append(
                {
                    "id": nid,
                    "name": name,
                    "etype": etype,
                    "visibility_scope": vis,
                    "provenance_refs": prov_list,
                }
            )

    vis_edges: list[dict[str, Any]] = []
    for eid, src, dst, rel, vis, principals, scope_id, standing, prov in edge_rows:
        if src not in vis_ids or dst not in vis_ids:
            continue
        scope = VisibilityScope(vis, tuple(principals or ()), scope_id)
        prov_list = prov if isinstance(prov, list) else json.loads(prov or "[]")
        if can_read(acl, scope) and is_visible(standing, prov_list, retracted):
            vis_edges.append(
                {
                    "id": eid,
                    "src_entity_id": src,
                    "dst_entity_id": dst,
                    "relation": rel,
                    "visibility_scope": vis,
                    "provenance_refs": prov_list,
                }
            )

    return {"nodes": vis_nodes, "edges": vis_edges}


def merge_entity_records(
    conn: Any,
    bank_id: str,
    target_entity_id: str,
    source_entity_id: str,
) -> dict[str, Any]:
    """Merge ``source_entity_id`` into ``target_entity_id`` using ``strict_scope_meet``
    and provenance union (never escalates visibility; soft-retracts source)."""
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT id::text, visibility_scope, acl_principals, scope_id, standing, provenance_refs
            FROM memory_entities
            WHERE bank_id = %s AND id::text IN (%s, %s)
            """,
            (bank_id, target_entity_id, source_entity_id),
        )
        rows = {r[0]: r for r in cur.fetchall()}
        if target_entity_id not in rows or source_entity_id not in rows:
            raise ValueError("both target and source entities must exist in bank")
        _, t_vis, t_p, t_sid, t_st, t_prov = rows[target_entity_id]
        _, s_vis, s_p, s_sid, s_st, s_prov = rows[source_entity_id]

        meet = strict_scope_meet(
            VisibilityScope(t_vis, tuple(t_p or ()), t_sid),
            VisibilityScope(s_vis, tuple(s_p or ()), s_sid),
        )
        merged_standing: StandingKind = (
            "active" if (t_st == "active" and s_st == "active") else "disputed"
        )
        t_list = t_prov if isinstance(t_prov, list) else json.loads(t_prov or "[]")
        s_list = s_prov if isinstance(s_prov, list) else json.loads(s_prov or "[]")
        merged_prov = t_list + s_list

        cur.execute(
            """
            UPDATE memory_entities
            SET visibility_scope = %s,
                acl_principals = %s,
                scope_id = %s,
                standing = %s,
                provenance_refs = %s::jsonb
            WHERE bank_id = %s AND id::text = %s
            """,
            (
                meet.kind,
                list(meet.principals),
                meet.scope_id,
                merged_standing,
                json.dumps(merged_prov),
                bank_id,
                target_entity_id,
            ),
        )
        cur.execute(
            """
            UPDATE memory_entities
            SET standing = 'retracted'
            WHERE bank_id = %s AND id::text = %s
            """,
            (bank_id, source_entity_id),
        )
    conn.commit()
    return {
        "id": target_entity_id,
        "visibility_scope": meet.kind,
        "acl_principals": list(meet.principals),
        "scope_id": meet.scope_id,
        "standing": merged_standing,
        "provenance_refs": merged_prov,
    }


def promote_overlay_doc(
    conn: Any,
    overlay_bank_id: str,
    overlay_source: str,
    base_bank_id: str,
    base_source: str,
    attestation: PromotionAttestation,
) -> bool:
    """Promote a copy-on-write overlay doc to a base bank iff all 4 gates pass."""
    if not attestation.is_valid():
        return False
    with conn.cursor() as cur:
        cur.execute(
            """
            UPDATE doc_heads
            SET overlay_of_bank_id = %s,
                overlay_of_path = %s,
                promotion_attestation = %s::jsonb
            WHERE bank_id = %s AND source = %s
            """,
            (
                base_bank_id,
                base_source,
                json.dumps(attestation.to_dict()),
                overlay_bank_id,
                overlay_source,
            ),
        )
    conn.commit()
    return True


def advance_dream_watermark(
    conn: Any,
    bank_id: str,
    source_bank_id: str,
    candidate_seqs: Sequence[int],
) -> tuple[int, list[int]]:
    """Return ``(new_watermark, eligible_seqs)`` with strict watermark idempotence."""
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT watermark_seq FROM dream_watermarks
            WHERE bank_id = %s AND source_bank_id = %s
            """,
            (bank_id, source_bank_id),
        )
        row = cur.fetchone()
        current = int(row[0]) if row is not None else 0
        eligible = [s for s in candidate_seqs if s > current]
        if not eligible:
            return current, []
        new_wm = max(eligible)
        cur.execute(
            """
            INSERT INTO dream_watermarks (bank_id, source_bank_id, watermark_seq, updated_at)
            VALUES (%s, %s, %s, now())
            ON CONFLICT (bank_id, source_bank_id)
            DO UPDATE SET watermark_seq = EXCLUDED.watermark_seq, updated_at = now()
            """,
            (bank_id, source_bank_id, new_wm),
        )
    conn.commit()
    return new_wm, eligible
