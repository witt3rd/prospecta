"""ctypes parity tests for Lean 4.35 `ProspectaSpec.FFI.Stages` C23 ABI symbols."""
from __future__ import annotations

import ctypes
import importlib.util
import json
import shutil
import subprocess
import sys
import types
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


def _load_local_module(name: str, rel_path: str):
    if name in sys.modules:
        return sys.modules[name]
    spec = importlib.util.spec_from_file_location(name, _REPO_ROOT / rel_path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


def _load_stages_module():
    try:
        return _load_local_module("prospecta_stages_mod", "prospecta/stages.py")
    except ModuleNotFoundError:
        sys.modules.pop("prospecta_stages_mod", None)
        pkg = types.ModuleType("prospecta")
        pkg.__path__ = [str(_REPO_ROOT / "prospecta")]
        sys.modules.setdefault("prospecta", pkg)
        _load_local_module("prospecta._filters", "prospecta/_filters.py")
        _load_local_module("prospecta._scorecut", "prospecta/_scorecut.py")
        ch_pkg = types.ModuleType("prospecta.channels")
        ch_pkg.__path__ = [str(_REPO_ROOT / "prospecta" / "channels")]
        sys.modules.setdefault("prospecta.channels", ch_pkg)
        stub_base = types.ModuleType("prospecta.channels.base")
        stub_base.RecallState = object
        sys.modules.setdefault("prospecta.channels.base", stub_base)
        stub_fusion = types.ModuleType("prospecta.channels.fusion")
        stub_fusion.FusedDoc = object
        sys.modules.setdefault("prospecta.channels.fusion", stub_fusion)
        return _load_local_module("prospecta_stages_mod", "prospecta/stages.py")


_core_ffi = _load_core_ffi_module()
_stages = _load_stages_module()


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


def _rat(value: float | int | Fraction) -> dict[str, int]:
    f = Fraction(value).limit_denominator(10_000_000)
    return {"num": int(f.numerator), "den": int(f.denominator)}


class _LeanStagesABI:
    """Thin ctypes wrapper over `ProspectaSpec.FFI.Stages` C23 symbols."""

    def __init__(self, lib: ctypes.CDLL) -> None:
        self.lib = lib

        if not lib.prospecta_core_is_initialized():
            lib.lean_initialize_runtime_module()
            lib.lean_init_task_manager()
            for sym in (
                "initialize_ProspectaSpec_ProspectaSpec_FFI_Runtime",
                "initialize_ProspectaSpec_ProspectaSpec_FFI_Stages",
            ):
                init_mod = getattr(lib, sym)
                init_mod.argtypes = [ctypes.c_uint8]
                init_mod.restype = ctypes.c_void_p
                res = init_mod(1)
                if not res or ctypes.c_uint8.from_address(res + 7).value != 0:
                    raise RuntimeError(f"{sym} failed")
            lib.lean_io_mark_end_initialization()
        else:
            init_mod = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Stages
            init_mod.argtypes = [ctypes.c_uint8]
            init_mod.restype = ctypes.c_void_p
            res = init_mod(1)
            if not res or ctypes.c_uint8.from_address(res + 7).value != 0:
                raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_Stages failed")

        self._mk_string = lib.lean_mk_string_from_bytes
        self._mk_string.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        self._mk_string.restype = ctypes.c_void_p

        self._dec_ref_cold = lib.lean_dec_ref_cold
        self._dec_ref_cold.argtypes = [ctypes.c_void_p]
        self._dec_ref_cold.restype = None

        for attr, sym in (
            ("_validate_recall_config", "prospecta_lean_stages_validate_recall_config"),
            ("_deduplicate_near_copies", "prospecta_lean_stages_deduplicate_near_copies"),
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

    def validate_recall_config(self, config: Any) -> dict[str, Any]:
        payload = {"config": config}
        out = self._validate_recall_config(self._to_lean_str(json.dumps(payload)))
        return json.loads(self._read_and_dec_str(out))

    def deduplicate_near_copies(
        self,
        texts: list[str],
        order: list[int],
        threshold: float | int | Fraction | dict[str, int] | None = None,
    ) -> dict[str, Any]:
        thr = None
        if threshold is not None:
            thr = threshold if isinstance(threshold, dict) else _rat(threshold)
        payload = {"texts": texts, "order": order, "threshold": thr}
        out = self._deduplicate_near_copies(self._to_lean_str(json.dumps(payload)))
        return json.loads(self._read_and_dec_str(out))

    def call_raw(self, sym: str, raw_req: str) -> dict[str, Any]:
        fn = getattr(self, sym)
        out = fn(self._to_lean_str(raw_req))
        return json.loads(self._read_and_dec_str(out))


class _SubprocessStagesABI:
    """Fallback proxy when another test already finalized `prospecta_core_init()` in-process."""

    def __init__(self, lib_path: Path) -> None:
        self._lib_path = str(lib_path)

    def _call(self, method: str, *args):
        script = (
            "import ctypes, json, sys\n"
            "sys.path.insert(0, '.')\n"
            "from tests.test_ffi_stages import _LeanStagesABI, _core_ffi\n"
            "lib = ctypes.CDLL(sys.argv[1])\n"
            "_core_ffi._bind_base_signatures(lib)\n"
            "abi = _LeanStagesABI(lib)\n"
            "payload = json.loads(sys.stdin.read())\n"
            "res = getattr(abi, payload['method'])(*payload['args'])\n"
            "print(json.dumps(res))\n"
        )
        proc = subprocess.run(
            [sys.executable, "-c", script, self._lib_path],
            input=json.dumps({"method": method, "args": list(args)}),
            cwd=str(_REPO_ROOT),
            capture_output=True,
            text=True,
            check=True,
        )
        return json.loads(proc.stdout)

    def validate_recall_config(self, config: Any) -> dict[str, Any]:
        return self._call("validate_recall_config", config)

    def deduplicate_near_copies(
        self,
        texts: list[str],
        order: list[int],
        threshold: float | int | Fraction | dict[str, int] | None = None,
    ) -> dict[str, Any]:
        thr = threshold if (threshold is None or isinstance(threshold, dict)) else _rat(threshold)
        return self._call("deduplicate_near_copies", texts, order, thr)

    def call_raw(self, sym: str, raw_req: str) -> dict[str, Any]:
        return self._call("call_raw", sym, raw_req)


@unittest.skipUnless(_lean_toolchain_available(), "Lean 4.35 + C23 toolchain required")
class TestFFIStagesParity(unittest.TestCase):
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
            "prospecta_lean_stages_validate_recall_config",
            "prospecta_lean_stages_deduplicate_near_copies",
        ):
            assert hasattr(lib, sym), f"Missing exported symbol {sym}"

        if not lib.prospecta_core_is_initialized():
            cls.abi = _LeanStagesABI(lib)
        else:
            cls.abi = _SubprocessStagesABI(lib_path)

    def test_validate_recall_config_parity(self) -> None:
        cases: list[Any] = [
            {},
            {"depth": None},
            {"depth": "standard"},
            {"depth": "deep", "rerank": {"enabled": True, "stage": "cross_encoder", "top_n": 10, "min_score": 0.15}},
            {"rerank": {"enabled": False}},
            {
                "models": {"decision_model": "typesafe/jev-1.14", "query_writer_model": "openai/gpt-4o-mini"},
                "stage3_sufficiency": {"enabled": True, "threshold": 0.7},
                "stage0_gate": {"enabled": True, "needs_memory_threshold": 0.5},
                "expansion": {
                    "max_searches": 5,
                    "max_concurrency": 3,
                    "deadline_s": 2.5,
                    "max_tokens": 1000,
                    "fallback_min_rel": 0.1,
                    "near_copy_cosine": 0.9,
                },
                "rerank": {
                    "enabled": True,
                    "stage": "cross_encoder",
                    "model": "qwen/qwen3-reranker-8b",
                    "top_n": 10,
                    "timeout_s": 4.0,
                    "retries": 1,
                    "deduplicate_near_copies": False,
                    "min_score": 0.15,
                    "min_rel_score": 0.05,
                },
            },
            # Invalid cases
            "not-a-dict",
            123,
            None,
            {"unknown_key": 1},
            {"depth": "shallow"},
            {"depth": 42},
            {"models": "bad"},
            {"models": {"bad_key": "x"}},
            {"models": {"decision_model": ""}},
            {"models": {"query_writer_model": ""}},
            {"stage3_sufficiency": {"enabled": "yes"}},
            {"stage3_sufficiency": {"threshold": 1.2}},
            {"stage3_sufficiency": {"threshold": -0.01}},
            {"stage0_gate": {"enabled": 1}},
            {"stage0_gate": {"needs_memory_threshold": -0.1}},
            {"expansion": {"max_searches": 0}},
            {"expansion": {"max_concurrency": 0}},
            {"expansion": {"max_tokens": -1}},
            {"expansion": {"deadline_s": 0}},
            {"expansion": {"fallback_min_rel": 1.01}},
            {"expansion": {"near_copy_cosine": 0}},
            {"expansion": {"near_copy_cosine": 1.0}},
            {"rerank": {"enabled": True}},
            {"rerank": {"enabled": True, "stage": "sonnet"}},
            {"rerank": {"model": ""}},
            {"rerank": {"top_n": 0}},
            {"rerank": {"timeout_s": 0}},
            {"rerank": {"retries": -1}},
            {"rerank": {"deduplicate_near_copies": "yes"}},
            {"rerank": {"min_score": 1.5}},
            {"rerank": {"min_rel_score": -0.01}},
        ]
        for cfg in cases:
            py_ok = True
            try:
                _stages.validate_recall_config(cfg)
            except ValueError:
                py_ok = False
            resp = self.abi.validate_recall_config(cfg)
            self.assertTrue(resp["ok"], msg=(cfg, resp))
            self.assertEqual(resp["valid"], py_ok, msg=f"validity mismatch for cfg={cfg!r}, resp={resp!r}")
            if not py_ok:
                self.assertIn("error", resp)

    def test_deduplicate_near_copies_parity(self) -> None:
        cases: list[tuple[list[str], list[int], float | None]] = [
            ([], [], None),
            (["alpha beta gamma", "alpha beta gamma"], [0, 1], None),
            (["...", "---", "alpha beta"], [0, 1, 2], 0.88),
            (
                [
                    "The quick brown fox jumps over the lazy dog near the river",
                    "The quick brown fox jumps over the lazy dog near the creek",
                    "Completely unrelated note about harbour lanterns and tides",
                    "The quick brown fox jumps over the lazy dog near the river",
                ],
                [3, 1, 2, 0],
                0.80,
            ),
            (
                [
                    "Deploy postgres-16 with pgvector 0.8!",
                    "deploy POSTGRES_16 with pgvector 0 8",
                    "deploy postgres 16 with pgvector 0 8",
                    "unrelated note",
                ],
                [0, 1, 2, 3],
                0.70,
            ),
            (
                [
                    "one two three four",
                    "one two three five",
                    "one two three four",
                ],
                [2, 0, 1],
                0.99,
            ),
        ]
        for texts, order, threshold in cases:
            if threshold is None:
                py_surv, py_coll = _stages.deduplicate_near_copies(texts, order)
            else:
                py_surv, py_coll = _stages.deduplicate_near_copies(texts, order, threshold=threshold)
            resp = self.abi.deduplicate_near_copies(texts, order, threshold)
            self.assertTrue(resp["ok"], msg=(texts, order, threshold, resp))
            self.assertEqual(resp["survivors"], py_surv, msg=(texts, order, threshold))
            self.assertEqual({int(k): v for k, v in resp["collapsed"].items()}, py_coll)

    def test_invalid_json_returns_structured_error(self) -> None:
        for attr in ("_validate_recall_config", "_deduplicate_near_copies"):
            resp = self.abi.call_raw(attr, "{not-valid-json")
            self.assertFalse(resp["ok"])
            self.assertIn("error", resp)

        resp_missing_cfg = self.abi.call_raw("_validate_recall_config", "{}")
        self.assertFalse(resp_missing_cfg["ok"])
        self.assertIn("error", resp_missing_cfg)

        resp_bad_dedup = self.abi.call_raw("_deduplicate_near_copies", '{"texts": "not-a-list", "order": []}')
        self.assertFalse(resp_bad_dedup["ok"])
        self.assertIn("error", resp_bad_dedup)


if __name__ == "__main__":
    unittest.main()
