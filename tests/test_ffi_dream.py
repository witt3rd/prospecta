"""ctypes parity tests for Lean 4.35 -> C23 Dream and DreamCluster ABI exports."""
from __future__ import annotations

import ctypes
import importlib.util
import json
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


# Subprocess helper: initializes `ProspectaSpec.FFI.Dream` alongside the Lean runtime
# before `lean_io_mark_end_initialization()` so it works even if another test in the
# parent pytest process already called `prospecta_core_init()`.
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

lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Dream.argtypes = [ctypes.c_uint8]
lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Dream.restype = ctypes.c_void_p

lib.lean_mk_string_from_bytes.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
lib.lean_mk_string_from_bytes.restype = ctypes.c_void_p

lib.prospecta_lean_dream_review_harmful_min.argtypes = [ctypes.c_void_p]
lib.prospecta_lean_dream_review_harmful_min.restype = ctypes.c_uint32

lib.prospecta_lean_dream_review_recalled_without_use_min.argtypes = [ctypes.c_void_p]
lib.prospecta_lean_dream_review_recalled_without_use_min.restype = ctypes.c_uint32

lib.prospecta_lean_dream_default_promote_used_min.argtypes = [ctypes.c_void_p]
lib.prospecta_lean_dream_default_promote_used_min.restype = ctypes.c_uint32

for sym in (
    "prospecta_lean_dream_plan_note_proposals_json",
    "prospecta_lean_dream_apply_proposals_json",
    "prospecta_lean_dream_cluster_near_duplicates_json",
):
    fn = getattr(lib, sym)
    fn.argtypes = [ctypes.c_void_p]
    fn.restype = ctypes.c_void_p

lib.lean_initialize_runtime_module()
lib.lean_init_task_manager()
res = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Dream(1)
tag = ctypes.c_uint8.from_address(res + 7).value
if tag != 0:
    raise RuntimeError(f"initialize_ProspectaSpec_ProspectaSpec_FFI_Dream failed with tag={tag}")
lib.lean_io_mark_end_initialization()

# lean_box(0) == ((0 << 1) | 1) == 1
constants = {
    "review_harmful_min": int(lib.prospecta_lean_dream_review_harmful_min(ctypes.c_void_p(1))),
    "review_recalled_without_use_min": int(lib.prospecta_lean_dream_review_recalled_without_use_min(ctypes.c_void_p(1))),
    "default_promote_used_min": int(lib.prospecta_lean_dream_default_promote_used_min(ctypes.c_void_p(1))),
}

def call_json(sym_name, payload_dict):
    raw = json.dumps(payload_dict).encode("utf-8")
    s_obj = lib.lean_mk_string_from_bytes(raw, len(raw))
    out_obj = getattr(lib, sym_name)(s_obj)
    size = ctypes.c_uint64.from_address(out_obj + 8).value
    out_bytes = ctypes.string_at(out_obj + 32, size - 1)
    return json.loads(out_bytes.decode("utf-8"))

req = json.loads(sys.stdin.read())
results = [call_json(item["fn"], item["payload"]) for item in req["calls"]]
print(json.dumps({"constants": constants, "results": results}))
"""


@unittest.skipUnless(_lean_toolchain_available(), "Pinned Lean + C23 toolchain required")
class TestFFIDreamParity(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._lib_path = _core_ffi.find_core_library(auto_build=True)

    def _run_calls(self, calls: list[dict[str, Any]]) -> dict[str, Any]:
        proc = subprocess.run(
            [sys.executable, "-c", _SUBPROCESS_HARNESS, str(self._lib_path)],
            input=json.dumps({"calls": calls}),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr or proc.stdout)
        return json.loads(proc.stdout)

    def test_exported_symbols_and_constants(self) -> None:
        lib = ctypes.CDLL(str(self._lib_path))
        for sym in (
            "initialize_ProspectaSpec_ProspectaSpec_FFI_Dream",
            "prospecta_lean_dream_plan_note_proposals_json",
            "prospecta_lean_dream_apply_proposals_json",
            "prospecta_lean_dream_cluster_near_duplicates_json",
            "prospecta_lean_dream_review_harmful_min",
            "prospecta_lean_dream_review_recalled_without_use_min",
            "prospecta_lean_dream_default_promote_used_min",
        ):
            self.assertTrue(hasattr(lib, sym), f"missing exported symbol: {sym}")

    def test_invalid_inputs_return_structured_error(self) -> None:
        resp = self._run_calls([
            {"fn": "prospecta_lean_dream_plan_note_proposals_json", "payload": {"profile": "task_domain"}},
            {"fn": "prospecta_lean_dream_apply_proposals_json", "payload": {"dry_run": True}},
            {"fn": "prospecta_lean_dream_cluster_near_duplicates_json", "payload": {"cosine_threshold": {"num": 1, "den": 0}}},
        ])
        for item in resp["results"]:
            self.assertEqual(item["status"], "error")
            self.assertIn("error", item)
