"""Tests for `--include-superseded` flag on `prospecta search` CLI.

Covers:
  - `_build_parser()` exposes `--include-superseded` on `search`, defaulting to False
  - `main(["search", ...])` forwards `include_superseded=False` by default and
    `include_superseded=True` when `--include-superseded` is passed (for both pretty
    and `--json` output)
  - `cmd_search` forwards `include_superseded` to `memory.search(...)`
  - Error handling when `memory.search` raises

Uses unittest + invented examples only (pytest-compatible without Postgres).
"""
from __future__ import annotations

import argparse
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

from prospecta.cli import _common  # noqa: E402
from prospecta.cli.__main__ import _build_parser, main  # noqa: E402
from prospecta.cli.search import cmd_search  # noqa: E402
from prospecta._types import RecalledMemory  # noqa: E402


class _FakeMemory:
    def __init__(self, *, results=None, error=None):
        self.calls = []
        self._results = results if results is not None else []
        self._error = error

    def search(self, query, **kwargs):
        self.calls.append((query, kwargs))
        if self._error is not None:
            raise self._error
        inc = bool(kwargs.get("include_superseded", False))
        return [r for r in self._results if inc or not r.source.startswith("superseded/")]


def _sample_results():
    return [
        RecalledMemory(
            content="Harbour lantern inspection passed on pier 4.",
            original_chunk="Harbour lantern inspection passed on pier 4.",
            source="active/lanterns.md",
            score=0.91,
            scores={"rrf": 0.91},
            metadata={},
            bank_id="harbour-notes",
            document_id="doc-active-1",
        ),
        RecalledMemory(
            content="Old lantern schedule replaced by winter notice.",
            original_chunk="Old lantern schedule replaced by winter notice.",
            source="superseded/lanterns-old.md",
            score=0.84,
            scores={"rrf": 0.84},
            metadata={},
            bank_id="harbour-notes",
            document_id="doc-superseded-1",
        ),
    ]


class TestCliSearchIncludeSuperseded(unittest.TestCase):
    def test_parser_default_and_flag(self):
        parser = _build_parser()
        args_default = parser.parse_args(["search", "harbour lanterns"])
        self.assertEqual(args_default.command, "search")
        self.assertEqual(args_default.query, "harbour lanterns")
        self.assertFalse(args_default.include_superseded)

        args_flag = parser.parse_args(["search", "harbour lanterns", "--include-superseded"])
        self.assertTrue(args_flag.include_superseded)

    def test_main_search_defaults_include_superseded_false(self):
        mem = _FakeMemory(results=_sample_results())
        stdout = io.StringIO()
        with patch.object(_common, "make_memory", return_value=mem), contextlib.redirect_stdout(stdout):
            rc = main(["search", "harbour lanterns", "--json"])

        self.assertEqual(rc, 0)
        self.assertEqual(len(mem.calls), 1)
        query, kwargs = mem.calls[0]
        self.assertEqual(query, "harbour lanterns")
        self.assertIs(kwargs["include_superseded"], False)
        payload = json.loads(stdout.getvalue())
        self.assertEqual([item["source"] for item in payload], ["active/lanterns.md"])

    def test_main_search_with_include_superseded_flag(self):
        mem = _FakeMemory(results=_sample_results())
        stdout = io.StringIO()
        with patch.object(_common, "make_memory", return_value=mem), contextlib.redirect_stdout(stdout):
            rc = main(["search", "harbour lanterns", "--include-superseded", "--json"])

        self.assertEqual(rc, 0)
        self.assertEqual(len(mem.calls), 1)
        query, kwargs = mem.calls[0]
        self.assertEqual(query, "harbour lanterns")
        self.assertIs(kwargs["include_superseded"], True)
        payload = json.loads(stdout.getvalue())
        self.assertEqual(
            [item["source"] for item in payload],
            ["active/lanterns.md", "superseded/lanterns-old.md"],
        )

    def test_cmd_search_without_attribute_defaults_false(self):
        mem = _FakeMemory(results=_sample_results())
        args = argparse.Namespace(
            query="harbour lanterns",
            limit=5,
            rrf_k=40,
            depth="deep",
            json=False,
        )
        stdout = io.StringIO()
        with patch.object(_common, "make_memory", return_value=mem), contextlib.redirect_stdout(stdout):
            rc = cmd_search(args)

        self.assertEqual(rc, 0)
        self.assertEqual(len(mem.calls), 1)
        _, kwargs = mem.calls[0]
        self.assertEqual(kwargs["limit"], 5)
        self.assertEqual(kwargs["rrf_k"], 40)
        self.assertEqual(kwargs["depth"], "deep")
        self.assertIs(kwargs["include_superseded"], False)
        self.assertIn("active/lanterns.md", stdout.getvalue())
        self.assertNotIn("superseded/lanterns-old.md", stdout.getvalue())

    def test_cmd_search_error_returns_2(self):
        mem = _FakeMemory(error=RuntimeError("boom"))
        args = argparse.Namespace(
            query="harbour lanterns",
            limit=10,
            rrf_k=60,
            depth=None,
            include_superseded=True,
            json=False,
        )
        stderr = io.StringIO()
        with patch.object(_common, "make_memory", return_value=mem), contextlib.redirect_stderr(stderr):
            rc = cmd_search(args)

        self.assertEqual(rc, 2)
        self.assertIn("error: search failed: boom", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
