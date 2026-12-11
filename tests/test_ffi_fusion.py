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

def _load_channels_fusion():
    try:
        from prospecta.channels.base import Candidate
        from prospecta.channels.fusion import fuse
        return Candidate, fuse
    except ModuleNotFoundError:
        import types

        pkg = sys.modules.setdefault("prospecta", types.ModuleType("prospecta"))
        pkg.__path__ = [str(_REPO_ROOT / "prospecta")]
        ch_pkg = sys.modules.setdefault("prospecta.channels", types.ModuleType("prospecta.channels"))
        ch_pkg.__path__ = [str(_REPO_ROOT / "prospecta" / "channels")]

        base_spec = importlib.util.spec_from_file_location(
            "prospecta.channels.base",
            _REPO_ROOT / "prospecta" / "channels" / "base.py",
        )
        assert base_spec is not None and base_spec.loader is not None
        base_mod = importlib.util.module_from_spec(base_spec)
        sys.modules["prospecta.channels.base"] = base_mod
        base_spec.loader.exec_module(base_mod)

        fus_spec = importlib.util.spec_from_file_location(
            "prospecta.channels.fusion",
            _REPO_ROOT / "prospecta" / "channels" / "fusion.py",
        )
        assert fus_spec is not None and fus_spec.loader is not None
        fus_mod = importlib.util.module_from_spec(fus_spec)
        sys.modules["prospecta.channels.fusion"] = fus_mod
        fus_spec.loader.exec_module(fus_mod)

        return base_mod.Candidate, fus_mod.fuse


Candidate, fuse = _load_channels_fusion()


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


def _rat(num: int, den: int = 1) -> dict[str, int]:
    return {"num": num, "den": den}


def _mk_cand(
    doc_id: str,
    source: str,
    channel: str,
    rank: int,
    *,
    item_id: str | None = None,
    score_pair: tuple[int, int] = (0, 1),
    evidence: str | None = None,
) -> tuple[Candidate, dict[str, Any]]:
    py_c = Candidate(
        document_id=doc_id,
        item_id=item_id,
        source=source,
        channel=channel,
        rank=rank,
        score=score_pair[0] / score_pair[1],
        evidence=evidence,
    )
    lean_c = {
        "document_id": doc_id,
        "item_id": item_id,
        "source": source,
        "channel": channel,
        "rank": rank,
        "score": _rat(*score_pair),
        "evidence": evidence,
    }
    return py_c, lean_c


@unittest.skipUnless(_lean_toolchain_available(), "Lean 4.35 + C23 toolchain required")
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

    def test_fuse_weighted_rrf_ctypes_parity(self) -> None:
        c_d1_a = _mk_cand("d1", "s1.md", "alpha", 1, item_id="i1", score_pair=(9, 10), evidence="alpha-1")
        c_d2_a = _mk_cand("d2", "s2.md", "alpha", 2, item_id="i2a", score_pair=(8, 10), evidence="alpha-2")
        c_d2_b = _mk_cand("d2", "s2.md", "beta", 1, item_id="i2b", score_pair=(7, 10), evidence="beta-1")
        c_d3_a_worse = _mk_cand("d3", "s3.md", "alpha", 4, item_id="i3w", score_pair=(4, 10), evidence="alpha-4")
        c_d3_a_best = _mk_cand("d3", "s3.md", "alpha", 3, item_id="i3b", score_pair=(5, 10), evidence="alpha-3")
        c_d3_a_later = _mk_cand("d3", "s3.md", "alpha", 5, item_id="i3l", score_pair=(3, 10), evidence="alpha-5")
        c_dark = _mk_cand("d-dark", "z-dark.md", "dark", 1, item_id="idark", score_pair=(1, 1), evidence="dark-1")
        c_absent = _mk_cand("d-abs", "z-abs.md", "absent", 1, item_id="iabs", score_pair=(1, 1), evidence="abs-1")

        c_tie_z = _mk_cand("dz", "zeta.md", "alpha", 1, item_id="iz", score_pair=(1, 2), evidence="z")
        c_tie_a = _mk_cand("da", "alpha.md", "beta", 1, item_id="ia", score_pair=(1, 2), evidence="a")
        c_tie_same_2 = _mk_cand("doc-2", "same.md", "alpha", 2, item_id="is2", score_pair=(1, 4))
        c_tie_same_1 = _mk_cand("doc-1", "same.md", "beta", 2, item_id="is1", score_pair=(1, 4))

        scenarios: list[
            tuple[dict[str, list[tuple[Candidate, dict[str, Any]]]], dict[str, tuple[int, int]], int, int | None]
        ] = [
            ({}, {"alpha": (1, 1)}, 60, None),
            (
                {
                    "beta": [c_d2_b],
                    "alpha": [c_d1_a, c_d2_a, c_d3_a_worse, c_d3_a_best, c_d3_a_later],
                    "dark": [c_dark],
                    "absent": [c_absent],
                },
                {"alpha": (4, 1), "beta": (1, 1), "dark": (0, 1)},
                60,
                None,
            ),
            (
                {
                    "beta": [c_d2_b],
                    "alpha": [c_d1_a, c_d2_a, c_d3_a_best],
                },
                {"alpha": (4, 1), "beta": (1, 1)},
                60,
                2,
            ),
            (
                {
                    "alpha": [c_tie_z, c_tie_same_2],
                    "beta": [c_tie_a, c_tie_same_1],
                },
                {"alpha": (1, 1), "beta": (1, 1)},
                60,
                None,
            ),
            (
                {
                    "beta": [c_tie_a, c_tie_same_1],
                    "alpha": [c_tie_z, c_tie_same_2],
                },
                {"alpha": (1, 1), "beta": (1, 1)},
                60,
                None,
            ),
            (
                {"dark": [c_dark], "absent": [c_absent]},
                {"dark": (0, 1)},
                60,
                None,
            ),
            (
                {"alpha": [c_d1_a, c_d2_a]},
                {"alpha": (3, 2)},
                10,
                1,
            ),
        ]

        cases = [
            {
                "lists": {ch: [lc for _, lc in cands] for ch, cands in raw_lists.items()},
                "weights": {ch: _rat(*w) for ch, w in raw_weights.items()},
                "k": k,
                "pool": pool,
            }
            for raw_lists, raw_weights, k, pool in scenarios
        ]
        batch = self._run_batch(cases)

        for (raw_lists, raw_weights, k, pool), lean_resp in zip(scenarios, batch["results"]):
            self.assertEqual(lean_resp["status"], "ok")
            py_lists = {ch: [p for p, _ in cands] for ch, cands in raw_lists.items()}
            py_weights = {ch: num / den for ch, (num, den) in raw_weights.items()}
            py_fused = fuse(py_lists, py_weights, k=k, pool=pool)

            lean_fused = lean_resp["fused"]
            self.assertEqual(len(lean_fused), len(py_fused))
            for lf, pf in zip(lean_fused, py_fused):
                self.assertEqual(lf["document_id"], pf.document_id)
                self.assertEqual(lf["source"], pf.source)
                self.assertAlmostEqual(lf["score"]["num"] / lf["score"]["den"], pf.score, places=12)
                self.assertEqual(lf["best"]["document_id"], pf.best.document_id)
                self.assertEqual(lf["best"]["item_id"], pf.best.item_id)
                self.assertEqual(lf["best"]["channel"], pf.best.channel)
                self.assertEqual(lf["best"]["rank"], pf.best.rank)
                self.assertEqual(lf["ranks"], pf.ranks)
                lean_scores = {ch: r["num"] / r["den"] for ch, r in lf["scores"].items()}
                self.assertEqual(set(lean_scores.keys()), set(pf.scores.keys()))
                for ch, sc in lean_scores.items():
                    self.assertAlmostEqual(sc, pf.scores[ch], places=12)

    def test_invalid_inputs_return_structured_error(self) -> None:
        resp = self._run_batch([
            {"weights": {}},
            {"lists": {}, "weights": {"a": {"num": 1, "den": 0}}},
        ])
        for item in resp["results"]:
            self.assertEqual(item["status"], "error")
            self.assertIn("error", item)
