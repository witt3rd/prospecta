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

















# ------------------------------------------------------------------ Postgres-backed tests

