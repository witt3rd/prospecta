"""C23 ABI ctypes parity tests for Lean 4.35 `ProspectaSpec.FFI.Scorecut`."""
from __future__ import annotations

import ctypes
import importlib.util
import json
import shutil
import unittest
from fractions import Fraction
from pathlib import Path

_REPO_ROOT = Path(__file__).resolve().parent.parent


def _load_module(name: str, rel_path: str):
    spec = importlib.util.spec_from_file_location(name, _REPO_ROOT / rel_path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


_core_ffi = _load_module("prospecta_core_ffi_for_scorecut", "prospecta/_core_ffi.py")
_scorecut = _load_module("prospecta_scorecut_ref", "prospecta/_scorecut.py")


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


def _bind_scorecut_symbols(lib: ctypes.CDLL) -> ctypes.CDLL:
    lib.prospecta_scorecut_estimate_tokens_len.argtypes = [ctypes.c_uint64]
    lib.prospecta_scorecut_estimate_tokens_len.restype = ctypes.c_uint64

    lib.prospecta_scorecut_resolve_depth.argtypes = [ctypes.c_int32, ctypes.c_int32]
    lib.prospecta_scorecut_resolve_depth.restype = ctypes.c_int32

    lib.prospecta_scorecut_pool_min_rel_json.argtypes = [ctypes.c_char_p]
    lib.prospecta_scorecut_pool_min_rel_json.restype = ctypes.c_void_p

    lib.prospecta_scorecut_rel_cut_json.argtypes = [ctypes.c_char_p]
    lib.prospecta_scorecut_rel_cut_json.restype = ctypes.c_void_p

    lib.prospecta_scorecut_split_batches_json.argtypes = [ctypes.c_char_p]
    lib.prospecta_scorecut_split_batches_json.restype = ctypes.c_void_p
    return lib


def _call_json(lib: ctypes.CDLL, fn, payload: dict) -> dict:
    raw_req = json.dumps(payload).encode("utf-8")
    ptr = fn(raw_req)
    assert ptr, "FFI JSON function returned NULL"
    try:
        raw_resp = ctypes.cast(ptr, ctypes.c_char_p).value
        assert raw_resp is not None
        return json.loads(raw_resp.decode("utf-8"))
    finally:
        lib.prospecta_core_free(ptr)


def _rat(value: float | int | Fraction) -> dict[str, int]:
    f = Fraction(value).limit_denominator(10_000_000)
    return {"num": int(f.numerator), "den": int(f.denominator)}


@unittest.skipUnless(_lean_toolchain_available(), "Lean 4.35 + C23 toolchain required")
class TestFFIScorecutParity(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        _core_ffi.reset_cache_for_tests()
        cls.lib = _bind_scorecut_symbols(_core_ffi.load_core_library(auto_build=True, verify_abi=True))

    def test_estimate_tokens_len_parity(self) -> None:
        for n in (0, 1, 3, 4, 5, 39, 40, 41, 400, 4000, 100_000):
            expected = _scorecut.estimate_tokens("x" * n)
            actual = int(self.lib.prospecta_scorecut_estimate_tokens_len(n))
            self.assertEqual(actual, expected, f"mismatch for char_len={n}")

    def test_resolve_depth_parity(self) -> None:
        code_to_str = {-1: None, 0: "standard", 1: "deep"}
        str_to_code = {"standard": 0, "deep": 1}
        for d_code, d_str in code_to_str.items():
            for cfg_code, cfg_str in code_to_str.items():
                cfg = None if cfg_str is None else {"depth": cfg_str}
                expected = str_to_code[_scorecut.resolve_depth(d_str, cfg)]
                actual = int(self.lib.prospecta_scorecut_resolve_depth(d_code, cfg_code))
                self.assertEqual(actual, expected, f"mismatch for depth={d_str}, cfg={cfg_str}")

        # Invalid depth codes must return -1 rather than crashing.
        self.assertEqual(int(self.lib.prospecta_scorecut_resolve_depth(99, -1)), -1)
        self.assertEqual(int(self.lib.prospecta_scorecut_resolve_depth(-1, -2)), -1)

    def test_pool_min_rel_json_parity(self) -> None:
        cases = [
            (None, None, None),
            ("standard", None, None),
            ("deep", None, None),
            ("deep", 0.25, "standard"),
            (None, 0.25, "standard"),
            (None, None, "deep"),
            (None, 0.05, None),
        ]
        for depth, cfg_explicit, cfg_depth in cases:
            recall_cfg = {}
            if cfg_depth is not None:
                recall_cfg["depth"] = cfg_depth
            if cfg_explicit is not None:
                recall_cfg["rerank"] = {"min_rel_score": cfg_explicit}
            expected = _scorecut.pool_min_rel(depth, recall_cfg or None)
            resp = _call_json(
                self.lib,
                self.lib.prospecta_scorecut_pool_min_rel_json,
                {
                    "depth": depth,
                    "cfg_explicit": None if cfg_explicit is None else _rat(cfg_explicit),
                    "cfg_depth": cfg_depth,
                },
            )
            self.assertEqual(resp["status"], "ok", msg=resp)
            rat = resp["pool_min_rel"]
            actual = rat["num"] / rat["den"]
            self.assertAlmostEqual(actual, expected, places=12)

        err = _call_json(
            self.lib,
            self.lib.prospecta_scorecut_pool_min_rel_json,
            {"depth": "ultra", "cfg_explicit": None, "cfg_depth": None},
        )
        self.assertEqual(err["status"], "error")

    def test_rel_cut_json_parity(self) -> None:
        cases = [
            (0.5, [("a", 10), ("b", 9), ("c", 5), ("d", 4), ("e", 3)]),
            (0.0, [("a", 10), ("b", 9), ("c", 5)]),
            (0.5, []),
            (0.5, [("a", 0), ("b", 0)]),
            (0.5, [("a", -2), ("b", -5)]),
            (0.15, [("best", 1.0), ("gold", 0.2), ("other", 0.5), ("drop", 0.14)]),
            (0.05, [("best", 1.0), ("edge", 0.05), ("drop", 0.04)]),
        ]
        for rel, items in cases:
            expected = [item_id for item_id, _ in _scorecut.rel_cut(items, lambda it: it[1], rel)]
            resp = _call_json(
                self.lib,
                self.lib.prospecta_scorecut_rel_cut_json,
                {
                    "rel": _rat(rel),
                    "items": [{"id": item_id, "score": _rat(score)} for item_id, score in items],
                },
            )
            self.assertEqual(resp["status"], "ok", msg=resp)
            self.assertEqual(resp["kept_ids"], expected, msg=f"rel={rel}, items={items}")

    def test_split_batches_json_parity(self) -> None:
        cases = [
            (250, []),
            (250, [("a", 400), ("b", 400), ("c", 4000), ("d", 40)]),
            (10, [("a", 100), ("b", 100), ("c", 1)]),
            (100, [("a", 12), ("b", 12), ("c", 12), ("d", 12)]),
        ]
        for budget, items in cases:
            py_items = [(item_id, "x" * char_len) for item_id, char_len in items]
            expected = [
                [item_id for item_id, _ in batch]
                for batch in _scorecut.split_batches(py_items, lambda it: it[1], budget_tokens=budget)
            ]
            resp = _call_json(
                self.lib,
                self.lib.prospecta_scorecut_split_batches_json,
                {
                    "budget_tokens": budget,
                    "items": [{"id": item_id, "char_len": char_len} for item_id, char_len in items],
                },
            )
            self.assertEqual(resp["status"], "ok", msg=resp)
            self.assertEqual(resp["batches"], expected, msg=f"budget={budget}, items={items}")

    def test_json_error_paths_do_not_crash(self) -> None:
        for fn in (
            self.lib.prospecta_scorecut_pool_min_rel_json,
            self.lib.prospecta_scorecut_rel_cut_json,
            self.lib.prospecta_scorecut_split_batches_json,
        ):
            ptr = fn(b"{not-valid-json")
            self.assertTrue(ptr)
            try:
                raw = ctypes.cast(ptr, ctypes.c_char_p).value
                assert raw is not None
                resp = json.loads(raw.decode("utf-8"))
                self.assertEqual(resp["status"], "error")
            finally:
                self.lib.prospecta_core_free(ptr)
