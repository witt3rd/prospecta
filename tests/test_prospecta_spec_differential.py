"""Differential conformance gate between Lean 4.35 `prospecta-check` and Python.

Builds `prospecta-check` via `lake build prospecta-check` in `spec/` when `lake` is available,
and compares Lean specification outputs against the Python reference implementations:
  1. `prospecta._scorecut`: `rel_cut`, `split_batches`, `pool_min_rel`
  2. `prospecta.bank_defaults`: `validate_profile_config`, `effective_profile_config`
  3. `prospecta.dream`: `plan_dream` (windowing + per-note retire/promote proposals) and `_apply_proposals`
  4. `prospecta.dream` (`DreamCluster`): `cluster_near_duplicates` (guardrails, cosine/Jaccard, canonical ranking)
  5. `prospecta.docs_store` (`DocsStore`): `compute_reverse_delta`, `apply_reverse_delta`, `doc_put`, `doc_get`
  6. `prospecta.channels.fusion` (`Fusion`): `fuse` (weighted RRF, best-rank dedup, zero-weight exclusion, tie-breaking, pool cap)
  7. `prospecta.cited` (`Cited`): `match_kind`, `supporting_snippet`, `build_citations`, `render_answer`
  8. `prospecta.evaluation` (`Eval`): `score_ranking`, `abstention_counts`, `verdict`
  9. `prospecta.stages` (`Stages`): `validate_recall_config`, `deduplicate_near_copies`, `rerank_cut`, `is_date_only`, `run_reranker`
 10. `prospecta._expand` (`Expand`): `clean_window`, `guard_terms`, `normalize_decision`, `merge_records`
 11. `prospecta._chunker` & `prospecta.channels.registry` (`ChunkerRegistry`): `chunk_paragraphs`, `validate_channel_config`, `effective_channel_config`, `ignored_channels`, `build_channels`
 12. `prospecta._filters`, `prospecta._retain`, `prospecta._ignore`, `prospecta.docs_reindex` (`FiltersIgnore`): `filter_fields`, `_doc_metadata`, `_body_and_offset`, `should_ignore`, `resolve_reindex_mode`
 13. `prospecta.source`, `prospecta.db.queries`, `prospecta._embed_migrate` (`SourceContract`): `default_concurrency`, `SourceConfig.from_env`, `_IDENT`/`validate_bank_id`, `document_record_id`, `ref_metadata`, `SourceIndexer.coverage`, `retrying_embed`/`_embed_all`/migration grouping

Uses `unittest` (and is pytest-compatible). Invented examples only.
"""
from __future__ import annotations

import ctypes
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
import types
import unittest
import uuid
from fractions import Fraction
from pathlib import Path
from typing import Any


def _ensure_dream_importable() -> None:
    """Allow importing `prospecta.dream` in minimal environments without `psycopg`/`pgvector`/`yaml`."""
    try:
        import prospecta.dream  # noqa: F401
        return
    except ModuleNotFoundError:
        pass

    if "psycopg" not in sys.modules:
        psycopg_stub = types.ModuleType("psycopg")
        psycopg_stub.connect = lambda *a, **kw: None
        psycopg_stub.Connection = object
        psycopg_stub.Cursor = object
        sys.modules["psycopg"] = psycopg_stub
    if "psycopg_pool" not in sys.modules:
        pool_stub = types.ModuleType("psycopg_pool")
        pool_stub.ConnectionPool = object
        sys.modules["psycopg_pool"] = pool_stub
    if "pgvector" not in sys.modules:
        pgv_stub = types.ModuleType("pgvector")
        pgv_psycopg = types.ModuleType("pgvector.psycopg")
        pgv_psycopg.register_vector = lambda *a, **kw: None
        pgv_stub.psycopg = pgv_psycopg
        sys.modules["pgvector"] = pgv_stub
        sys.modules["pgvector.psycopg"] = pgv_psycopg
    if "yaml" not in sys.modules:
        yaml_stub = types.ModuleType("yaml")
        yaml_stub.safe_load = lambda s: {}
        sys.modules["yaml"] = yaml_stub
    if "jinja2" not in sys.modules:
        jinja2_stub = types.ModuleType("jinja2")
        jinja2_stub.Environment = lambda *a, **kw: None
        jinja2_stub.FileSystemLoader = lambda *a, **kw: None
        jinja2_stub.StrictUndefined = object
        sys.modules["jinja2"] = jinja2_stub


_ensure_dream_importable()

import tempfile  # noqa: E402
from unittest import mock  # noqa: E402

from prospecta import (  # noqa: E402
    _chunker,
    _core_ffi,
    _embed_migrate,
    _expand,
    _filters,
    _ignore,
    _retain,
    _scorecut,
    bank_defaults,
    cited,
    docs_reindex,
    evaluation,
    source,
    stages,
)
from prospecta._parser import parse_frontmatter  # noqa: E402
from prospecta.db.queries import (  # noqa: E402
    REVIEW_HARMFUL_MIN,
    REVIEW_RECALLED_WITHOUT_USE_MIN,
    validate_bank_id,
)
from prospecta._types import GateDecision, RecalledMemory, SearchSpec  # noqa: E402
from prospecta.channels import registry as channel_registry  # noqa: E402
from prospecta.channels.base import Candidate  # noqa: E402
from prospecta.channels.fusion import FusedDoc, fuse  # noqa: E402
from prospecta.docs_store import (  # noqa: E402
    DocumentNotFoundError,
    RevisionConflictError,
    apply_reverse_delta,
    compute_reverse_delta,
    doc_get,
    doc_put,
    sha256_text,
)
from prospecta.dream import (  # noqa: E402
    DEFAULT_PROMOTE_USED_MIN,
    DreamProposal,
    NoteSnapshot,
    _apply_proposals,
    cluster_near_duplicates,
    plan_dream,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
SPEC_DIR = REPO_ROOT / "spec"
CHECK_BIN = SPEC_DIR / ".lake" / "build" / "bin" / "prospecta-check"

_BUILT_BIN: Path | None = None


def _resolve_lake_cmd() -> tuple[list[str], str | None] | None:
    lake = shutil.which("lake")
    if lake is not None:
        lake_path = Path(lake)
        if "shims" not in lake_path.parts and lake_path.resolve().name != "mise":
            return [lake], str(lake_path.parent)

    for base in (
        Path.home() / ".local" / "share" / "mise" / "installs" / "github-leanprover-lean4",
        Path("/home/dt/.local/share/mise/installs/github-leanprover-lean4"),
    ):
        candidate = base / "4.36.0" / "bin" / "lake"
        if candidate.is_file():
            return [str(candidate)], str(candidate.parent)

    if lake is not None and shutil.which("mise") is not None:
        return ["mise", "x", "github:leanprover/lean4@4.36.0", "--", "lake"], None

    return None


def _get_check_bin() -> Path:
    global _BUILT_BIN
    if _BUILT_BIN is not None and _BUILT_BIN.is_file():
        return _BUILT_BIN

    resolved = _resolve_lake_cmd()
    if resolved is not None:
        cmd_prefix, lake_dir = resolved
        env = os.environ.copy()
        if lake_dir is not None:
            env["PATH"] = f"{lake_dir}:{env.get('PATH', '')}"
        proc = subprocess.run(
            [*cmd_prefix, "build", "prospecta-check"],
            cwd=SPEC_DIR,
            env=env,
            capture_output=True,
            text=True,
        )
        if proc.returncode != 0:
            raise AssertionError(
                f"lake build prospecta-check failed (exit {proc.returncode}):\n"
                f"stdout:\n{proc.stdout}\nstderr:\n{proc.stderr}"
            )
    if CHECK_BIN.is_file():
        _BUILT_BIN = CHECK_BIN
        return _BUILT_BIN
    raise unittest.SkipTest("prospecta-check binary and lake executable not available")


def _run_lean(payload: dict[str, Any]) -> dict[str, Any]:
    bin_path = _get_check_bin()
    proc = subprocess.run(
        [str(bin_path)],
        input=json.dumps(payload),
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        raise AssertionError(
            f"prospecta-check failed (exit {proc.returncode}) for {payload!r}:\n"
            f"stdout={proc.stdout!r}\nstderr={proc.stderr!r}"
        )
    resp = json.loads(proc.stdout)
    if resp.get("status") != "ok":
        raise AssertionError(f"prospecta-check error response: {resp!r}")
    return resp


def _rat(num: int, den: int = 1) -> dict[str, int]:
    return {"num": num, "den": den}


class _FakeConn:
    """Minimal stub connection for `_apply_proposals` differential checks."""

    class _FakeCursor:
        def __init__(self):
            self._one = None

        def __enter__(self):
            return self

        def __exit__(self, *exc):
            return False

        def execute(self, sql, params=None):
            s = " ".join(sql.split()).lower()
            if "insert into recall_feedback" in s:
                self._one = (1, datetime.datetime(2026, 4, 1, tzinfo=datetime.timezone.utc))
            else:
                self._one = ("doc", 1, 1, 1, 0, 0, "superseded", None)

        def fetchone(self):
            return self._one

    def cursor(self):
        return self._FakeCursor()


class _FakeDocStoreConn:
    """Minimal in-memory fake DB for `doc_put` / `doc_get` differential checks."""

    class _Cursor:
        def __init__(self, state: dict[str, Any]):
            self._state = state
            self._one = None
            self._all: list[Any] = []

        def __enter__(self):
            return self

        def __exit__(self, *exc):
            return False

        def execute(self, sql, params=None):
            s = " ".join(sql.split()).lower()
            self._one = None
            self._all = []

            if "pg_advisory_xact_lock" in s:
                return

            if "from doc_heads h join documents d on d.id = h.document_id" in s:
                key = (params["bank_id"], params["source"])
                head = self._state["doc_heads"].get(key)
                if head is None:
                    self._one = None
                    return
                doc = self._state["documents"][head["document_id"]]
                if "h.created_at, h.updated_at" in s:
                    self._one = (
                        head["document_id"],
                        head["head_rev"],
                        head["content_hash"],
                        head["size_bytes"],
                        head["metadata"],
                        head["tags"],
                        head["created_at"],
                        head["updated_at"],
                        doc["original_text"],
                        doc["versioned"],
                    )
                else:
                    self._one = (
                        head["document_id"],
                        head["head_rev"],
                        head["content_hash"],
                        head["metadata"],
                        head["tags"],
                        doc["original_text"],
                    )
                return

            if s.startswith("insert into documents"):
                doc_id = str(uuid.uuid4())
                now = datetime.datetime(2026, 4, 1, 12, 0, 0, tzinfo=datetime.timezone.utc)
                self._state["documents"][doc_id] = {
                    "id": doc_id,
                    "bank_id": params["bank_id"],
                    "source": params["source"],
                    "original_text": params["original_text"],
                    "content_hash": params["content_hash"],
                    "tags": list(params["tags"]),
                    "document_metadata": json.loads(params["metadata"]),
                    "versioned": True,
                    "created_at": now,
                    "updated_at": now,
                }
                self._one = (doc_id,)
                return

            if s.startswith("insert into doc_heads"):
                now = datetime.datetime(2026, 4, 1, 12, 0, 0, tzinfo=datetime.timezone.utc)
                key = (params["bank_id"], params["source"])
                self._state["doc_heads"][key] = {
                    "bank_id": params["bank_id"],
                    "source": params["source"],
                    "document_id": params["doc_id"],
                    "head_rev": 1,
                    "content_hash": params["content_hash"],
                    "size_bytes": params["size_bytes"],
                    "metadata": json.loads(params["metadata"]),
                    "tags": list(params["tags"]),
                    "created_at": now,
                    "updated_at": now,
                }
                return

            if s.startswith("insert into document_revisions"):
                rev = params.get("rev", 1)
                now = datetime.datetime(2026, 4, 1, 12, 0, rev, tzinfo=datetime.timezone.utc)
                key = (params["bank_id"], params["source"], rev)
                self._state["document_revisions"][key] = {
                    "bank_id": params["bank_id"],
                    "source": params["source"],
                    "rev": rev,
                    "document_id": params["doc_id"],
                    "content_sha256": params["content_sha256"],
                    "size_bytes": params["size_bytes"],
                    "reverse_delta": params.get("reverse_delta", ""),
                    "author": params["author"],
                    "message": params["message"],
                    "metadata": json.loads(params["metadata"]),
                    "created_at": now,
                }
                return

            if s.startswith("update document_revisions set reverse_delta"):
                key = (params["bank_id"], params["source"], params["prev_rev"])
                self._state["document_revisions"][key]["reverse_delta"] = params["reverse_delta"]
                return

            if s.startswith("update documents set original_text"):
                doc = self._state["documents"][params["doc_id"]]
                doc["original_text"] = params["original_text"]
                doc["content_hash"] = params["content_hash"]
                doc["tags"] = list(params["tags"])
                doc["document_metadata"] = json.loads(params["metadata"])
                return

            if s.startswith("update doc_heads set head_rev"):
                key = (params["bank_id"], params["source"])
                head = self._state["doc_heads"][key]
                head["head_rev"] = params["head_rev"]
                head["content_hash"] = params["content_hash"]
                head["size_bytes"] = params["size_bytes"]
                head["metadata"] = json.loads(params["metadata"])
                head["tags"] = list(params["tags"])
                return

            if "from document_revisions" in s and "rev >= %(target_rev)s" in s:
                rows = [
                    r
                    for r in self._state["document_revisions"].values()
                    if r["bank_id"] == params["bank_id"]
                    and r["source"] == params["source"]
                    and params["target_rev"] <= r["rev"] < params["head_rev"]
                ]
                rows.sort(key=lambda r: r["rev"], reverse=True)
                self._all = [
                    (
                        r["rev"],
                        r["content_sha256"],
                        r["size_bytes"],
                        r["reverse_delta"],
                        r["metadata"],
                        r["created_at"],
                    )
                    for r in rows
                ]
                return

            raise AssertionError(f"Unhandled SQL in fake cursor: {sql}")

        def fetchone(self):
            return self._one

        def fetchall(self):
            return self._all

    def __init__(self):
        self.state: dict[str, Any] = {
            "documents": {},
            "doc_heads": {},
            "document_revisions": {},
        }

    def cursor(self):
        return self._Cursor(self.state)


class TestScorecutDifferential(unittest.TestCase):
    def test_rel_cut_conformance(self) -> None:
        cases: list[tuple[tuple[int, int], list[tuple[str, tuple[int, int]]]]] = [
            ((15, 100), []),
            ((15, 100), [("a", (10, 1)), ("b", (2, 1)), ("c", (1, 1))]),
            ((1, 2), [("n1", (10, 1)), ("n2", (9, 1)), ("n3", (5, 1)), ("n4", (4, 1)), ("n5", (3, 1))]),
            ((15, 100), [("z1", (0, 1)), ("z2", (0, 1))]),
            ((0, 1), [("x", (10, 1)), ("y", (1, 1))]),
            ((15, 100), [("neg1", (-2, 1)), ("neg2", (-1, 1))]),
            # Exact boundary: 15/100 * 20 = 3 exactly
            ((15, 100), [("best", (20, 1)), ("exact", (3, 1)), ("below", (299, 100))]),
        ]
        for rel_pair, items in cases:
            rel_frac = Fraction(*rel_pair)
            py_items = [(item_id, Fraction(*score_pair)) for item_id, score_pair in items]
            py_kept = [item_id for item_id, _ in _scorecut.rel_cut(py_items, lambda x: float(x[1]), float(rel_frac))]

            lean_resp = _run_lean(
                {
                    "op": "rel_cut",
                    "rel": _rat(*rel_pair),
                    "items": [{"id": item_id, "score": _rat(*score_pair)} for item_id, score_pair in items],
                }
            )
            self.assertEqual(lean_resp["kept_ids"], py_kept, f"mismatch for rel={rel_pair}, items={items}")

    def test_split_batches_conformance(self) -> None:
        cases: list[tuple[int, list[tuple[str, int]]]] = [
            (250, []),
            (250, [("a", 400), ("b", 400), ("c", 4000), ("d", 40)]),
            (10, [("x1", 0), ("x2", 3), ("x3", 4), ("x4", 40), ("x5", 8)]),
            (50, [("lone", 1000), ("tail1", 10), ("tail2", 10)]),
        ]
        for budget, items in cases:
            py_items = [(item_id, "x" * length) for item_id, length in items]
            py_batches = [
                [item_id for item_id, _ in batch]
                for batch in _scorecut.split_batches(py_items, lambda x: x[1], budget_tokens=budget)
            ]
            lean_resp = _run_lean(
                {
                    "op": "split_batches",
                    "budget_tokens": budget,
                    "items": [{"id": item_id, "char_len": length} for item_id, length in items],
                }
            )
            self.assertEqual(lean_resp["batches"], py_batches, f"mismatch for budget={budget}, items={items}")

    def test_pool_min_rel_conformance(self) -> None:
        cases: list[tuple[str | None, dict[str, Any] | None, tuple[int, int] | None]] = [
            (None, None, None),
            ("standard", None, None),
            ("deep", None, None),
            ("deep", {"depth": "standard", "rerank": {"min_rel_score": 0.25}}, None),
            (None, {"depth": "deep"}, None),
            (None, {"depth": "deep", "rerank": {"min_rel_score": 0.25}}, (25, 100)),
        ]
        for depth, recall_cfg, explicit_rat in cases:
            py_val = _scorecut.pool_min_rel(depth, recall_cfg)
            cfg_depth = (recall_cfg or {}).get("depth")
            lean_resp = _run_lean(
                {
                    "op": "pool_min_rel",
                    "depth": depth,
                    "cfg_explicit": _rat(*explicit_rat) if explicit_rat is not None else None,
                    "cfg_depth": cfg_depth,
                }
            )
            r = lean_resp["pool_min_rel"]
            lean_val = r["num"] / r["den"]
            self.assertAlmostEqual(lean_val, py_val, places=12)


class TestProfilePolicyDifferential(unittest.TestCase):
    def test_validate_profile_config_conformance(self) -> None:
        cases: list[tuple[Any, str | None]] = [
            ({}, None),
            ({}, "task_domain"),
            ({"recall_allowed": True, "auto_retire": False}, "task_domain"),
            ({"promote_to": "harbour-notes", "retention_days": 30, "window": 7}, "staging"),
            ({"auto_retire": False, "window": 14}, "lived_experience"),
            ({"auto_retire": True}, "lived_experience"),
            ({"unknown_flag": True}, "task_domain"),
            ({"recall_allowed": "yes"}, "task_domain"),
            ({"auto_retire": 1}, "task_domain"),
            ({"promote_to": ""}, "staging"),
            ({"promote_to": "   "}, "staging"),
            ({"retention_days": 0}, "task_domain"),
            ({"retention_days": -5}, "task_domain"),
            ({"retention_days": True}, "task_domain"),
            ({"window": 0}, "task_domain"),
            ({"window": False}, "task_domain"),
            (["not", "a", "dict"], "task_domain"),
        ]
        for cfg, profile in cases:
            py_ok = True
            py_res: dict[str, Any] | None = None
            try:
                py_res = bank_defaults.validate_profile_config(cfg, profile=profile)
            except ValueError:
                py_ok = False

            lean_resp = _run_lean(
                {
                    "op": "validate_profile_config",
                    "profile": profile,
                    "config": cfg,
                }
            )
            self.assertEqual(lean_resp["valid"], py_ok, f"validity mismatch for cfg={cfg!r}, profile={profile!r}")
            if py_ok:
                self.assertEqual(lean_resp["config"], py_res)

    def test_effective_profile_config_conformance(self) -> None:
        cases: list[tuple[str, dict[str, Any] | None]] = [
            ("task_domain", None),
            ("task_domain", {"auto_retire": False, "window": 14}),
            ("lived_experience", None),
            ("lived_experience", {"auto_retire": True, "window": 7, "retention_days": 30}),
            ("staging", {"promote_to": "harbour-notes", "recall_allowed": True}),
        ]
        for profile, stored in cases:
            py_eff = bank_defaults.effective_profile_config(profile, stored)
            lean_resp = _run_lean(
                {
                    "op": "effective_profile_config",
                    "profile": profile,
                    "stored": stored,
                }
            )
            self.assertEqual(lean_resp["effective"], py_eff)


class TestDreamDifferential(unittest.TestCase):
    def test_plan_note_proposals_and_windowing_conformance(self) -> None:
        as_of = datetime.date(2026, 4, 15)
        epoch = datetime.date(2026, 1, 1)

        def note_spec(
            doc_id: str,
            source: str,
            *,
            recalled: int = 0,
            used: int = 0,
            harmful: int = 0,
            verification_status: str = "unverified",
            day_offset: int | None = None,
        ) -> tuple[NoteSnapshot, dict[str, Any]]:
            created_on = (epoch + datetime.timedelta(days=day_offset)) if day_offset is not None else None
            snap = NoteSnapshot(
                bank_id="bank-spec",
                document_id=doc_id,
                source=source,
                content=f"Synthetic note {doc_id}",
                recalled=recalled,
                used=used,
                harmful=harmful,
                verification_status=verification_status,
                created_on=created_on,
            )
            lean_note = {
                "document_id": doc_id,
                "source": source,
                "considered": 0,
                "recalled": recalled,
                "used": used,
                "harmful": harmful,
                "verification_status": verification_status,
                "created_on_days": day_offset,
            }
            return snap, lean_note

        as_of_days = (as_of - epoch).days
        raw_notes = [
            note_spec("doc-harmful", "s1", harmful=1, verification_status="harmful", day_offset=as_of_days - 2),
            note_spec("doc-stale", "s2", recalled=4, used=0, verification_status="unverified", day_offset=as_of_days - 5),
            note_spec("doc-old", "s3", recalled=0, used=1, verification_status="verified", day_offset=as_of_days - 40),
            note_spec("doc-undated", "s4", harmful=1, verification_status="harmful", day_offset=None),
            note_spec("doc-future", "s5", harmful=1, verification_status="harmful", day_offset=as_of_days + 1),
        ]
        py_notes = [n for n, _ in raw_notes]
        lean_notes = [ln for _, ln in raw_notes]

        scenarios: list[tuple[str, dict[str, Any], str | None, bool]] = [
            ("task_domain", {"window": 7, "retention_days": 30}, None, True),
            ("task_domain", {"auto_retire": False, "retention_days": 10}, None, False),
            ("lived_experience", {"auto_retire": True, "retention_days": 5}, None, False),
            ("staging", {"window": 10}, "harbour-notes", False),
            ("staging", {}, None, True),
        ]

        for profile, profile_config, target_bank_id, dry_run in scenarios:
            _, py_props = plan_dream(
                py_notes,
                bank_id="bank-spec",
                profile=profile,
                profile_config=profile_config,
                target_bank_id=target_bank_id,
                dry_run=dry_run,
                as_of_date=as_of,
            )
            lean_resp = _run_lean(
                {
                    "op": "plan_note_proposals",
                    "bank_id": "bank-spec",
                    "profile": profile,
                    "stored": profile_config,
                    "target_bank_id": target_bank_id,
                    "dry_run": dry_run,
                    "promote_used_min": 1,
                    "as_of": as_of_days,
                    "notes": lean_notes,
                }
            )
            lean_props = lean_resp["proposals"]
            self.assertEqual(len(lean_props), len(py_props), f"count mismatch for {profile}, {profile_config}")
            for lp, pp in zip(lean_props, py_props):
                self.assertEqual(lp["kind"], pp.kind)
                self.assertEqual(lp["bank_id"], pp.bank_id)
                self.assertEqual(lp["target_bank_id"], pp.target_bank_id)
                self.assertEqual(lp["dry_run"], pp.dry_run)
                self.assertEqual(lp["applied"], pp.applied)
                self.assertEqual(lp["auto_apply_allowed"], pp.auto_apply_allowed)
                self.assertEqual(lp["blocked_reason"], pp.blocked_reason)
                if pp.kind == "retire":
                    self.assertEqual(lp["retire_reason"], pp.reason)
                elif pp.kind == "promote_from_staging":
                    self.assertEqual(lp["promote_reason"], pp.reason)

    def test_apply_proposals_belt_and_suspenders_conformance(self) -> None:
        note = NoteSnapshot(
            bank_id="diary-bank",
            document_id="doc-forged",
            source="s-diary",
            content="Synthetic note",
            harmful=2,
            verification_status="harmful",
        )
        for profile, stored, dry_run in [
            ("lived_experience", {"auto_retire": True}, False),
            ("task_domain", {"auto_retire": False}, False),
            ("task_domain", {}, False),
            ("task_domain", {}, True),
        ]:
            py_prop = DreamProposal(
                proposal_id="forged-1",
                kind="retire",
                bank_id="diary-bank",
                target_bank_id=None,
                action="retire_note",
                reason="harmful_feedback",
                dry_run=dry_run,
                applied=False,
                auto_apply_allowed=True,
                blocked_reason=None,
                evidence={},
                provenance={"source_document_ids": [note.document_id]},
            )
            if not dry_run:
                _apply_proposals(
                    _FakeConn(),
                    bank_id="diary-bank",
                    profile=profile,
                    profile_config=stored,
                    proposals=[py_prop],
                    notes_by_id={note.document_id: note},
                )

            lean_resp = _run_lean(
                {
                    "op": "apply_proposals",
                    "dry_run": dry_run,
                    "profile": profile,
                    "stored": stored,
                    "proposals": [
                        {
                            "kind": "retire",
                            "bank_id": "diary-bank",
                            "target_bank_id": None,
                            "dry_run": dry_run,
                            "applied": False,
                            "auto_apply_allowed": True,
                            "blocked_reason": None,
                            "retire_reason": "harmful_feedback",
                            "promote_reason": None,
                        }
                    ],
                }
            )
            lp = lean_resp["proposals"][0]
            self.assertEqual(lp["applied"], py_prop.applied)
            self.assertEqual(lp["auto_apply_allowed"], py_prop.auto_apply_allowed)
            self.assertEqual(lp["blocked_reason"], py_prop.blocked_reason)


class TestDreamClusterDifferential(unittest.TestCase):
    def test_cluster_near_duplicates_conformance(self) -> None:
        def mk_note(
            doc_id: str,
            source: str,
            *,
            embedding: list[int] | None = None,
            tokens: list[str] = (),
            considered: int = 0,
            recalled: int = 0,
            used: int = 0,
            harmful: int = 0,
            verification_status: str = "unverified",
        ) -> tuple[NoteSnapshot, dict[str, Any]]:
            snap = NoteSnapshot(
                bank_id="bank-cluster",
                document_id=doc_id,
                source=source,
                content=f"Synthetic cluster note {doc_id}",
                embedding=[float(x) for x in embedding] if embedding is not None else None,
                exact_tokens=frozenset(tokens),
                considered=considered,
                recalled=recalled,
                used=used,
                harmful=harmful,
                verification_status=verification_status,
            )
            lean_note = {
                "document_id": doc_id,
                "source": source,
                "considered": considered,
                "recalled": recalled,
                "used": used,
                "harmful": harmful,
                "verification_status": verification_status,
                "embedding": embedding,
                "exact_tokens": list(tokens),
            }
            return snap, lean_note

        # Transitive bridge via cosine + Jaccard, plus superseded & harmful guardrails and singleton
        raw_notes = [
            mk_note(
                "d-unv-high",
                "s2",
                embedding=[10, 0],
                tokens=["alpha", "beta", "gamma", "delta"],
                used=8,
                recalled=10,
                verification_status="unverified",
            ),
            mk_note(
                "d-ver-low",
                "s3",
                embedding=[9, 1],  # cos = 9/sqrt(82) ~ 0.994 >= 0.90
                tokens=["alpha", "beta", "epsilon", "zeta"],
                used=1,
                recalled=2,
                verification_status="verified",
            ),
            mk_note(
                "d-tsv-bridge",
                "s1",
                embedding=[0, 10],  # orthogonal to d-ver-low, but shares 9/10 tokens with d-tsv-mate
                tokens=["t1", "t2", "t3", "t4", "t5", "t6", "t7", "t8", "t9"],
                used=3,
                verification_status="unverified",
            ),
            mk_note(
                "d-tsv-mate",
                "s4",
                embedding=None,
                tokens=["t1", "t2", "t3", "t4", "t5", "t6", "t7", "t8", "t9", "t10"],  # 9/10 = 0.90 >= 0.85
                used=5,
                verification_status="unverified",
            ),
            mk_note(
                "d-superseded",
                "s0",
                embedding=[10, 0],
                tokens=["alpha", "beta", "gamma", "delta"],
                used=99,
                verification_status="superseded",
            ),
            mk_note(
                "d-harmful",
                "s0b",
                embedding=[10, 0],
                tokens=["alpha", "beta", "gamma", "delta"],
                harmful=2,
                verification_status="harmful",
            ),
            mk_note(
                "d-singleton",
                "s9",
                embedding=[1, 10],
                tokens=["omega", "psi"],
                used=4,
            ),
        ]
        py_notes = [n for n, _ in raw_notes]
        lean_notes = [ln for _, ln in raw_notes]

        for include_superseded, include_harmful in [
            (False, True),
            (False, False),
            (True, True),
            (True, False),
        ]:
            py_clusters = cluster_near_duplicates(
                py_notes,
                include_superseded=include_superseded,
                include_harmful=include_harmful,
            )
            lean_resp = _run_lean(
                {
                    "op": "cluster_near_duplicates",
                    "include_superseded": include_superseded,
                    "include_harmful": include_harmful,
                    "notes": lean_notes,
                }
            )
            lean_clusters = lean_resp["clusters"]
            self.assertEqual(
                len(lean_clusters),
                len(py_clusters),
                f"cluster count mismatch for include_superseded={include_superseded}, include_harmful={include_harmful}",
            )
            for lc, pc in zip(lean_clusters, py_clusters):
                self.assertEqual(lc["canonical_id"], pc.canonical.document_id)
                self.assertEqual(lc["duplicate_ids"], [d.document_id for d in pc.duplicates])
                self.assertEqual(lc["note_ids"], [n.document_id for n in pc.notes])
                self.assertEqual(lc["match_signals"], list(pc.match_signals))


class TestDocsStoreDifferential(unittest.TestCase):
    def test_reverse_delta_roundtrip_conformance(self) -> None:
        cases: list[tuple[str, str]] = [
            ("", ""),
            ("", "hello\nworld\n"),
            ("hello\nworld\n", ""),
            ("line 1\nline 2\nline 3\n", "line 1\nline TWO\nline 3\n"),
            ("no trailing newline", "no trailing newline\nadded line"),
            ("alpha\nbeta\ngamma", "alpha\ndelta\nepsilon\ngamma\nzeta"),
            ("only\nidentical\nlines", "only\nidentical\nlines"),
        ]
        for old_text, new_text in cases:
            py_delta_json = compute_reverse_delta(new_text, old_text)
            py_reconstructed = apply_reverse_delta(new_text, py_delta_json)
            self.assertEqual(py_reconstructed, old_text)

            lean_resp = _run_lean(
                {
                    "op": "doc_reverse_delta",
                    "new_text": new_text,
                    "old_text": old_text,
                }
            )
            self.assertEqual(lean_resp["reconstructed"], py_reconstructed)

            # Cross-check: Lean applies Python's delta and Python applies Lean's delta
            py_delta_obj = json.loads(py_delta_json)
            lean_from_py = _run_lean(
                {
                    "op": "doc_apply_reverse_delta",
                    "current_text": new_text,
                    "delta": py_delta_obj,
                }
            )
            self.assertEqual(lean_from_py["reconstructed"], old_text)

            py_from_lean = apply_reverse_delta(new_text, json.dumps(lean_resp["delta"]))
            self.assertEqual(py_from_lean, old_text)

    def test_doc_put_and_doc_get_cas_conformance(self) -> None:
        conn = _FakeDocStoreConn()
        lean_state: dict[str, Any] | None = None

        def step_put(
            content: str,
            *,
            expected_rev: int | None = None,
            metadata: dict[str, Any] | None = None,
            tags: list[str] | None = None,
        ) -> None:
            nonlocal lean_state
            meta_dict = dict(metadata or {})
            tags_list = list(tags or [])
            payload = {
                "content_hash": sha256_text(content),
                "metadata_key": json.dumps(meta_dict, sort_keys=True),
                "tags_key": tags_list,
            }
            py_err: int | None = None
            py_res = None
            try:
                py_res = doc_put(
                    conn,
                    bank_id="ctx-spec",
                    source="notes/guide.md",
                    content=content,
                    expected_rev=expected_rev,
                    metadata=meta_dict,
                    tags=tags_list,
                )
            except RevisionConflictError as exc:
                py_err = exc.actual_rev

            lean_resp = _run_lean(
                {
                    "op": "doc_put",
                    "state": lean_state,
                    "content": content,
                    "payload": payload,
                    "expected_rev": expected_rev,
                    "valid_source": True,
                }
            )
            if py_err is not None:
                self.assertFalse(lean_resp["ok"])
                self.assertEqual(lean_resp["error"]["kind"], "revision_conflict")
                self.assertEqual(lean_resp["error"]["actual_rev"], py_err)
            else:
                assert py_res is not None
                self.assertTrue(lean_resp["ok"])
                self.assertEqual(lean_resp["rev"], py_res.rev)
                self.assertEqual(lean_resp["put_status"], py_res.status)
                lean_state = lean_resp["state"]

        def step_get(rev: int | None = None) -> None:
            py_not_found = False
            py_rec = None
            try:
                py_rec = doc_get(conn, bank_id="ctx-spec", source="notes/guide.md", rev=rev)
            except (DocumentNotFoundError, ValueError):
                py_not_found = True

            lean_resp = _run_lean(
                {
                    "op": "doc_get",
                    "state": lean_state or {"head_rev": 0, "revisions": []},
                    "rev": rev,
                }
            )
            if py_not_found:
                self.assertFalse(lean_resp["ok"])
                self.assertEqual(lean_resp["error"]["kind"], "document_not_found")
            else:
                assert py_rec is not None
                self.assertTrue(lean_resp["ok"])
                self.assertEqual(lean_resp["rev"], py_rec.rev)
                self.assertEqual(lean_resp["content"], py_rec.content)

        # Absent doc: get fails, CAS expected_rev=1 fails, create with expected_rev=0 succeeds
        step_get(None)
        step_put("v1\nline 2\n", expected_rev=1)
        step_put("v1\nline 2\n", expected_rev=0, metadata={"k": "1"}, tags=["t1"])

        # Idempotent unchanged put
        step_put("v1\nline 2\n", expected_rev=1, metadata={"k": "1"}, tags=["t1"])

        # CAS mismatch on existing rev 1
        step_put("v2\nline 2\n", expected_rev=0)

        # Update to rev 2 and rev 3
        step_put("v2\nline 2 edited\nline 3\n", expected_rev=1, metadata={"k": "2"}, tags=["t1", "t2"])
        step_put("v3\nline 3\n", expected_rev=2, metadata={"k": "3"}, tags=["t2"])

        # Historical reads & OOB rev checks
        step_get(None)
        step_get(3)
        step_get(2)
        step_get(1)
        step_get(0)
        step_get(4)


class TestFusionDifferential(unittest.TestCase):
    def test_fuse_weighted_rrf_conformance(self) -> None:
        def mk_cand(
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

        # Scenario 1: Multi-channel weighted RRF, duplicate within one channel (best rank wins),
        # heaviest-channel evidence selection, and zero/absent-weight exclusion.
        c_d1_a = mk_cand("d1", "s1.md", "alpha", 1, item_id="i1", score_pair=(9, 10), evidence="alpha-1")
        c_d2_a = mk_cand("d2", "s2.md", "alpha", 2, item_id="i2a", score_pair=(8, 10), evidence="alpha-2")
        c_d2_b = mk_cand("d2", "s2.md", "beta", 1, item_id="i2b", score_pair=(7, 10), evidence="beta-1")
        c_d3_a_worse = mk_cand("d3", "s3.md", "alpha", 4, item_id="i3w", score_pair=(4, 10), evidence="alpha-4")
        c_d3_a_best = mk_cand("d3", "s3.md", "alpha", 3, item_id="i3b", score_pair=(5, 10), evidence="alpha-3")
        c_d3_a_later_worse = mk_cand("d3", "s3.md", "alpha", 5, item_id="i3l", score_pair=(3, 10), evidence="alpha-5")
        c_dark = mk_cand("d-dark", "z-dark.md", "dark", 1, item_id="idark", score_pair=(1, 1), evidence="dark-1")
        c_absent = mk_cand("d-abs", "z-abs.md", "absent", 1, item_id="iabs", score_pair=(1, 1), evidence="abs-1")

        # Scenario 2: Exact score tie broken by (source, document_id) independent of channel order.
        c_tie_z = mk_cand("dz", "zeta.md", "alpha", 1, item_id="iz", score_pair=(1, 2), evidence="z")
        c_tie_a = mk_cand("da", "alpha.md", "beta", 1, item_id="ia", score_pair=(1, 2), evidence="a")
        c_tie_same_src_2 = mk_cand("doc-2", "same.md", "alpha", 2, item_id="is2", score_pair=(1, 4))
        c_tie_same_src_1 = mk_cand("doc-1", "same.md", "beta", 2, item_id="is1", score_pair=(1, 4))

        scenarios: list[tuple[dict[str, list[tuple[Candidate, dict[str, Any]]]], dict[str, tuple[int, int]], int, int | None]] = [
            ({}, {"alpha": (1, 1)}, 60, None),
            (
                {
                    "beta": [c_d2_b],
                    "alpha": [c_d1_a, c_d2_a, c_d3_a_worse, c_d3_a_best, c_d3_a_later_worse],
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
                    "alpha": [c_tie_z, c_tie_same_src_2],
                    "beta": [c_tie_a, c_tie_same_src_1],
                },
                {"alpha": (1, 1), "beta": (1, 1)},
                60,
                None,
            ),
            (
                {
                    "beta": [c_tie_a, c_tie_same_src_1],
                    "alpha": [c_tie_z, c_tie_same_src_2],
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
        ]

        for raw_lists, raw_weights, k, pool in scenarios:
            py_lists = {ch: [p for p, _ in cands] for ch, cands in raw_lists.items()}
            py_weights = {ch: num / den for ch, (num, den) in raw_weights.items()}
            py_fused = fuse(py_lists, py_weights, k=k, pool=pool)

            lean_resp = _run_lean(
                {
                    "op": "fuse",
                    "lists": {ch: [lc for _, lc in cands] for ch, cands in raw_lists.items()},
                    "weights": {ch: _rat(*w) for ch, w in raw_weights.items()},
                    "k": k,
                    "pool": pool,
                }
            )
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


class TestCitedDifferential(unittest.TestCase):
    def test_match_kind_conformance(self) -> None:
        for exact in (False, True):
            for lexical in (False, True):
                for semantic in (False, True):
                    for date in (False, True):
                        py_mk = cited.match_kind(
                            exact=exact, lexical=lexical, semantic=semantic, date=date
                        )
                        lean_resp = _run_lean(
                            {
                                "op": "cited_match_kind",
                                "exact": exact,
                                "lexical": lexical,
                                "semantic": semantic,
                                "date": date,
                            }
                        )
                        self.assertEqual(lean_resp["match_kind"], py_mk)

    def test_supporting_snippet_conformance(self) -> None:
        cases: list[tuple[str, str]] = [
            ("Alpha opened the gate. Beta watched the harbour lights! Gamma slept.", "who watched the harbour"),
            ("Alpha opened the gate. Beta watched the harbour lights! Gamma slept.", "nothing in common"),
            ("First sentence here? Second sentence also matches harbour! Third.", "harbour"),
            ("   no punctuation at all   ", "anything"),
            ("   \n\n  ", "claim"),
            ("Short. Another line\nThird line about anchor_token_123.", "anchor_token_123"),
        ]
        for chunk, claim in cases:
            py_snip = cited.supporting_snippet(chunk, claim)
            lean_resp = _run_lean(
                {
                    "op": "cited_supporting_snippet",
                    "chunk": chunk,
                    "claim": claim,
                }
            )
            self.assertEqual(lean_resp["snippet"], py_snip, f"mismatch for chunk={chunk!r}, claim={claim!r}")

    def test_build_citations_and_render_answer_conformance(self) -> None:
        items_data = [
            {
                "source": "harbour.md",
                "created_on": "2026-01-10",
                "original_chunk": "Alpha opened the gate. Beta watched the harbour lights! Gamma slept.",
                "exact_snippet": "<<harbour>> lights",
            },
            {
                "source": "notes.md",
                "created_on": None,
                "original_chunk": "Delta repaired the lantern.\nEpsilon logged the tide.",
                "exact_snippet": None,
            },
        ]
        py_items = [
            RecalledMemory(
                content=d["original_chunk"],
                original_chunk=d["original_chunk"],
                source=d["source"],
                score=1.0,
                scores={"hybrid_chunk": 1.0, "rrf": 1.0},
                metadata={},
                bank_id="bank-cited",
                document_id=f"doc-{idx}",
                created_on=d["created_on"],
                exact_snippet=d["exact_snippet"],
            )
            for idx, d in enumerate(items_data, start=1)
        ]

        answers = [
            "No markers at all.",
            "Beta watched the harbour [1].",
            "Beta watched the lights [1][2]. Again [1, 2]. Out of bounds [0] and [3].\nNew claim about tide [2].",
            "Only unknown [9] and [0].",
            "Malformed [abc] and [1,] then valid [ 2 ].",
        ]
        for answer in answers:
            py_cits = cited.build_citations(answer, py_items)
            lean_cits_resp = _run_lean(
                {
                    "op": "cited_build_citations",
                    "answer": answer,
                    "items": items_data,
                }
            )
            self.assertEqual(lean_cits_resp["citations"], py_cits, f"citations mismatch for {answer!r}")

            py_rendered = cited.render_answer(answer, py_cits)
            lean_render_resp = _run_lean(
                {
                    "op": "cited_render_answer",
                    "answer": answer,
                    "citations": py_cits,
                }
            )
            self.assertEqual(lean_render_resp["rendered"], py_rendered, f"render mismatch for {answer!r}")



class TestEvalDifferential(unittest.TestCase):
    def test_score_ranking_conformance(self) -> None:
        cases: list[tuple[list[str], list[str]]] = [
            ([], ["a.md"]),
            (["a.md"], ["a.md"]),
            (["x.md", "Notes/B.md", "a.md"], ["a", "b.md", "zzz.md"]),
            (["notes\\Alpha.MD", "alpha", "beta.md", "gamma.md"], ["ALPHA.md", "gamma"]),
            (
                [f"n{i}.md" for i in range(1, 13)],
                ["n11.md", "n12"],
            ),
            (
                ["d1.md", "d1.md", "d2.md", "d3.md"],
                ["d2.md", "d3.md"],
            ),
        ]
        for ranked, gold in cases:
            py_sc = evaluation.score_ranking(ranked, gold)
            lean_resp = _run_lean(
                {
                    "op": "eval_score_ranking",
                    "ranked": ranked,
                    "gold": gold,
                }
            )
            self.assertEqual(lean_resp["first_rank"], py_sc["first_rank"], f"first_rank mismatch for {ranked}, {gold}")
            for m in ("hit1", "hit10", "mrr", "cover10"):
                r = lean_resp[m]
                self.assertAlmostEqual(r["num"] / r["den"], py_sc[m], places=12, msg=f"{m} mismatch for {ranked}, {gold}")

    def test_abstention_counts_conformance(self) -> None:
        scenarios: list[list[dict[str, Any]]] = [
            [],
            [{"abstained": True, "has_gold": None}, {"abstained": False, "has_gold": None}],
            [
                {"abstained": True, "has_gold": True},
                {"abstained": True, "has_gold": False},
                {"abstained": False, "has_gold": True},
                {"abstained": True, "has_gold": None},
            ],
            [
                {"abstained": False, "has_gold": True},
                {"abstained": False, "has_gold": False},
            ],
        ]
        for rows in scenarios:
            py_c = evaluation.abstention_counts(rows)
            lean_resp = _run_lean({"op": "eval_abstention_counts", "rows": rows})
            self.assertEqual(lean_resp["abstained"], py_c["abstained"])
            self.assertEqual(lean_resp["false_abstain"], py_c["false_abstain"])
            self.assertEqual(lean_resp["ground_truth"], py_c["ground_truth"])

    def test_ablation_verdict_conformance(self) -> None:
        def mk_summary(
            g_hit1: tuple[int, int],
            g_hit10: tuple[int, int],
            g_mrr: tuple[int, int],
            g_cov: tuple[int, int],
            g_n: int,
            *,
            g2: tuple[tuple[int, int], tuple[int, int], tuple[int, int], tuple[int, int], int] | None = None,
            multi: tuple[int, int] | None = None,
        ) -> tuple[dict[str, Any], dict[str, Any]]:
            py_s: dict[str, Any] = {
                "gold": {
                    "hit1": g_hit1[0] / g_hit1[1],
                    "hit10": g_hit10[0] / g_hit10[1],
                    "mrr": g_mrr[0] / g_mrr[1],
                    "cover10": g_cov[0] / g_cov[1],
                    "n": g_n,
                },
                "gold2": {
                    "hit1": g2[0][0] / g2[0][1] if g2 else 0.0,
                    "hit10": g2[1][0] / g2[1][1] if g2 else 0.0,
                    "mrr": g2[2][0] / g2[2][1] if g2 else 0.0,
                    "cover10": g2[3][0] / g2[3][1] if g2 else 0.0,
                    "n": g2[4] if g2 else 0,
                },
                "multinote_cover10": (multi[0] / multi[1]) if multi is not None else None,
            }
            lean_s: dict[str, Any] = {
                "gold": {
                    "hit1": _rat(*g_hit1),
                    "hit10": _rat(*g_hit10),
                    "mrr": _rat(*g_mrr),
                    "cover10": _rat(*g_cov),
                    "n": g_n,
                },
                "gold2": {
                    "hit1": _rat(*g2[0]) if g2 else _rat(0, 1),
                    "hit10": _rat(*g2[1]) if g2 else _rat(0, 1),
                    "mrr": _rat(*g2[2]) if g2 else _rat(0, 1),
                    "cover10": _rat(*g2[3]) if g2 else _rat(0, 1),
                    "n": g2[4] if g2 else 0,
                },
                "multinote_cover10": _rat(*multi) if multi is not None else None,
            }
            return py_s, lean_s

        full_py, full_lean = mk_summary(
            (8, 10), (9, 10), (85, 100), (9, 10), 10,
            g2=((7, 10), (8, 10), (75, 100), (8, 10), 10),
            multi=(6, 10),
        )
        # Drop in gold.hit1 >= 0.03 -> earns
        var1_py, var1_lean = mk_summary(
            (7, 10), (9, 10), (85, 100), (9, 10), 10,
            g2=((7, 10), (8, 10), (75, 100), (8, 10), 10),
            multi=(6, 10),
        )
        # Drop only in gold.cover10 and gold2.cover10 -> ignored, does not earn
        var2_py, var2_lean = mk_summary(
            (8, 10), (9, 10), (85, 100), (7, 10), 10,
            g2=((7, 10), (8, 10), (75, 100), (5, 10), 10),
            multi=(6, 10),
        )
        # Drop in multinote.cover10 >= 0.03 and gold2.mrr >= 0.03 -> earns
        var3_py, var3_lean = mk_summary(
            (8, 10), (9, 10), (85, 100), (9, 10), 10,
            g2=((7, 10), (8, 10), (70, 100), (8, 10), 10),
            multi=(55, 100),
        )
        # Identical summary -> does not earn
        for var_py, var_lean in [
            (var1_py, var1_lean),
            (var2_py, var2_lean),
            (var3_py, var3_lean),
            (full_py, full_lean),
        ]:
            py_v = evaluation.verdict(full_py, var_py)
            lean_v = _run_lean(
                {
                    "op": "eval_verdict",
                    "full": full_lean,
                    "variant": var_lean,
                }
            )
            self.assertEqual(lean_v["earns"], py_v["earns"])
            self.assertEqual(lean_v["because"], py_v["because"])
            self.assertEqual(set(lean_v["deltas"].keys()), set(py_v["deltas"].keys()))
            for k, r in lean_v["deltas"].items():
                self.assertAlmostEqual(r["num"] / r["den"], py_v["deltas"][k], places=12)


class TestStagesDifferential(unittest.TestCase):
    def test_validate_recall_config_conformance(self) -> None:
        cases: list[Any] = [
            {},
            {"depth": "standard"},
            {"depth": "deep", "rerank": {"enabled": True, "stage": "cross_encoder", "top_n": 10, "min_score": 0.15}},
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
            "not-a-dict",
            {"unknown_key": 1},
            {"depth": "shallow"},
            {"models": {"bad_key": "x"}},
            {"models": {"decision_model": ""}},
            {"stage3_sufficiency": {"enabled": "yes"}},
            {"stage3_sufficiency": {"threshold": 1.2}},
            {"stage0_gate": {"needs_memory_threshold": -0.1}},
            {"expansion": {"max_searches": 0}},
            {"expansion": {"max_tokens": -1}},
            {"expansion": {"deadline_s": 0}},
            {"expansion": {"near_copy_cosine": 0}},
            {"expansion": {"near_copy_cosine": 1.0}},
            {"rerank": {"enabled": True}},
            {"rerank": {"enabled": True, "stage": "sonnet"}},
            {"rerank": {"top_n": 0}},
            {"rerank": {"retries": -1}},
            {"rerank": {"min_score": 1.5}},
            {"rerank": {"min_rel_score": -0.01}},
        ]
        for cfg in cases:
            py_ok = True
            try:
                stages.validate_recall_config(cfg)
            except ValueError:
                py_ok = False
            lean_resp = _run_lean({"op": "stages_validate_recall_config", "config": cfg})
            self.assertEqual(lean_resp["valid"], py_ok, f"validity mismatch for cfg={cfg!r}")

    def test_deduplicate_near_copies_conformance(self) -> None:
        cases: list[tuple[list[str], list[int], float]] = [
            (["alpha beta gamma", "alpha beta gamma"], [0, 1], 0.88),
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
        ]
        for texts, order, threshold in cases:
            py_surv, py_coll = stages.deduplicate_near_copies(texts, order, threshold=threshold)
            lean_resp = _run_lean(
                {
                    "op": "stages_deduplicate_near_copies",
                    "texts": texts,
                    "order": order,
                    "threshold": threshold,
                }
            )
            self.assertEqual(lean_resp["survivors"], py_surv)
            self.assertEqual({int(k): v for k, v in lean_resp["collapsed"].items()}, py_coll)

    def test_rerank_cut_conformance(self) -> None:
        items_text = [
            ("d0", "cat sat on the warm mat"),
            ("d1", "cat sat on the warm mat"),
            ("d2", "dog barked at the bright moon"),
            ("d3", "bird sang in the tall pine"),
        ]
        scores = [(0, (8, 10)), (1, (9, 10)), (2, (1, 10)), (3, (5, 10))]
        lean_items = [{"document_id": doc_id, "evidence": ev} for doc_id, ev in items_text]
        lean_scores = [{"idx": idx, "score": _rat(*sc)} for idx, sc in scores]

        for dedup, top_n in [(True, 2), (False, 2), (True, 1)]:
            py_scores = {idx: num / den for idx, (num, den) in scores}
            ranked = sorted(py_scores, key=lambda i: (-py_scores[i], i))
            kept = [i for i in ranked if py_scores[i] >= 0.15]
            n_below = len(ranked) - len(kept)
            py_coll: dict[int, int] = {}
            if dedup:
                kept, py_coll = stages.deduplicate_near_copies([ev for _, ev in items_text], kept)
            py_order = kept[:top_n]
            py_over = len(kept) - len(py_order)

            lean_resp = _run_lean(
                {
                    "op": "stages_rerank_cut",
                    "items": lean_items,
                    "scores": lean_scores,
                    "min_score": _rat(15, 100),
                    "top_n": top_n,
                    "deduplicate": dedup,
                }
            )
            self.assertEqual(lean_resp["order"], py_order)
            self.assertEqual(lean_resp["n_below_min_score"], n_below)
            self.assertEqual({int(k): v for k, v in lean_resp["collapsed"].items()}, py_coll)
            self.assertEqual(lean_resp["n_over_top_n"], py_over)

    def test_is_date_only_and_run_reranker_conformance(self) -> None:
        def mk_item(doc_id: str, *, exact: bool = False, lexical: bool = False, semantic: bool = False, date: bool = False):
            detail = {
                "exact_rank": 1 if exact else None,
                "stem_rank": 1 if lexical else None,
                "sem_rank": 1 if semantic else None,
                "date_rank": 1 if date else None,
            }
            cand = Candidate(
                document_id=doc_id,
                item_id=None,
                source=f"{doc_id}.md",
                channel="hybrid",
                rank=1,
                score=1.0,
                evidence=f"evidence {doc_id}",
                detail=detail,
            )
            fdoc = FusedDoc(document_id=doc_id, source=f"{doc_id}.md", score=1.0, best=cand)
            py_it = stages.Item(doc=fdoc, header=doc_id, evidence=f"evidence {doc_id}")
            lean_it = {
                "document_id": doc_id,
                "header": doc_id,
                "evidence": f"evidence {doc_id}",
                "flags": {"exact": exact, "lexical": lexical, "semantic": semantic, "date": date},
            }
            return py_it, lean_it

        class _OkReranker:
            name = "cross_encoder"
            model = "qwen/qwen3-reranker-8b"

            def rerank(self, query, items, calls):
                order = list(reversed(range(len(items))))
                return stages.Outcome(order=order, grades={})

        class _FailReranker:
            name = "cross_encoder"
            model = "qwen/qwen3-reranker-8b"

            def rerank(self, query, items, calls):
                raise RuntimeError("timed out")

        date_items = [mk_item("d1", date=True), mk_item("d2", date=True)]
        mixed_items = [mk_item("d1", date=True), mk_item("d2", lexical=True)]
        empty_items: list[tuple[stages.Item, dict[str, Any]]] = []

        for pair_list in [empty_items, date_items, mixed_items]:
            py_its = [p for p, _ in pair_list]
            lean_its = [l for _, l in pair_list]
            self.assertEqual(
                _run_lean({"op": "stages_is_date_only", "items": lean_its})["is_date_only"],
                stages.is_date_only(py_its),
            )

        for pair_list in [date_items, mixed_items]:
            py_its = [p for p, _ in pair_list]
            lean_its = [l for _, l in pair_list]

            # Ok case
            py_ord, _, py_rec = stages.run_reranker(_OkReranker(), "q", py_its, [])
            lean_ok = _run_lean(
                {
                    "op": "stages_run_reranker",
                    "items": lean_its,
                    "call_result": {"kind": "ok", "order": list(reversed(range(len(lean_its))))},
                }
            )
            self.assertEqual(lean_ok["ordered_ids"], [it.doc.document_id for it in py_ord])
            self.assertEqual(lean_ok["skipped"], bool(py_rec.get("skipped", False)))
            self.assertEqual(lean_ok["fallback_reason"], py_rec.get("fallback_reason"))

            # Failed case
            py_ord_f, _, py_rec_f = stages.run_reranker(_FailReranker(), "q", py_its, [])
            lean_fail = _run_lean(
                {
                    "op": "stages_run_reranker",
                    "items": lean_its,
                    "call_result": {"kind": "failed", "error": "RuntimeError: timed out"},
                }
            )
            self.assertEqual(lean_fail["ordered_ids"], [it.doc.document_id for it in py_ord_f])
            self.assertEqual(lean_fail["skipped"], bool(py_rec_f.get("skipped", False)))
            self.assertEqual(lean_fail["fallback_reason"], py_rec_f.get("fallback_reason"))


class TestExpandDifferential(unittest.TestCase):
    def test_clean_window_conformance(self) -> None:
        today = datetime.date(2026, 4, 15)
        today_json = {"year": today.year, "month": today.month, "day": today.day}
        cases: list[tuple[str | None, str | None]] = [
            (None, None),
            ("2026", None),
            (None, "2026-02"),
            ("2024-02", "2024-02"),
            ("2025-03-01T12:30:00Z", "2025-03-15 08:00:00"),
            ("  1990-01-01 ", " 2027-04-16 "),
            ("1989-12-31", "2026-01-01"),
            ("2026-01-01", "2027-04-17"),
            ("2026-05-01", "2026-04-01"),
            ("2025-02-29", "2025-03-01"),
            ("not-a-date", "2026-01-01"),
        ]
        for df, dt in cases:
            py_lo, py_hi = _expand.clean_window(df, dt, today)
            lean_resp = _run_lean(
                {
                    "op": "expand_clean_window",
                    "date_from": df,
                    "date_to": dt,
                    "today": today_json,
                }
            )
            self.assertEqual((lean_resp["date_from"], lean_resp["date_to"]), (py_lo, py_hi))

    def test_guard_terms_conformance(self) -> None:
        prompt = 'Check "harbour lights" with HybridChunks and Dan Maycock before v1.14.'
        verbatim = _expand.verbatim_terms(prompt)
        scenarios: list[list[SearchSpec]] = [
            [],
            [
                SearchSpec(query="harbour status", terms=("HybridChunks",)),
                SearchSpec(query="maycock notes", terms=("v1.14",)),
            ],
            [
                SearchSpec(query="all present", terms=('"harbour lights"', "hybridchunks", "v1.14", "Dan Maycock")),
            ],
        ]
        for searches in scenarios:
            py_out, py_back = _expand.guard_terms(searches, prompt)
            lean_resp = _run_lean(
                {
                    "op": "expand_guard_terms",
                    "searches": [
                        {
                            "query": s.query,
                            "terms": list(s.terms),
                            "date_from": s.date_from,
                            "date_to": s.date_to,
                        }
                        for s in searches
                    ],
                    "verbatim_terms": verbatim,
                }
            )
            self.assertEqual(lean_resp["put_back"], py_back)
            self.assertEqual(
                [(s["query"], tuple(s["terms"]), s["date_from"], s["date_to"]) for s in lean_resp["searches"]],
                [(s.query, s.terms, s.date_from, s.date_to) for s in py_out],
            )

    def test_normalize_decision_conformance(self) -> None:
        cases: list[tuple[Any, dict[str, Any]]] = [
            (
                GateDecision(needs_memory=0.75, skip=False, reason="ok", model="jev", tokens_in=10, tokens_out=2),
                {
                    "kind": "decision",
                    "needs_memory": _rat(3, 4),
                    "skip": False,
                    "reason": "ok",
                    "model": "jev",
                    "tokens_in": 10,
                    "tokens_out": 2,
                },
            ),
            (True, {"kind": "bool", "value": True}),
            (False, {"kind": "bool", "value": False}),
            (0.4, {"kind": "num", "value": _rat(2, 5), "is_finite": True}),
            (1.5, {"kind": "num", "value": _rat(3, 2), "is_finite": True}),
            (float("nan"), {"kind": "num", "value": _rat(0, 1), "is_finite": False}),
            (
                {"needs_memory": 0.6, "skip": True, "reason": "cached"},
                {"kind": "mapping", "needs_memory": _rat(3, 5), "is_num": True, "skip": True, "reason": "cached"},
            ),
            ({"skip": True}, {"kind": "mapping", "needs_memory": None, "is_num": True}),
            ("invalid-string", {"kind": "invalid", "label": "str"}),
        ]
        for py_in, lean_in in cases:
            py_ok = True
            py_dec = None
            try:
                py_dec = _expand.normalize_decision(py_in)
            except ValueError:
                py_ok = False
            lean_resp = _run_lean({"op": "expand_normalize_decision", "input": lean_in})
            self.assertEqual(lean_resp["ok"], py_ok, f"mismatch for {py_in!r}")
            if py_ok and py_dec is not None:
                d = lean_resp["decision"]
                self.assertAlmostEqual(d["needs_memory"]["num"] / d["needs_memory"]["den"], py_dec.needs_memory, places=12)
                self.assertEqual(d["skip"], py_dec.skip)
                self.assertEqual(d["reason"], py_dec.reason)
                self.assertEqual(d["model"], py_dec.model)

    def test_merge_records_conformance(self) -> None:
        def mk_mem(
            doc_id: str,
            source: str,
            chunk: str,
            score_pair: tuple[int, int],
            *,
            item_id: str | None = None,
            rel_pair: tuple[int, int] | None = None,
            exact_snippet: str | None = None,
        ) -> tuple[RecalledMemory, dict[str, Any]]:
            py_m = RecalledMemory(
                content=chunk,
                original_chunk=chunk,
                source=source,
                score=score_pair[0] / score_pair[1],
                scores={"hybrid_chunk": score_pair[0] / score_pair[1]},
                metadata={},
                bank_id="bank-expand",
                document_id=doc_id,
                item_id=item_id,
                relevance_score=(rel_pair[0] / rel_pair[1]) if rel_pair is not None else None,
                exact_snippet=exact_snippet,
            )
            lean_m = {
                "document_id": doc_id,
                "item_id": item_id,
                "source": source,
                "original_chunk": chunk,
                "score": _rat(*score_pair),
                "relevance_score": _rat(*rel_pair) if rel_pair is not None else None,
                "has_exact_snippet": exact_snippet is not None,
            }
            return py_m, lean_m

        # Same doc across searches (tie-break by exact_snippet), plus wording near-copy and meaning near-copy
        d1_s1 = mk_mem("d1", "s1.md", "alpha beta gamma delta", (5, 10), item_id="i1")
        d1_s2 = mk_mem("d1", "s1.md", "alpha beta gamma delta", (5, 10), item_id="i1", exact_snippet="<<alpha>>")
        d2_word_copy = mk_mem("d2", "s2.md", "alpha beta gamma delta", (3, 10), item_id="i2")
        d3_meaning_copy = mk_mem("d3", "s3.md", "completely different wording about lanterns", (4, 10), item_id="i3")
        d4_distinct = mk_mem("d4", "s4.md", "harbour tide schedule for autumn", (2, 10), item_id="i4")

        per_search = {
            2: [d1_s2],
            1: [d1_s1, d2_word_copy, d3_meaning_copy, d4_distinct],
        }
        vectors = {
            "i1": [10, 0],
            "i3": [9, 1],  # cos = 9/sqrt(82) ~ 0.994 >= 0.90
            "i4": [0, 10],
        }

        for vec_arg in (None, vectors):
            py_per = {n: [p for p, _ in items] for n, items in per_search.items()}
            py_vecs = ({k: [float(x) for x in v] for k, v in vec_arg.items()} if vec_arg is not None else None)
            py_out = _expand.merge_records(py_per, vectors=py_vecs)

            lean_resp = _run_lean(
                {
                    "op": "expand_merge_records",
                    "per_search": {str(n): [lm for _, lm in items] for n, items in per_search.items()},
                    "vectors": vec_arg,
                }
            )
            lean_out = lean_resp["merged"]
            self.assertEqual(len(lean_out), len(py_out))
            for lm, pm in zip(lean_out, py_out):
                self.assertEqual(lm["document_id"], pm.document_id)
                self.assertEqual(lm["source"], pm.source)
                self.assertAlmostEqual(
                    lm["relevance_score"]["num"] / lm["relevance_score"]["den"],
                    pm.relevance_score,
                    places=12,
                )
                self.assertEqual(tuple(lm["found_by"]), pm.found_by)
                self.assertEqual(tuple(lm["collapsed_ids"]), pm.collapsed_ids or ())
                self.assertEqual(tuple(lm["collapsed_sources"]), pm.collapsed_sources or ())


class TestChunkerRegistryDifferential(unittest.TestCase):
    def test_chunk_paragraphs_conformance(self) -> None:
        cases: list[tuple[str, int, int]] = [
            ("", 1000, 100),
            ("   \n\n  \t  ", 100, 20),
            ("Para one.\n\nPara two.\n \t \n\nPara three.", 20, 5),
            ("alpha beta gamma delta epsilon zeta eta theta iota kappa", 18, 6),
            ("supercalifragilisticexpialidocious", 10, 3),
            ("one two three\n\nfour five six\n\nseven eight", 15, 10),
            ("hello", 0, 10),
        ]
        for text, max_chars, overlap in cases:
            py_ok = True
            py_chunks = []
            try:
                py_chunks = _chunker.chunk_paragraphs(text, max_chars=max_chars, overlap=overlap)
            except ValueError:
                py_ok = False

            lean_resp = _run_lean(
                {
                    "op": "chunker_chunk_paragraphs",
                    "text": text,
                    "max_chars": max_chars,
                    "overlap": overlap,
                }
            )
            self.assertEqual(lean_resp["ok"], py_ok, f"ok mismatch for max_chars={max_chars}")
            if py_ok:
                lean_chunks = lean_resp["chunks"]
                self.assertEqual(len(lean_chunks), len(py_chunks))
                for lc, pc in zip(lean_chunks, py_chunks):
                    self.assertEqual(lc["ordinal"], pc.ordinal)
                    self.assertEqual(lc["char_start"], pc.char_start)
                    self.assertEqual(lc["char_end"], pc.char_end)
                    self.assertEqual(lc["content"], pc.content)
                    self.assertEqual(text[lc["char_start"]:lc["char_end"]], lc["content"])

    def test_validate_channel_config_conformance(self) -> None:
        cases: list[Any] = [
            [],
            [{"name": "hybrid_chunk"}],
            [{"name": "hybrid_chunk", "enabled": True, "weight": 0}],
            [{"name": "hybrid_chunk", "enabled": False, "weight": 2.5, "params": {"ef_search": 80}}],
            "not-a-list",
            [{"name": "dense_chunk"}],
            [{}],
            [{"name": "hybrid_chunk"}, {"name": "hybrid_chunk"}],
            [{"name": "hybrid_chunk", "weight": -1}],
            [{"name": "hybrid_chunk", "weight": True}],
            [{"name": "hybrid_chunk", "weight": None}],
        ]
        for cfg in cases:
            py_ok = True
            try:
                channel_registry.validate_channel_config(cfg)
            except ValueError:
                py_ok = False
            lean_resp = _run_lean({"op": "registry_validate_channel_config", "config": cfg})
            self.assertEqual(lean_resp["valid"], py_ok, f"validity mismatch for cfg={cfg!r}")

    def test_effective_channel_config_and_build_conformance(self) -> None:
        cases: list[list[dict[str, Any]]] = [
            [],
            [{"name": "dense_chunk", "weight": 1}, {"name": "meta", "enabled": True}],
            [{"name": "hybrid_chunk", "enabled": True, "weight": 2.0}],
            [{"name": "hybrid_chunk", "enabled": False}],
            [{"name": "dense_chunk"}, {"name": "hybrid_chunk", "enabled": True, "weight": 0.5}],
        ]
        for stored in cases:
            py_eff = channel_registry.effective_channel_config(stored)
            py_ign = channel_registry.ignored_channels(stored)
            py_built = channel_registry.build_channels(py_eff)

            lean_resp = _run_lean({"op": "registry_effective_channel_config", "stored": stored})
            self.assertEqual([e.get("name") for e in lean_resp["effective"]], [e.get("name") for e in py_eff])
            self.assertEqual(lean_resp["ignored"], py_ign)
            self.assertEqual(lean_resp["built_names"], [c.name for c in py_built])

class TestFiltersIgnoreDifferential(unittest.TestCase):
    @staticmethod
    def _to_lean_scalar(v: Any) -> Any:
        if v is None or isinstance(v, (bool, int, str)):
            return v
        if isinstance(v, datetime.datetime):
            d = v.date()
            return {"__kind": "date", "year": d.year, "month": d.month, "day": d.day}
        if isinstance(v, datetime.date):
            return {"__kind": "date", "year": v.year, "month": v.month, "day": v.day}
        if isinstance(v, dict):
            return {}
        return str(v)

    @classmethod
    def _to_lean_source(cls, src: dict[str, Any] | None) -> dict[str, Any] | None:
        if src is None:
            return None
        out: dict[str, Any] = {}
        for k, v in src.items():
            if isinstance(v, (list, tuple)):
                out[k] = [cls._to_lean_scalar(x) for x in v]
            else:
                out[k] = cls._to_lean_scalar(v)
        return out

    def test_filter_fields_conformance(self) -> None:
        scenarios: list[list[dict[str, Any] | None]] = [
            [],
            [None, {}],
            [
                {"created_on": "2026-04-01", "person": "  Alice  ", "type": "note"},
                {"created_on": "2020-01-01", "person": "Bob", "source_kind": "journal"},
            ],
            [
                {"created": "2025-12-31T08:00:00Z", "date": "2020-01-01", "person": ["  Carol ", "Dan"]},
                {"source_kind": "meeting", "type": "memo"},
            ],
            [
                {"created_on": "not-a-date", "person": "   ", "source_kind": True},
                {"date": datetime.date(2024, 2, 29), "person": 42, "type": ["  spec  "]},
            ],
            [
                {"created_on": datetime.datetime(2026, 1, 15, 9, 30), "person": False},
            ],
        ]
        for srcs in scenarios:
            py_res = _filters.filter_fields(*srcs)
            lean_resp = _run_lean(
                {
                    "op": "filters_filter_fields",
                    "sources": [self._to_lean_source(s) for s in srcs],
                }
            )
            self.assertEqual(
                lean_resp["created_on"],
                py_res["created_on"].isoformat() if py_res["created_on"] is not None else None,
            )
            self.assertEqual(lean_resp["person"], py_res["person"])
            self.assertEqual(lean_resp["source_kind"], py_res["source_kind"])

    def test_doc_metadata_and_body_offset_conformance(self) -> None:
        cases: list[tuple[dict[str, Any], str]] = [
            (
                {},
                "---\ncreated: 2026-03-10\nperson: Alice\n---\n\nBody line 1\nBody line 2",
            ),
            (
                {"created": "custom-date", "extra": "val"},
                "---\ncreated_on: 2026-04-01\nperson: Bob\n---\n\nHello body",
            ),
            (
                {"person": "Caller"},
                "---\n---\n   \n",
            ),
            (
                {},
                "Plain note without frontmatter.",
            ),
        ]
        for meta, content in cases:
            py_meta = _retain._doc_metadata(meta, content)
            fm = parse_frontmatter(content).frontmatter or {}
            lean_meta_resp = _run_lean(
                {
                    "op": "filters_doc_metadata",
                    "metadata": self._to_lean_source(meta),
                    "frontmatter": self._to_lean_source(fm),
                }
            )
            self.assertEqual(lean_meta_resp["metadata"], py_meta)

            py_body, py_off = _retain._body_and_offset(content)
            parsed_body = parse_frontmatter(content).body
            lean_body_resp = _run_lean(
                {
                    "op": "filters_body_and_offset",
                    "content": content,
                    "parsed_body": parsed_body,
                }
            )
            self.assertEqual((lean_body_resp["body"], lean_body_resp["offset"]), (py_body, py_off))

    def test_should_ignore_conformance(self) -> None:
        ignore_text = """
# Comment line

*.tmp
private/
!keep.tmp
sub/*.log
"""
        rel_paths = [
            ".git/config",
            "src/__pycache__/mod.pyc",
            "notes.pyc",
            "scratch.tmp",
            "keep.tmp",
            "private/secret.md",
            "nested/private/file.md",
            "sub/app.log",
            "other/app.log",
            "notes/readme.md",
        ]
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            (root / ".memoryignore").write_text(ignore_text, encoding="utf-8")
            _ignore.clear_ignore_cache()
            try:
                root_parts = list(root.parts)
                for rel in rel_paths:
                    p = root / rel
                    py_ignored = _ignore.should_ignore(p, root)
                    lean_resp = _run_lean(
                        {
                            "op": "ignore_should_ignore",
                            "path_parts": list(p.parts),
                            "root_parts": root_parts,
                            "ignore_text": ignore_text,
                        }
                    )
                    self.assertEqual(lean_resp["ignored"], py_ignored, f"ignore mismatch for {rel}")
            finally:
                _ignore.clear_ignore_cache()

    def test_resolve_reindex_mode_conformance(self) -> None:
        cases: list[tuple[str | None, str | None]] = [
            (None, None),
            (None, "async"),
            (None, "  NONE "),
            ("  ", "async"),
            ("SYNC", "none"),
            ("async", None),
            ("none", "sync"),
            ("invalid", "sync"),
            (None, "bogus"),
        ]
        for mode, env_mode in cases:
            env_patch = {} if env_mode is None else {docs_reindex.ENV_REINDEX_MODE: env_mode}
            with mock.patch.dict(os.environ, env_patch, clear=False):
                if env_mode is None:
                    os.environ.pop(docs_reindex.ENV_REINDEX_MODE, None)
                py_ok = True
                py_mode = None
                try:
                    py_mode = docs_reindex.resolve_reindex_mode(mode)
                except ValueError:
                    py_ok = False
                lean_resp = _run_lean(
                    {
                        "op": "reindex_resolve_mode",
                        "mode": mode,
                        "env_mode": env_mode,
                    }
                )
                self.assertEqual(lean_resp["ok"], py_ok, f"ok mismatch for mode={mode!r}, env={env_mode!r}")
                if py_ok:
                    self.assertEqual(lean_resp["mode"], py_mode)


class TestSourceContractDifferential(unittest.TestCase):
    def test_clamp_concurrency_and_identifiers_conformance(self) -> None:
        for raw_n in [-5, 0, 1, 8, 16, 32, 100]:
            with mock.patch.dict(os.environ, {"PROSPECTA_INDEX_CONCURRENCY": str(raw_n)}, clear=False):
                py_n = source.default_concurrency()
            lean_resp = _run_lean({"op": "source_clamp_concurrency", "n": raw_n})
            self.assertEqual(lean_resp["concurrency"], py_n)

        id_cases = [
            "",
            "_valid_1",
            "host_app",
            "1bad",
            "has-hyphen",
            "a" * 63,
            "a" * 64,
        ]
        for cand in id_cases:
            py_ident = True
            try:
                source._ident(cand, "identifier")
            except source.SourceContractError:
                py_ident = False
            py_bank = True
            try:
                validate_bank_id(cand)
            except ValueError:
                py_bank = False
            lean_resp = _run_lean({"op": "source_validate_ids", "ident": cand, "bank_id": cand})
            self.assertEqual(lean_resp["valid_ident"], py_ident, f"ident mismatch for {cand!r}")
            self.assertEqual(lean_resp["valid_bank_id"], py_bank, f"bank_id mismatch for {cand!r}")

    def test_source_config_from_env_and_metadata_conformance(self) -> None:
        env_cases: list[tuple[str | None, str | None]] = [
            (None, None),
            ("   ", "records"),
            ("host_app", None),
            ("  host_app  ", " records , , events "),
            ("1bad", "records"),
            ("host_app", "records, 1bad"),
        ]
        for schema_raw, views_raw in env_cases:
            env_patch: dict[str, str] = {}
            if schema_raw is not None:
                env_patch["PROSPECTA_SOURCE_SCHEMA"] = schema_raw
            if views_raw is not None:
                env_patch["PROSPECTA_SOURCE_VIEWS"] = views_raw
            with mock.patch.dict(os.environ, env_patch, clear=False):
                if schema_raw is None:
                    os.environ.pop("PROSPECTA_SOURCE_SCHEMA", None)
                if views_raw is None:
                    os.environ.pop("PROSPECTA_SOURCE_VIEWS", None)
                py_ok = True
                py_cfg = None
                try:
                    py_cfg = source.SourceConfig.from_env()
                except source.SourceContractError:
                    py_ok = False

            views_list = views_raw.split(",") if views_raw is not None else []
            lean_resp = _run_lean(
                {
                    "op": "source_validate_config",
                    "schema": schema_raw,
                    "views": views_list,
                }
            )
            if not py_ok:
                self.assertTrue(lean_resp["present"])
                self.assertFalse(lean_resp["valid"])
            elif py_cfg is None:
                self.assertFalse(lean_resp["present"])
            else:
                self.assertTrue(lean_resp["present"])
                self.assertTrue(lean_resp["valid"])
                self.assertEqual(lean_resp["schema"], py_cfg.schema)
                self.assertEqual(tuple(lean_resp["views"]), py_cfg.views)

        for project, title in [
            ("alpha", "Spec"),
            ("a/b", r'Quote "here" and \slash'),
        ]:
            py_id = source.document_record_id(project, title)
            lean_resp = _run_lean(
                {
                    "op": "source_document_record_id",
                    "project": project,
                    "title": title,
                }
            )
            self.assertEqual(lean_resp["record_id"], py_id)

        rec = {
            "kind": "note",
            "record_id": "r-1",
            "revision": "rev-2",
            "person": "Alice",
            "project": "",
            "audience_key": "team",
            "created_date": datetime.date(2026, 4, 15),
        }
        py_meta = source.ref_metadata(rec)
        lean_meta_resp = _run_lean(
            {
                "op": "source_ref_metadata",
                "kind": rec["kind"],
                "record_id": rec["record_id"],
                "revision": rec["revision"],
                "person": rec["person"],
                "project": rec["project"],
                "audience_key": rec["audience_key"],
                "created_date": rec["created_date"].isoformat(),
            }
        )
        self.assertEqual(lean_meta_resp["metadata"], py_meta)

    def test_coverage_tally_conformance(self) -> None:
        # Compare Python SourceIndexer.coverage() for a single (kind, project) bucket against Lean tallyCoverage
        host_rows = [
            ("note", "proj-a", "r1", "v1", None),
            ("note", "proj-a", "r2", "v1", None),
            ("note", "proj-a", "r3", "v2", None),
            ("note", "proj-a", "r4", "v1", datetime.datetime(2026, 4, 1, tzinfo=datetime.timezone.utc)),
            ("note", "proj-a", "r5", "v1", datetime.datetime(2026, 4, 1, tzinfo=datetime.timezone.utc)),
        ]
        ref_rows = [
            ("note", "proj-a", "r1", "v1"),
            ("note", "proj-a", "r3", "v1"),
            ("note", "proj-a", "r4", "v1"),
            ("note", "proj-a", "r-orphan", "v1"),
            ("note", "proj-a", 'doc:["proj-a", "Doc1"]', "doc-v2"),
        ]
        doc_states = {
            'doc:["proj-a", "Doc1"]': {"revision": "doc-v2"},
        }

        class _FakeCovPool:
            max_size = 1

            class _FakeConn:
                def __enter__(self):
                    return self

                def __exit__(self, *exc):
                    return False

                def execute(self, sql, params=None):
                    class _Res:
                        def __init__(self, rows):
                            self._rows = rows

                        def fetchall(self):
                            return self._rows

                    s = " ".join(sql.split()).lower()
                    if "from source_refs" in s:
                        return _Res(ref_rows)
                    return _Res(host_rows)

                def rollback(self):
                    pass

            def connection(self):
                return self._FakeConn()

        class _FakeMem:
            _default_bank_id = "bank-cov"
            _pool = _FakeCovPool()

        indexer = source.SourceIndexer(_FakeMem(), source.SourceConfig(schema="host_app"))
        indexer._document_state = lambda k, rid: doc_states.get(rid)
        py_covs = indexer.coverage(kind="note", project="proj-a")
        self.assertEqual(len(py_covs), 1)
        py_cov = py_covs[0]

        derived_map = {(k, rid): rev for k, _, rid, rev in ref_rows}
        host_keys = {(k, rid) for k, _, rid, _, _ in host_rows}
        lean_host_entries = [
            {
                "row": {
                    "kind": k,
                    "project": p,
                    "record_id": rid,
                    "revision": rev,
                    "deleted": deleted is not None,
                },
                "have_rev": derived_map.get((k, rid)),
            }
            for k, p, rid, rev, deleted in sorted(host_rows, key=lambda r: (r[0], r[1] or "", r[2]))
        ]
        lean_unmatched = [
            {
                "record_id": rid,
                "have_rev": rev,
                "doc_rev": doc_states[rid]["revision"] if rid in doc_states else None,
            }
            for (k, _, rid, rev) in sorted(ref_rows, key=lambda r: (r[0], r[2]))
            if (k, rid) not in host_keys
        ]
        lean_resp = _run_lean(
            {
                "op": "source_tally_coverage",
                "kind": "note",
                "project": "proj-a",
                "host_entries": lean_host_entries,
                "unmatched_derived": lean_unmatched,
            }
        )
        lc = lean_resp["coverage"]
        self.assertEqual(lc["live"], py_cov.live)
        self.assertEqual(lc["indexed"], py_cov.indexed)
        self.assertEqual(lc["missing"], [m["record_id"] for m in py_cov.missing])
        self.assertEqual(lc["stale"], [s["record_id"] for s in py_cov.stale])
        self.assertEqual(lc["orphaned"], [o["record_id"] for o in py_cov.orphaned])

    def test_embed_migration_planning_and_backoff_conformance(self) -> None:
        source_docs = [
            {"doc_id": "d1", "content_hash": "h1", "chunk_count": 5},
            {"doc_id": "d2", "content_hash": "h2", "chunk_count": 8},
            {"doc_id": "d3", "content_hash": "h3", "chunk_count": 6},
            {"doc_id": "d4", "content_hash": "h4", "chunk_count": 10},
            {"doc_id": "d5", "content_hash": "h5", "chunk_count": 3},
        ]
        migrated_ids = ["d2"]

        # Verify retry schedule matches retrying_embed sleep delays
        delays: list[float] = []
        attempts = {"n": 0}

        def flaky_embed(texts: list[str]) -> list[list[float]]:
            attempts["n"] += 1
            if attempts["n"] <= 3:
                raise RuntimeError("429")
            return [[0.0] for _ in texts]

        wrapped = _embed_migrate.retrying_embed(
            flaky_embed, retries=4, base_delay=0.5, sleep=delays.append
        )
        wrapped(["hello"])

        lean_resp = _run_lean(
            {
                "op": "source_embed_plan",
                "batch_size": 10,
                "source_docs": source_docs,
                "migrated_ids": migrated_ids,
                "max_docs": 3,
                "base_delay": _rat(1, 2),
                "retries": 3,
            }
        )
        self.assertEqual(lean_resp["pending_ids"], ["d1", "d3", "d4", "d5"])
        self.assertEqual(lean_resp["budgeted_ids"], ["d1", "d3", "d4"])
        self.assertEqual(lean_resp["groups"], [["d1", "d3"], ["d4"]])
        lean_delays = [r["num"] / r["den"] for r in lean_resp["retry_schedule"]]
        self.assertEqual(lean_delays, delays)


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

    # Eval
    for sym in (
        "prospecta_eval_norm_note_name",
        "prospecta_eval_score_ranking",
        "prospecta_eval_abstention_counts",
        "prospecta_eval_summarize",
        "prospecta_eval_parse_questions",
        "prospecta_eval_ablation_verdict",
    ):
        fn = getattr(lib, sym)
        fn.argtypes = c_str_out_1
        fn.restype = ctypes.c_void_p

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


@unittest.skipUnless(_lean_c23_toolchain_available(), "Lean 4.35 + C23 toolchain required")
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


@unittest.skipUnless(_lean_c23_toolchain_available(), "Lean 4.35 + C23 toolchain required")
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
        self.assertEqual(int(self.lib.prospecta_dream_default_promote_used_min()), DEFAULT_PROMOTE_USED_MIN)

        as_of = datetime.date(2026, 4, 15)
        epoch = datetime.date(2026, 1, 1)
        as_of_days = (as_of - epoch).days
        py_note = NoteSnapshot(
            bank_id="bank-c23",
            document_id="doc-h",
            source="s1",
            content="Synthetic note",
            harmful=1,
            verification_status="harmful",
            created_on=as_of - datetime.timedelta(days=1),
        )
        _, py_props = plan_dream([py_note], bank_id="bank-c23", profile="task_domain", as_of_date=as_of)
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
        self.assertEqual(len(plan_resp["proposals"]), len(py_props))
        self.assertEqual(plan_resp["proposals"][0]["kind"], py_props[0].kind)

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

        cl_notes = [
            NoteSnapshot(
                bank_id="bank-c23",
                document_id="d1",
                source="s1",
                content="a",
                embedding=[10.0, 0.0],
                exact_tokens=frozenset(["alpha", "beta"]),
                used=5,
            ),
            NoteSnapshot(
                bank_id="bank-c23",
                document_id="d2",
                source="s2",
                content="b",
                embedding=[9.0, 1.0],
                exact_tokens=frozenset(["alpha", "gamma"]),
                used=1,
            ),
        ]
        py_clusters = cluster_near_duplicates(cl_notes)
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
        self.assertEqual(len(cl_resp["clusters"]), len(py_clusters))
        self.assertEqual(cl_resp["clusters"][0]["canonical_id"], py_clusters[0].canonical.document_id)

    def test_eval_c23_parity(self) -> None:
        norm_resp = json.loads(_call_c23_str(self.lib, self.lib.prospecta_eval_norm_note_name, "Notes/Alpha.MD"))
        self.assertEqual(norm_resp["norm"], evaluation._norm("Notes/Alpha.MD"))

        sc_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_eval_score_ranking,
            {"ranked": ["x.md", "a.md"], "gold": ["a"]},
        )
        py_sc = evaluation.score_ranking(["x.md", "a.md"], ["a"])
        self.assertEqual(sc_resp["first_rank"], py_sc["first_rank"])
        self.assertAlmostEqual(sc_resp["mrr"]["num"] / sc_resp["mrr"]["den"], py_sc["mrr"], places=12)

        ab_rows = [{"abstained": True, "has_gold": True}, {"abstained": False, "has_gold": False}]
        ab_resp = _call_c23_json(self.lib, self.lib.prospecta_eval_abstention_counts, {"rows": ab_rows})
        py_ab = evaluation.abstention_counts(ab_rows)
        self.assertEqual(ab_resp["abstained"], py_ab["abstained"])
        self.assertEqual(ab_resp["false_abstain"], py_ab["false_abstain"])

        sum_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_eval_summarize,
            {
                "per_question": [
                    {
                        "gold": {"hit1": _rat(1, 1), "hit10": _rat(1, 1), "mrr": _rat(1, 1), "cover10": _rat(1, 1)},
                        "gold2": None,
                        "n_gold": 1,
                        "abstained": False,
                        "has_gold": True,
                    }
                ]
            },
        )
        py_sum = evaluation.summarize([{"gold": evaluation.score_ranking(["a.md"], ["a.md"]), "n_gold": 1}])
        self.assertTrue(sum_resp["ok"])
        self.assertEqual(sum_resp["gold"]["n"], py_sum["gold"]["n"])

        q_md = "## Q001 | single\nWhat happened at the harbour?\ngold: harbour.md\n"
        q_resp = json.loads(_call_c23_str(self.lib, self.lib.prospecta_eval_parse_questions, q_md))
        py_qs = evaluation.parse_questions(q_md)
        self.assertTrue(q_resp["ok"])
        self.assertEqual(len(q_resp["questions"]), len(py_qs))
        self.assertEqual(q_resp["questions"][0]["gold"], py_qs[0].gold)

        full_s = {
            "gold": {"hit1": _rat(8, 10), "hit10": _rat(9, 10), "mrr": _rat(85, 100), "cover10": _rat(9, 10), "n": 10},
            "gold2": {"hit1": _rat(0, 1), "hit10": _rat(0, 1), "mrr": _rat(0, 1), "cover10": _rat(0, 1), "n": 0},
            "multinote_cover10": None,
        }
        var_s = {
            "gold": {"hit1": _rat(7, 10), "hit10": _rat(9, 10), "mrr": _rat(85, 100), "cover10": _rat(9, 10), "n": 10},
            "gold2": {"hit1": _rat(0, 1), "hit10": _rat(0, 1), "mrr": _rat(0, 1), "cover10": _rat(0, 1), "n": 0},
            "multinote_cover10": None,
        }
        v_resp = _call_c23_json(
            self.lib,
            self.lib.prospecta_eval_ablation_verdict,
            {"margin": None, "full": full_s, "variant": var_s},
        )
        self.assertTrue(v_resp["earns"])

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
