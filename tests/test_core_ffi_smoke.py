"""Smoke tests for Lean 4.35 -> C23 `libprospecta_core` FFI scaffold and ctypes loader."""
from __future__ import annotations

import ctypes
import importlib.util
import json
import shutil
import subprocess
import sys
import unittest
from pathlib import Path
from unittest import mock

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
        Path.home() / ".local" / "share" / "mise" / "installs" / "github-leanprover-lean4" / "4.36.0" / "bin",
        Path("/home/dt/.local/share/mise/installs/github-leanprover-lean4/4.36.0/bin"),
        Path.home() / ".elan" / "toolchains" / "leanprover--lean4---4.36.0" / "bin",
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

    def test_lean_string_and_json_helpers_error_handling(self) -> None:
        fake_lib = mock.MagicMock()
        with self.assertRaises(TypeError):
            _core_ffi.mk_lean_string(fake_lib, 123)  # type: ignore[arg-type]

        with self.assertRaises(_core_ffi.CoreFFIError):
            _core_ffi.read_lean_string(fake_lib, None, context="test")

        with self.assertRaises(_core_ffi.CoreFFIError):
            _core_ffi.read_lean_string(fake_lib, ctypes.c_void_p(0), context="test")

        class _MissingSymbolLib:
            lean_mk_string_from_bytes = mock.MagicMock()
            lean_dec_ref_cold = mock.MagicMock()

        with self.assertRaises(_core_ffi.CoreFFIError):
            _core_ffi.init_lean_module(
                _MissingSymbolLib(),  # type: ignore[arg-type]
                "initialize_Missing",
            )

        with self.assertRaises(_core_ffi.CoreFFIError):
            _core_ffi.call_lean_str(
                _MissingSymbolLib(),  # type: ignore[arg-type]
                "missing_symbol",
                "arg",
            )

    @unittest.skipUnless(_lean_toolchain_available(), "Lean 4.35 + C23 toolchain required")
    def test_lean_string_and_json_helpers_roundtrip(self) -> None:
        # Run in a fresh subprocess so `initialize_ProspectaSpec_ProspectaSpec_FFI_*`
        # executes cleanly even if earlier tests in the same process already called
        # `prospecta_core_init()` (which seals Lean initialization).
        script = (
            "import importlib.util, json, sys\n"
            "spec = importlib.util.spec_from_file_location('prospecta_core_ffi', sys.argv[1])\n"
            "mod = importlib.util.module_from_spec(spec)\n"
            "spec.loader.exec_module(mod)\n"
            "lib = mod.load_core_library(auto_build=True, verify_abi=True)\n"
            "mod.init_lean_module(lib, 'initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker')\n"
            "mod.init_lean_module(lib, 'initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker')\n"
            "ptr = mod.mk_lean_string(lib, 'hello\\x00world — αβγ')\n"
            "decoded = mod.read_lean_string(lib, ptr, context='roundtrip')\n"
            "delta_raw = mod.call_lean_str(\n"
            "    lib, 'prospecta_lean_doc_compute_reverse_delta', 'line1\\nline2', 'line1\\nold2'\n"
            ")\n"
            "applied = json.loads(mod.call_lean_str(\n"
            "    lib, 'prospecta_lean_doc_apply_reverse_delta', 'line1\\nline2', delta_raw\n"
            "))\n"
            "mod.init_lean_module(lib, 'initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore')\n"
            "date_resp = mod.call_lean_json(\n"
            "    lib, 'prospecta_lean_coerce_date', {'value': '2026-03-14'}\n"
            ")\n"
            "print(json.dumps({'decoded': decoded, 'applied': applied, 'date_resp': date_resp}))\n"
        )
        proc = subprocess.run(
            [sys.executable, "-c", script, str(_REPO_ROOT / "prospecta" / "_core_ffi.py")],
            cwd=str(_REPO_ROOT),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr or proc.stdout)
        out = json.loads(proc.stdout)
        self.assertEqual(out["decoded"], "hello\x00world — αβγ")
        self.assertTrue(out["applied"]["ok"])
        self.assertEqual(out["applied"]["text"], "line1\nold2")
        self.assertTrue(out["date_resp"]["ok"])
        self.assertEqual(out["date_resp"]["date"], "2026-03-14")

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
