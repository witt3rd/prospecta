"""Differential conformance gate between Lean 4.35 `prospecta-check` and Python.

Builds `prospecta-check` via `lake build prospecta-check` in `spec/` when `lake` is available,
and compares Lean specification outputs against the Python reference implementations:
  1. `prospecta._scorecut`: `rel_cut`, `split_batches`, `pool_min_rel`
  2. `prospecta.bank_defaults`: `validate_profile_config`, `effective_profile_config`
  3. `prospecta.dream`: `plan_dream` (windowing + per-note retire/promote proposals) and `_apply_proposals`

Uses `unittest` (and is pytest-compatible). Invented examples only.
"""
from __future__ import annotations

import datetime
import json
import os
import shutil
import subprocess
import sys
import types
import unittest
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


_ensure_dream_importable()

from prospecta import _scorecut, bank_defaults  # noqa: E402
from prospecta.dream import (  # noqa: E402
    DreamProposal,
    NoteSnapshot,
    _apply_proposals,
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
        candidate = base / "4.35.0" / "bin" / "lake"
        if candidate.is_file():
            return [str(candidate)], str(candidate.parent)

    if lake is not None and shutil.which("mise") is not None:
        return ["mise", "x", "github:leanprover/lean4@4.35.0", "--", "lake"], None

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


if __name__ == "__main__":
    unittest.main()
