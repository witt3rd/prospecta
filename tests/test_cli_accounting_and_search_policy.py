"""Search policy refusal."""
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
from prospecta.cli.__main__ import main  # noqa: E402
from prospecta.cli.search import cmd_search  # noqa: E402


class _SearchPolicyMemory:
    def __init__(self, error):
        self.calls = []
        self._error = error

    def search(self, query, **kwargs):
        self.calls.append((query, kwargs))
        raise self._error


class TestCliSearchRecallAllowedRefusal(unittest.TestCase):
    def test_main_search_permission_error_returns_3(self):
        mem = _SearchPolicyMemory(
            PermissionError("staging bank cannot be queried for recall: stage-notes")
        )
        stderr = io.StringIO()
        with patch.object(_common, "make_memory", return_value=mem), contextlib.redirect_stderr(stderr):
            rc = main(["search", "harbour lanterns", "--json"])

        self.assertEqual(rc, 3)
        err = stderr.getvalue()
        self.assertIn("error: staging bank cannot be queried for recall: stage-notes", err)
        self.assertNotIn("search failed:", err)

    def test_cmd_search_recall_allowed_false_returns_3(self):
        mem = _SearchPolicyMemory(
            PermissionError("task_domain bank cannot be queried for recall (recall_allowed=false): locked-notes")
        )
        args = argparse.Namespace(
            query="harbour lanterns",
            limit=10,
            rrf_k=60,
            depth=None,
            include_superseded=False,
            json=False,
        )
        stderr = io.StringIO()
        with patch.object(_common, "make_memory", return_value=mem), contextlib.redirect_stderr(stderr):
            rc = cmd_search(args)

        self.assertEqual(rc, 3)
        err = stderr.getvalue()
        self.assertIn(
            "error: task_domain bank cannot be queried for recall (recall_allowed=false): locked-notes",
            err,
        )
        self.assertNotIn("search failed:", err)


if __name__ == "__main__":
    unittest.main()
