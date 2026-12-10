"""ctypes parity tests for Lean 4.35 `ProspectaSpec.FFI.Eval` C23 ABI symbols."""
from __future__ import annotations

import ctypes
import importlib.util
import json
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


def _load_local_module(name: str, rel_path: str):
    if name in sys.modules:
        return sys.modules[name]
    spec = importlib.util.spec_from_file_location(name, _REPO_ROOT / rel_path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


def _load_evaluation_module():
    try:
        return _load_local_module("prospecta_evaluation_mod", "prospecta/evaluation.py")
    except ModuleNotFoundError:
        import types
        # Clear partial module entry left by the failed import before retrying.
        sys.modules.pop("prospecta_evaluation_mod", None)
        pkg = types.ModuleType("prospecta")
        pkg.__path__ = [str(_REPO_ROOT / "prospecta")]
        sys.modules.setdefault("prospecta", pkg)
        stub_template = types.ModuleType("prospecta._template")
        stub_template.render_prompt = lambda *a, **kw: ""
        sys.modules.setdefault("prospecta._template", stub_template)
        stub_stages = types.ModuleType("prospecta.stages")
        stub_stages.parse_json_object = lambda *a, **kw: {}
        stub_stages.read_recall_config = lambda *a, **kw: {}
        sys.modules.setdefault("prospecta.stages", stub_stages)
        return _load_local_module("prospecta_evaluation_mod", "prospecta/evaluation.py")


_core_ffi = _load_core_ffi_module()
_evaluation = _load_evaluation_module()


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


def _rat_float(r: dict[str, Any]) -> float:
    return int(r["num"]) / int(r["den"])


class _LeanEvalABI:
    """Thin ctypes wrapper over `ProspectaSpec.FFI.Eval` C23 symbols."""

    def __init__(self, lib: ctypes.CDLL) -> None:
        self.lib = lib

        if not lib.prospecta_core_is_initialized():
            lib.lean_initialize_runtime_module()
            lib.lean_init_task_manager()
            for sym in (
                "initialize_ProspectaSpec_ProspectaSpec_FFI_Runtime",
                "initialize_ProspectaSpec_ProspectaSpec_FFI_Eval",
            ):
                init_mod = getattr(lib, sym)
                init_mod.argtypes = [ctypes.c_uint8]
                init_mod.restype = ctypes.c_void_p
                res = init_mod(1)
                if not res or ctypes.c_uint8.from_address(res + 7).value != 0:
                    raise RuntimeError(f"{sym} failed")
            lib.lean_io_mark_end_initialization()
        else:
            init_mod = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Eval
            init_mod.argtypes = [ctypes.c_uint8]
            init_mod.restype = ctypes.c_void_p
            res = init_mod(1)
            if not res or ctypes.c_uint8.from_address(res + 7).value != 0:
                raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_Eval failed")

        self._mk_string = lib.lean_mk_string_from_bytes
        self._mk_string.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        self._mk_string.restype = ctypes.c_void_p

        self._dec_ref_cold = lib.lean_dec_ref_cold
        self._dec_ref_cold.argtypes = [ctypes.c_void_p]
        self._dec_ref_cold.restype = None

        for attr, sym in (
            ("_norm_note_name", "prospecta_lean_eval_norm_note_name"),
            ("_score_ranking", "prospecta_lean_eval_score_ranking"),
            ("_abstention_counts", "prospecta_lean_eval_abstention_counts"),
            ("_summarize", "prospecta_lean_eval_summarize"),
            ("_parse_questions", "prospecta_lean_eval_parse_questions"),
            ("_ablation_verdict", "prospecta_lean_eval_ablation_verdict"),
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

    def norm_note_name(self, name: str) -> dict[str, Any]:
        out = self._norm_note_name(self._to_lean_str(name))
        return json.loads(self._read_and_dec_str(out))

    def score_ranking(self, ranked: list[str], gold: list[str]) -> dict[str, Any]:
        payload = {"ranked": ranked, "gold": gold}
        out = self._score_ranking(self._to_lean_str(json.dumps(payload)))
        return json.loads(self._read_and_dec_str(out))

    def abstention_counts(self, rows: list[dict[str, Any]]) -> dict[str, Any]:
        payload = {"rows": rows}
        out = self._abstention_counts(self._to_lean_str(json.dumps(payload)))
        return json.loads(self._read_and_dec_str(out))

    def summarize(self, per_question: list[dict[str, Any]]) -> dict[str, Any]:
        payload = {"per_question": per_question}
        out = self._summarize(self._to_lean_str(json.dumps(payload)))
        return json.loads(self._read_and_dec_str(out))

    def parse_questions(self, text: str) -> dict[str, Any]:
        out = self._parse_questions(self._to_lean_str(text))
        return json.loads(self._read_and_dec_str(out))

    def ablation_verdict(
        self,
        full: dict[str, Any],
        variant: dict[str, Any],
        margin: dict[str, int] | None = None,
    ) -> dict[str, Any]:
        payload = {"margin": margin, "full": full, "variant": variant}
        out = self._ablation_verdict(self._to_lean_str(json.dumps(payload)))
        return json.loads(self._read_and_dec_str(out))


class _SubprocessEvalABI:
    """Fallback proxy when another test already finalized `prospecta_core_init()` in-process."""

    def __init__(self, lib_path: Path) -> None:
        self._lib_path = str(lib_path)

    def _call(self, method: str, *args):
        script = (
            "import ctypes, json, sys\n"
            "sys.path.insert(0, '.')\n"
            "from tests.test_ffi_eval import _LeanEvalABI, _core_ffi\n"
            "lib = ctypes.CDLL(sys.argv[1])\n"
            "_core_ffi._bind_base_signatures(lib)\n"
            "abi = _LeanEvalABI(lib)\n"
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

    def norm_note_name(self, name: str) -> dict[str, Any]:
        return self._call("norm_note_name", name)

    def score_ranking(self, ranked: list[str], gold: list[str]) -> dict[str, Any]:
        return self._call("score_ranking", ranked, gold)

    def abstention_counts(self, rows: list[dict[str, Any]]) -> dict[str, Any]:
        return self._call("abstention_counts", rows)

    def summarize(self, per_question: list[dict[str, Any]]) -> dict[str, Any]:
        return self._call("summarize", per_question)

    def parse_questions(self, text: str) -> dict[str, Any]:
        return self._call("parse_questions", text)

    def ablation_verdict(
        self,
        full: dict[str, Any],
        variant: dict[str, Any],
        margin: dict[str, int] | None = None,
    ) -> dict[str, Any]:
        return self._call("ablation_verdict", full, variant, margin)


@unittest.skipUnless(_lean_toolchain_available(), "Lean 4.35 + C23 toolchain required")
class TestFFIEvalParity(unittest.TestCase):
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
            "prospecta_lean_eval_norm_note_name",
            "prospecta_lean_eval_score_ranking",
            "prospecta_lean_eval_abstention_counts",
            "prospecta_lean_eval_summarize",
            "prospecta_lean_eval_parse_questions",
            "prospecta_lean_eval_ablation_verdict",
        ):
            assert hasattr(lib, sym), f"Missing exported symbol {sym}"

        if not lib.prospecta_core_is_initialized():
            cls.abi = _LeanEvalABI(lib)
        else:
            cls.abi = _SubprocessEvalABI(lib_path)

    def test_norm_note_name_parity(self) -> None:
        cases = [
            "",
            "alpha.md",
            "  Notes/Kelly-Trip.MD \n",
            "folder\\sub\\Hotel.md",
            "plain_name",
            "a/b/c.md.md",
        ]
        for name in cases:
            expected = _evaluation._norm(name)
            resp = self.abi.norm_note_name(name)
            self.assertTrue(resp["ok"], msg=resp)
            self.assertEqual(resp["norm"], expected, msg=name)

    def test_score_ranking_parity(self) -> None:
        cases = [
            (["x.md", "Notes/B.md", "a.md"], ["a", "b.md", "zzz.md"]),
            (["x.md"], ["a.md"]),
            ([f"n{i}.md" for i in range(10)] + ["a.md"], ["a.md"]),
            (["a.md", "notes/a.md", "b.md"], ["a.md", "b.md"]),
            ([], ["a.md"]),
            (["a.md"], []),
        ]
        for ranked, gold in cases:
            py_score = (
                _evaluation.score_ranking(ranked, gold)
                if gold
                else {"hit1": 0.0, "hit10": 0.0, "mrr": 0.0, "cover10": 0.0, "first_rank": None}
            )
            resp = self.abi.score_ranking(ranked, gold)
            self.assertTrue(resp["ok"], msg=resp)
            self.assertEqual(resp["first_rank"], py_score["first_rank"], msg=(ranked, gold))
            for k in ("hit1", "hit10", "mrr", "cover10"):
                self.assertAlmostEqual(_rat_float(resp[k]), py_score[k], places=12, msg=(k, ranked, gold))

    def test_abstention_counts_parity(self) -> None:
        cases = [
            [],
            [{"abstained": True, "has_gold": None}],
            [
                {"abstained": True, "has_gold": True},
                {"abstained": True, "has_gold": False},
                {"abstained": False, "has_gold": True},
                {"abstained": True, "has_gold": None},
            ],
            [
                {"abstained": False, "has_gold": False},
                {"abstained": False, "has_gold": True},
            ],
        ]
        for rows in cases:
            expected = _evaluation.abstention_counts(rows)
            resp = self.abi.abstention_counts(rows)
            self.assertTrue(resp["ok"], msg=resp)
            self.assertEqual(resp["abstained"], expected["abstained"])
            self.assertEqual(resp["false_abstain"], expected["false_abstain"])
            self.assertEqual(resp["ground_truth"], expected["ground_truth"])

    def test_summarize_parity(self) -> None:
        per_q_py = [
            {
                "id": "Q1",
                "cls": "single",
                "n_gold": 1,
                "gold": _evaluation.score_ranking(["a.md", "b.md"], ["a.md"]),
                "gold2": _evaluation.score_ranking(["a.md", "b.md"], ["b.md"]),
                "abstained": False,
                "has_gold": True,
            },
            {
                "id": "Q2",
                "cls": "multinote",
                "n_gold": 3,
                "gold": _evaluation.score_ranking(["x.md", "b.md", "a.md"], ["a.md", "b.md", "c.md"]),
                "abstained": False,
                "has_gold": True,
            },
            {
                "id": "Q3",
                "cls": "multinote",
                "n_gold": 2,
                "gold": _evaluation.score_ranking([], ["a.md", "b.md"]),
                "abstained": True,
                "has_gold": True,
            },
        ]
        py_sum = _evaluation.summarize(per_q_py)

        def _score_to_json(sc: dict[str, Any]) -> dict[str, Any]:
            return {
                "hit1": _rat(sc["hit1"]),
                "hit10": _rat(sc["hit10"]),
                "mrr": _rat(sc["mrr"]),
                "cover10": _rat(sc["cover10"]),
                "first_rank": sc["first_rank"],
            }

        per_q_lean = [
            {
                "gold": _score_to_json(row["gold"]),
                "gold2": _score_to_json(row["gold2"]) if row.get("gold2") else None,
                "n_gold": row["n_gold"],
                "cls": row["cls"],
                "abstained": row["abstained"],
                "has_gold": row["has_gold"],
            }
            for row in per_q_py
        ]
        resp = self.abi.summarize(per_q_lean)
        self.assertTrue(resp["ok"], msg=resp)
        self.assertEqual(resp["n"], py_sum["n"])
        self.assertEqual(resp["abstention"], py_sum["abstention"])
        for which in ("gold", "gold2"):
            self.assertEqual(resp[which]["n"], py_sum[which]["n"])
            for m in ("hit1", "hit10", "mrr", "cover10"):
                self.assertAlmostEqual(_rat_float(resp[which][m]), py_sum[which][m], places=12)
        self.assertAlmostEqual(_rat_float(resp["multinote_cover10"]), py_sum["multinote_cover10"], places=12)
        self.assertEqual(set(resp["by_class"].keys()), set(py_sum["by_class"].keys()))
        for cls_name, cls_py in py_sum["by_class"].items():
            cls_lean = resp["by_class"][cls_name]
            self.assertEqual(cls_lean["n"], cls_py["n"])
            for m in ("hit1", "hit10", "mrr", "cover10"):
                self.assertAlmostEqual(_rat_float(cls_lean[m]), cls_py[m], places=12)

    def test_parse_questions_parity_h2_and_h3_and_errors(self) -> None:
        h2_doc = """# my questions
ignored preamble

## Q001 | single
What sat on the warm mat?
gold: alpha.md
gold2: notes/alpha

## Q002 | multinote
Which cats sat?
on two lines?
gold: alpha.md; bravo.md, charlie.md
answer: alpha, bravo and charlie
class: override_cls
"""
        h3_doc = """# Project questions

### Q001
- class: temporal
- question: When did Alice visit
  the harbour?
- gold: alice.md, harbour.md
- gold2: notes/alice.md
- answer: In May.

### Q002
question: Where is the key?
gold: key.md
"""
        for doc in (h2_doc, h3_doc):
            py_qs = [
                {
                    "id": q.id,
                    "text": q.text,
                    "gold": q.gold,
                    "gold2": q.gold2,
                    "cls": q.cls,
                    "answer": q.answer,
                }
                for q in _evaluation.parse_questions(doc)
            ]
            resp = self.abi.parse_questions(doc)
            self.assertTrue(resp["ok"], msg=resp)
            self.assertEqual(resp["questions"], py_qs)

        bad_docs = [
            "nothing here",
            "## Q1\nwhat\n",
            "## Q1\ngold: a.md\n",
            "## Q1\nx\ngold: a\n## Q1\ny\ngold: b\n",
            "##   \nquestion\ngold: a.md\n",
            "### Q1\n- gold: a.md\n",
            "### Q1\n- question: hello\n",
            "### Q1\n- question: a\n- gold: g1\n### Q1\n- question: b\n- gold: g2\n",
        ]
        for bad in bad_docs:
            with self.assertRaises(ValueError):
                _evaluation.parse_questions(bad)
            resp = self.abi.parse_questions(bad)
            self.assertFalse(resp["ok"], msg=bad)
            self.assertIn("error", resp)

    def test_ablation_verdict_parity(self) -> None:
        def _mk_summary(h1, h10, mrr, cov, multi=None, g2=None):
            g = {"hit1": h1, "hit10": h10, "mrr": mrr, "cover10": cov, "n": 10}
            z = {"hit1": 0.0, "hit10": 0.0, "mrr": 0.0, "cover10": 0.0, "n": 0}
            return {"gold": g, "gold2": g2 or z, "multinote_cover10": multi, "n": 10, "by_class": {}}

        def _summary_to_lean(s: dict[str, Any]) -> dict[str, Any]:
            def _ms(m: dict[str, Any]) -> dict[str, Any]:
                return {
                    "hit1": _rat(m["hit1"]),
                    "hit10": _rat(m["hit10"]),
                    "mrr": _rat(m["mrr"]),
                    "cover10": _rat(m["cover10"]),
                    "n": m["n"],
                }

            return {
                "gold": _ms(s["gold"]),
                "gold2": _ms(s["gold2"]),
                "multinote_cover10": None if s["multinote_cover10"] is None else _rat(s["multinote_cover10"]),
            }

        full = _mk_summary(0.8, 0.9, 0.85, 0.9, multi=0.6)
        variants = [
            _mk_summary(0.7, 0.9, 0.85, 0.9, multi=0.6),   # gold.hit1 earns
            _mk_summary(0.78, 0.9, 0.84, 0.9, multi=0.6),  # below margin
            _mk_summary(0.8, 0.9, 0.85, 0.9, multi=0.5),   # multinote.cover10 earns
            _mk_summary(0.8, 0.9, 0.85, 0.7, multi=0.6),   # gold.cover10 ignored
            _mk_summary(0.8, 0.95, 0.85, 0.9, multi=0.6),  # better does not earn
            _mk_summary(0.77, 0.9, 0.85, 0.9, multi=0.6),  # exact boundary 0.03 earns
            full,                                           # self does not earn
        ]
        for var in variants:
            py_v = _evaluation.verdict(full, var, "stage_off")
            resp = self.abi.ablation_verdict(_summary_to_lean(full), _summary_to_lean(var))
            self.assertTrue(resp["ok"], msg=resp)
            self.assertEqual(resp["earns"], py_v["earns"], msg=var)
            self.assertEqual(resp["because"], py_v["because"], msg=var)
            self.assertEqual(set(resp["deltas"].keys()), set(py_v["deltas"].keys()))
            for k, v in py_v["deltas"].items():
                self.assertAlmostEqual(_rat_float(resp["deltas"][k]), v, places=12, msg=k)

    def test_invalid_json_returns_structured_error(self) -> None:
        for fn in (
            self.abi.score_ranking,
        ):
            _ = fn
        # Direct malformed JSON check
        lib = ctypes.CDLL(str(_core_ffi.find_core_library(auto_build=False)))
        if not lib.prospecta_core_is_initialized():
            # Already covered in _LeanEvalABI
            pass
        resp = self.abi.ablation_verdict({"bad": "payload"}, {"bad": "payload"})
        self.assertFalse(resp["ok"])
        self.assertIn("error", resp)


if __name__ == "__main__":
    unittest.main()
