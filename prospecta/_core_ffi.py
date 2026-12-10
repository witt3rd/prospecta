"""ctypes loader and runtime lifecycle bridge for Lean 4.35 -> C23 `libprospecta_core`."""
from __future__ import annotations

import ctypes
import json
import os
import subprocess
import threading
from pathlib import Path
from typing import Any

PROSPECTA_CORE_ABI_VERSION = 1

_REPO_ROOT = Path(__file__).resolve().parent.parent
_DEFAULT_LIB_PATH = _REPO_ROOT / "native" / "build" / "libprospecta_core.so"
_BUILD_SCRIPT = _REPO_ROOT / "scripts" / "build_core.sh"

_LEAN_STR_SIZE_OFFSET = ctypes.sizeof(ctypes.c_size_t)
_LEAN_STR_DATA_OFFSET = ctypes.sizeof(ctypes.c_size_t) * 4

_LOCK = threading.RLock()
_CACHED_LIB: ctypes.CDLL | None = None
_CACHED_PATH: Path | None = None
_BOUND_LEAN_STRING_LIBS: set[int] = set()
_INITIALIZED_MODULES: set[tuple[int, str]] = set()
_BOUND_STR_CALL_SYMBOLS: set[tuple[int, str]] = set()


class CoreFFIError(RuntimeError):
    """Raised when `libprospecta_core` cannot be located, built, loaded, or initialized."""


def find_core_library(*, auto_build: bool = False) -> Path:
    """Locate `libprospecta_core.so`, optionally building it via `scripts/build_core.sh`."""
    candidates: list[Path] = []
    env_path = os.environ.get("PROSPECTA_CORE_LIB")
    if env_path:
        candidates.append(Path(env_path))
    candidates.extend([
        _DEFAULT_LIB_PATH,
        Path(__file__).resolve().parent / "libprospecta_core.so",
    ])

    for path in candidates:
        if path.is_file():
            return path

    if auto_build and _BUILD_SCRIPT.is_file():
        target = Path(env_path) if env_path else _DEFAULT_LIB_PATH
        proc = subprocess.run(
            ["bash", str(_BUILD_SCRIPT), str(target)],
            cwd=str(_REPO_ROOT),
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            raise CoreFFIError(
                f"Failed to build libprospecta_core via {_BUILD_SCRIPT} "
                f"(exit {proc.returncode}):\n{proc.stderr or proc.stdout}"
            )
        if target.is_file():
            return target

    searched = ", ".join(str(p) for p in candidates)
    raise CoreFFIError(f"libprospecta_core.so not found (searched: {searched})")


def _ensure_lean_string_fns(lib: ctypes.CDLL) -> None:
    key = id(lib)
    with _LOCK:
        if key in _BOUND_LEAN_STRING_LIBS:
            return
        lib.lean_mk_string_from_bytes.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        lib.lean_mk_string_from_bytes.restype = ctypes.c_void_p

        lib.lean_dec_ref_cold.argtypes = [ctypes.c_void_p]
        lib.lean_dec_ref_cold.restype = None

        _BOUND_LEAN_STRING_LIBS.add(key)


def _bind_base_signatures(lib: ctypes.CDLL) -> None:
    lib.prospecta_core_init.argtypes = []
    lib.prospecta_core_init.restype = ctypes.c_int32

    lib.prospecta_core_is_initialized.argtypes = []
    lib.prospecta_core_is_initialized.restype = ctypes.c_int32

    lib.prospecta_core_abi_version.argtypes = []
    lib.prospecta_core_abi_version.restype = ctypes.c_uint32

    lib.prospecta_core_version.argtypes = []
    lib.prospecta_core_version.restype = ctypes.c_char_p

    lib.prospecta_core_free.argtypes = [ctypes.c_void_p]
    lib.prospecta_core_free.restype = None

    lib.prospecta_core_ping.argtypes = []
    lib.prospecta_core_ping.restype = ctypes.c_int32

    _ensure_lean_string_fns(lib)


def load_core_library(*, auto_build: bool = True, verify_abi: bool = True) -> ctypes.CDLL:
    """Load and initialize `libprospecta_core.so` (cached, thread-safe)."""
    global _CACHED_LIB, _CACHED_PATH
    with _LOCK:
        if _CACHED_LIB is not None:
            return _CACHED_LIB

        lib_path = find_core_library(auto_build=auto_build)
        try:
            lib = ctypes.CDLL(str(lib_path))
        except OSError as exc:
            raise CoreFFIError(f"Failed to load {lib_path}: {exc}") from exc

        _bind_base_signatures(lib)

        rc = int(lib.prospecta_core_init())
        if rc != 0:
            raise CoreFFIError(f"prospecta_core_init() failed with status {rc}")

        if verify_abi:
            abi = int(lib.prospecta_core_abi_version())
            if abi != PROSPECTA_CORE_ABI_VERSION:
                raise CoreFFIError(
                    f"libprospecta_core ABI mismatch: expected {PROSPECTA_CORE_ABI_VERSION}, got {abi}"
                )

        _CACHED_LIB = lib
        _CACHED_PATH = lib_path
        return lib


def init_lean_module(lib: ctypes.CDLL, init_symbol: str) -> None:
    """Idempotently initialize a Lean 4.35 FFI module in `libprospecta_core`."""
    cache_key = (id(lib), init_symbol)
    with _LOCK:
        if cache_key in _INITIALIZED_MODULES:
            return
        _ensure_lean_string_fns(lib)
        try:
            init_fn = getattr(lib, init_symbol)
        except AttributeError as exc:
            raise CoreFFIError(f"Missing Lean module initializer {init_symbol!r}") from exc

        init_fn.argtypes = [ctypes.c_uint8]
        init_fn.restype = ctypes.c_void_p

        res = init_fn(1)
        if not res:
            raise CoreFFIError(f"{init_symbol} returned NULL")
        try:
            tag = ctypes.c_uint8.from_address(int(res) + 7).value
        finally:
            lib.lean_dec_ref_cold(res)
        if tag != 0:
            raise CoreFFIError(f"{init_symbol} failed (tag={tag})")
        _INITIALIZED_MODULES.add(cache_key)


def mk_lean_string(lib: ctypes.CDLL, value: str) -> int:
    """Allocate a Lean 4 `String` object from a Python `str` (UTF-8, NUL-safe)."""
    if not isinstance(value, str):
        raise TypeError(f"Expected str, got {type(value).__name__}")
    _ensure_lean_string_fns(lib)
    raw = value.encode("utf-8")
    ptr = lib.lean_mk_string_from_bytes(raw, len(raw))
    if not ptr:
        raise CoreFFIError("lean_mk_string_from_bytes returned NULL")
    return int(ptr)


def read_lean_string(
    lib: ctypes.CDLL,
    obj_ptr: int | ctypes.c_void_p | None,
    *,
    context: str = "Lean FFI",
) -> str:
    """Decode a Lean 4 `String` object to Python `str` and decrement its refcount."""
    ptr = obj_ptr.value if isinstance(obj_ptr, ctypes.c_void_p) else obj_ptr
    if not ptr:
        raise CoreFFIError(f"{context} returned NULL string object")
    _ensure_lean_string_fns(lib)
    addr = int(ptr)
    try:
        size = ctypes.c_size_t.from_address(addr + _LEAN_STR_SIZE_OFFSET).value
        byte_len = size - 1 if size > 0 else 0
        raw = ctypes.string_at(addr + _LEAN_STR_DATA_OFFSET, byte_len)
        return raw.decode("utf-8")
    finally:
        lib.lean_dec_ref_cold(addr)


def call_lean_str(lib: ctypes.CDLL, symbol: str, *args: str) -> str:
    """Call an exported Lean `String -> ... -> String` function and decode its result."""
    _ensure_lean_string_fns(lib)
    sym_key = (id(lib), symbol)
    with _LOCK:
        try:
            fn = getattr(lib, symbol)
        except AttributeError as exc:
            raise CoreFFIError(f"Missing Lean FFI symbol {symbol!r}") from exc
        if sym_key not in _BOUND_STR_CALL_SYMBOLS:
            fn.argtypes = [ctypes.c_void_p] * len(args)
            fn.restype = ctypes.c_void_p
            _BOUND_STR_CALL_SYMBOLS.add(sym_key)

    lean_args: list[int] = []
    try:
        for arg in args:
            lean_args.append(mk_lean_string(lib, arg))
    except Exception:
        for ptr in lean_args:
            lib.lean_dec_ref_cold(ptr)
        raise

    out_obj = fn(*lean_args)
    return read_lean_string(lib, out_obj, context=symbol)


def call_lean_json(lib: ctypes.CDLL, symbol: str, payload: Any) -> Any:
    """Call an exported Lean JSON-in/JSON-out function and return the parsed JSON value."""
    raw_resp = call_lean_str(lib, symbol, json.dumps(payload))
    return json.loads(raw_resp)


def get_core_library_path() -> Path | None:
    """Return the loaded library path if `load_core_library()` has succeeded."""
    return _CACHED_PATH


def ping() -> int:
    """Call `prospecta_core_ping()` through the initialized Lean 4.35 FFI runtime."""
    lib = load_core_library()
    return int(lib.prospecta_core_ping())


def core_version() -> str:
    """Return the `prospecta_core_version()` string."""
    lib = load_core_library()
    raw = lib.prospecta_core_version()
    return raw.decode("utf-8") if raw is not None else ""


def abi_version() -> int:
    """Return `prospecta_core_abi_version()`."""
    lib = load_core_library()
    return int(lib.prospecta_core_abi_version())


def is_initialized() -> bool:
    """Return True if the Lean 4.35 runtime in `libprospecta_core` is initialized."""
    lib = load_core_library()
    return bool(lib.prospecta_core_is_initialized())


def reset_cache_for_tests() -> None:
    """Clear the cached CDLL handle and symbol bindings (for unit tests only)."""
    global _CACHED_LIB, _CACHED_PATH
    with _LOCK:
        _CACHED_LIB = None
        _CACHED_PATH = None
        _BOUND_LEAN_STRING_LIBS.clear()
        _INITIALIZED_MODULES.clear()
        _BOUND_STR_CALL_SYMBOLS.clear()
