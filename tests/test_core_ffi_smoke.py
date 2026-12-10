"""Smoke tests for Lean 4.35 -> C23 `libprospecta_core` FFI scaffold and ctypes loader."""
from __future__ import annotations

import ctypes
import shutil
import subprocess
import unittest
from pathlib import Path
from unittest import mock

import importlib.util

_REPO_ROOT = Path(__file__).resolve().parent.parent


def _load_core_ffi_module():
    try:
        from prospecta import _core_ffi as mod
        return mod
    except ModuleNotFoundError:
        spec = importlib.util.spec_from_file_location(
            "prospecta_core_ffi",
            _REPO_ROOT / "prospecta" / "_core_ffi.py",
        )
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod


_core_ffi = _load_core_ffi_module()

_BUILD_SCRIPT = _REPO_ROOT / "scripts" / "build_core.sh"


def _lean_toolchain_available() -> bool:
    has_cc = any(shutil.which(c) is not None for c in ("clang", "gcc", "leanc"))
    if not has_cc:
        return False
    if shutil.which("lean") is not None and shutil.which("lake") is not None:
        return True
    for base in (
        Path.home() / ".local" / "share" / "mise" / "installs" / "github-leanprover-lean4" / "4.35.0" / "bin",
        Path("/home/dt/.local/share/mise/installs/github-leanprover-lean4/4.35.0/bin"),
        Path.home() / ".elan" / "toolchains" / "leanprover--lean4---4.35.0" / "bin",
    ):
        if (base / "lean").is_file() and (base / "lake").is_file():
            return True
    return False


class TestCoreFFIScaffold(unittest.TestCase):
    @unittest.skipUnless(_lean_toolchain_available(), "Lean 4.35 + C23 toolchain required")
    def test_build_and_load_core_library(self) -> None:
        _core_ffi.reset_cache_for_tests()
        lib = _core_ffi.load_core_library(auto_build=True, verify_abi=True)
        self.assertIsInstance(lib, ctypes.CDLL)
        self.assertTrue(_core_ffi.is_initialized())
        self.assertEqual(_core_ffi.abi_version(), _core_ffi.PROSPECTA_CORE_ABI_VERSION)
        self.assertEqual(_core_ffi.ping(), 42)
        self.assertIn("lean4.35", _core_ffi.core_version())

        # Idempotent re-init and repeated calls must succeed cleanly.
        self.assertEqual(lib.prospecta_core_init(), 0)
        self.assertEqual(_core_ffi.ping(), 42)
        lib.prospecta_core_free(None)

        path = _core_ffi.get_core_library_path()
        self.assertIsNotNone(path)
        self.assertTrue(path.is_file())

    def test_missing_library_raises_without_autobuild(self) -> None:
        _core_ffi.reset_cache_for_tests()
        nonexistent = _REPO_ROOT / "native" / "build" / "does_not_exist_libprospecta_core.so"
        with mock.patch.dict("os.environ", {"PROSPECTA_CORE_LIB": str(nonexistent)}):
            # Only raises if neither default nor package-local .so exists; ensure find_core_library
            # respects PROSPECTA_CORE_LIB first when present, and raises CoreFFIError if nothing exists.
            if not (_REPO_ROOT / "native" / "build" / "libprospecta_core.so").is_file():
                with self.assertRaises(_core_ffi.CoreFFIError):
                    _core_ffi.find_core_library(auto_build=False)

    @unittest.skipUnless(_lean_toolchain_available(), "Lean 4.35 + C23 toolchain required")
    def test_build_script_zero_warnings(self) -> None:
        proc = subprocess.run(
            ["bash", str(_BUILD_SCRIPT)],
            cwd=str(_REPO_ROOT),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr or proc.stdout)
        combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
        self.assertNotIn("warning:", combined.lower())
