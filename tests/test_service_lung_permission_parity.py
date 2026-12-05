"""Service tests for PermissionError -> lung scope mapping and bank serialization
parity in prospecta/service.py.

Uses in-memory fakes (unittest + invented examples only, no Postgres required).
"""
from __future__ import annotations

import datetime
import json
import sys
import threading
import types
import unittest
import urllib.error
import urllib.request
from contextlib import contextmanager
from types import SimpleNamespace


def _ensure_service_importable():
    """Allow importing prospecta.service in minimal environments without psycopg/pgvector."""
    try:
        import prospecta.service  # noqa: F401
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


_ensure_service_importable()

from prospecta.bank_defaults import validate_bank_profile, validate_profile_config  # noqa: E402
from prospecta.service import ApiError, Server, Service, make_handler  # noqa: E402


class _FakeCursor:
    def __init__(self, rows_map: dict[str, tuple]):
        self._rows = rows_map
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
                (r[0], r[7], r[8])
                for b in names
                if (r := self._rows.get(b)) is not None
            ]
        elif "from banks where bank_id =" in s or "where bank_id = %(bank_id)s" in s:
            key = params["bank_id"] if isinstance(params, dict) else params[0]
            self._one = self._rows.get(key)
        else:
            raise AssertionError(f"unexpected SQL in fake cursor: {sql}")

    def fetchone(self):
        return self._one

    def fetchall(self):
        return list(self._all)


class _FakeConn:
    def __init__(self, rows_map: dict[str, tuple]):
        self._rows = rows_map

    def cursor(self):
        return _FakeCursor(self._rows)

    def commit(self):
        pass

    def rollback(self):
        pass


class _FakePool:
    def __init__(self, rows_map: dict[str, tuple]):
        self._rows = rows_map

    @contextmanager
    def connection(self):
        yield _FakeConn(self._rows)


class _FakeMemory:
    def __init__(
        self,
        initial: dict[str, tuple[str, dict]] | None = None,
        *,
        recall_errors: dict[str, str] | None = None,
        expand_errors: dict[str, str] | None = None,
    ):
        self.default_bank_id = "main"
        self._default_bank_id = "main"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 32 for _ in texts]
        now = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)
        self.rows: dict[str, tuple] = {}
        for bid, (profile, cfg) in (initial or {"main": ("task_domain", {})}).items():
            self.rows[bid] = (bid, 32, None, None, None, now, now, profile, dict(cfg))
        self._pool = _FakePool(self.rows)
        self._recall_errors = dict(recall_errors or {})
        self._expand_errors = dict(expand_errors or {})
        self.created: list[tuple[str, dict]] = []

    def create_bank(
        self,
        bank_id: str,
        *,
        embedding_dim: int,
        embedding_model_id=None,
        mission=None,
        retain_mission=None,
        profile: str = "task_domain",
        profile_config: dict | None = None,
    ) -> None:
        validate_bank_profile(profile)
        validated = validate_profile_config(profile_config or {}, profile=profile)
        now = datetime.datetime(2026, 1, 2, tzinfo=datetime.timezone.utc)
        self.rows[bank_id] = (
            bank_id,
            embedding_dim,
            embedding_model_id,
            mission,
            retain_mission,
            now,
            now,
            profile,
            validated,
        )
        self.created.append((bank_id, dict(validated)))

    def set_profile_config(
        self,
        config: dict,
        bank_id: str | None = None,
        *,
        profile: str | None = None,
    ) -> None:
        target = bank_id or self.default_bank_id
        if target not in self.rows:
            raise ValueError(f"No such bank: {target!r}")
        row = self.rows[target]
        eff_profile = profile if profile is not None else row[7]
        if profile is not None:
            validate_bank_profile(profile)
        validated = validate_profile_config(config, profile=eff_profile)
        now = datetime.datetime(2026, 1, 3, tzinfo=datetime.timezone.utc)
        self.rows[target] = (
            row[0], row[1], row[2], row[3], row[4], row[5], now, eff_profile, validated
        )

    def recall(self, queries, *, limit=10, metadata_filter=None, **options):
        if self._default_bank_id in self._recall_errors:
            raise PermissionError(self._recall_errors[self._default_bank_id])
        return [
            SimpleNamespace(
                document_id="doc-1",
                source="notes/harbour",
                original_chunk="Harbour crane inspection note.",
                score=0.95,
                created_on="2026-01-10",
            )
        ]

    def expand_and_recall(self, task: str, *, kind: str = "task"):
        if self._default_bank_id in self._expand_errors:
            raise PermissionError(self._expand_errors[self._default_bank_id])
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
        try:
            return e.code, json.loads(e.read().decode("utf-8"))
        finally:
            e.close()


class TestServiceLungPermissionAndBankParity(unittest.TestCase):
    def test_lung_search_maps_memory_permission_error_to_scope(self):
        msg = "staging bank cannot be queried for recall: stage-inbox"
        mem = _FakeMemory(
            {"main": ("task_domain", {}), "stage-inbox": ("staging", {})},
            recall_errors={"stage-inbox": msg},
        )
        svc = Service(mem, None)

        out = svc.lung_memory({"op": "search", "query": "crane", "banks": ["stage-inbox"]})
        self.assertEqual(out["status"], "unavailable")
        self.assertEqual(out["reason"], "scope")
        self.assertEqual(out["detail"], msg)

        # Multi-bank search where second bank raises PermissionError also maps to scope
        out2 = svc.lung_memory({"op": "search", "query": "crane", "banks": ["main", "stage-inbox"]})
        self.assertEqual(out2["status"], "unavailable")
        self.assertEqual(out2["reason"], "scope")
        self.assertEqual(out2["detail"], msg)

    def test_lung_recall_maps_memory_permission_error_to_scope(self):
        msg = "task_domain bank cannot be queried for recall (recall_allowed=false): locked-ops"
        mem = _FakeMemory(
            {"main": ("task_domain", {}), "locked-ops": ("task_domain", {})},
            expand_errors={"locked-ops": msg},
        )
        svc = Service(mem, None)

        out = svc.lung_memory({"op": "recall", "task": "check lamps", "banks": ["locked-ops"]})
        self.assertEqual(out["status"], "unavailable")
        self.assertEqual(out["reason"], "scope")
        self.assertEqual(out["detail"], msg)

    def test_http_lung_search_permission_error_returns_200_unavailable_scope(self):
        msg = "staging bank cannot be queried for recall: stage-inbox"
        mem = _FakeMemory(
            {"main": ("task_domain", {}), "stage-inbox": ("staging", {})},
            recall_errors={"stage-inbox": msg},
        )
        svc = Service(mem, None)
        srv = Server(("127.0.0.1", 0), make_handler(svc, None))
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            base = f"http://127.0.0.1:{srv.server_address[1]}"
            st, reply = _post(base, "/lung-memory/1", {
                "op": "search",
                "query": "crane",
                "banks": ["stage-inbox"],
            })
            self.assertEqual(st, 200)
            self.assertEqual(reply["status"], "unavailable")
            self.assertEqual(reply["reason"], "scope")
            self.assertEqual(reply["detail"], msg)
        finally:
            srv.shutdown()
            srv.server_close()

    def test_create_bank_and_set_bank_profile_share_read_bank_dict_helper(self):
        mem = _FakeMemory({"main": ("task_domain", {})})
        svc = Service(mem, None)

        created = svc.create_bank({
            "bank_id": "harbour-stage",
            "profile": "staging",
            "profile_config": {"promote_to": "main"},
            "mission": "Collect dock logs",
        })
        self.assertEqual(created["bank"]["bank_id"], "harbour-stage")
        self.assertEqual(created["bank"]["profile"], "staging")
        self.assertEqual(created["bank"]["profile_config"], {"promote_to": "main"})
        self.assertEqual(created["bank"]["mission"], "Collect dock logs")
        self.assertIsNotNone(created["bank"]["created_at"])

        updated = svc.set_bank_profile({
            "bank_id": "harbour-stage",
            "profile": "task_domain",
            "profile_config": {"recall_allowed": True},
        })
        self.assertEqual(updated["bank"]["bank_id"], "harbour-stage")
        self.assertEqual(updated["bank"]["profile"], "task_domain")
        self.assertEqual(updated["bank"]["profile_config"], {"recall_allowed": True})

        with self.assertRaises(ApiError) as ctx:
            svc._read_bank_dict("missing-bank")
        self.assertEqual(ctx.exception.status, 404)


if __name__ == "__main__":
    unittest.main()
