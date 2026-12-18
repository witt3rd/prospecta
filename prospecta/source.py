"""Index records IN PLACE from views a host application provides.

Prospecta knows nothing about the host: it only reads a view contract (see
docs/source-contract.md) from a configured schema. It never copies record text
into a store of record. What it keeps are derived items (chunks,
embeddings) plus one reference row per record
(source_refs: kind, record id, revision, filter columns; no text).

All operations are idempotent and keyed by (kind, record_id, revision).
"""
from __future__ import annotations

import ctypes
import json
import os
import threading
from dataclasses import dataclass, field

from prospecta._core_ffi import (
    call_lean_json,
    call_lean_str,
    init_lean_module,
    load_core_library,
    mk_lean_string,
)


MAX_INDEX_CONCURRENCY = 32
DEFAULT_INDEX_CONCURRENCY = 8

_SCALAR_LOCK = threading.Lock()


def _source_contract_lib() -> ctypes.CDLL:
    lib = load_core_library(auto_build=True, verify_abi=True)
    init_lean_module(lib, "initialize_ProspectaSpec_ProspectaSpec_FFI_SourceContract")
    with _SCALAR_LOCK:
        if not getattr(lib, "_prospecta_source_scalar_bound", False):
            lib.prospecta_lean_source_clamp_concurrency.argtypes = [ctypes.c_int64]
            lib.prospecta_lean_source_clamp_concurrency.restype = ctypes.c_uint32

            lib.prospecta_lean_source_is_valid_ident.argtypes = [ctypes.c_void_p]
            lib.prospecta_lean_source_is_valid_ident.restype = ctypes.c_uint8

            lib._prospecta_source_scalar_bound = True
    return lib


def _clamp_concurrency(n: int) -> int:
    lib = _source_contract_lib()
    return int(lib.prospecta_lean_source_clamp_concurrency(int(n)))


def default_concurrency() -> int:
    """PROSPECTA_INDEX_CONCURRENCY (default 8), clamped to 1..32."""
    raw = os.environ.get("PROSPECTA_INDEX_CONCURRENCY")
    try:
        n = int(raw) if raw else DEFAULT_INDEX_CONCURRENCY
    except ValueError:
        n = DEFAULT_INDEX_CONCURRENCY
    return _clamp_concurrency(n)


# The fixed columns every source view must provide, with the Postgres type
# family each is read as (the view may use any castable type, e.g. uuid ids).
SOURCE_COLUMNS = (
    "kind", "record_id", "revision", "title", "text",
    "person", "project", "created_date", "audience_key", "deleted_at",
)
DEFAULT_VIEWS = ("records",)


class SourceContractError(RuntimeError):
    """A configured source view is missing or lacks contract columns."""


def _ident(name: str, what: str) -> str:
    lib = _source_contract_lib()
    if not lib.prospecta_lean_source_is_valid_ident(mk_lean_string(lib, name or "")):
        raise SourceContractError(f"invalid {what} {name!r}")
    return name


@dataclass(frozen=True)
class SourceConfig:
    schema: str
    views: tuple[str, ...] = DEFAULT_VIEWS

    def __post_init__(self):
        lib = _source_contract_lib()
        resp = call_lean_json(
            lib,
            "prospecta_lean_source_validate_config",
            {"schema": self.schema or "", "views": list(self.views)},
        )
        if not resp.get("ok"):
            raise SourceContractError(resp.get("error") or f"invalid source config {self.schema!r}")

    @classmethod
    def from_env(cls) -> "SourceConfig | None":
        """PROSPECTA_SOURCE_SCHEMA (+ PROSPECTA_SOURCE_VIEWS, comma list)."""
        lib = _source_contract_lib()
        schema_raw = os.environ.get("PROSPECTA_SOURCE_SCHEMA")
        views_raw = os.environ.get("PROSPECTA_SOURCE_VIEWS")
        views_list = views_raw.split(",") if views_raw is not None else []
        resp = call_lean_json(
            lib,
            "prospecta_lean_source_config_from_env",
            {"schema": schema_raw, "views": views_list},
        )
        if not resp.get("ok"):
            raise SourceContractError(resp.get("error") or "invalid source config")
        cfg = resp.get("config")
        if cfg is None:
            return None
        return cls(cfg["schema"], tuple(cfg["views"]))

@dataclass
class IndexResult:
    kind: str
    record_id: str
    status: str            # indexed | unchanged | removed | absent
    revision: str | None = None
    items: int = 0

    def as_dict(self) -> dict:
        return {"kind": self.kind, "record_id": self.record_id, "status": self.status,
                "revision": self.revision, "items": self.items}


@dataclass
class Coverage:
    """host views vs derived items, for one kind (and optionally one project)."""
    kind: str
    project: str | None
    live: int = 0                         # records the views show as not deleted
    indexed: int = 0                      # of those, current in Prospecta
    missing: list[dict] = field(default_factory=list)   # {record_id, revision}
    stale: list[dict] = field(default_factory=list)     # {record_id, revision, indexed_revision}
    orphaned: list[dict] = field(default_factory=list)  # derived, but gone/deleted in the view

    def as_dict(self) -> dict:
        return {"kind": self.kind, "project": self.project, "live": self.live,
                "indexed": self.indexed, "missing": self.missing, "stale": self.stale,
                "orphaned": self.orphaned}


class SourceIndexer:
    """Index/remove/coverage over the host views, writing into a Memory's bank."""

    def __init__(self, memory, config: SourceConfig, concurrency: int | None = None):
        """A record is indexed as chunk items only, with no model call."""
        self._m = memory
        self.config = config
        self.concurrency = default_concurrency() if concurrency is None else concurrency

    def _call(self, command, **fields):
        from ._engine import invoke
        return invoke(self._m, command, fields,
                      (self.config.schema, ','.join(self.config.views), str(self.concurrency)))

    def check_contract(self) -> None:
        try:
            self._call('source.check')
        except RuntimeError as exc:
            raise SourceContractError(str(exc)) from exc

    def index_record(self, kind: str, record_id: str) -> IndexResult:
        return IndexResult(**self._call('source.index', kind=kind, record_id=record_id))

    def reconcile(self, refs: list[dict], concurrency: int | None = None) -> dict:
        return self._call('source.reconcile', references=refs, concurrency=concurrency)

    def remove_record(self, kind: str, record_id: str) -> IndexResult:
        return IndexResult(**self._call('source.remove', kind=kind, record_id=record_id))

    def reindex_kind(self, kind: str, concurrency: int | None = None) -> dict:
        return self._call('source.index', kind=kind, reindex=True, concurrency=concurrency)

    def coverage(self, kind: str | None = None, project: str | None = None) -> list[Coverage]:
        result = self._call('source.coverage', kind=kind, project=project)
        return [Coverage(**row) for row in result['coverage']]


def document_record_id(project: str, title: str) -> str:
    """The record id under which a (project, title) document is kept."""
    lib = _source_contract_lib()
    resp = json.loads(call_lean_str(lib, "prospecta_lean_source_document_record_id", project, title))
    if not resp.get("ok"):
        raise RuntimeError(resp.get("error") or "document_record_id failed")
    return resp["record_id"]


def ref_metadata(rec: dict) -> dict:
    """Metadata stamped on every derived item (and used for lookup filters)."""
    lib = _source_contract_lib()
    created = rec.get("created_date")
    created_str = created.isoformat() if hasattr(created, "isoformat") else (created or None)
    resp = call_lean_json(
        lib,
        "prospecta_lean_source_ref_metadata",
        {
            "kind": rec["kind"],
            "record_id": rec["record_id"],
            "revision": rec["revision"],
            "person": rec.get("person"),
            "project": rec.get("project"),
            "audience_key": rec.get("audience_key"),
            "created_date": created_str,
        },
    )
    if not resp.get("ok"):
        raise RuntimeError(resp.get("error") or "ref_metadata failed")
    return resp["metadata"]
