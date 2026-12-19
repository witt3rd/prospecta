"""Bank profiles (migration 0021): task_domain | lived_experience | staging + profile_config,
exposed via `prospecta create-bank --profile`, `GET/POST /banks`, and refused on
`POST /lookup` recall when a staging bank is attached. Invented examples only."""
from __future__ import annotations

import re
from pathlib import Path

import pytest

from prospecta import bank_defaults

MIGRATION_0021 = (
    Path(__file__).resolve().parent.parent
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
