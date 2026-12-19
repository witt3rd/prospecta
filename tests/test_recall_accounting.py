"""Recall accounting migration and evidence-gated review policy."""
from pathlib import Path
import re

from prospecta.db.queries import (
    RECALL_FEEDBACK_SIGNALS,
    REVIEW_HARMFUL_MIN,
    REVIEW_RECALLED_WITHOUT_USE_MIN,
    VERIFICATION_STATUSES,
    review_reasons_for_note,
)

MIGRATION_0022 = (
    Path(__file__).resolve().parent.parent
    / "db"
    / "migrations"
    / "0022_recall_accounting.sql"
)


# ------------------------------------------------------------------ migration & pure logic (Tier 1)

def test_migration_0022_defines_recall_feedback_and_note_accounting():
    sql = MIGRATION_0022.read_text(encoding="utf-8")
    norm = " ".join(re.sub(r"--[^\n]*", "", sql).split()).lower()
    assert "create table if not exists recall_feedback" in norm
    assert "create table if not exists note_accounting" in norm
    for col in ("considered", "recalled", "used", "harmful", "verification_status"):
        assert col in norm
    for sig in RECALL_FEEDBACK_SIGNALS:
        assert f"'{sig}'" in norm
    for st in VERIFICATION_STATUSES:
        assert f"'{st}'" in norm


def test_review_reasons_are_evidence_gated_and_never_calendar_based():
    # Purely unverified with low recall and zero harmful -> no review
    assert review_reasons_for_note(
        considered=5, recalled=2, used=0, harmful=0, verification_status="unverified"
    ) == []
    # Recalled >= 3 without use while unverified -> flagged
    assert review_reasons_for_note(
        considered=3,
        recalled=REVIEW_RECALLED_WITHOUT_USE_MIN,
        used=0,
        harmful=0,
        verification_status="unverified",
    ) == ["recalled_without_use"]
    # Once used or verified, recalled_without_use clears
    assert review_reasons_for_note(
        considered=5, recalled=5, used=1, harmful=0, verification_status="unverified"
    ) == []
    assert review_reasons_for_note(
        considered=5, recalled=5, used=0, harmful=0, verification_status="verified"
    ) == []
    # Harmful feedback always flags
    assert review_reasons_for_note(
        considered=1, recalled=1, used=1, harmful=REVIEW_HARMFUL_MIN, verification_status="harmful"
    ) == ["harmful_feedback"]
    # Both reasons can fire together when still unverified with harmful count >= 1
    assert review_reasons_for_note(
        considered=4, recalled=4, used=0, harmful=1, verification_status="unverified"
    ) == ["harmful_feedback", "recalled_without_use"]
