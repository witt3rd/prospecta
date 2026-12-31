from __future__ import annotations

import ctypes
import datetime
import json
import re
import shutil
import subprocess
import unittest
from pathlib import Path
from typing import Any

from prospecta import (  # noqa: E402
    _chunker,
    _core_ffi,
    _expand,
    _filters,
    _retain,
    _scorecut,
    bank_defaults,
    cited,
    docs_reindex,
    source,
    stages,
)
from prospecta._parser import parse_frontmatter  # noqa: E402
from prospecta.db.queries import (  # noqa: E402
    REVIEW_HARMFUL_MIN,
    REVIEW_RECALLED_WITHOUT_USE_MIN,
)
from prospecta._types import GateDecision, RecalledMemory, SearchSpec  # noqa: E402
from prospecta.channels import registry as channel_registry  # noqa: E402
from prospecta.channels.base import Candidate  # noqa: E402
from prospecta.channels.fusion import FusedDoc, fuse  # noqa: E402
from prospecta.docs_store import (  # noqa: E402
    compute_reverse_delta,
    sha256_text,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
SPEC_DIR = REPO_ROOT / "spec"


def _resolve_lake_cmd() -> tuple[list[str], str | None] | None:
    from tests.lean_tools import lean_bin
    tools = lean_bin()
    return ([str(tools / 'lake')], str(tools)) if tools else None


def _rat(num: int, den: int = 1) -> dict[str, int]:
    return {"num": num, "den": den}


def _lean_c23_toolchain_available() -> bool:
    has_cc = any(shutil.which(c) is not None for c in ("clang", "gcc", "leanc"))
    if not has_cc:
        return False
    return _resolve_lake_cmd() is not None


def _bind_unified_c23_abi(lib: ctypes.CDLL) -> ctypes.CDLL:
    """Bind ctypes signatures for all C23 ABI functions declared in `native/prospecta_core.h`."""
    c_str_out_1 = [ctypes.c_char_p]
    c_str_out_2 = [ctypes.c_char_p, ctypes.c_char_p]

    # Runtime
    lib.prospecta_core_init.argtypes = []
    lib.prospecta_core_init.restype = ctypes.c_int32
    lib.prospecta_core_is_initialized.argtypes = []
    lib.prospecta_core_is_initialized.restype = ctypes.c_int32
    lib.prospecta_core_abi_version.argtypes = []
    lib.prospecta_core_abi_version.restype = ctypes.c_uint32
    lib.prospecta_core_version.argtypes = []
    lib.prospecta_core_version.restype = ctypes.c_char_p
    lib.prospecta_core_free.argtypes = [ctypes.c_void_p]
    lib.prospecta_core_free.restype = None
    lib.prospecta_core_ping.argtypes = []
    lib.prospecta_core_ping.restype = ctypes.c_int32

    # Scorecut
    lib.prospecta_scorecut_estimate_tokens_len.argtypes = [ctypes.c_uint64]
    lib.prospecta_scorecut_estimate_tokens_len.restype = ctypes.c_uint64
    lib.prospecta_scorecut_resolve_depth.argtypes = [ctypes.c_int32, ctypes.c_int32]
    lib.prospecta_scorecut_resolve_depth.restype = ctypes.c_int32
    for sym in (
        "prospecta_scorecut_pool_min_rel_json",
        "prospecta_scorecut_rel_cut_json",
        "prospecta_scorecut_split_batches_json",
    ):
        fn = getattr(lib, sym)
        fn.argtypes = c_str_out_1
        fn.restype = ctypes.c_void_p

    # Cited
    lib.prospecta_cited_match_kind.argtypes = [ctypes.c_uint8, ctypes.c_uint8, ctypes.c_uint8, ctypes.c_uint8]
    lib.prospecta_cited_match_kind.restype = ctypes.c_void_p
    lib.prospecta_cited_supporting_snippet.argtypes = c_str_out_2
    lib.prospecta_cited_supporting_snippet.restype = ctypes.c_void_p
    for sym in ("prospecta_cited_build_citations", "prospecta_cited_render_answer"):
        fn = getattr(lib, sym)
        fn.argtypes = c_str_out_1
        fn.restype = ctypes.c_void_p

    # DocsChunker
    for sym in ("prospecta_doc_compute_reverse_delta", "prospecta_doc_apply_reverse_delta"):
        fn = getattr(lib, sym)
        fn.argtypes = c_str_out_2
        fn.restype = ctypes.c_void_p
    for sym in (
        "prospecta_doc_put",
        "prospecta_doc_get",
        "prospecta_validate_channel_config",
        "prospecta_effective_channel_config",
    ):
        fn = getattr(lib, sym)
        fn.argtypes = c_str_out_1
        fn.restype = ctypes.c_void_p
    lib.prospecta_chunk_paragraphs.argtypes = [ctypes.c_char_p, ctypes.c_uint32, ctypes.c_int32]
    lib.prospecta_chunk_paragraphs.restype = ctypes.c_void_p

    # Dream
    for sym in ('prospecta_dream_context', 'prospecta_dream_finish'):
        fn = getattr(lib, sym)
        fn.argtypes = c_str_out_2
        fn.restype = ctypes.c_void_p
    for sym in (
        "prospecta_dream_run",
        "prospecta_dream_plan_note_proposals_json",
        "prospecta_dream_apply_proposals_json",
        "prospecta_dream_cluster_near_duplicates_json",
    ):
        fn = getattr(lib, sym)
        fn.argtypes = c_str_out_1
        fn.restype = ctypes.c_void_p
    for sym in (
        "prospecta_dream_review_harmful_min",
        "prospecta_dream_review_recalled_without_use_min",
        "prospecta_dream_default_promote_used_min",
    ):
        fn = getattr(lib, sym)
        fn.argtypes = []
        fn.restype = ctypes.c_uint32

    # Expand
    for sym in (
        "prospecta_expand_clean_window",
        "prospecta_expand_norm_term",
        "prospecta_expand_guard_terms",
        "prospecta_expand_normalize_decision",
        "prospecta_expand_deduplicate_by_meaning",
        "prospecta_expand_merge_records",
    ):
        fn = getattr(lib, sym)
        fn.argtypes = c_str_out_1
        fn.restype = ctypes.c_void_p

    # FiltersIgnore
    for sym in (
        "prospecta_coerce_date",
        "prospecta_filter_fields",
        "prospecta_doc_metadata",
        "prospecta_parse_ignore_patterns",
        "prospecta_should_ignore",
        "prospecta_resolve_reindex_mode",
    ):
        fn = getattr(lib, sym)
        fn.argtypes = c_str_out_1
        fn.restype = ctypes.c_void_p
    lib.prospecta_body_and_offset.argtypes = c_str_out_2
    lib.prospecta_body_and_offset.restype = ctypes.c_void_p

    # Fusion
    lib.prospecta_fusion_fuse_json.argtypes = c_str_out_1
    lib.prospecta_fusion_fuse_json.restype = ctypes.c_void_p
    lib.prospecta_fusion_default_rrf_k.argtypes = []
    lib.prospecta_fusion_default_rrf_k.restype = ctypes.c_uint32

    # ProfilePolicy
    lib.prospecta_validate_bank_profile.argtypes = c_str_out_1
    lib.prospecta_validate_bank_profile.restype = ctypes.c_int32
    lib.prospecta_default_profile_config.argtypes = c_str_out_1
    lib.prospecta_default_profile_config.restype = ctypes.c_void_p
    lib.prospecta_validate_profile_config.argtypes = c_str_out_2
    lib.prospecta_validate_profile_config.restype = ctypes.c_void_p
    lib.prospecta_effective_profile_config.argtypes = c_str_out_2
    lib.prospecta_effective_profile_config.restype = ctypes.c_void_p
    lib.prospecta_retire_block_code.argtypes = c_str_out_2
    lib.prospecta_retire_block_code.restype = ctypes.c_uint32

    # SourceContract
    lib.prospecta_source_clamp_concurrency.argtypes = [ctypes.c_int64]
    lib.prospecta_source_clamp_concurrency.restype = ctypes.c_uint32
    lib.prospecta_source_is_valid_ident.argtypes = c_str_out_1
    lib.prospecta_source_is_valid_ident.restype = ctypes.c_int32
    lib.prospecta_source_is_valid_bank_id.argtypes = c_str_out_1
    lib.prospecta_source_is_valid_bank_id.restype = ctypes.c_int32
    for sym in (
        "prospecta_source_validate_config",
        "prospecta_source_config_from_env",
        "prospecta_source_ref_metadata",
        "prospecta_source_tally_coverage",
    ):
        fn = getattr(lib, sym)
        fn.argtypes = c_str_out_1
        fn.restype = ctypes.c_void_p
    lib.prospecta_source_document_record_id.argtypes = c_str_out_2
    lib.prospecta_source_document_record_id.restype = ctypes.c_void_p

    # Stages
    for sym in (
        "prospecta_stages_validate_recall_config",
        "prospecta_stages_deduplicate_near_copies",
    ):
        fn = getattr(lib, sym)
        fn.argtypes = c_str_out_1
        fn.restype = ctypes.c_void_p

    return lib


def _call_c23_str(lib: ctypes.CDLL, fn: Any, *args: Any) -> str:
    encoded = [a.encode("utf-8") if isinstance(a, str) else a for a in args]
    ptr = fn(*encoded)
    if not ptr:
        raise AssertionError(f"C23 ABI function {fn} returned NULL")
    try:
        raw = ctypes.cast(ptr, ctypes.c_char_p).value
        assert raw is not None
        return raw.decode("utf-8")
    finally:
        lib.prospecta_core_free(ptr)


def _call_c23_json(lib: ctypes.CDLL, fn: Any, payload: Any) -> dict[str, Any]:
    return json.loads(_call_c23_str(lib, fn, json.dumps(payload)))


@unittest.skipUnless(_lean_c23_toolchain_available(), "Pinned Lean + C23 toolchain required")
class TestUnifiedC23ABISymbols(unittest.TestCase):
    """Verify zero-warning build and presence of all C23 + Lean @[export] symbols in `libprospecta_core.so`."""

    @classmethod
    def setUpClass(cls) -> None:
        build_script = REPO_ROOT / "scripts" / "build_core.sh"
        proc = subprocess.run(
            ["bash", str(build_script)],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            raise AssertionError(
                f"scripts/build_core.sh failed (exit {proc.returncode}):\n"
                f"stdout:\n{proc.stdout}\nstderr:\n{proc.stderr}"
            )
        combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
        if "warning:" in combined.lower():
            raise AssertionError(f"scripts/build_core.sh emitted warnings:\n{combined}")

        _core_ffi.reset_cache_for_tests()
        cls.lib = _bind_unified_c23_abi(_core_ffi.load_core_library(auto_build=False, verify_abi=True))

    def test_runtime_lifecycle_symbols(self) -> None:
        self.assertEqual(int(self.lib.prospecta_core_init()), 0)
        self.assertEqual(int(self.lib.prospecta_core_is_initialized()), 1)
        self.assertEqual(int(self.lib.prospecta_core_abi_version()), _core_ffi.PROSPECTA_CORE_ABI_VERSION)
        self.assertEqual(int(self.lib.prospecta_core_ping()), 42)
        ver = self.lib.prospecta_core_version().decode("utf-8")
        self.assertIn("lean4.35", ver)
        self.lib.prospecta_core_free(None)

    def test_all_header_c23_symbols_exported(self) -> None:
        header_text = (REPO_ROOT / "native" / "prospecta_core.h").read_text(encoding="utf-8")
        declared = re.findall(
            r"^(?:int32_t|uint32_t|uint64_t|const char\s*\*|char\s*\*|void)\s*(prospecta_[a-z0-9_]+)\s*\(",
            header_text,
            re.M,
        )
        self.assertGreaterEqual(len(declared), 64)
        missing = [sym for sym in declared if not hasattr(self.lib, sym)]
        self.assertEqual(missing, [], f"Missing C23 ABI symbols in libprospecta_core.so: {missing}")

    def test_all_lean_ffi_module_exports_present(self) -> None:
        ffi_dir = SPEC_DIR / "ProspectaSpec" / "FFI"
        lean_files = [lf for lf in sorted(ffi_dir.glob("*.lean")) if lf.name != "Codec.lean"]
        self.assertEqual(len(lean_files), 26)
        self.assertIn(ffi_dir / "Engine.lean", lean_files)
        self.assertIn(ffi_dir / "Feedback.lean", lean_files)
        self.assertIn(ffi_dir / "LookupRequest.lean", lean_files)
        self.assertIn(ffi_dir / "Lookup.lean", lean_files)
        self.assertIn(ffi_dir / "Retain.lean", lean_files)
        self.assertIn(ffi_dir / "DocRequest.lean", lean_files)
        self.assertIn(ffi_dir / "DocPage.lean", lean_files)
        self.assertIn(ffi_dir / "DocRead.lean", lean_files)
        self.assertIn(ffi_dir / "DocWrite.lean", lean_files)
        self.assertIn(ffi_dir / "Digest.lean", lean_files)
        self.assertIn(ffi_dir / "NativeJson.lean", lean_files)
        self.assertIn(ffi_dir / "Embeddings.lean", lean_files)
        all_exports: list[str] = []
        for lf in lean_files:
            found = re.findall(r"@\[export\s+([^\]]+)\]", lf.read_text(encoding="utf-8"))
            self.assertGreater(len(found), 0, f"No @[export] symbols found in {lf}")
            all_exports.extend(found)
        missing = [sym for sym in all_exports if not hasattr(self.lib, sym)]
        self.assertEqual(missing, [], f"Missing Lean @[export] symbols in libprospecta_core.so: {missing}")


@unittest.skipUnless(_lean_c23_toolchain_available(), "Pinned Lean + C23 toolchain required")
class TestUnifiedC23ABIParityAllModules(unittest.TestCase):
    """End-to-end Lean/Python differential parity via unified C23 ABI symbols across all 12 FFI modules."""

    @classmethod
    def setUpClass(cls) -> None:
        _core_ffi.reset_cache_for_tests()
        cls.lib = _bind_unified_c23_abi(_core_ffi.load_core_library(auto_build=True, verify_abi=True))

    def test_scorecut_c23_parity(self) -> None:
        for n in (0, 1, 4, 40, 4000):
            self.assertEqual(
                int(self.lib.prospecta_scorecut_estimate_tokens_len(n)),
                _scorecut.estimate_tokens("x" * n),
            )
        code_to_str = {-1: None, 0: "standard", 1: "deep"}
        str_to_code = {"standard": 0, "deep": 1}
        for d_code, d_str in code_to_str.items():
            for cfg_code, cfg_str in code_to_str.items():
                cfg = None if cfg_str is None else {"depth": cfg_str}
                self.assertEqual(
                    int(self.lib.prospecta_scorecut_resolve_depth(d_code, cfg_code)),
                    str_to_code[_scorecut.resolve_depth(d_str, cfg)],
                )
        self.assertEqual(int(self.lib.prospecta_scorecut_resolve_depth(99, -1)), -1)

        pool_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_scorecut_pool_min_rel_json,
            {"depth": "deep", "cfg_explicit": _rat(25, 100), "cfg_depth": "standard"},
        )
        self.assertEqual(pool_resp["status"], "ok")
        self.assertAlmostEqual(
            pool_resp["pool_min_rel"]["num"] / pool_resp["pool_min_rel"]["den"],
            _scorecut.pool_min_rel("deep", {"depth": "standard", "rerank": {"min_rel_score": 0.25}}),
            places=12,
        )

        rel_items = [("a", (10, 1)), ("b", (2, 1)), ("c", (1, 1))]
        rel_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_scorecut_rel_cut_json,
            {"rel": _rat(15, 100), "items": [{"id": i, "score": _rat(*s)} for i, s in rel_items]},
        )
        self.assertEqual(rel_resp["status"], "ok")
        py_kept = [i for i, _ in _scorecut.rel_cut([(i, n / d) for i, (n, d) in rel_items], lambda x: x[1], 0.15)]
        self.assertEqual(rel_resp["kept_ids"], py_kept)

        batch_items = [("a", 400), ("b", 400), ("c", 4000), ("d", 40)]
        batch_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_scorecut_split_batches_json,
            {"budget_tokens": 250, "items": [{"id": i, "char_len": ln} for i, ln in batch_items]},
        )
        self.assertEqual(batch_resp["status"], "ok")
        py_batches = [
            [i for i, _ in b]
            for b in _scorecut.split_batches([(i, "x" * ln) for i, ln in batch_items], lambda x: x[1], budget_tokens=250)
        ]
        self.assertEqual(batch_resp["batches"], py_batches)

    def test_cited_c23_parity(self) -> None:
        for exact in (0, 1):
            for lexical in (0, 1):
                for semantic in (0, 1):
                    for date in (0, 1):
                        resp = json.loads(_call_c23_str(self.lib, self.lib.prospecta_cited_match_kind, exact, lexical, semantic, date))
                        self.assertEqual(
                            resp["match_kind"],
                            cited.match_kind(
                                exact=bool(exact),
                                lexical=bool(lexical),
                                semantic=bool(semantic),
                                date=bool(date),
                            ),
                        )

        chunk = "Alpha opened the gate. Beta watched the harbour lights! Gamma slept."
        claim = "who watched the harbour"
        snip_resp = json.loads(_call_c23_str(self.lib, self.lib.prospecta_cited_supporting_snippet, chunk, claim))
        self.assertEqual(snip_resp["snippet"], cited.supporting_snippet(chunk, claim))

        items_data = [
            {
                "source": "harbour.md",
                "created_on": "2026-01-10",
                "original_chunk": chunk,
                "exact_snippet": "<<harbour>> lights",
            }
        ]
        py_items = [
            RecalledMemory(
                content=chunk,
                original_chunk=chunk,
                source="harbour.md",
                score=1.0,
                scores={"hybrid_chunk": 1.0},
                metadata={},
                bank_id="bank-c23",
                document_id="doc-1",
                created_on="2026-01-10",
                exact_snippet="<<harbour>> lights",
            )
        ]
        answer = "Beta watched the harbour [1]."
        py_cits = cited.build_citations(answer, py_items)
        cits_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_cited_build_citations,
            {"answer": answer, "items": items_data},
        )
        self.assertEqual(cits_resp["citations"], py_cits)

        render_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_cited_render_answer,
            {"answer": answer, "citations": py_cits},
        )
        self.assertEqual(render_resp["rendered"], cited.render_answer(answer, py_cits))

    def test_docs_chunker_c23_parity(self) -> None:
        old_text = "line 1\nline 2\nline 3\n"
        new_text = "line 1\nline TWO\nline 3\n"
        py_delta = compute_reverse_delta(new_text, old_text)
        c_delta_raw = _call_c23_str(self.lib, self.lib.prospecta_doc_compute_reverse_delta, new_text, old_text)
        self.assertEqual(json.loads(c_delta_raw), json.loads(py_delta))
        applied_resp = json.loads(_call_c23_str(self.lib, self.lib.prospecta_doc_apply_reverse_delta, new_text, c_delta_raw))
        self.assertTrue(applied_resp["ok"])
        self.assertEqual(applied_resp["text"], old_text)

        put_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_doc_put,
            {
                "state": None,
                "content": new_text,
                "payload": {"content_hash": sha256_text(new_text), "metadata_key": "{}", "tags_key": []},
                "expected_rev": 0,
                "valid_source": True,
            },
        )
        self.assertTrue(put_resp["ok"])
        self.assertEqual(put_resp["rev"], 1)

        get_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_doc_get,
            {"state": put_resp["state"], "rev": 1},
        )
        self.assertTrue(get_resp["ok"])
        self.assertEqual(get_resp["content"], new_text)

        text = "Para one.\n\nPara two.\n\nPara three."
        py_chunks = _chunker.chunk_paragraphs(text, max_chars=20, overlap=5)
        c_chunks = json.loads(_call_c23_str(self.lib, self.lib.prospecta_chunk_paragraphs, text, 20, 5))
        self.assertTrue(c_chunks["ok"])
        self.assertEqual([c["content"] for c in c_chunks["chunks"]], [c.content for c in py_chunks])

        stored = [{"name": "hybrid_chunk", "enabled": True, "weight": 2.0}]
        val_resp = json.loads(_call_c23_str(self.lib, self.lib.prospecta_validate_channel_config, json.dumps(stored)))
        self.assertTrue(val_resp["valid"])
        eff_resp = json.loads(_call_c23_str(self.lib, self.lib.prospecta_effective_channel_config, json.dumps(stored)))
        self.assertEqual(
            [e["name"] for e in eff_resp["effective"]],
            [e["name"] for e in channel_registry.effective_channel_config(stored)],
        )

    def test_dream_effect_order_and_receipts(self) -> None:
        request = dict(bank_id='draft', profile='staging', stored={}, target_bank_id='archive',
                       as_of=1, include_superseded=False, include_harmful=True,
                       cosine_threshold=1, jaccard_threshold=1,
                       notes=[dict(document_id=k, source=k, verification_status='verified',
                                   created_on_days=1) for k in ['b', 'a']])
        run = self.lib.prospecta_dream_run
        preview = _call_c23_json(self.lib, run, dict(request, dry_run=True))
        self.assertEqual(preview['steps'], [])
        planned = _call_c23_json(self.lib, run, dict(request, dry_run=False))
        self.assertEqual([(s['op'], s['document_id']) for s in planned['steps']],
                         [('promote', 'a'), ('feedback', 'a'), ('promote', 'b'), ('feedback', 'b')])
        for ids in [[], ['x'], ['x', 'y'], ['x', 'y', 'z']]:
            ptr = self.lib.prospecta_dream_finish(planned['report'].encode(), json.dumps(ids).encode())
            try:
                text = ctypes.string_at(ptr)
                if len(ids) != 2:
                    self.assertEqual(text, b'')
                else:
                    self.assertEqual([p['provenance']['promoted_document_id']
                                      for p in json.loads(text)['proposals']], ids)
            finally:
                self.lib.prospecta_core_free(ptr)

    def test_dream_c23_parity(self) -> None:
        self.assertEqual(int(self.lib.prospecta_dream_review_harmful_min()), REVIEW_HARMFUL_MIN)
        self.assertEqual(
            int(self.lib.prospecta_dream_review_recalled_without_use_min()),
            REVIEW_RECALLED_WITHOUT_USE_MIN,
        )

        as_of = datetime.date(2026, 4, 15)
        epoch = datetime.date(2026, 1, 1)
        as_of_days = (as_of - epoch).days
        plan_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_dream_plan_note_proposals_json,
            {
                "bank_id": "bank-c23",
                "profile": "task_domain",
                "stored": {},
                "target_bank_id": None,
                "dry_run": True,
                "promote_used_min": 1,
                "as_of": as_of_days,
                "notes": [
                    {
                        "document_id": "doc-h",
                        "source": "s1",
                        "considered": 0,
                        "recalled": 0,
                        "used": 0,
                        "harmful": 1,
                        "verification_status": "harmful",
                        "created_on_days": as_of_days - 1,
                    }
                ],
            },
        )
        self.assertEqual(plan_resp["status"], "ok")

        apply_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_dream_apply_proposals_json,
            {
                "dry_run": False,
                "profile": "lived_experience",
                "stored": {"auto_retire": True},
                "proposals": plan_resp["proposals"],
            },
        )
        self.assertEqual(apply_resp["status"], "ok")
        self.assertEqual(apply_resp["proposals"][0]["blocked_reason"], "lived_experience_protected")

        cl_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_dream_cluster_near_duplicates_json,
            {
                "include_superseded": False,
                "include_harmful": True,
                "notes": [
                    {
                        "document_id": "d1",
                        "source": "s1",
                        "considered": 0,
                        "recalled": 0,
                        "used": 5,
                        "harmful": 0,
                        "verification_status": "unverified",
                        "embedding": [10, 0],
                        "exact_tokens": ["alpha", "beta"],
                    },
                    {
                        "document_id": "d2",
                        "source": "s2",
                        "considered": 0,
                        "recalled": 0,
                        "used": 1,
                        "harmful": 0,
                        "verification_status": "unverified",
                        "embedding": [9, 1],
                        "exact_tokens": ["alpha", "gamma"],
                    },
                ],
            },
        )
        self.assertEqual(cl_resp["status"], "ok")

    def test_expand_c23_parity(self) -> None:
        cw_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_expand_clean_window,
            {"date_from": "2026-02", "date_to": None, "today": {"year": 2026, "month": 4, "day": 15}},
        )
        self.assertEqual((cw_resp["date_from"], cw_resp["date_to"]), _expand.clean_window("2026-02", None, datetime.date(2026, 4, 15)))

        nt_resp = json.loads(_call_c23_str(self.lib, self.lib.prospecta_expand_norm_term, ' "HybridChunks" '))
        self.assertEqual(nt_resp["norm"], _expand._norm(' "HybridChunks" '))

        gt_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_expand_guard_terms,
            {"searches": [{"query": "harbour", "terms": [], "date_from": None, "date_to": None}], "verbatim_terms": ["HybridChunks"]},
        )
        py_gt, py_back = _expand.guard_terms([SearchSpec(query="harbour")], "Check HybridChunks.")
        self.assertEqual(gt_resp["put_back"], py_back)
        self.assertEqual(gt_resp["searches"][0]["terms"], list(py_gt[0].terms))

        nd_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_expand_normalize_decision,
            {"kind": "bool", "value": True},
        )
        self.assertTrue(nd_resp["ok"])
        self.assertEqual(nd_resp["decision"]["skip"], _expand.normalize_decision(True).skip)

        dm_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_expand_deduplicate_by_meaning,
            {"vectors": [[10, 0], [9, 1], [0, 10]], "order": [0, 1, 2], "threshold": _rat(90, 100)},
        )
        py_surv, py_coll = stages.deduplicate_by_meaning([[10.0, 0.0], [9.0, 1.0], [0.0, 10.0]], [0, 1, 2], threshold=0.90)
        self.assertEqual(dm_resp["survivors"], py_surv)
        self.assertEqual({int(i): int(twin) for i, twin in dm_resp["collapsed"]}, py_coll)

        m_py = RecalledMemory(
            content="alpha beta",
            original_chunk="alpha beta",
            source="s1.md",
            score=0.5,
            scores={"hybrid_chunk": 0.5},
            metadata={},
            bank_id="bank-c23",
            document_id="d1",
            item_id="i1",
        )
        mr_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_expand_merge_records,
            {
                "per_search": {
                    "1": [
                        {
                            "document_id": "d1",
                            "item_id": "i1",
                            "source": "s1.md",
                            "original_chunk": "alpha beta",
                            "score": _rat(1, 2),
                            "relevance_score": None,
                            "has_exact_snippet": False,
                        }
                    ]
                },
            },
        )
        py_merged = _expand.merge_records({1: [m_py]}, vectors=None)
        self.assertTrue(mr_resp["ok"])
        self.assertEqual([m["document_id"] for m in mr_resp["records"]], [m.document_id for m in py_merged])

    def test_filters_ignore_c23_parity(self) -> None:
        cd_resp = _call_c23_json(self.lib, self.lib.prospecta_coerce_date, {"value": "2026-03-14"})
        self.assertEqual(cd_resp["date"], _filters.coerce_date("2026-03-14").isoformat())

        ff_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_filter_fields,
            {"sources": [{"created_on": "2026-04-01", "person": " Alice ", "type": "note"}]},
        )
        py_ff = _filters.filter_fields({"created_on": "2026-04-01", "person": " Alice ", "type": "note"})
        self.assertEqual(ff_resp["person"], py_ff["person"])
        self.assertEqual(ff_resp["source_kind"], py_ff["source_kind"])

        def _to_c23_filter_val(v: Any) -> Any:
            if isinstance(v, datetime.datetime):
                d = v.date()
                return {"__date__": {"year": d.year, "month": d.month, "day": d.day}}
            if isinstance(v, datetime.date):
                return {"__date__": {"year": v.year, "month": v.month, "day": v.day}}
            if isinstance(v, dict):
                return {k: _to_c23_filter_val(val) for k, val in v.items()}
            if isinstance(v, (list, tuple)):
                return [_to_c23_filter_val(x) for x in v]
            return v

        dm_content = "---\nperson: FM\ncreated_on: 2026-04-01\n---\n\nBody text"
        dm_fm = parse_frontmatter(dm_content).frontmatter or {}
        dm_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_doc_metadata,
            {
                "metadata": _to_c23_filter_val({"person": "Caller"}),
                "frontmatter": _to_c23_filter_val(dm_fm),
            },
        )
        self.assertEqual(dm_resp["metadata"], _retain._doc_metadata({"person": "Caller"}, dm_content))

        content = "---\nperson: Alice\n---\n\nBody text"
        parsed_body = parse_frontmatter(content).body
        py_body, py_off = _retain._body_and_offset(content)
        bo_resp = json.loads(_call_c23_str(self.lib, self.lib.prospecta_body_and_offset, content, parsed_body))
        self.assertEqual((bo_resp["body"], bo_resp["offset"]), (py_body, py_off))

        ig_text = "*.tmp\n!keep.tmp\n"
        pats_resp = json.loads(_call_c23_str(self.lib, self.lib.prospecta_parse_ignore_patterns, ig_text))
        self.assertIn("*.tmp", pats_resp["patterns"])

        si_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_should_ignore,
            {"path_parts": ["root", "scratch.tmp"], "root_parts": ["root"], "patterns": pats_resp["patterns"]},
        )
        self.assertTrue(si_resp["ignored"])

        rm_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_resolve_reindex_mode,
            {"mode": "SYNC", "env_mode": "none"},
        )
        self.assertEqual(rm_resp["mode"], docs_reindex.resolve_reindex_mode("SYNC"))

    def test_fusion_c23_parity(self) -> None:
        self.assertEqual(int(self.lib.prospecta_fusion_default_rrf_k()), 60)
        py_lists = {
            "alpha": [
                Candidate(
                    document_id="d1",
                    item_id="i1",
                    source="s1.md",
                    channel="alpha",
                    rank=1,
                    score=0.9,
                    evidence=None,
                )
            ]
        }
        py_fused = fuse(py_lists, {"alpha": 2.0}, k=60, pool=None)
        f_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_fusion_fuse_json,
            {
                "lists": {
                    "alpha": [
                        {
                            "document_id": "d1",
                            "item_id": "i1",
                            "source": "s1.md",
                            "channel": "alpha",
                            "rank": 1,
                            "score": _rat(9, 10),
                            "evidence": None,
                        }
                    ]
                },
                "weights": {"alpha": _rat(2, 1)},
                "k": 60,
                "pool": None,
            },
        )
        self.assertEqual(f_resp["status"], "ok")
        self.assertEqual(f_resp["fused"][0]["document_id"], py_fused[0].document_id)
        self.assertAlmostEqual(
            f_resp["fused"][0]["score"]["num"] / f_resp["fused"][0]["score"]["den"],
            py_fused[0].score,
            places=12,
        )

    def test_profile_policy_c23_parity(self) -> None:
        for p in ("task_domain", "lived_experience", "staging"):
            self.assertEqual(int(self.lib.prospecta_validate_bank_profile(p.encode("utf-8"))), 1)
        self.assertEqual(int(self.lib.prospecta_validate_bank_profile(b"bogus")), 0)

        def_resp = json.loads(_call_c23_str(self.lib, self.lib.prospecta_default_profile_config, "lived_experience"))
        self.assertTrue(def_resp["ok"])
        self.assertEqual(def_resp["config"], bank_defaults.effective_profile_config("lived_experience", None))

        val_resp = json.loads(
            _call_c23_str(
                self.lib,
                self.lib.prospecta_validate_profile_config,
                json.dumps({"auto_retire": False, "window": 7}),
                json.dumps("task_domain"),
            )
        )
        self.assertTrue(val_resp["ok"])
        self.assertEqual(
            val_resp["config"],
            bank_defaults.validate_profile_config({"auto_retire": False, "window": 7}, profile="task_domain"),
        )

        eff_resp = json.loads(
            _call_c23_str(
                self.lib,
                self.lib.prospecta_effective_profile_config,
                "task_domain",
                json.dumps({"auto_retire": False}),
            )
        )
        self.assertTrue(eff_resp["ok"])
        self.assertEqual(
            eff_resp["effective"],
            bank_defaults.effective_profile_config("task_domain", {"auto_retire": False}),
        )

        self.assertEqual(int(self.lib.prospecta_retire_block_code(b"lived_experience", b"{}")), 1)
        self.assertEqual(int(self.lib.prospecta_retire_block_code(b"task_domain", b'{"auto_retire": false}')), 2)
        self.assertEqual(int(self.lib.prospecta_retire_block_code(b"task_domain", b"{}")), 0)

    def test_source_contract_c23_parity(self) -> None:
        self.assertEqual(int(self.lib.prospecta_source_clamp_concurrency(0)), 1)
        self.assertEqual(int(self.lib.prospecta_source_clamp_concurrency(100)), 32)
        self.assertEqual(int(self.lib.prospecta_source_is_valid_ident(b"host_app")), 1)
        self.assertEqual(int(self.lib.prospecta_source_is_valid_ident(b"1bad")), 0)
        self.assertEqual(int(self.lib.prospecta_source_is_valid_bank_id(b"bank-01")), 1)
        self.assertEqual(int(self.lib.prospecta_source_is_valid_bank_id(b"")), 0)

        vc_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_source_validate_config,
            {"schema": "host_app", "views": ["records"]},
        )
        self.assertTrue(vc_resp["ok"])

        env_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_source_config_from_env,
            {"schema": "  host_app  ", "views": [" records ", ""]},
        )
        self.assertTrue(env_resp["ok"])
        self.assertEqual(env_resp["config"]["schema"], "host_app")
        self.assertEqual(env_resp["config"]["views"], ["records"])

        rid_resp = json.loads(_call_c23_str(self.lib, self.lib.prospecta_source_document_record_id, "alpha", "Spec"))
        self.assertEqual(rid_resp["record_id"], source.document_record_id("alpha", "Spec"))

        meta_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_source_ref_metadata,
            {
                "kind": "note",
                "record_id": "r-1",
                "revision": "rev-1",
                "person": "Alice",
                "project": "",
                "audience_key": "team",
                "created_date": "2026-04-15",
            },
        )
        self.assertTrue(meta_resp["ok"])
        self.assertEqual(
            meta_resp["metadata"],
            source.ref_metadata(
                {
                    "kind": "note",
                    "record_id": "r-1",
                    "revision": "rev-1",
                    "person": "Alice",
                    "project": "",
                    "audience_key": "team",
                    "created_date": datetime.date(2026, 4, 15),
                }
            ),
        )

        cov_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_source_tally_coverage,
            {
                "kind": "note",
                "project": "proj-a",
                "host_entries": [
                    {
                        "kind": "note",
                        "project": "proj-a",
                        "record_id": "r1",
                        "revision": "v1",
                        "deleted": False,
                        "have_rev": "v1",
                    }
                ],
                "unmatched_derived": [],
            },
        )
        self.assertTrue(cov_resp["ok"])
        self.assertEqual(cov_resp["coverage"]["live"], 1)
        self.assertEqual(cov_resp["coverage"]["indexed"], 1)

    def test_stages_c23_parity(self) -> None:
        cfg = {"depth": "deep", "rerank": {"enabled": True, "stage": "cross_encoder", "top_n": 10, "min_score": 0.15}}
        stages.validate_recall_config(cfg)
        v_resp = _call_c23_json(self.lib, self.lib.prospecta_stages_validate_recall_config, {"config": cfg})
        self.assertTrue(v_resp["ok"])
        self.assertTrue(v_resp["valid"])

        texts = ["alpha beta gamma", "alpha beta gamma", "harbour lantern tide"]
        py_surv, py_coll = stages.deduplicate_near_copies(texts, [0, 1, 2], threshold=0.88)
        d_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_stages_deduplicate_near_copies,
            {"texts": texts, "order": [0, 1, 2], "threshold": _rat(88, 100)},
        )
        self.assertTrue(d_resp["ok"])
        self.assertEqual(d_resp["survivors"], py_surv)
        self.assertEqual({int(k): v for k, v in d_resp["collapsed"].items()}, py_coll)


if __name__ == "__main__":
    unittest.main()
