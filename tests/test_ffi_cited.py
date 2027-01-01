"""Parity and C23 ABI tests for Lean 4.35 `ProspectaSpec.FFI.Cited` exports."""
from __future__ import annotations

import ctypes
import importlib.util
import json
import shutil
import subprocess
import sys
import unittest
from dataclasses import dataclass
from pathlib import Path
from typing import Any

_REPO_ROOT = Path(__file__).resolve().parent.parent
_BUILD_SCRIPT = _REPO_ROOT / "scripts" / "build_core.sh"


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


class _LeanCitedABI:
    """Thin ctypes wrapper over `ProspectaSpec.FFI.Cited` C23 symbols."""

    def __init__(self, lib: ctypes.CDLL) -> None:
        self.lib = lib

        # `initialize_ProspectaSpec_ProspectaSpec_FFI_Cited` transitively
        # initializes `Lean.Data.Json`, which registers Lean options before
        # `lean_io_mark_end_initialization()`.
        if not lib.prospecta_core_is_initialized():
            lib.lean_initialize_runtime_module()
            lib.lean_init_task_manager()
            for sym in (
                "initialize_ProspectaSpec_ProspectaSpec_FFI_Runtime",
                "initialize_ProspectaSpec_ProspectaSpec_FFI_Cited",
            ):
                init_mod = getattr(lib, sym)
                init_mod.argtypes = [ctypes.c_uint8]
                init_mod.restype = ctypes.c_void_p
                res = init_mod(1)
                if not res or ctypes.c_uint8.from_address(res + 7).value != 0:
                    raise RuntimeError(f"{sym} failed")
            lib.lean_io_mark_end_initialization()
        else:
            init_mod = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Cited
            init_mod.argtypes = [ctypes.c_uint8]
            init_mod.restype = ctypes.c_void_p
            res = init_mod(1)
            if not res or ctypes.c_uint8.from_address(res + 7).value != 0:
                raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_Cited failed")

        self._mk_string = lib.lean_mk_string_from_bytes
        self._mk_string.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        self._mk_string.restype = ctypes.c_void_p

        self._dec_ref_cold = lib.lean_dec_ref_cold
        self._dec_ref_cold.argtypes = [ctypes.c_void_p]
        self._dec_ref_cold.restype = None

        self._match_kind = lib.prospecta_lean_cited_match_kind
        self._match_kind.argtypes = [ctypes.c_uint8, ctypes.c_uint8, ctypes.c_uint8, ctypes.c_uint8]
        self._match_kind.restype = ctypes.c_void_p

        self._supporting_snippet = lib.prospecta_lean_cited_supporting_snippet
        self._supporting_snippet.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        self._supporting_snippet.restype = ctypes.c_void_p

        self._build_citations = lib.prospecta_lean_cited_build_citations
        self._build_citations.argtypes = [ctypes.c_void_p]
        self._build_citations.restype = ctypes.c_void_p

        self._render_answer = lib.prospecta_lean_cited_render_answer
        self._render_answer.argtypes = [ctypes.c_void_p]
        self._render_answer.restype = ctypes.c_void_p

    def _to_lean_str(self, s: str) -> int:
        raw = s.encode("utf-8")
        return int(self._mk_string(raw, len(raw)))

    def _read_and_dec_str(self, obj_ptr: int) -> str:
        assert obj_ptr, "Lean returned NULL string object"
        # lean_string_object: m_header (8B) + m_size (8B) + m_capacity (8B) + m_length (8B) + m_data[]
        size = ctypes.c_uint64.from_address(obj_ptr + 8).value
        raw = ctypes.string_at(obj_ptr + 32, size - 1)
        out = raw.decode("utf-8")
        self._dec_ref_cold(obj_ptr)
        return out

    def match_kind(self, *, exact: bool, lexical: bool, semantic: bool, date: bool = False) -> str | None:
        out = self._match_kind(int(exact), int(lexical), int(semantic), int(date))
        return json.loads(self._read_and_dec_str(out))["match_kind"]

    def supporting_snippet(self, chunk: str, claim: str) -> str:
        out = self._supporting_snippet(self._to_lean_str(chunk), self._to_lean_str(claim))
        return json.loads(self._read_and_dec_str(out))["snippet"]

    def build_citations(self, req: dict[str, Any]) -> dict[str, Any]:
        out = self._build_citations(self._to_lean_str(json.dumps(req)))
        return json.loads(self._read_and_dec_str(out))

    def render_answer(self, req: dict[str, Any]) -> dict[str, Any]:
        out = self._render_answer(self._to_lean_str(json.dumps(req)))
        return json.loads(self._read_and_dec_str(out))


@unittest.skipUnless(_lean_toolchain_available(), "Pinned Lean + C23 toolchain required")
class TestFFICitedParity(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        proc = subprocess.run(
            ["bash", str(_BUILD_SCRIPT)],
            cwd=str(_REPO_ROOT),
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            raise AssertionError(f"build_core.sh failed:\n{proc.stderr or proc.stdout}")
        combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
        if "warning:" in combined.lower():
            raise AssertionError(f"build_core.sh emitted warnings:\n{combined}")

        _core_ffi.reset_cache_for_tests()
        lib_path = _core_ffi.find_core_library(auto_build=False)
        lib = ctypes.CDLL(str(lib_path))
        _core_ffi._bind_base_signatures(lib)
        for sym in (
            "prospecta_lean_cited_match_kind",
            "prospecta_lean_cited_supporting_snippet",
            "prospecta_lean_cited_build_citations",
            "prospecta_lean_cited_render_answer",
        ):
            assert hasattr(lib, sym), f"Missing exported symbol {sym}"

        cls.abi = _LeanCitedABI(lib)

    def test_invalid_json_returns_structured_error(self) -> None:
        for fn in (self.abi.build_citations, self.abi.render_answer):
            resp = fn({"bad": "payload"})
            self.assertFalse(resp["ok"])
            self.assertIn("error", resp)


if __name__ == "__main__":
    unittest.main()
