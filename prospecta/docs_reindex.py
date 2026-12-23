from __future__ import annotations

import os
from typing import TYPE_CHECKING, Any, Literal

from prospecta._core_ffi import call_lean_json, init_lean_module, load_core_library

ReindexMode = Literal["sync", "async", "none"]
VALID_REINDEX_MODES: tuple[ReindexMode, ...] = ("sync", "async", "none")
ENV_REINDEX_MODE = "PROSPECTA_DOCS_REINDEX_MODE"

def _filters_ignore_lib():
    lib = load_core_library(auto_build=True, verify_abi=True)
    init_lean_module(lib, "initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore")
    return lib


def resolve_reindex_mode(mode: str | None = None) -> ReindexMode:
    """Resolve and validate a docs re-index mode (`sync` | `async` | `none`).

    When `mode` is `None`, reads `PROSPECTA_DOCS_REINDEX_MODE` (default `"sync"`).
    Raises `ValueError` for unknown modes.

    Implemented in Lean 4.35 (`ProspectaSpec.FFI.FiltersIgnore.leanResolveReindexMode`)
    and invoked via `libprospecta_core` FFI.
    """
    if mode is not None and not isinstance(mode, str):
        raise ValueError(
            f"Invalid reindex mode {mode!r}; expected one of {VALID_REINDEX_MODES}"
        )
    env_mode = os.environ.get(ENV_REINDEX_MODE) if mode is None else None
    lib = _filters_ignore_lib()
    resp = call_lean_json(
        lib,
        "prospecta_lean_resolve_reindex_mode",
        {"mode": mode, "env_mode": env_mode},
    )
    if not resp.get("ok"):
        raise ValueError(
            resp.get("error") or f"Invalid reindex mode {mode!r}; expected one of {VALID_REINDEX_MODES}"
        )
    return resp["mode"]  # type: ignore[return-value]
