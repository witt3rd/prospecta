"""Offline Tier 1 FFI conformance tests for ProspectaSpec.FFI.Extensions (libprospecta_core.so)."""

from __future__ import annotations

from prospecta import _core_ffi
from prospecta.extensions import (
    AclFilter,
    PromotionAttestation,
    VisibilityScope,
    can_read,
    is_visible,
    strict_scope_meet,
)


def test_acl_can_read_and_strict_scope_meet_via_ffi() -> None:
    alice = AclFilter(principal="alice", authorized_scopes=("proj-1",), allow_shared=True)
    bob = AclFilter(principal="bob", authorized_scopes=("proj-2",), allow_shared=False)

    assert can_read(alice, VisibilityScope("confined", principals=("alice", "carol"))) is True
    assert can_read(bob, VisibilityScope("confined", principals=("alice", "carol"))) is False
    assert can_read(alice, VisibilityScope("scoped", scope_id="proj-1")) is True
    assert can_read(alice, VisibilityScope("scoped", scope_id="proj-2")) is False
    assert can_read(alice, VisibilityScope("shared")) is True
    assert can_read(bob, VisibilityScope("shared")) is False

    m1 = strict_scope_meet(
        VisibilityScope("confined", principals=("alice", "carol")),
        VisibilityScope("confined", principals=("alice", "bob")),
    )
    assert m1 == VisibilityScope("confined", principals=("alice",))
    m2 = strict_scope_meet(
        VisibilityScope("confined", principals=("alice",)),
        VisibilityScope("scoped", scope_id="proj-1"),
    )
    assert m2 == VisibilityScope("confined", principals=())


def test_provenance_is_visible_via_ffi() -> None:
    prov = [{"source_key": "src-1", "content_hash": "h1"}]
    assert is_visible("active", prov, set()) is True
    assert is_visible("active", prov, {"src-1"}) is False
    assert is_visible("disputed", prov, set()) is False
    assert is_visible("retracted", prov, set()) is False


def test_promotion_attestation_via_ffi() -> None:
    assert PromotionAttestation(True, True, True, True).is_valid() is True
    assert PromotionAttestation(True, True, False, True).is_valid() is False


def test_graph_closed_subgraph_and_merge_nodes_retracted_sticky_via_ffi() -> None:
    lib = _core_ffi.load_core_library()
    sub = _core_ffi.call_lean_json(
        lib,
        "prospecta_lean_ext_closed_subgraph_json",
        {
            "acl": {"principal": "alice", "authorized_scopes": ["s1"], "allow_shared": True},
            "retracted": [],
            "nodes": [
                {"id": "n1", "entity_type": "team", "scope": {"kind": "shared"}, "standing": "active", "provenance": []},
                {"id": "n2", "entity_type": "person", "scope": {"kind": "confined", "principals": ["bob"]}, "standing": "active", "provenance": []},
            ],
            "edges": [
                {"id": "e1", "src_id": "n1", "dst_id": "n2", "relation": "owns", "scope": {"kind": "shared"}, "standing": "active", "provenance": []},
            ],
        },
    )
    assert sub == {"status": "ok", "node_ids": ["n1"], "edge_ids": []}

    merged = _core_ffi.call_lean_json(
        lib,
        "prospecta_lean_ext_merge_nodes_json",
        {
            "target": {
                "id": "n1",
                "entity_type": "team",
                "scope": {"kind": "shared"},
                "standing": "active",
                "provenance": [{"source_key": "s1", "content_hash": "h1"}],
            },
            "source": {
                "id": "n2",
                "entity_type": "team",
                "scope": {"kind": "confined", "principals": ["alice"]},
                "standing": "retracted",
                "provenance": [{"source_key": "s2", "content_hash": "h2"}],
            },
        },
    )
    assert merged["status"] == "ok"
    assert merged["scope"] == {"kind": "confined", "principals": ["alice"], "scope_id": None}
    assert merged["standing"] == "retracted"
    assert len(merged["provenance"]) == 2


def test_overlay_dream_eligible_rollup_idempotent_via_ffi() -> None:
    lib = _core_ffi.load_core_library()
    items = [
        {"id": "i1", "seq": 5, "scope": {"kind": "shared"}, "standing": "active", "provenance": [{"source_key": "k1", "content_hash": "h1"}]},
        {"id": "i2", "seq": 9, "scope": {"kind": "confined", "principals": ["alice"]}, "standing": "active", "provenance": [{"source_key": "k2", "content_hash": "h2"}]},
    ]
    r1 = _core_ffi.call_lean_json(
        lib,
        "prospecta_lean_ext_eligible_rollup_json",
        {
            "acl": {"principal": "alice", "authorized_scopes": ["s1"], "allow_shared": True},
            "retracted": [],
            "watermark": 0,
            "items": items,
        },
    )
    assert r1["status"] == "ok"
    assert r1["eligible_ids"] == ["i1", "i2"]
    assert r1["scope"] == {"kind": "confined", "principals": ["alice"], "scope_id": None}
    assert r1["next_watermark"] == 9

    r2 = _core_ffi.call_lean_json(
        lib,
        "prospecta_lean_ext_eligible_rollup_json",
        {
            "acl": {"principal": "alice", "authorized_scopes": ["s1"], "allow_shared": True},
            "retracted": [],
            "watermark": r1["next_watermark"],
            "items": items,
        },
    )
    assert r2["status"] == "ok"
    assert r2["eligible_ids"] == []
    assert r2["next_watermark"] == 9
