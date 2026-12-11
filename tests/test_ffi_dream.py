"""ctypes parity tests for Lean 4.35 -> C23 Dream and DreamCluster ABI exports."""
from __future__ import annotations

import ctypes
import datetime
import importlib.util
import json
import shutil
import subprocess
import sys
import types
import unittest
from pathlib import Path
from typing import Any

_REPO_ROOT = Path(__file__).resolve().parent.parent
if str(_REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(_REPO_ROOT))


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

from prospecta.dream import (  # noqa: E402
    DEFAULT_PROMOTE_USED_MIN,
    REVIEW_HARMFUL_MIN,
    REVIEW_RECALLED_WITHOUT_USE_MIN,
    DreamProposal,
    NoteSnapshot,
    _apply_proposals,
    cluster_near_duplicates,
    plan_dream,
)


class _FakeConn:
    """Minimal stub connection for `_apply_proposals` parity checks."""

    class _FakeCursor:
        def __enter__(self):
            return self

        def __exit__(self, *exc):
            return False

        def __init__(self):
            self._calls = 0

        def execute(self, sql, params=None):
            self._calls += 1
            return None

        def fetchone(self):
            if self._calls == 1:
                return (1, datetime.datetime(2026, 4, 15, tzinfo=datetime.timezone.utc))
            return ("bank", "doc", 0, 0, 0, 0, "superseded", None)

    def cursor(self):
        return self._FakeCursor()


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


@unittest.skipUnless(_lean_toolchain_available(), "Lean 4.35 + C23 toolchain required")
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

        resp = self._run_calls([])
        self.assertEqual(
            resp["constants"],
            {
                "review_harmful_min": REVIEW_HARMFUL_MIN,
                "review_recalled_without_use_min": REVIEW_RECALLED_WITHOUT_USE_MIN,
                "default_promote_used_min": DEFAULT_PROMOTE_USED_MIN,
            },
        )

    def test_plan_note_proposals_ctypes_parity(self) -> None:
        as_of = datetime.date(2026, 4, 15)
        epoch = datetime.date(2026, 1, 1)
        as_of_days = (as_of - epoch).days

        def mk_note(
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
                bank_id="bank-ffi",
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

        raw_notes = [
            mk_note("doc-harmful", "s1", harmful=1, verification_status="harmful", day_offset=as_of_days - 2),
            mk_note("doc-stale", "s2", recalled=4, used=0, verification_status="unverified", day_offset=as_of_days - 5),
            mk_note("doc-old", "s3", recalled=0, used=1, verification_status="verified", day_offset=as_of_days - 40),
            mk_note("doc-undated", "s4", harmful=1, verification_status="harmful", day_offset=None),
            mk_note("doc-future", "s5", harmful=1, verification_status="harmful", day_offset=as_of_days + 1),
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

        calls = [
            {
                "fn": "prospecta_lean_dream_plan_note_proposals_json",
                "payload": {
                    "bank_id": "bank-ffi",
                    "profile": profile,
                    "stored": profile_config,
                    "target_bank_id": target_bank_id,
                    "dry_run": dry_run,
                    "promote_used_min": 1,
                    "as_of": as_of_days,
                    "notes": lean_notes,
                },
            }
            for profile, profile_config, target_bank_id, dry_run in scenarios
        ]
        resp = self._run_calls(calls)

        for (profile, profile_config, target_bank_id, dry_run), lean_resp in zip(scenarios, resp["results"]):
            self.assertEqual(lean_resp["status"], "ok", msg=lean_resp)
            _, py_props = plan_dream(
                py_notes,
                bank_id="bank-ffi",
                profile=profile,
                profile_config=profile_config,
                target_bank_id=target_bank_id,
                dry_run=dry_run,
                as_of_date=as_of,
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

    def test_apply_proposals_ctypes_parity(self) -> None:
        note = NoteSnapshot(
            bank_id="diary-bank",
            document_id="doc-forged",
            source="s-diary",
            content="Synthetic note",
            harmful=2,
            verification_status="harmful",
        )
        scenarios = [
            ("lived_experience", {"auto_retire": True}, False),
            ("task_domain", {"auto_retire": False}, False),
            ("task_domain", {}, False),
            ("task_domain", {}, True),
        ]
        calls = [
            {
                "fn": "prospecta_lean_dream_apply_proposals_json",
                "payload": {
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
                },
            }
            for profile, stored, dry_run in scenarios
        ]
        resp = self._run_calls(calls)

        for (profile, stored, dry_run), lean_resp in zip(scenarios, resp["results"]):
            self.assertEqual(lean_resp["status"], "ok", msg=lean_resp)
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
            lp = lean_resp["proposals"][0]
            self.assertEqual(lp["applied"], py_prop.applied)
            self.assertEqual(lp["auto_apply_allowed"], py_prop.auto_apply_allowed)
            self.assertEqual(lp["blocked_reason"], py_prop.blocked_reason)
            self.assertEqual(lean_resp["applied_count"], 1 if py_prop.applied else 0)

    def test_cluster_near_duplicates_ctypes_parity(self) -> None:
        def mk_note(
            doc_id: str,
            source: str,
            *,
            embedding: list[int] | None = None,
            tokens: tuple[str, ...] = (),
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

        raw_notes = [
            mk_note(
                "d-unv-high",
                "s2",
                embedding=[10, 0],
                tokens=("alpha", "beta", "gamma", "delta"),
                used=8,
                recalled=10,
                verification_status="unverified",
            ),
            mk_note(
                "d-ver-low",
                "s3",
                embedding=[9, 1],
                tokens=("alpha", "beta", "epsilon", "zeta"),
                used=1,
                recalled=2,
                verification_status="verified",
            ),
            mk_note(
                "d-tsv-bridge",
                "s1",
                embedding=[0, 10],
                tokens=("t1", "t2", "t3", "t4", "t5", "t6", "t7", "t8", "t9"),
                used=3,
                verification_status="unverified",
            ),
            mk_note(
                "d-tsv-mate",
                "s4",
                embedding=None,
                tokens=("t1", "t2", "t3", "t4", "t5", "t6", "t7", "t8", "t9", "t10"),
                used=5,
                verification_status="unverified",
            ),
            mk_note(
                "d-superseded",
                "s0",
                embedding=[10, 0],
                tokens=("alpha", "beta", "gamma", "delta"),
                used=99,
                verification_status="superseded",
            ),
            mk_note(
                "d-harmful",
                "s0b",
                embedding=[10, 0],
                tokens=("alpha", "beta", "gamma", "delta"),
                harmful=2,
                verification_status="harmful",
            ),
            mk_note(
                "d-singleton",
                "s9",
                embedding=[1, 10],
                tokens=("omega", "psi"),
                used=4,
            ),
        ]
        py_notes = [n for n, _ in raw_notes]
        lean_notes = [ln for _, ln in raw_notes]

        modes = [
            (False, True),
            (False, False),
            (True, True),
            (True, False),
        ]
        calls = [
            {
                "fn": "prospecta_lean_dream_cluster_near_duplicates_json",
                "payload": {
                    "include_superseded": inc_sup,
                    "include_harmful": inc_harm,
                    "notes": lean_notes,
                },
            }
            for inc_sup, inc_harm in modes
        ]
        resp = self._run_calls(calls)

        for (inc_sup, inc_harm), lean_resp in zip(modes, resp["results"]):
            self.assertEqual(lean_resp["status"], "ok", msg=lean_resp)
            py_clusters = cluster_near_duplicates(
                py_notes,
                include_superseded=inc_sup,
                include_harmful=inc_harm,
            )
            lean_clusters = lean_resp["clusters"]
            self.assertEqual(len(lean_clusters), len(py_clusters))
            for lc, pc in zip(lean_clusters, py_clusters):
                self.assertEqual(lc["canonical_id"], pc.canonical.document_id)
                self.assertEqual(lc["duplicate_ids"], [d.document_id for d in pc.duplicates])
                self.assertEqual(lc["note_ids"], [n.document_id for n in pc.notes])
                self.assertEqual(lc["match_signals"], list(pc.match_signals))

    def test_invalid_inputs_return_structured_error(self) -> None:
        resp = self._run_calls([
            {"fn": "prospecta_lean_dream_plan_note_proposals_json", "payload": {"profile": "task_domain"}},
            {"fn": "prospecta_lean_dream_apply_proposals_json", "payload": {"dry_run": True}},
            {"fn": "prospecta_lean_dream_cluster_near_duplicates_json", "payload": {"cosine_threshold": {"num": 1, "den": 0}}},
        ])
        for item in resp["results"]:
            self.assertEqual(item["status"], "error")
            self.assertIn("error", item)
