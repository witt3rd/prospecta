"""ctypes parity tests for Lean 4.35 -> C23 Fusion RRF ABI exports."""
from __future__ import annotations

import ctypes
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import unittest
from pathlib import Path
from typing import Any

_REPO_ROOT = Path(__file__).resolve().parent.parent
if str(_REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(_REPO_ROOT))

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


from tests.lean_tools import toolchain_available as _lean_toolchain_available


# Subprocess helper: initializes `ProspectaSpec_FFI_Fusion` alongside the Lean runtime
# before `lean_io_mark_end_initialization()` so it works even if another test in the
# parent pytest process already called `prospecta_core_init()` (which seals Lean options).
_SUBPROCESS_HARNESS = r"""
import ctypes, json, sys

lib_path = sys.argv[1]
lib = ctypes.CDLL(lib_path)

lib.lean_initialize_runtime_module.argtypes = []
lib.lean_initialize_runtime_module.restype = None
lib.lean_init_task_manager.argtypes = []
lib.lean_init_task_manager.restype = None
lib.lean_io_mark_end_initialization.argtypes = []
lib.lean_io_mark_end_initialization.restype = None

lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Fusion.argtypes = [ctypes.c_uint8]
lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Fusion.restype = ctypes.c_void_p

lib.lean_mk_string.argtypes = [ctypes.c_char_p]
lib.lean_mk_string.restype = ctypes.c_void_p

lib.prospecta_lean_fusion_default_rrf_k.argtypes = [ctypes.c_void_p]
lib.prospecta_lean_fusion_default_rrf_k.restype = ctypes.c_uint32

lib.prospecta_lean_fusion_fuse_json.argtypes = [ctypes.c_void_p]
lib.prospecta_lean_fusion_fuse_json.restype = ctypes.c_void_p

lib.lean_initialize_runtime_module()
lib.lean_init_task_manager()
res = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Fusion(1)
tag = ctypes.c_uint8.from_address(res + 7).value
if tag != 0:
    raise RuntimeError(f"initialize_ProspectaSpec_ProspectaSpec_FFI_Fusion failed with tag={tag}")
lib.lean_io_mark_end_initialization()

# lean_box(0) == ((0 << 1) | 1) == 1
default_k = int(lib.prospecta_lean_fusion_default_rrf_k(ctypes.c_void_p(1)))

def call_fuse(payload_dict):
    raw = json.dumps(payload_dict).encode("utf-8")
    s_obj = lib.lean_mk_string(raw)
    out_obj = lib.prospecta_lean_fusion_fuse_json(s_obj)
    # lean_string_object: 8-byte header + 3 * 8-byte size_t (m_size, m_capacity, m_length) = 32 bytes
    out_bytes = ctypes.c_char_p(out_obj + 32).value
    return json.loads(out_bytes.decode("utf-8"))

req = json.loads(sys.stdin.read())
if req.get("mode") == "batch":
    results = [call_fuse(case) for case in req["cases"]]
    print(json.dumps({"default_k": default_k, "results": results}))
else:
    print(json.dumps({"default_k": default_k, "result": call_fuse(req["payload"])}))
"""


@unittest.skipUnless(_lean_toolchain_available(), "Pinned Lean + C23 toolchain required")
class TestFFIFusionParity(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._lib_path = _core_ffi.find_core_library(auto_build=True)

    def _run_batch(self, cases: list[dict[str, Any]]) -> dict[str, Any]:
        proc = subprocess.run(
            [sys.executable, "-c", _SUBPROCESS_HARNESS, str(self._lib_path)],
            input=json.dumps({"mode": "batch", "cases": cases}),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr or proc.stdout)
        return json.loads(proc.stdout)

    def test_exported_symbols_present_and_default_k(self) -> None:
        lib = ctypes.CDLL(str(self._lib_path))
        self.assertTrue(hasattr(lib, "prospecta_lean_fusion_fuse_json"))
        self.assertTrue(hasattr(lib, "prospecta_lean_fusion_default_rrf_k"))
        resp = self._run_batch([{"lists": {}, "weights": {}}])
        self.assertEqual(resp["default_k"], 60)
        self.assertEqual(resp["results"][0], {"status": "ok", "fused": []})

    def test_invalid_inputs_return_structured_error(self) -> None:
        resp = self._run_batch([
            {"weights": {}},
            {"lists": {}, "weights": {"a": {"num": 1, "den": 0}}},
        ])
        for item in resp["results"]:
            self.assertEqual(item["status"], "error")
            self.assertIn("error", item)
