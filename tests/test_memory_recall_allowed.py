"""Unit tests for effective_profile_config recall_allowed enforcement in Memory read paths.

Offline unit tests (Tier 1, no Postgres required) using unittest + in-memory fakes
to verify:
  1. `Memory.search`, `Memory.recall`, and `Memory.ask` raise `PermissionError`
     when the target bank's `effective_profile_config["recall_allowed"]` is False
     (including `staging` banks by default, or `task_domain` / `lived_experience`
     with `recall_allowed=False` override), before touching Stage 1 / LLM.
  2. `Memory.expand_and_recall` and `Memory.recall_for_task` preserve the P7/P22
     "never raises" contract: when `recall_allowed` is False they return an
     `ExpandedRecall` with empty `block`/`items` and a descriptive `error`
     without calling `run_expansion`.
  3. Banks with `recall_allowed=True` (default `task_domain`, `lived_experience`,
     or `staging` with `{"recall_allowed": True}` override) proceed normally.
  4. Missing banks (`No such bank: ...` from `bank_profile`) do not block read
     paths (preserving existing fake-pool unit tests).

Invented examples only.
"""
from __future__ import annotations

import datetime
import sys
import types
import unittest
from contextlib import contextmanager
from unittest.mock import patch


def _ensure_memory_importable():
    """Allow importing prospecta.memory in minimal environments without psycopg/pgvector."""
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
    if "jinja2" not in sys.modules:
        jinja2_stub = types.ModuleType("jinja2")
        jinja2_stub.Environment = lambda *a, **kw: types.SimpleNamespace(get_template=lambda name: None)
        jinja2_stub.FileSystemLoader = lambda *a, **kw: None
        jinja2_stub.StrictUndefined = object
        sys.modules["jinja2"] = jinja2_stub


_ensure_memory_importable()

import prospecta._expand_run  # noqa: E402
from prospecta._types import ExpandedRecall  # noqa: E402
from prospecta.memory import Memory  # noqa: E402


class _FakeBankCursor:
    def __init__(self, banks: dict[str, tuple[str, dict]]):
        self._banks = banks
        self._one = None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        s = " ".join(sql.split()).lower()
        self._one = None
        if "from banks" in s and "where bank_id = %(bank_id)s" in s:
            key = (params or {}).get("bank_id")
            if key in self._banks:
                now = datetime.datetime(2026, 3, 1, 9, 0, 0, tzinfo=datetime.timezone.utc)
                profile, cfg = self._banks[key]
                self._one = (key, 64, "stub-embed", None, None, now, now, profile, cfg)
        else:
            raise AssertionError(f"unexpected SQL: {sql}")

    def fetchone(self):
        return self._one


class _FakeConn:
    def __init__(self, banks: dict[str, tuple[str, dict]]):
        self._banks = banks

    def cursor(self):
        return _FakeBankCursor(self._banks)

    def rollback(self):
        return None


class _FakePool:
    def __init__(self, banks: dict[str, tuple[str, dict]]):
        self._banks = banks

    @contextmanager
    def connection(self):
        yield _FakeConn(self._banks)


def _make_memory(banks: dict[str, tuple[str, dict]], bank_id: str) -> Memory:
    mem = Memory.__new__(Memory)
    mem._pool = _FakePool(banks)
    mem._default_bank_id = bank_id
    mem._shadow_bank_id = None
    mem._shadow_embed = None
    mem._embed = lambda texts: [[0.1, 0.2, 0.3, 0.4] for _ in texts]
    mem._llm = lambda messages: "not in memory"
    mem._synth_llm = None
    mem._jev = None
    mem._rerank_transport = None
    mem._reranker_model = None
    mem._decision_model = None
    mem._tracer = lambda *args, **kwargs: None
    return mem


class MemoryRecallAllowedTests(unittest.TestCase):
    def setUp(self):
        self.banks = {
            "main": ("task_domain", {}),
            "journal": ("lived_experience", {}),
            "stage-default": ("staging", {}),
            "stage-override": ("staging", {"recall_allowed": True}),
            "domain-disabled": ("task_domain", {"recall_allowed": False}),
            "exp-disabled": ("lived_experience", {"recall_allowed": False}),
        }

    def test_search_refuses_recall_allowed_false_banks(self):
        for bank_id, expected_substr in (
            ("stage-default", "staging bank cannot be queried for recall: stage-default"),
            ("domain-disabled", "task_domain bank cannot be queried for recall (recall_allowed=false): domain-disabled"),
            ("exp-disabled", "lived_experience bank cannot be queried for recall (recall_allowed=false): exp-disabled"),
        ):
            mem = _make_memory(self.banks, bank_id)
            with self.assertRaises(PermissionError) as ctx:
                mem.search("harbour lamps")
            self.assertEqual(str(ctx.exception), expected_substr)

    def test_recall_refuses_recall_allowed_false_banks(self):
        for bank_id, expected_substr in (
            ("stage-default", "staging bank cannot be queried for recall: stage-default"),
            ("domain-disabled", "recall_allowed=false"),
            ("exp-disabled", "recall_allowed=false"),
        ):
            mem = _make_memory(self.banks, bank_id)
            with self.assertRaises(PermissionError) as ctx:
                mem.recall(["harbour lamps"])
            self.assertIn(expected_substr, str(ctx.exception))

    def test_ask_refuses_recall_allowed_false_banks(self):
        for bank_id in ("stage-default", "domain-disabled", "exp-disabled"):
            mem = _make_memory(self.banks, bank_id)
            with self.assertRaises(PermissionError) as ctx:
                mem.ask("What happened to the harbour lamps?")
            self.assertIn(bank_id, str(ctx.exception))

    def test_expand_and_recall_and_recall_for_task_never_raise_on_refusal(self):
        for bank_id, expected_substr in (
            ("stage-default", "staging bank cannot be queried for recall: stage-default"),
            ("domain-disabled", "task_domain bank cannot be queried for recall (recall_allowed=false): domain-disabled"),
            ("exp-disabled", "lived_experience bank cannot be queried for recall (recall_allowed=false): exp-disabled"),
        ):
            mem = _make_memory(self.banks, bank_id)
            with patch("prospecta._expand_run.run_expansion") as mock_run:
                res_chat = mem.expand_and_recall("harbour lamps", gate=False)
                res_task = mem.recall_for_task(title="Lamps", ask="Check harbour lamps")
            mock_run.assert_not_called()
            for res in (res_chat, res_task):
                self.assertIsInstance(res, ExpandedRecall)
                self.assertEqual(res.block, "")
                self.assertEqual(res.items, [])
                self.assertEqual(res.error, expected_substr)

    def test_expand_and_recall_never_raises_if_bank_profile_errors(self):
        mem = _make_memory(self.banks, "main")
        with patch.object(mem, "bank_profile", side_effect=RuntimeError("db down")):
            res = mem.expand_and_recall("harbour lamps", gate=False)
        self.assertIsInstance(res, ExpandedRecall)
        self.assertEqual(res.block, "")
        self.assertEqual(res.items, [])
        self.assertIn("RuntimeError: db down", res.error or "")

    def test_allowed_banks_proceed_through_read_paths(self):
        for bank_id in ("main", "journal", "stage-override", "missing-bank"):
            mem = _make_memory(self.banks, bank_id)
            self.assertIsNone(mem._recall_allowed_error())
            with patch("prospecta._expand_run.run_expansion") as mock_run:
                mock_run.return_value = ExpandedRecall(
                    kind="chat", block="ok", items=[], searches=[], runs=[],
                )
                got = mem.expand_and_recall("harbour lamps", gate=False)
            mock_run.assert_called_once()
            self.assertIsNone(got.error)
            self.assertEqual(got.block, "ok")


if __name__ == "__main__":
    unittest.main()
