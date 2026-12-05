"""Tests for `prospecta dream` CLI subcommand delegating to `Memory.dream`.

Covers:
  - `_build_parser()` wiring for `dream` (`--apply`, `--target-bank`,
    `--cosine-threshold`, `--jaccard-threshold`, `--promote-used-min`,
    `--limit`, `--include-superseded`, `--include-harmful` /
    `--no-include-harmful`, `--as-of-date`, `--json`, `--bank`)
  - `main(["dream", ...])` dispatch to `cmd_dream` and `Memory.dream(...)`
  - Default dry-run (`dry_run=True`) vs `--apply` (`dry_run=False`)
  - `--as-of-date` and `--promote-used-min` forwarding and end-to-end
    window/threshold gating through real `Memory.dream` on in-memory fakes
  - `--json` vs human-readable output formats
  - Validation & error handling: invalid `--as-of-date` / `--promote-used-min < 1` (exit 4),
    missing `DATABASE_URL` (exit 1 from make_memory), unexpected errors (exit 2)

Uses unittest + invented examples only (pytest-compatible without Postgres).
"""
from __future__ import annotations

import contextlib
import io
import json
import sys
import types
import unittest
from unittest.mock import patch


def _ensure_cli_importable():
    """Allow importing prospecta.cli.* in minimal environments without psycopg/pgvector."""
    try:
        import prospecta.memory  # noqa: F401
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


_ensure_cli_importable()

from prospecta.cli.__main__ import _build_parser, main  # noqa: E402
from prospecta.cli.dream import cmd_dream  # noqa: E402
from prospecta.dream import DreamProposal, DreamReport  # noqa: E402
from tests.test_memory_dream import _make_stub_memory  # noqa: E402


class _SpyMemory:
    def __init__(self, report: DreamReport | None = None, error: Exception | None = None):
        self.calls: list[dict] = []
        self._report = report or DreamReport(
            bank_id="harbour-notes",
            profile="task_domain",
            target_bank_id=None,
            dry_run=True,
            include_superseded=False,
            include_harmful=True,
            notes_scanned=2,
            notes_active=2,
            notes_superseded=0,
            notes_harmful=0,
            superseded_excluded=0,
            harmful_excluded=0,
            clusters_found=1,
            proposals=[
                DreamProposal(
                    proposal_id="prop-001",
                    kind="merge",
                    bank_id="harbour-notes",
                    target_bank_id=None,
                    action="merge_cluster",
                    reason="near_duplicate_cluster",
                    dry_run=True,
                    applied=False,
                    auto_apply_allowed=True,
                    blocked_reason=None,
                    evidence={"document_ids": ["doc-1", "doc-2"]},
                    provenance={"sources": ["notes/a.md", "notes/b.md"]},
                )
            ],
        )
        self._error = error

    def dream(self, **kwargs):
        self.calls.append(kwargs)
        if self._error is not None:
            raise self._error
        return self._report


class TestCliDreamParser(unittest.TestCase):
    def test_parser_defaults(self):
        parser = _build_parser()
        args = parser.parse_args(["dream"])
        self.assertEqual(args.command, "dream")
        self.assertFalse(args.apply)
        self.assertIsNone(args.target_bank)
        self.assertEqual(args.cosine_threshold, 0.90)
        self.assertEqual(args.jaccard_threshold, 0.85)
        self.assertEqual(args.promote_used_min, 1)
        self.assertEqual(args.limit, 500)
        self.assertFalse(args.include_superseded)
        self.assertTrue(args.include_harmful)
        self.assertIsNone(args.as_of_date)
        self.assertFalse(args.json)

    def test_parser_all_flags(self):
        parser = _build_parser()
        args = parser.parse_args(
            [
                "--bank",
                "inbox-staging",
                "dream",
                "--apply",
                "--target-bank",
                "harbour-notes",
                "--cosine-threshold",
                "0.92",
                "--jaccard-threshold",
                "0.80",
                "--promote-used-min",
                "3",
                "--limit",
                "120",
                "--include-superseded",
                "--no-include-harmful",
                "--as-of-date",
                "2026-04-15",
                "--json",
            ]
        )
        self.assertEqual(args.bank, "inbox-staging")
        self.assertTrue(args.apply)
        self.assertEqual(args.target_bank, "harbour-notes")
        self.assertEqual(args.cosine_threshold, 0.92)
        self.assertEqual(args.jaccard_threshold, 0.80)
        self.assertEqual(args.promote_used_min, 3)
        self.assertEqual(args.limit, 120)
        self.assertTrue(args.include_superseded)
        self.assertFalse(args.include_harmful)
        self.assertEqual(args.as_of_date, "2026-04-15")
        self.assertTrue(args.json)


class TestCliDreamDispatch(unittest.TestCase):
    def test_delegates_to_memory_dream_with_defaults(self):
        spy = _SpyMemory()
        out = io.StringIO()
        with (
            patch("prospecta.cli._common.make_memory", return_value=spy),
            contextlib.redirect_stdout(out),
        ):
            rc = main(["dream"])

        self.assertEqual(rc, 0)
        self.assertEqual(len(spy.calls), 1)
        self.assertEqual(
            spy.calls[0],
            {
                "target_bank_id": None,
                "dry_run": True,
                "cosine_threshold": 0.90,
                "jaccard_threshold": 0.85,
                "promote_used_min": 1,
                "limit": 500,
                "include_superseded": False,
                "include_harmful": True,
                "as_of_date": None,
            },
        )
        text = out.getvalue()
        self.assertIn("dream [dry-run] bank=harbour-notes profile=task_domain", text)
        self.assertIn("[merge] id=prop-001", text)

    def test_forwards_all_flags_and_emits_json(self):
        spy = _SpyMemory()
        out = io.StringIO()
        with (
            patch("prospecta.cli._common.make_memory", return_value=spy),
            contextlib.redirect_stdout(out),
        ):
            rc = main(
                [
                    "dream",
                    "--apply",
                    "--target-bank",
                    "main-notes",
                    "--cosine-threshold",
                    "0.93",
                    "--jaccard-threshold",
                    "0.88",
                    "--promote-used-min",
                    "4",
                    "--limit",
                    "250",
                    "--include-superseded",
                    "--no-include-harmful",
                    "--as-of-date",
                    "2026-05-01",
                    "--json",
                ]
            )

        self.assertEqual(rc, 0)
        self.assertEqual(
            spy.calls[0],
            {
                "target_bank_id": "main-notes",
                "dry_run": False,
                "cosine_threshold": 0.93,
                "jaccard_threshold": 0.88,
                "promote_used_min": 4,
                "limit": 250,
                "include_superseded": True,
                "include_harmful": False,
                "as_of_date": "2026-05-01",
            },
        )
        payload = json.loads(out.getvalue())
        self.assertEqual(payload["bank_id"], "harbour-notes")
        self.assertEqual(payload["summary"]["total_proposals"], 1)

    def test_end_to_end_with_memory_dream_as_of_date_and_promote_used_min(self):
        mem, state, _pool, _retained = _make_stub_memory("harbour-notes")
        state["banks"]["harbour-notes"]["profile_config"] = {"window": 7}
        for doc in state["documents"]:
            if doc["bank_id"] == "harbour-notes":
                doc["metadata"] = {"created_on": "2026-04-02"}

        out_future = io.StringIO()
        with (
            patch("prospecta.cli._common.make_memory", return_value=mem),
            contextlib.redirect_stdout(out_future),
        ):
            rc_future = main(["dream", "--as-of-date", "2026-06-01", "--json"])
        self.assertEqual(rc_future, 0)
        future_data = json.loads(out_future.getvalue())
        self.assertEqual(future_data["clusters_found"], 0)
        self.assertEqual(future_data["proposals"], [])

        out_in_window = io.StringIO()
        with (
            patch("prospecta.cli._common.make_memory", return_value=mem),
            contextlib.redirect_stdout(out_in_window),
        ):
            rc_in = main(["dream", "--as-of-date", "2026-04-06", "--json"])
        self.assertEqual(rc_in, 0)
        in_data = json.loads(out_in_window.getvalue())
        self.assertEqual(in_data["clusters_found"], 1)
        self.assertEqual(len(in_data["proposals"]), 3)

        staging_mem, s_state, _s_pool, _s_ret = _make_stub_memory("inbox-staging")
        s_state["accounting"][("inbox-staging", "66666666-6666-6666-6666-666666666666")][
            "verification_status"
        ] = "unverified"
        out_low = io.StringIO()
        with (
            patch("prospecta.cli._common.make_memory", return_value=staging_mem),
            contextlib.redirect_stdout(out_low),
        ):
            rc_low = main(["dream", "--promote-used-min", "2", "--json"])
        self.assertEqual(rc_low, 0)
        low_data = json.loads(out_low.getvalue())
        promotes_low = [p for p in low_data["proposals"] if p["kind"] == "promote_from_staging"]
        self.assertGreaterEqual(len(promotes_low), 1)

        out_high = io.StringIO()
        with (
            patch("prospecta.cli._common.make_memory", return_value=staging_mem),
            contextlib.redirect_stdout(out_high),
        ):
            rc_high = main(["dream", "--promote-used-min", "5", "--json"])
        self.assertEqual(rc_high, 0)
        high_data = json.loads(out_high.getvalue())
        promotes_high = [p for p in high_data["proposals"] if p["kind"] == "promote_from_staging"]
        self.assertEqual(promotes_high, [])

    def test_validation_and_error_handling(self):
        mem, _state, _pool, _retained = _make_stub_memory("harbour-notes")

        err_date = io.StringIO()
        with (
            patch("prospecta.cli._common.make_memory", return_value=mem),
            contextlib.redirect_stderr(err_date),
        ):
            rc_date = main(["dream", "--as-of-date", "not-a-date"])
        self.assertEqual(rc_date, 4)
        self.assertIn("as_of_date", err_date.getvalue())

        err_min = io.StringIO()
        with (
            patch("prospecta.cli._common.make_memory", return_value=mem),
            contextlib.redirect_stderr(err_min),
        ):
            rc_min = main(["dream", "--promote-used-min", "0"])
        self.assertEqual(rc_min, 4)
        self.assertIn("promote_used_min", err_min.getvalue())

        err_db = io.StringIO()
        with (
            patch.dict("os.environ", {"DATABASE_URL": ""}, clear=False),
            contextlib.redirect_stderr(err_db),
        ):
            args = _build_parser().parse_args(["dream"])
            args.database_url = None
            rc_db = cmd_dream(args)
        self.assertEqual(rc_db, 1)

        spy_err = _SpyMemory(error=RuntimeError("boom"))
        err_boom = io.StringIO()
        with (
            patch("prospecta.cli._common.make_memory", return_value=spy_err),
            contextlib.redirect_stderr(err_boom),
        ):
            rc_boom = main(["dream"])
        self.assertEqual(rc_boom, 2)
        self.assertIn("dream failed: boom", err_boom.getvalue())


if __name__ == "__main__":
    unittest.main()
