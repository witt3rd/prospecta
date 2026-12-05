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
from prospecta.service import ApiError, Server, Service, make_handler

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
        if "select bank_id, profile from banks where bank_id = any" in s:
            names = params[0]
            self._all = [(b, self._state["banks"][b]) for b in names if b in self._state["banks"]]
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


def _http_call(base: str, method: str, path: str, body: dict | None = None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(base + path, data=data, method=method)
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, json.loads(resp.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


# ------------------------------------------------------------------ service & CLI unit tests

def test_lung_parse_record_feedback_and_accounting():
    doc_id = str(uuid.uuid4())
    assert Service.lung_parse({
        "op": "record_feedback",
        "bank": "main",
        "document_id": doc_id,
        "signal": "used",
        "context": {"task": "t1"},
    }) == ("record_feedback", "main", doc_id, "used", {"task": "t1"})

    assert Service.lung_parse({"op": "accounting"}) == ("accounting", None, 50)
    assert Service.lung_parse({"op": "accounting", "bank": "main", "limit": 10}) == (
        "accounting", ["main"], 10
    )
    assert Service.lung_parse({"op": "accounting", "banks": ["main", "ops"]}) == (
        "accounting", ["main", "ops"], 50
    )

    for bad in (
        {"op": "record_feedback", "bank": "", "document_id": doc_id, "signal": "used"},
        {"op": "record_feedback", "bank": "main", "document_id": doc_id, "signal": "used", "context": []},
        {"op": "accounting", "limit": 0},
        {"op": "accounting", "limit": True},
        {"op": "accounting", "banks": [123]},
    ):
        with pytest.raises(ApiError) as exc:
            Service.lung_parse(bad)
        assert exc.value.status == 400


def test_http_lung_memory_record_feedback_and_accounting():
    mem = _FakeMemory()
    doc_harm = mem.add_doc("main", "harbor/crane-1")
    doc_stale = mem.add_doc("main", "harbor/tide-2")
    doc_good = mem.add_doc("ops", "ops/lamp-3")

    svc = Service(mem, None)
    srv = Server(("127.0.0.1", 0), make_handler(svc, None))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{srv.server_address[1]}"
    try:
        # Unknown bank / unknown document / invalid signal
        st, r = _http_call(base, "POST", "/lung-memory/1", {
            "op": "record_feedback", "bank": "missing", "document_id": doc_harm, "signal": "used",
        })
        assert st == 200 and r["status"] == "unavailable" and r["reason"] == "scope"

        st, r = _http_call(base, "POST", "/lung-memory/1", {
            "op": "record_feedback", "bank": "main", "document_id": str(uuid.uuid4()), "signal": "used",
        })
        assert st == 200 and r["status"] == "unavailable" and r["reason"] == "scope"

        st, r = _http_call(base, "POST", "/lung-memory/1", {
            "op": "record_feedback", "bank": "main", "document_id": doc_harm, "signal": "bogus",
        })
        assert st == 200 and r["status"] == "unavailable" and r["reason"] == "malformed"

        # Record feedback sequence
        for sig in ("considered", "recalled", "harmful"):
            st, r = _http_call(base, "POST", "/lung-memory/1", {
                "op": "record_feedback",
                "bank": "main",
                "document_id": doc_harm,
                "signal": sig,
                "context": {"source": "unit-test"},
            })
            assert st == 200 and r["status"] == "ok"

        assert r["accounting"]["considered"] == 1
        assert r["accounting"]["recalled"] == 1
        assert r["accounting"]["harmful"] == 1
        assert r["accounting"]["verification_status"] == "harmful"

        for _ in range(3):
            st, _ = _http_call(base, "POST", "/lung-memory/1", {
                "op": "record_feedback", "bank": "main", "document_id": doc_stale, "signal": "recalled",
            })
            assert st == 200

        for sig in ("recalled", "used", "verified"):
            st, _ = _http_call(base, "POST", "/lung-memory/1", {
                "op": "record_feedback", "bank": "ops", "document_id": doc_good, "signal": sig,
            })
            assert st == 200

        # Append-only ledger kept every event
        assert len(mem.state["feedback"]) == 9

        # Accounting across all banks
        st, acc = _http_call(base, "POST", "/lung-memory/1", {"op": "accounting"})
        assert st == 200 and acc["status"] == "ok"
        a = acc["accounting"]
        assert a["notes_tracked"] == 3
        assert a["considered"] == 1
        assert a["recalled"] == 5
        assert a["used"] == 1
        assert a["harmful"] == 1
        assert a["by_status"] == {"unverified": 1, "verified": 1, "harmful": 1, "superseded": 0}
        cands = {c["document_id"]: c for c in a["review_candidates"]}
        assert set(cands) == {doc_harm, doc_stale}
        assert cands[doc_harm]["reasons"] == ["harmful_feedback"]
        assert cands[doc_stale]["reasons"] == ["recalled_without_use"]
        assert doc_good not in cands

        # Scoped to ops -> 0 review candidates
        st, acc_ops = _http_call(base, "POST", "/lung-memory/1", {
            "op": "accounting", "banks": ["ops"],
        })
        assert st == 200 and acc_ops["accounting"]["review_candidates"] == []
    finally:
        srv.shutdown()
        srv.server_close()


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

def test_db_migration_0022_and_accounting_roundtrip(fresh_db):
    import psycopg
    from prospecta.memory import Memory
    from tests._stub_embedder import EMBED_DIM, stub_embed

    m = Memory(database_url=fresh_db, bank_id="acct-bank", embed=stub_embed)
    try:
        m.create_bank("acct-bank", embedding_dim=EMBED_DIM)
        doc_harm = m.retain("Old harbor procedure.", source="notes/old-harbor")
        doc_stale = m.retain("Unused beacon note.", source="notes/unused-beacon")
        doc_good = m.retain("Verified tide chart.", source="notes/tide-chart")

        svc = Service(m, None)
        for sig in ("considered", "recalled", "harmful"):
            out = svc.lung_memory({
                "op": "record_feedback",
                "bank": "acct-bank",
                "document_id": doc_harm,
                "signal": sig,
            })
            assert out["status"] == "ok"

        for _ in range(3):
            out = svc.lung_memory({
                "op": "record_feedback",
                "bank": "acct-bank",
                "document_id": doc_stale,
                "signal": "recalled",
            })
            assert out["status"] == "ok"

        for sig in ("considered", "recalled", "used", "verified"):
            out = svc.lung_memory({
                "op": "record_feedback",
                "bank": "acct-bank",
                "document_id": doc_good,
                "signal": sig,
            })
            assert out["status"] == "ok"

        acc = svc.lung_memory({"op": "accounting", "banks": ["acct-bank"]})
        assert acc["status"] == "ok"
        summary = acc["accounting"]
        assert summary["notes_tracked"] == 3
        assert summary["considered"] == 2
        assert summary["recalled"] == 5
        assert summary["used"] == 1
        assert summary["harmful"] == 1
        assert summary["by_status"] == {
            "unverified": 1,
            "verified": 1,
            "harmful": 1,
            "superseded": 0,
        }
        by_doc = {c["document_id"]: c for c in summary["review_candidates"]}
        assert set(by_doc) == {doc_harm, doc_stale}
        assert by_doc[doc_harm]["reasons"] == ["harmful_feedback"]
        assert by_doc[doc_stale]["reasons"] == ["recalled_without_use"]

        with psycopg.connect(fresh_db) as c:
            fb_count = c.execute(
                "SELECT COUNT(*) FROM recall_feedback WHERE bank_id = 'acct-bank'"
            ).fetchone()[0]
        assert fb_count == 10
    finally:
        m.close()
