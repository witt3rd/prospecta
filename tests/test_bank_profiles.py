"""Bank profiles (migration 0021): task_domain | lived_experience | staging + profile_config,
exposed via `prospecta create-bank --profile`, `GET/POST /banks`, and refused on
`POST /lung-memory/1` recall when a staging bank is attached. Invented examples only."""
from __future__ import annotations

import argparse
import datetime
import json
import re
import threading
import urllib.error
import urllib.request
from contextlib import contextmanager
from pathlib import Path
from types import SimpleNamespace

import pytest

from prospecta import bank_defaults
from prospecta.cli.__main__ import _build_parser
from prospecta.service import ApiError, Server, Service, make_handler

MIGRATION_0021 = (
    Path(__file__).resolve().parent.parent
    / "prospecta"
    / "db"
    / "migrations"
    / "0021_bank_profiles.sql"
)


# ------------------------------------------------------------------ migration & defaults (Tier 1)

def test_migration_0021_adds_profile_and_profile_config():
    sql = MIGRATION_0021.read_text(encoding="utf-8")
    norm = " ".join(re.sub(r"--[^\\n]*", "", sql).split()).lower()
    assert "alter table banks add column if not exists profile text not null default 'task_domain'" in norm
    assert "check (profile in ('task_domain', 'lived_experience', 'staging'))" in norm
    assert "alter table banks add column if not exists profile_config jsonb not null default '{}'::jsonb" in norm


def test_bank_profile_defaults_and_validation():
    assert bank_defaults.BANK_PROFILES == ("task_domain", "lived_experience", "staging")
    assert bank_defaults.DEFAULT_BANK_PROFILE == "task_domain"
    assert bank_defaults.NEW_BANK_PROFILE_CONFIG == {}
    for p in bank_defaults.BANK_PROFILES:
        assert bank_defaults.validate_bank_profile(p) == p
    for bad in ("", "unknown", "STAGING", None, 123):
        with pytest.raises(ValueError):
            bank_defaults.validate_bank_profile(bad)


def test_cli_create_bank_exposes_profile_flag():
    parser = _build_parser()
    default_args = parser.parse_args(["create-bank", "--id", "b1", "--embedding-dim", "32"])
    assert default_args.profile == "task_domain"
    for p in ("task_domain", "lived_experience", "staging"):
        parsed = parser.parse_args(["create-bank", "--id", "b1", "--embedding-dim", "32", "--profile", p])
        assert parsed.profile == p
    with pytest.raises(SystemExit):
        parser.parse_args(["create-bank", "--id", "b1", "--embedding-dim", "32", "--profile", "bogus"])


def test_run_create_bank_passes_profile_to_memory(monkeypatch, capsys):
    from prospecta.cli import bank as cli_bank

    calls = []

    class FakeMemory:
        def __init__(self, *, database_url, bank_id):
            self.database_url = database_url
            self.bank_id = bank_id

        def create_bank(self, bank_id, **kwargs):
            calls.append((bank_id, kwargs))

        def close(self):
            pass

    monkeypatch.setattr(cli_bank, "Memory", FakeMemory)
    args = argparse.Namespace(
        database_url="postgres://u:p@localhost/db",
        id="notes-staging",
        embedding_dim=32,
        embedding_model_id=None,
        mission=None,
        retain_mission=None,
        profile="staging",
    )
    assert cli_bank.run_create_bank(args) == 0
    assert calls == [(
        "notes-staging",
        {
            "embedding_dim": 32,
            "embedding_model_id": None,
            "mission": None,
            "retain_mission": None,
            "profile": "staging",
        },
    )]
    assert "profile=staging" in capsys.readouterr().out


# ------------------------------------------------------------------ service unit tests (no DB)

class _FakeCursor:
    def __init__(self, rows_map: dict):
        self._rows = rows_map
        self._result = []
        self._one = None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        s = " ".join(sql.split()).lower()
        if "from banks order by bank_id" in s:
            self._result = [self._rows[k] for k in sorted(self._rows)]
            self._one = None
        elif "from banks where bank_id = any" in s:
            names = params[0]
            self._result = [(k, self._rows[k][7], self._rows[k][8]) for k in names if k in self._rows]
            self._one = None
        elif "from banks where bank_id =" in s:
            key = params["bank_id"] if isinstance(params, dict) else params[0]
            self._one = self._rows.get(key)
            self._result = [self._one] if self._one is not None else []
        else:
            raise AssertionError(f"unexpected SQL in fake cursor: {sql}")

    def fetchall(self):
        return list(self._result)

    def fetchone(self):
        return self._one


class _FakeConn:
    def __init__(self, rows_map: dict):
        self._rows = rows_map

    def cursor(self):
        return _FakeCursor(self._rows)

    def rollback(self):
        pass


class _FakePool:
    def __init__(self, rows_map: dict):
        self._rows = rows_map

    @contextmanager
    def connection(self):
        yield _FakeConn(self._rows)


class _FakeMemory:
    def __init__(self, initial_banks: dict | None = None):
        self.default_bank_id = "main"
        self._default_bank_id = "main"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 32 for _ in texts]
        self.rows = dict(initial_banks or {})
        self._pool = _FakePool(self.rows)
        self.expand_calls = []

    def create_bank(
        self,
        bank_id: str,
        *,
        embedding_dim: int,
        embedding_model_id: str | None = None,
        mission: str | None = None,
        retain_mission: str | None = None,
        profile: str = bank_defaults.DEFAULT_BANK_PROFILE,
        profile_config: dict | None = None,
    ) -> None:
        bank_defaults.validate_bank_profile(profile)
        now = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)
        if bank_id in self.rows:
            if self.rows[bank_id][1] != embedding_dim:
                from prospecta.memory import BankConfigConflict
                raise BankConfigConflict(f"dim mismatch for {bank_id}")
            return
        self.rows[bank_id] = (
            bank_id,
            embedding_dim,
            embedding_model_id,
            mission,
            retain_mission,
            now,
            now,
            profile,
            profile_config if profile_config is not None else {},
        )

    def expand_and_recall(self, task: str, kind: str = "task"):
        self.expand_calls.append((self._default_bank_id, task, kind))
        return SimpleNamespace(error=None, deadline_hit=False, items=[])


def _http_call(base: str, method: str, path: str, body: dict | None = None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(base + path, data=data, method=method)
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, json.loads(resp.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def test_http_get_and_post_banks_expose_profile_and_profile_config():
    mem = _FakeMemory()
    mem.create_bank("main", embedding_dim=32)
    svc = Service(mem, None)
    srv = Server(("127.0.0.1", 0), make_handler(svc, None))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{srv.server_address[1]}"
    try:
        st, out = _http_call(base, "POST", "/banks", {
            "bank_id": "exp-bank",
            "profile": "lived_experience",
            "profile_config": {"retention_days": 30},
        })
        assert st == 200
        assert out["bank"]["bank_id"] == "exp-bank"
        assert out["bank"]["profile"] == "lived_experience"
        assert out["bank"]["profile_config"] == {"retention_days": 30}

        st, listed = _http_call(base, "GET", "/banks")
        assert st == 200
        by_id = {b["bank_id"]: b for b in listed["banks"]}
        assert by_id["main"]["profile"] == "task_domain"
        assert by_id["main"]["profile_config"] == {}
        assert by_id["exp-bank"]["profile"] == "lived_experience"
        assert by_id["exp-bank"]["profile_config"] == {"retention_days": 30}

        st, bad = _http_call(base, "POST", "/banks", {"bank_id": "bad-p", "profile": "invalid"})
        assert st == 400 and "profile" in bad["error"].lower()

        st, bad_cfg = _http_call(base, "POST", "/banks", {"bank_id": "bad-c", "profile_config": []})
        assert st == 400 and "profile_config" in bad_cfg["error"]
    finally:
        srv.shutdown()
        srv.server_close()


def test_lung_memory_recall_refuses_staging_bank_before_running():
    mem = _FakeMemory()
    mem.create_bank("domain-a", embedding_dim=32, profile="task_domain")
    mem.create_bank("exp-b", embedding_dim=32, profile="lived_experience")
    mem.create_bank("stage-c", embedding_dim=32, profile="staging")
    svc = Service(mem, None)

    # Staging bank alone -> unavailable scope, expand_and_recall never called
    reply = svc.lung_memory({"op": "recall", "task": "check lamps", "banks": ["stage-c"]})
    assert reply["status"] == "unavailable"
    assert reply["reason"] == "scope"
    assert "stage-c" in reply["detail"]
    assert mem.expand_calls == []

    # Mixed with a valid bank -> still refused before any recall runs
    reply2 = svc.lung_memory({"op": "recall", "task": "check lamps", "banks": ["domain-a", "stage-c"]})
    assert reply2["status"] == "unavailable"
    assert reply2["reason"] == "scope"
    assert "stage-c" in reply2["detail"]
    assert mem.expand_calls == []

    # task_domain and lived_experience are allowed on recall
    ok = svc.lung_memory({"op": "recall", "task": "check lamps", "banks": ["domain-a", "exp-b"]})
    assert ok["status"] == "ok"
    assert [c[0] for c in mem.expand_calls] == ["domain-a", "exp-b"]

    # Direct search is not refused on staging banks (only recall refuses staging)
    # (recall_for_search uses mem.recall, tested via _lung_need_banks allow_staging=True)
    svc._lung_need_banks(["stage-c"], allow_staging=True)


def test_http_lung_memory_recall_refuses_staging_bank():
    mem = _FakeMemory()
    mem.create_bank("stage-http", embedding_dim=32, profile="staging")
    svc = Service(mem, None)
    srv = Server(("127.0.0.1", 0), make_handler(svc, None))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{srv.server_address[1]}"
    try:
        st, reply = _http_call(base, "POST", "/lung-memory/1", {
            "op": "recall",
            "task": "check lamps",
            "banks": ["stage-http"],
        })
        assert st == 200
        assert reply == {
            "status": "unavailable",
            "reason": "scope",
            "detail": "staging bank cannot be attached for recall: stage-http",
            "retention": "unattested",
        }
        assert mem.expand_calls == []
    finally:
        srv.shutdown()
        srv.server_close()


# ------------------------------------------------------------------ Postgres-backed tests

def test_db_migration_0021_and_roundtrip(fresh_db):
    import psycopg
    from tests._stub_embedder import EMBED_DIM, stub_embed
    from prospecta.memory import Memory

    m = Memory(database_url=fresh_db, bank_id="default-p", embed=stub_embed)
    try:
        m.create_bank("default-p", embedding_dim=EMBED_DIM)
        m.create_bank("exp-p", embedding_dim=EMBED_DIM, profile="lived_experience",
                      profile_config={"window": 7})
        m.create_bank("stage-p", embedding_dim=EMBED_DIM, profile="staging")
        with psycopg.connect(fresh_db) as c:
            rows = dict(c.execute(
                "SELECT bank_id, (profile, profile_config) FROM banks ORDER BY bank_id"
            ).fetchall())
        assert rows["default-p"] == ("task_domain", {})
        assert rows["exp-p"] == ("lived_experience", {"window": 7})
        assert rows["stage-p"] == ("staging", {})

        svc = Service(m, None)
        out = svc.lung_memory({"op": "recall", "task": "harbour lamps", "banks": ["stage-p"]})
        assert out["status"] == "unavailable" and out["reason"] == "scope"
    finally:
        m.close()
