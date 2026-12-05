"""Service tests for effective_profile_config recall_allowed on /lung-memory/1 and
include_superseded on /lookup (PROSPECTA-P0).

Uses in-memory fakes (unittest + invented examples only, no Postgres required).
"""
from __future__ import annotations

import datetime
import json
import threading
import unittest
import urllib.error
import urllib.request
from contextlib import contextmanager
from types import SimpleNamespace

from prospecta.service import ApiError, Server, Service, make_handler


class _FakeCursor:
    def __init__(self, banks: dict[str, tuple[str, dict]]):
        self._banks = banks
        self._one = None
        self._all = []

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        s = " ".join(sql.split()).lower()
        self._one = None
        self._all = []
        if "from banks where bank_id = any" in s:
            names = params[0]
            self._all = [
                (b, self._banks[b][0], self._banks[b][1])
                for b in names
                if b in self._banks
            ]
        elif "from banks where bank_id =" in s:
            key = params["bank_id"] if isinstance(params, dict) else params[0]
            if key in self._banks:
                now = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)
                profile, cfg = self._banks[key]
                self._one = (key, 32, None, None, None, now, now, profile, cfg)
        else:
            raise AssertionError(f"unexpected SQL in fake cursor: {sql}")

    def fetchone(self):
        return self._one

    def fetchall(self):
        return list(self._all)


class _FakeConn:
    def __init__(self, banks: dict[str, tuple[str, dict]]):
        self._banks = banks

    def cursor(self):
        return _FakeCursor(self._banks)

    def commit(self):
        pass

    def rollback(self):
        pass


class _FakePool:
    def __init__(self, banks: dict[str, tuple[str, dict]]):
        self._banks = banks

    @contextmanager
    def connection(self):
        yield _FakeConn(self._banks)


class _FakeMemory:
    def __init__(self, banks: dict[str, tuple[str, dict]] | None = None):
        self.default_bank_id = "main"
        self._default_bank_id = "main"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 32 for _ in texts]
        self.banks = dict(banks or {"main": ("task_domain", {})})
        self._pool = _FakePool(self.banks)
        self.recall_calls: list[tuple[str, list[str], dict]] = []
        self.task_calls: list[tuple[str, dict]] = []
        self.expand_calls: list[tuple[str, str, str]] = []

    def recall(self, queries, *, limit=10, metadata_filter=None, **options):
        self.recall_calls.append((self._default_bank_id, list(queries), dict(options)))
        inc = bool(options.get("include_superseded", False))
        hits = [
            SimpleNamespace(
                document_id="doc-active",
                source="notes/active",
                original_chunk="Harbor crane active note.",
                score=0.9,
                created_on="2026-01-10",
                match_kind="hybrid",
                exact_snippet=None,
                relevance_score=0.9,
                metadata={"kind": "note", "record_id": "rec-active", "revision": 1},
            )
        ]
        if inc:
            hits.append(
                SimpleNamespace(
                    document_id="doc-sup",
                    source="notes/superseded",
                    original_chunk="Harbor crane superseded note.",
                    score=0.8,
                    created_on="2026-01-05",
                    match_kind="hybrid",
                    exact_snippet=None,
                    relevance_score=0.8,
                    metadata={"kind": "note", "record_id": "rec-sup", "revision": 1},
                )
            )
        return hits

    def recall_for_task(self, *, title: str, ask: str, done=None, project=None, max_tokens=0, **options):
        self.task_calls.append((self._default_bank_id, dict(options)))
        return SimpleNamespace(
            queries=[ask],
            block="1. Harbor crane context.",
            searches=[],
            items=[],
            fallbacks=[],
            error=None,
        )

    def expand_and_recall(self, task: str, *, kind: str = "task"):
        self.expand_calls.append((self._default_bank_id, task, kind))
        return SimpleNamespace(error=None, deadline_hit=False, items=[])


def _post(base: str, path: str, body: dict) -> tuple[int, dict]:
    req = urllib.request.Request(
        base + path,
        data=json.dumps(body).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read().decode("utf-8"))


class TestServiceProfilePolicy(unittest.TestCase):
    def test_lung_recall_enforces_effective_recall_allowed_policy(self):
        mem = _FakeMemory({
            "main": ("task_domain", {}),
            "domain-disabled": ("task_domain", {"recall_allowed": False}),
            "exp-disabled": ("lived_experience", {"recall_allowed": False}),
            "stage-default": ("staging", {}),
            "stage-override": ("staging", {"recall_allowed": True}),
        })
        svc = Service(mem, None)

        # task_domain with recall_allowed=False is refused
        out1 = svc.lung_memory({"op": "recall", "task": "check lamps", "banks": ["domain-disabled"]})
        self.assertEqual(out1["status"], "unavailable")
        self.assertEqual(out1["reason"], "scope")
        self.assertIn("domain-disabled", out1["detail"])
        self.assertIn("recall_allowed=false", out1["detail"])

        # lived_experience with recall_allowed=False is refused even if paired with an allowed bank
        out2 = svc.lung_memory({"op": "recall", "task": "check lamps", "banks": ["main", "exp-disabled"]})
        self.assertEqual(out2["status"], "unavailable")
        self.assertEqual(out2["reason"], "scope")
        self.assertIn("exp-disabled", out2["detail"])

        # staging default (recall_allowed=False) is refused
        out3 = svc.lung_memory({"op": "recall", "task": "check lamps", "banks": ["stage-default"]})
        self.assertEqual(out3["status"], "unavailable")
        self.assertEqual(out3["reason"], "scope")
        self.assertEqual(out3["detail"], "staging bank cannot be attached for recall: stage-default")

        # No expand_and_recall calls happened while refused
        self.assertEqual(mem.expand_calls, [])

        # staging with recall_allowed=True override is allowed
        out4 = svc.lung_memory({"op": "recall", "task": "check lamps", "banks": ["stage-override"]})
        self.assertEqual(out4["status"], "ok")
        self.assertEqual([c[0] for c in mem.expand_calls], ["stage-override"])

        # Direct search does not enforce recall_allowed=False
        out5 = svc.lung_memory({"op": "search", "query": "crane", "banks": ["domain-disabled"]})
        self.assertEqual(out5["status"], "ok")

    def test_lookup_exposes_include_superseded_and_validates_bool(self):
        mem = _FakeMemory({"main": ("task_domain", {})})
        svc = Service(mem, None)

        # Default: include_superseded is not set (or False) -> only active note returned
        res_default = svc.lookup({"questions": ["harbor crane"]})
        self.assertEqual([r["record_id"] for r in res_default["results"][0]["results"]], ["rec-active"])
        self.assertNotIn("include_superseded", mem.recall_calls[-1][2])

        # Explicit false -> forwarded as False, only active note returned
        res_false = svc.lookup({"questions": ["harbor crane"], "include_superseded": False})
        self.assertEqual([r["record_id"] for r in res_false["results"][0]["results"]], ["rec-active"])
        self.assertIs(mem.recall_calls[-1][2]["include_superseded"], False)

        # Explicit true -> forwarded as True, both active and superseded returned
        res_true = svc.lookup({"questions": ["harbor crane"], "include_superseded": True})
        self.assertEqual(
            [r["record_id"] for r in res_true["results"][0]["results"]],
            ["rec-active", "rec-sup"],
        )
        self.assertIs(mem.recall_calls[-1][2]["include_superseded"], True)

        # Task lookup forwards include_superseded too
        svc.lookup({"task": {"title": "Lamps", "ask": "Check harbor lamps"}, "include_superseded": True})
        self.assertIs(mem.task_calls[-1][1]["include_superseded"], True)

        # Non-bool rejected with 400 ApiError
        for bad in ("true", 1, 0, None, []):
            with self.assertRaises(ApiError) as ctx:
                svc.lookup({"questions": ["harbor crane"], "include_superseded": bad})
            self.assertEqual(ctx.exception.status, 400)
            self.assertIn("include_superseded", ctx.exception.message)

    def test_http_lookup_and_lung_policy(self):
        mem = _FakeMemory({
            "main": ("task_domain", {}),
            "domain-disabled": ("task_domain", {"recall_allowed": False}),
        })
        svc = Service(mem, None)
        srv = Server(("127.0.0.1", 0), make_handler(svc, None))
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            base = f"http://127.0.0.1:{srv.server_address[1]}"

            st, body = _post(base, "/lookup", {"questions": ["harbor crane"], "include_superseded": True})
            self.assertEqual(st, 200)
            self.assertEqual(
                [r["record_id"] for r in body["results"][0]["results"]],
                ["rec-active", "rec-sup"],
            )

            st_bad, err = _post(base, "/lookup", {"questions": ["harbor crane"], "include_superseded": "yes"})
            self.assertEqual(st_bad, 400)
            self.assertIn("include_superseded", err["error"])

            st_lung, lung_reply = _post(
                base,
                "/lung-memory/1",
                {"op": "recall", "task": "check lamps", "banks": ["domain-disabled"]},
            )
            self.assertEqual(st_lung, 200)
            self.assertEqual(lung_reply["status"], "unavailable")
            self.assertEqual(lung_reply["reason"], "scope")
            self.assertIn("domain-disabled", lung_reply["detail"])
        finally:
            srv.shutdown()
            srv.server_close()


if __name__ == "__main__":
    unittest.main()
