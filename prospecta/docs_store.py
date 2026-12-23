from __future__ import annotations

import hashlib
import json
from typing import Any


def _load_core_ffi():
    try:
        from prospecta import _core_ffi
        return _core_ffi
    except ModuleNotFoundError:
        import importlib.util
        from pathlib import Path

        mod_path = Path(__file__).resolve().with_name("_core_ffi.py")
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod


_core_ffi = _load_core_ffi()


def _docs_chunker_lib():
    lib = _core_ffi.load_core_library(auto_build=True, verify_abi=True)
    _core_ffi.init_lean_module(lib, "initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker")
    return lib


def sha256_text(text: str) -> str:
    """Return lowercase hex SHA-256 of UTF-8 encoded `text`."""
    if not isinstance(text, str):
        raise TypeError(f"text must be str, got {type(text).__name__}")
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def compute_reverse_delta(new_text: str, old_text: str) -> str:
    """Compute a lossless JSON reverse delta transforming `new_text` -> `old_text` via Lean FFI."""
    if not isinstance(new_text, str) or not isinstance(old_text, str):
        raise TypeError("new_text and old_text must be str")
    lib = _docs_chunker_lib()
    return _core_ffi.call_lean_str(
        lib, "prospecta_lean_doc_compute_reverse_delta", new_text, old_text
    )


def apply_reverse_delta(current_text: str, reverse_delta: str) -> str:
    """Apply a JSON reverse delta produced by `compute_reverse_delta` to `current_text` via Lean FFI."""
    if not isinstance(current_text, str):
        raise TypeError(f"current_text must be str, got {type(current_text).__name__}")
    if not reverse_delta:
        return current_text
    if not isinstance(reverse_delta, str):
        raise TypeError(f"reverse_delta must be str, got {type(reverse_delta).__name__}")

    lib = _docs_chunker_lib()
    raw = _core_ffi.call_lean_str(
        lib, "prospecta_lean_doc_apply_reverse_delta", current_text, reverse_delta
    )
    resp = json.loads(raw)
    if not resp.get("ok"):
        raise ValueError(resp.get("error") or "Unsupported reverse_delta format")
    return resp["text"]


def slice_doc_lines(
    text: str,
    *,
    offset: int | None = None,
    limit: int | None = None,
) -> dict[str, Any]:
    """Slice `text` by 1-indexed line `offset` (default 1) and optional `limit` via Lean FFI."""
    if offset is not None and (isinstance(offset, bool) or not isinstance(offset, int) or offset < 1):
        raise ValueError(f"offset must be >= 1 or None, got {offset!r}")
    if limit is not None and (isinstance(limit, bool) or not isinstance(limit, int) or limit < 1):
        raise ValueError(f"limit must be >= 1 or None, got {limit!r}")
    req: dict[str, Any] = {"text": text}
    if offset is not None:
        req["offset"] = offset
    if limit is not None:
        req["limit"] = limit
    lib = _docs_chunker_lib()
    raw = _core_ffi.call_lean_str(lib, "prospecta_lean_doc_slice_lines", json.dumps(req))
    resp = json.loads(raw)
    if not resp.get("ok"):
        raise ValueError(resp.get("error", "slice_doc_lines failed"))
    return resp
