"""ctypes loader and runtime lifecycle bridge for Lean 4.35 -> C23 `libprospecta_core`."""
from __future__ import annotations

import ctypes
import os
import subprocess
import threading
from pathlib import Path

PROSPECTA_CORE_ABI_VERSION = 1

_REPO_ROOT = Path(__file__).resolve().parent.parent
_DEFAULT_LIB_PATH = _REPO_ROOT / "native" / "build" / "libprospecta_core.so"
_BUILD_SCRIPT = _REPO_ROOT / "scripts" / "build_core.sh"

_LOCK = threading.Lock()
_CACHED_LIB: ctypes.CDLL | None = None
_CACHED_PATH: Path | None = None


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
    """Clear the cached CDLL handle (for unit tests only)."""
    global _CACHED_LIB, _CACHED_PATH
    with _LOCK:
        _CACHED_LIB = None
        _CACHED_PATH = None
