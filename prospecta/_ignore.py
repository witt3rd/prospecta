"""
Memory Ignore Patterns

Controls which paths are excluded from indexing.

No external dependencies - can be imported standalone.

Core ignore pattern parsing and path matching are implemented in Lean 4.35
(`ProspectaSpec.FFI.FiltersIgnore`) and invoked via `libprospecta_core` FFI.
"""

from __future__ import annotations

import ctypes
import json
import logging
from pathlib import Path

logger = logging.getLogger(__name__)

# Always excluded - never part of the index
DEFAULT_IGNORE_DIRS = {
    ".git",
    "__pycache__",
    ".venv",
    "venv",
    "node_modules",
    ".mypy_cache",
    ".pytest_cache",
    ".claude",
    "site-packages",
}

DEFAULT_IGNORE_PATTERNS = [
    "*.pyc",
    "*.pyo",
    "*.egg-info",
]

_ignore_patterns_cache: dict[Path, list[str]] = {}


def _load_core_ffi():
    try:
        from prospecta._core_ffi import load_core_library
        return load_core_library
    except ModuleNotFoundError:
        import importlib.util

        mod_path = Path(__file__).resolve().with_name("_core_ffi.py")
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.load_core_library


load_core_library = _load_core_ffi()

_INITIALIZED_LIBS: set[int] = set()
_LEAN_STR_SIZE_OFFSET = ctypes.sizeof(ctypes.c_size_t)
_LEAN_STR_DATA_OFFSET = ctypes.sizeof(ctypes.c_size_t) * 4


def _filters_ignore_lib() -> ctypes.CDLL:
    lib = load_core_library(auto_build=True, verify_abi=True)
    key = id(lib)
    if key not in _INITIALIZED_LIBS:
        lib.lean_mk_string_from_bytes.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        lib.lean_mk_string_from_bytes.restype = ctypes.c_void_p

        lib.lean_dec_ref_cold.argtypes = [ctypes.c_void_p]
        lib.lean_dec_ref_cold.restype = None

        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore.argtypes = [ctypes.c_uint8]
        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore.restype = ctypes.c_void_p

        res = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore(1)
        if not res:
            raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore returned NULL")
        tag = ctypes.c_uint8.from_address(res + 7).value
        lib.lean_dec_ref_cold(res)
        if tag != 0:
            raise RuntimeError(f"initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore failed (tag={tag})")

        lib.prospecta_lean_parse_ignore_patterns.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_parse_ignore_patterns.restype = ctypes.c_void_p

        lib.prospecta_lean_should_ignore.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_should_ignore.restype = ctypes.c_void_p

        _INITIALIZED_LIBS.add(key)
    return lib


def _mk_lean_str(lib: ctypes.CDLL, value: str) -> ctypes.c_void_p:
    raw = value.encode("utf-8")
    ptr = lib.lean_mk_string_from_bytes(raw, len(raw))
    if not ptr:
        raise RuntimeError("lean_mk_string_from_bytes returned NULL")
    return ptr


def _read_and_dec_lean_str(lib: ctypes.CDLL, obj: ctypes.c_void_p) -> str:
    if not obj:
        raise RuntimeError("Lean FiltersIgnore FFI returned NULL string object")
    try:
        size = ctypes.c_size_t.from_address(obj + _LEAN_STR_SIZE_OFFSET).value
        raw = ctypes.string_at(obj + _LEAN_STR_DATA_OFFSET, size - 1)
        return raw.decode("utf-8")
    finally:
        lib.lean_dec_ref_cold(obj)


def load_ignore_patterns(root: Path) -> list[str]:
    """Load ignore patterns from .memoryignore file.

    Args:
        root: Directory to look for .memoryignore

    Returns:
        List of gitignore-style patterns
    """
    if root in _ignore_patterns_cache:
        return _ignore_patterns_cache[root]

    content = ""
    ignore_file = root / ".memoryignore"
    if ignore_file.exists():
        try:
            content = ignore_file.read_text(encoding="utf-8")
        except Exception as e:
            logger.debug(f"[memory] failed to read .memoryignore at {ignore_file}: {e}")

    lib = _filters_ignore_lib()
    out_obj = lib.prospecta_lean_parse_ignore_patterns(_mk_lean_str(lib, content))
    resp = json.loads(_read_and_dec_lean_str(lib, out_obj))
    if not resp.get("ok"):
        raise RuntimeError(resp.get("error") or "prospecta_lean_parse_ignore_patterns failed")

    patterns = list(resp["patterns"])
    _ignore_patterns_cache[root] = patterns
    return patterns


def should_ignore(path: Path, root: Path) -> bool:
    """Check if a path should be ignored based on .memoryignore patterns.

    Args:
        path: Path to check
        root: Root directory for pattern matching

    Returns:
        True if path should be ignored
    """
    patterns = load_ignore_patterns(root)
    lib = _filters_ignore_lib()
    payload = json.dumps({
        "path_parts": list(path.parts),
        "root_parts": list(root.parts),
        "patterns": patterns,
    })
    out_obj = lib.prospecta_lean_should_ignore(_mk_lean_str(lib, payload))
    resp = json.loads(_read_and_dec_lean_str(lib, out_obj))
    if not resp.get("ok"):
        raise RuntimeError(resp.get("error") or "prospecta_lean_should_ignore failed")
    return bool(resp["ignored"])


def clear_ignore_cache():
    """Clear the ignore patterns cache (useful for testing)."""
    _ignore_patterns_cache.clear()
