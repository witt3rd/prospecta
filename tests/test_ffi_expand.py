"""ctypes parity tests for Lean 4.35 `ProspectaSpec.FFI.Expand` C23 ABI symbols."""
from __future__ import annotations

import ctypes
import datetime as dt
import importlib.util
import json
import math
import shutil
import subprocess
import sys
import unittest
from fractions import Fraction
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


def _rat(value: float | int | Fraction) -> dict[str, int]:
    f = Fraction(value).limit_denominator(10_000_000)
    return {"num": int(f.numerator), "den": int(f.denominator)}


class _LeanExpandABI:
    """Thin ctypes wrapper over `ProspectaSpec.FFI.Expand` C23 symbols."""

    def __init__(self, lib: ctypes.CDLL) -> None:
        self.lib = lib

        if not lib.prospecta_core_is_initialized():
            lib.lean_initialize_runtime_module()
            lib.lean_init_task_manager()
            for sym in (
                "initialize_ProspectaSpec_ProspectaSpec_FFI_Runtime",
                "initialize_ProspectaSpec_ProspectaSpec_FFI_Expand",
            ):
                init_mod = getattr(lib, sym)
                init_mod.argtypes = [ctypes.c_uint8]
                init_mod.restype = ctypes.c_void_p
                res = init_mod(1)
                if not res or ctypes.c_uint8.from_address(res + 7).value != 0:
                    raise RuntimeError(f"{sym} failed")
            lib.lean_io_mark_end_initialization()
        else:
            init_mod = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Expand
            init_mod.argtypes = [ctypes.c_uint8]
            init_mod.restype = ctypes.c_void_p
            res = init_mod(1)
            if not res or ctypes.c_uint8.from_address(res + 7).value != 0:
                raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_Expand failed")

        self._mk_string = lib.lean_mk_string_from_bytes
        self._mk_string.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        self._mk_string.restype = ctypes.c_void_p

        self._dec_ref_cold = lib.lean_dec_ref_cold
        self._dec_ref_cold.argtypes = [ctypes.c_void_p]
        self._dec_ref_cold.restype = None

        for attr, sym in (
            ("_clean_window", "prospecta_lean_expand_clean_window"),
            ("_norm_term", "prospecta_lean_expand_norm_term"),
            ("_guard_terms", "prospecta_lean_expand_guard_terms"),
            ("_normalize_decision", "prospecta_lean_expand_normalize_decision"),
            ("_dedup_meaning", "prospecta_lean_expand_deduplicate_by_meaning"),
            ("_merge_records", "prospecta_lean_expand_merge_records"),
        ):
            fn = getattr(lib, sym)
            fn.argtypes = [ctypes.c_void_p]
            fn.restype = ctypes.c_void_p
            setattr(self, attr, fn)

    def _to_lean_str(self, s: str) -> int:
        raw = s.encode("utf-8")
        return int(self._mk_string(raw, len(raw)))

    def _read_and_dec_str(self, obj_ptr: int) -> str:
        assert obj_ptr, "Lean returned NULL string object"
        size = ctypes.c_uint64.from_address(obj_ptr + 8).value
        raw = ctypes.string_at(obj_ptr + 32, size - 1)
        out = raw.decode("utf-8")
        self._dec_ref_cold(obj_ptr)
        return out

    def _call_json(self, fn, payload: dict[str, Any]) -> dict[str, Any]:
        out = fn(self._to_lean_str(json.dumps(payload)))
        return json.loads(self._read_and_dec_str(out))

    def clean_window(self, date_from: str | None, date_to: str | None, today: dt.date) -> dict[str, Any]:
        return self._call_json(
            self._clean_window,
            {"date_from": date_from, "date_to": date_to, "today": today.isoformat()},
        )

    def norm_term(self, term: str) -> dict[str, Any]:
        out = self._norm_term(self._to_lean_str(term))
        return json.loads(self._read_and_dec_str(out))

    def guard_terms(self, searches: list[dict[str, Any]], verbatim_terms: list[str]) -> dict[str, Any]:
        return self._call_json(
            self._guard_terms,
            {"searches": searches, "verbatim_terms": verbatim_terms},
        )

    def normalize_decision(self, payload: dict[str, Any]) -> dict[str, Any]:
        return self._call_json(self._normalize_decision, payload)

    def deduplicate_by_meaning(
        self,
        vectors: list[list[int] | None],
        order: list[int],
        threshold: float | None = None,
    ) -> dict[str, Any]:
        return self._call_json(
            self._dedup_meaning,
            {
                "vectors": vectors,
                "order": order,
                "threshold": None if threshold is None else _rat(threshold),
            },
        )

    def merge_records(
        self,
        per_search: dict[str, list[dict[str, Any]]],
        *,
        near_copy_jaccard: float | None = None,
        vectors: dict[str, list[int]] | None = None,
        near_copy_cosine: float | None = None,
    ) -> dict[str, Any]:
        return self._call_json(
            self._merge_records,
            {
                "per_search": per_search,
                "near_copy_jaccard": None if near_copy_jaccard is None else _rat(near_copy_jaccard),
                "vectors": vectors,
                "near_copy_cosine": None if near_copy_cosine is None else _rat(near_copy_cosine),
            },
        )


@unittest.skipUnless(_lean_toolchain_available(), "Pinned Lean + C23 toolchain required")
class TestFFIExpandParity(unittest.TestCase):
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
            "prospecta_lean_expand_clean_window",
            "prospecta_lean_expand_norm_term",
            "prospecta_lean_expand_guard_terms",
            "prospecta_lean_expand_normalize_decision",
            "prospecta_lean_expand_deduplicate_by_meaning",
            "prospecta_lean_expand_merge_records",
        ):
            assert hasattr(lib, sym), f"Missing exported symbol {sym}"

        cls.abi = _LeanExpandABI(lib)

    def test_json_error_paths_return_structured_errors(self) -> None:
        if isinstance(self.abi, _LeanExpandABI):
            for fn in (
                self.abi._clean_window,
                self.abi._guard_terms,
                self.abi._normalize_decision,
                self.abi._dedup_meaning,
                self.abi._merge_records,
            ):
                out = fn(self.abi._to_lean_str("{invalid-json"))
                resp = json.loads(self.abi._read_and_dec_str(out))
                self.assertFalse(resp["ok"])
                self.assertIn("error", resp)


if __name__ == "__main__":
    unittest.main()
