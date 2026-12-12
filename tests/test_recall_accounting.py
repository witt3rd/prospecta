"""Recall accounting (migration 0022): append-only recall_feedback, per-note note_accounting
counters, POST /lung-memory/1 op=record_feedback and op=accounting, `prospecta stats --accounting`,
and evidence-gated review candidates (never calendar-based). Invented examples only."""
from __future__ import annotations

import argparse
import datetime
import json
import re
import threading
import urllib.error
import urllib.request
import uuid
from contextlib import contextmanager
from pathlib import Path

import pytest

from prospecta.cli.__main__ import _build_parser
from prospecta.db.queries import (
    RECALL_FEEDBACK_SIGNALS,
    REVIEW_HARMFUL_MIN,
    REVIEW_RECALLED_WITHOUT_USE_MIN,
    VERIFICATION_STATUSES,
    recall_accounting_summary,
    record_recall_feedback,
    review_reasons_for_note,
)

MIGRATION_0022 = (
    Path(__file__).resolve().parent.parent
    / "prospecta"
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


# ------------------------------------------------------------------ in-memory fake DB for Tier 1

class _FakeAccountingCursor:
    def __init__(self, state: dict):
        self._state = state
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
            self._all = [(b, self._state["banks"][b], {}) for b in names if b in self._state["banks"]]
        elif "select 1 from documents where bank_id = %s and id = %s::uuid" in s:
            bank_id, doc_id = params
            ok = (bank_id, str(doc_id)) in self._state["documents"]
            self._one = (1,) if ok else None
        elif "insert into recall_feedback" in s:
            fid = len(self._state["feedback"]) + 1
            now = datetime.datetime(2026, 2, 1, 12, 0, 0, tzinfo=datetime.timezone.utc)
            self._state["feedback"].append({
                "id": fid,
                "bank_id": params["bank_id"],
                "document_id": params["document_id"],
                "signal": params["signal"],
                "context": json.loads(params["context"]),
                "created_at": now,
            })
            self._one = (fid, now)
        elif "insert into note_accounting" in s:
            key = (params["bank_id"], params["document_id"])
            now = datetime.datetime(2026, 2, 1, 12, 0, 0, tzinfo=datetime.timezone.utc)
            cur = self._state["accounting"].get(key, {
                "considered": 0,
                "recalled": 0,
                "used": 0,
                "harmful": 0,
                "verification_status": "unverified",
            })
            cur["considered"] += params["d_considered"]
            cur["recalled"] += params["d_recalled"]
            cur["used"] += params["d_used"]
            cur["harmful"] += params["d_harmful"]
            if params["next_status"] is not None:
                cur["verification_status"] = params["next_status"]
            cur["last_feedback_at"] = now
            self._state["accounting"][key] = cur
            self._one = (
                params["bank_id"],
                params["document_id"],
                cur["considered"],
                cur["recalled"],
                cur["used"],
                cur["harmful"],
                cur["verification_status"],
                cur["last_feedback_at"],
            )
        elif "from note_accounting na join documents d" in s:
            bank_filter = params.get("bank_id") if isinstance(params, dict) else None
            harm_min = params["harm_min"]
            rec_min = params["rec_min"]
            limit = params["limit"]
            rows = []
            for (b_id, doc_id), c in self._state["accounting"].items():
                if bank_filter is not None and b_id != bank_filter:
                    continue
                if (
                    c["harmful"] >= harm_min
                    or c["verification_status"] == "harmful"
                    or (
                        c["recalled"] >= rec_min
                        and c["used"] == 0
                        and c["verification_status"] == "unverified"
                    )
                ):
                    rows.append((
                        b_id,
                        doc_id,
                        self._state["documents"][(b_id, doc_id)],
                        c["considered"],
                        c["recalled"],
                        c["used"],
                        c["harmful"],
                        c["verification_status"],
                        c["last_feedback_at"],
                    ))
            rows.sort(key=lambda r: (-r[6], -r[4], r[0], r[1]))
            self._all = rows[:limit]
        elif "from note_accounting na" in s:
            bank_filter = params.get("bank_id") if isinstance(params, dict) else None
            items = [
                c for (b_id, _), c in self._state["accounting"].items()
                if bank_filter is None or b_id == bank_filter
            ]
            self._one = (
                len(items),
                sum(x["considered"] for x in items),
                sum(x["recalled"] for x in items),
                sum(x["used"] for x in items),
                sum(x["harmful"] for x in items),
                sum(1 for x in items if x["verification_status"] == "unverified"),
                sum(1 for x in items if x["verification_status"] == "verified"),
                sum(1 for x in items if x["verification_status"] == "harmful"),
                sum(1 for x in items if x["verification_status"] == "superseded"),
            )
        elif s.startswith("select count(*) from "):
            bank_id = params[0] if params else None
            if "from banks" in s:
                self._one = (1 if bank_id in self._state["banks"] else 0,) if bank_id else (len(self._state["banks"]),)
            elif "from documents" in s:
                self._one = (
                    sum(1 for b, _ in self._state["documents"] if bank_id is None or b == bank_id),
                )
            else:
                self._one = (0,)
        else:
            raise AssertionError(f"unexpected SQL in fake accounting cursor: {sql}")

    def fetchone(self):
        return self._one

    def fetchall(self):
        return list(self._all)


class _FakeConn:
    def __init__(self, state: dict):
        self._state = state
        self.commits = 0
        self.rollbacks = 0

    def cursor(self):
        return _FakeAccountingCursor(self._state)

    def commit(self):
        self.commits += 1

    def rollback(self):
        self.rollbacks += 1


class _FakePool:
    def __init__(self, state: dict):
        self._state = state

    @contextmanager
    def connection(self):
        yield _FakeConn(self._state)


class _FakeMemory:
    def __init__(self):
        self.default_bank_id = "main"
        self._default_bank_id = "main"
        self._embed = lambda texts: [[0.0] * 32 for _ in texts]
        self.state = {
            "banks": {"main": "task_domain", "ops": "lived_experience"},
            "documents": {},
            "feedback": [],
            "accounting": {},
        }
        self._pool = _FakePool(self.state)

    def add_doc(self, bank_id: str, source: str) -> str:
        doc_id = str(uuid.uuid4())
        self.state["documents"][(bank_id, doc_id)] = source
        return doc_id




# ------------------------------------------------------------------ service & CLI unit tests





def test_cli_stats_accounting_flag_and_output(monkeypatch, capsys):
    from prospecta.cli import _common
    from prospecta.cli.__main__ import main

    parser = _build_parser()
    parsed = parser.parse_args(["stats", "--bank-only", "--accounting"])
    assert parsed.accounting is True and parsed.bank_only is True

    mem = _FakeMemory()
    doc_id = mem.add_doc("main", "harbor/beacon-9")
    with mem._pool.connection() as conn:
        record_recall_feedback(conn, bank_id="main", document_id=doc_id, signal="harmful")
        conn.commit()

    monkeypatch.setattr(_common, "make_memory", lambda args: mem)
    rc = main(["stats", "--bank-only", "--accounting"])
    assert rc == 0
    out = capsys.readouterr().out
    assert "accounting:" in out
    assert "notes_tracked" in out
    assert "review_candidates: 1" in out
    assert "harbor/beacon-9" in out
    assert "reasons=harmful_feedback" in out


# ------------------------------------------------------------------ Postgres-backed tests

