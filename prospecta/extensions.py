from __future__ import annotations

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
