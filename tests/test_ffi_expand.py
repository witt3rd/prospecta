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


def _load_local_module(name: str, rel_path: str):
    if name in sys.modules:
        return sys.modules[name]
    spec = importlib.util.spec_from_file_location(name, _REPO_ROOT / rel_path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


def _load_prospecta_expand():
    try:
        from prospecta import _expand, _types, stages
        return _expand, _types, stages
    except ModuleNotFoundError:
        import types

        pkg = sys.modules.setdefault("prospecta", types.ModuleType("prospecta"))
        pkg.__path__ = [str(_REPO_ROOT / "prospecta")]
        _types = _load_local_module("prospecta._types", "prospecta/_types.py")
        _load_local_module("prospecta._common_words", "prospecta/_common_words.py")
        try:
            _load_local_module("prospecta._template", "prospecta/_template.py")
        except ModuleNotFoundError:
            tmpl_mod = types.ModuleType("prospecta._template")
            tmpl_mod.render_prompt = lambda *a, **kw: ""
            sys.modules["prospecta._template"] = tmpl_mod
        _load_local_module("prospecta._filters", "prospecta/_filters.py")
        _load_local_module("prospecta._scorecut", "prospecta/_scorecut.py")
        ch_pkg = sys.modules.setdefault("prospecta.channels", types.ModuleType("prospecta.channels"))
        ch_pkg.__path__ = [str(_REPO_ROOT / "prospecta" / "channels")]
        _load_local_module("prospecta.channels.base", "prospecta/channels/base.py")
        _load_local_module("prospecta.channels.fusion", "prospecta/channels/fusion.py")
        stages = _load_local_module("prospecta.stages", "prospecta/stages.py")
        _expand = _load_local_module("prospecta._expand", "prospecta/_expand.py")
        return _expand, _types, stages


_core_ffi = _load_core_ffi_module()
_expand, _types, _stages = _load_prospecta_expand()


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


class _SubprocessExpandABI:
    """Fallback proxy when another test already finalized `prospecta_core_init()` in-process."""

    def __init__(self, lib_path: Path) -> None:
        self._lib_path = str(lib_path)

    def _call(self, method: str, args: list[Any], kwargs: dict[str, Any] | None = None) -> dict[str, Any]:
        script = (
            "import ctypes, datetime as dt, json, sys\n"
            "sys.path.insert(0, '.')\n"
            "from tests.test_ffi_expand import _LeanExpandABI, _core_ffi\n"
            "lib = ctypes.CDLL(sys.argv[1])\n"
            "_core_ffi._bind_base_signatures(lib)\n"
            "abi = _LeanExpandABI(lib)\n"
            "payload = json.loads(sys.stdin.read())\n"
            "if payload['method'] == 'clean_window':\n"
            "    payload['args'][2] = dt.date.fromisoformat(payload['args'][2])\n"
            "res = getattr(abi, payload['method'])(*payload['args'], **payload['kwargs'])\n"
            "print(json.dumps(res))\n"
        )
        proc = subprocess.run(
            [sys.executable, "-c", script, self._lib_path],
            input=json.dumps({"method": method, "args": args, "kwargs": kwargs or {}}),
            cwd=str(_REPO_ROOT),
            capture_output=True,
            text=True,
            check=True,
        )
        return json.loads(proc.stdout)

    def clean_window(self, date_from: str | None, date_to: str | None, today: dt.date) -> dict[str, Any]:
        return self._call("clean_window", [date_from, date_to, today.isoformat()])

    def norm_term(self, term: str) -> dict[str, Any]:
        return self._call("norm_term", [term])

    def guard_terms(self, searches: list[dict[str, Any]], verbatim_terms: list[str]) -> dict[str, Any]:
        return self._call("guard_terms", [searches, verbatim_terms])

    def normalize_decision(self, payload: dict[str, Any]) -> dict[str, Any]:
        return self._call("normalize_decision", [payload])

    def deduplicate_by_meaning(
        self,
        vectors: list[list[int] | None],
        order: list[int],
        threshold: float | None = None,
    ) -> dict[str, Any]:
        return self._call("deduplicate_by_meaning", [vectors, order, threshold])

    def merge_records(
        self,
        per_search: dict[str, list[dict[str, Any]]],
        *,
        near_copy_jaccard: float | None = None,
        vectors: dict[str, list[int]] | None = None,
        near_copy_cosine: float | None = None,
    ) -> dict[str, Any]:
        return self._call(
            "merge_records",
            [per_search],
            {
                "near_copy_jaccard": near_copy_jaccard,
                "vectors": vectors,
                "near_copy_cosine": near_copy_cosine,
            },
        )


def _mk_recalled(
    doc_id: str,
    source: str,
    chunk: str,
    score: float,
    *,
    item_id: str | None = None,
    relevance_score: float | None = None,
    exact_snippet: str | None = None,
) -> tuple[Any, dict[str, Any]]:
    py_rec = _types.RecalledMemory(
        content=chunk,
        original_chunk=chunk,
        source=source,
        score=score,
        scores={"hybrid_chunk": score, "rrf": score},
        metadata={},
        bank_id="test-bank",
        document_id=doc_id,
        relevance_score=relevance_score,
        exact_snippet=exact_snippet,
        item_id=item_id,
    )
    lean_rec = {
        "document_id": doc_id,
        "item_id": item_id,
        "source": source,
        "original_chunk": chunk,
        "score": _rat(score),
        "relevance_score": None if relevance_score is None else _rat(relevance_score),
        "has_exact_snippet": bool(exact_snippet),
    }
    return py_rec, lean_rec


@unittest.skipUnless(_lean_toolchain_available(), "Lean 4.35 + C23 toolchain required")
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

        if not lib.prospecta_core_is_initialized():
            cls.abi = _LeanExpandABI(lib)
        else:
            cls.abi = _SubprocessExpandABI(lib_path)

    def test_clean_window_parity(self) -> None:
        today = dt.date(2026, 4, 15)
        cases = [
            (None, None),
            ("2024", "2024"),
            ("2024-02", "2024-02"),
            ("2023-02", "2023-02"),
            ("2026-04-01T10:20:30Z", "2026-04-15 23:59:59"),
            ("2024-03-10", None),
            (None, "2025-12-31"),
            ("1990-01-01", "2027-04-16"),
            ("1989-12-31", "2024-01-01"),
            ("2024-01-01", "2027-04-17"),
            ("2025-05-01", "2025-04-30"),
            ("2025-02-29", "2025-03-01"),
            ("not-a-date", "2026-01-01"),
        ]
        for df, dt_to in cases:
            expected = _expand.clean_window(df, dt_to, today)
            resp = self.abi.clean_window(df, dt_to, today)
            self.assertTrue(resp["ok"], msg=(df, dt_to, resp))
            self.assertEqual((resp["date_from"], resp["date_to"]), expected, msg=(df, dt_to))

    def test_norm_term_and_guard_terms_parity(self) -> None:
        for raw in (
            '  "Dan  Maycock" ',
            "\tHybrid\n\tSearch\r",
            '""',
            "PROSPECTA_DB_POOL_MAX",
            "src/main.rs",
        ):
            resp = self.abi.norm_term(raw)
            self.assertTrue(resp["ok"], msg=resp)
            self.assertEqual(resp["norm"], _expand._norm(raw), msg=raw)

        prompt = (
            'Check "harbour lamps" and PROSPECTA_DB_POOL_MAX with Dan Maycock on v1.14 '
            "in docs/exact-tsv.md."
        )
        verbatim = _expand.verbatim_terms(prompt)
        scenarios = [
            [],
            [_types.SearchSpec(query="lamps", terms=(), date_from=None, date_to=None)],
            [
                _types.SearchSpec(query="lamps", terms=("  DAN  maycock ",), date_from="2025-01-01", date_to=None),
                _types.SearchSpec(query="config", terms=("v1.14", "docs/exact-tsv.md"), date_from=None, date_to="2026-01-01"),
            ],
            [
                _types.SearchSpec(query="all", terms=tuple(verbatim), date_from=None, date_to=None),
            ],
        ]
        for searches in scenarios:
            py_searches, py_back = _expand.guard_terms(searches, prompt)
            lean_in = [
                {
                    "query": s.query,
                    "terms": list(s.terms),
                    "date_from": s.date_from,
                    "date_to": s.date_to,
                }
                for s in searches
            ]
            resp = self.abi.guard_terms(lean_in, verbatim)
            self.assertTrue(resp["ok"], msg=resp)
            self.assertEqual(resp["put_back"], py_back)
            self.assertEqual(len(resp["searches"]), len(py_searches))
            for ls, ps in zip(resp["searches"], py_searches):
                self.assertEqual(ls["query"], ps.query)
                self.assertEqual(tuple(ls["terms"]), ps.terms)
                self.assertEqual(ls["date_from"], ps.date_from)
                self.assertEqual(ls["date_to"], ps.date_to)

    def test_normalize_decision_parity(self) -> None:
        # GateDecision passthrough
        gd = _types.GateDecision(needs_memory=0.75, skip=False, reason="needs prior note", model="jev", tokens_in=10, tokens_out=2, cost_usd=0.001)
        py_gd = _expand.normalize_decision(gd)
        resp = self.abi.normalize_decision({
            "kind": "decision",
            "decision": {
                "needs_memory": _rat(0.75),
                "skip": False,
                "reason": "needs prior note",
                "model": "jev",
                "tokens_in": 10,
                "tokens_out": 2,
                "cost_usd": _rat(0.001),
            },
        })
        self.assertTrue(resp["ok"], msg=resp)
        d = resp["decision"]
        self.assertAlmostEqual(d["needs_memory"]["num"] / d["needs_memory"]["den"], py_gd.needs_memory, places=9)
        self.assertEqual(d["skip"], py_gd.skip)
        self.assertEqual(d["reason"], py_gd.reason)
        self.assertEqual(d["model"], py_gd.model)
        self.assertEqual(d["tokens_in"], py_gd.tokens_in)
        self.assertEqual(d["tokens_out"], py_gd.tokens_out)

        # Bool values
        for b in (True, False):
            py_b = _expand.normalize_decision(b)
            resp_b = self.abi.normalize_decision({"kind": "bool", "value": b})
            self.assertTrue(resp_b["ok"], msg=resp_b)
            nm = resp_b["decision"]["needs_memory"]
            self.assertEqual(nm["num"] / nm["den"], py_b.needs_memory)

        # Numeric values in [0, 1] vs invalid
        for val in (0.0, 0.5, 1.0):
            py_n = _expand.normalize_decision(val)
            resp_n = self.abi.normalize_decision({"kind": "num", "value": _rat(val), "is_finite": True})
            self.assertTrue(resp_n["ok"], msg=resp_n)
            nm = resp_n["decision"]["needs_memory"]
            self.assertAlmostEqual(nm["num"] / nm["den"], py_n.needs_memory, places=12)

        for bad_payload in (
            {"kind": "num", "value": _rat(1.2), "is_finite": True},
            {"kind": "num", "value": _rat(-0.1), "is_finite": True},
            {"kind": "num", "value": _rat(0.5), "is_finite": False},
            {"kind": "mapping", "is_num": False},
            {"kind": "invalid", "invalid_kind": "str"},
        ):
            resp_err = self.abi.normalize_decision(bad_payload)
            self.assertFalse(resp_err["ok"], msg=(bad_payload, resp_err))
            self.assertIn("error", resp_err)

        # Mapping with needs_memory
        mapping = {"needs_memory": 0.6, "skip": True, "reason": "greeting", "model": "custom"}
        py_m = _expand.normalize_decision(mapping)
        resp_m = self.abi.normalize_decision({
            "kind": "mapping",
            "is_num": True,
            "needs_memory": _rat(0.6),
            "skip": True,
            "reason": "greeting",
            "model": "custom",
        })
        self.assertTrue(resp_m["ok"], msg=resp_m)
        dm = resp_m["decision"]
        self.assertAlmostEqual(dm["needs_memory"]["num"] / dm["needs_memory"]["den"], py_m.needs_memory, places=12)
        self.assertEqual(dm["skip"], py_m.skip)
        self.assertEqual(dm["reason"], py_m.reason)
        self.assertEqual(dm["model"], py_m.model)

    def test_deduplicate_by_meaning_parity(self) -> None:
        vectors: list[list[int] | None] = [
            [10, 0, 0],     # 0: kept
            [9, 4, 0],      # 1: cos = 9/sqrt(97) ~ 0.9138 >= 0.90 -> collapses into 0
            [0, 10, 0],     # 2: cos = 0 with 0 -> kept
            None,           # 3: missing -> kept as is
            [0, 0, 0],      # 4: zero norm -> kept as is
            [1, 2],         # 5: wrong dim -> kept as is
            [0, 9, 4],      # 6: cos with 0 is 0, cos with 2 is 0.9138 >= 0.90 -> collapses into 2
        ]
        order = [0, 1, 2, 3, 4, 5, 6]
        py_surv, py_coll = _stages.deduplicate_by_meaning(vectors, order, threshold=0.90)
        resp = self.abi.deduplicate_by_meaning(vectors, order, threshold=0.90)
        self.assertTrue(resp["ok"], msg=resp)
        self.assertEqual(resp["survivors"], py_surv)
        self.assertEqual({i: t for i, t in resp["collapsed"]}, py_coll)

    def test_merge_records_parity(self) -> None:
        a_low, la_low = _mk_recalled(
            "doc-a", "a.md", "alpha beta gamma delta epsilon", 0.4, item_id="item-a"
        )
        a_high, la_high = _mk_recalled(
            "doc-a", "a.md", "alpha beta gamma delta epsilon", 0.8, item_id="item-a", exact_snippet="<<alpha>>"
        )
        b_tie_no_snip, lb_no = _mk_recalled(
            "doc-b", "b.md", "completely different note about postgres index", 0.7, item_id="item-b"
        )
        b_tie_snip, lb_snip = _mk_recalled(
            "doc-b", "b.md", "completely different note about postgres index", 0.7, item_id="item-b", exact_snippet="<<postgres>>"
        )
        # Near-copy by Jaccard wording to doc-a (same words, slightly reordered/extra)
        c_wording, lc_wording = _mk_recalled(
            "doc-c", "c.md", "alpha beta gamma delta epsilon", 0.6, item_id="item-c"
        )
        # Distinct wording, near-copy by embedding cosine to doc-b
        d_meaning, ld_meaning = _mk_recalled(
            "doc-d", "d.md", "unrelated phrasing covering vector database tuning", 0.5, item_id="item-d"
        )
        # Distinct wording and orthogonal vector -> survives
        e_surv, le_surv = _mk_recalled(
            "doc-e", "e.md", "quarterly budget review and hiring targets", 0.3, item_id="item-e"
        )

        py_per_search = {
            2: [a_high, b_tie_snip, d_meaning],
            1: [a_low, b_tie_no_snip, c_wording, e_surv],
        }
        lean_per_search = {
            "2": [la_high, lb_snip, ld_meaning],
            "1": [la_low, lb_no, lc_wording, le_surv],
        }
        vectors = {
            "item-a": [10, 0, 0],
            "item-b": [0, 10, 0],
            "item-d": [0, 9, 4],   # cos(item-b, item-d) ~ 0.9138 >= 0.90
            "item-e": [0, 0, 10],
        }

        py_out = _expand.merge_records(py_per_search, vectors=vectors)
        resp = self.abi.merge_records(lean_per_search, vectors=vectors)
        self.assertTrue(resp["ok"], msg=resp)

        lean_out = resp["records"]
        self.assertEqual(len(lean_out), len(py_out))
        for lr, pr in zip(lean_out, py_out):
            self.assertEqual(lr["document_id"], pr.document_id)
            self.assertEqual(lr["source"], pr.source)
            self.assertAlmostEqual(
                lr["relevance_score"]["num"] / lr["relevance_score"]["den"],
                pr.relevance_score,
                places=12,
            )
            self.assertEqual(tuple(lr["found_by"]), pr.found_by)
            self.assertEqual(tuple(lr["collapsed_ids"]), pr.collapsed_ids or ())
            self.assertEqual(tuple(lr["collapsed_sources"]), pr.collapsed_sources or ())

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
