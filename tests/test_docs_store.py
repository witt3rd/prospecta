"""Migration 0023 (doc_heads, document_revisions, scoped content_hash) and reverse-delta docs_store."""
from __future__ import annotations

import re
from pathlib import Path

import pytest

from prospecta.docs_store import (
    apply_reverse_delta,
    compute_reverse_delta,
    sha256_text,
)

MIGRATION_0023 = (
    Path(__file__).resolve().parent.parent
    / "db"
    / "migrations"
    / "0023_versioned_docs.sql"
)


# ------------------------------------------------------------------ Migration 0023 (Tier 1)


def test_migration_0023_defines_doc_heads_revisions_and_scoped_content_hash():
    sql = MIGRATION_0023.read_text(encoding="utf-8")
    norm = " ".join(re.sub(r"--[^\n]*", "", sql).split()).lower()
    assert "add column if not exists versioned boolean not null default false" in norm
    assert "drop constraint if exists documents_bank_id_content_hash_key" in norm
    assert "create unique index if not exists documents_bank_unversioned_content_hash_uidx" in norm
    assert "where versioned = false" in norm
    assert "create unique index if not exists documents_bank_versioned_source_uidx" in norm
    assert "where versioned = true" in norm
    assert "create table if not exists doc_heads" in norm
    assert "create table if not exists document_revisions" in norm
    assert "reverse_delta" in norm
    assert "content_sha256" in norm


# ------------------------------------------------------------------ Lean FFI reverse-delta (Tier 1)


@pytest.mark.parametrize(
    "old_text,new_text",
    [
        ("", ""),
        ("", "hello\nworld\n"),
        ("hello\nworld\n", ""),
        ("line 1\nline 2\nline 3\n", "line 1\nline TWO\nline 3\n"),
        ("no trailing newline", "no trailing newline\nadded line"),
        ("alpha\nbeta\ngamma", "alpha\ndelta\nepsilon\ngamma\nzeta"),
        ("unicode: café ☕\nemoji: 🚀", "unicode: café ☕\nemoji: 🛰️\nextra"),
        ("only\nidentical\nlines", "only\nidentical\nlines"),
    ],
)
def test_reverse_delta_round_trips_losslessly(old_text, new_text):
    delta = compute_reverse_delta(new_text, old_text)
    reconstructed = apply_reverse_delta(new_text, delta)
    assert reconstructed == old_text
    assert sha256_text(reconstructed) == sha256_text(old_text)


def test_reverse_delta_multi_revision_chain_round_trip():
    revs = [
        "v1: initial draft\nline a\nline b\n",
        "v2: initial draft\nline a modified\nline b\nline c\n",
        "v3: header\nline a modified\nline c\n",
        "v4: completely rewritten",
        "v5: ",
        "v6: restored\nline a modified\nline c\n",
    ]
    deltas = [compute_reverse_delta(revs[i + 1], revs[i]) for i in range(len(revs) - 1)]
    cur = revs[-1]
    for i in range(len(deltas) - 1, -1, -1):
        cur = apply_reverse_delta(cur, deltas[i])
        assert cur == revs[i]
        assert sha256_text(cur) == sha256_text(revs[i])
