"""In-place source views: indexing, retirement, coverage, service."""
from __future__ import annotations

import json
import threading
import urllib.error
import urllib.request

import psycopg
import pytest

from prospecta.db.migrate import run_migrations
from prospecta.memory import Memory
from prospecta.source import SourceConfig, SourceContractError, SourceIndexer
from tests._stub_embedder import EMBED_DIM, stub_embed
from tests.test_shared_schema import bare_db  # noqa: F401  (fixture)

HOST_DDL = """
CREATE SCHEMA host_app;
CREATE TABLE host_app.notes (
    id int PRIMARY KEY, rev int NOT NULL DEFAULT 1, title text, body text,
    who text, proj text, day date, aud text, gone timestamptz);
CREATE VIEW host_app.records AS
  SELECT 'note'::text AS kind, id AS record_id, rev AS revision, title, body AS text,
         who AS person, proj AS project, day AS created_date, aud AS audience_key,
         gone AS deleted_at
  FROM host_app.notes;
"""


def _q(url, sql, *params):
    with psycopg.connect(url, autocommit=True) as c:
        return c.execute(sql, params).fetchall() if sql.lstrip().upper().startswith("SELECT") \
            else c.execute(sql, params)


@pytest.fixture
def env(bare_db, monkeypatch):  # noqa: F811
    with psycopg.connect(bare_db, autocommit=True) as c:
        c.execute(HOST_DDL)
    run_migrations(bare_db, schema="prospecta_shared")
    mem = Memory(database_url=bare_db, bank_id="b", embed=stub_embed, schema="prospecta_shared")
    mem.create_bank("b", embedding_dim=EMBED_DIM)
    ix = SourceIndexer(mem, SourceConfig("host_app", ("records",)))
    yield bare_db, mem, ix
    mem.close()


def _note(url, id, rev=1, body="Alpha paragraph about gardens.\n\nBeta paragraph about tea.",
          proj="p1", aud="team-a", gone=None, person="ann"):
    _q(url, "INSERT INTO host_app.notes VALUES (%s,%s,'T',%s,%s,%s,'2026-01-02',%s,%s) "
            "ON CONFLICT (id) DO UPDATE SET rev=EXCLUDED.rev, body=EXCLUDED.body, "
            "proj=EXCLUDED.proj, aud=EXCLUDED.aud, gone=EXCLUDED.gone",
       id, rev, body, person, proj, aud, gone)


def _items(url, rid):
    return _q(url, "SELECT kind, metadata->>'revision' FROM prospecta_shared.memory_items "
                   "WHERE metadata->>'record_id' = %s ORDER BY kind", rid)


def test_contract_check(env):
    url, mem, ix = env
    ix.check_contract()
    with pytest.raises(SourceContractError, match="does not exist"):
        SourceIndexer(mem, SourceConfig("host_app", ("nope",))).check_contract()
    _q(url, "CREATE VIEW host_app.bad AS SELECT 'x'::text AS kind")
    with pytest.raises(SourceContractError, match="lacks columns"):
        SourceIndexer(mem, SourceConfig("host_app", ("bad",))).check_contract()


def test_index_is_idempotent_and_keeps_no_text(env):
    url, mem, ix = env
    _note(url, 1)
    r = ix.index_record("note", "1")
    assert (r.status, r.revision) == ("indexed", "1") and r.items >= 1
    assert ix.index_record("note", "1").status == "unchanged"
    kinds = [k for k, _ in _items(url, "1")]
    assert kinds and set(kinds) == {"chunk"}
    # no second store of record: the anchor document holds no text
    assert _q(url, "SELECT original_text FROM prospecta_shared.documents") == [("",)]
    assert _q(url, "SELECT count(*) FROM prospecta_shared.documents")[0][0] == 1
    # nothing written into the host's schema
    assert _q(url, "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace "
                   "WHERE n.nspname='host_app'")[0][0] == 3   # notes, its pkey index, records view


def test_index_makes_no_model_call(env):
    url, mem, ix = env
    calls = []
    mem._llm = lambda messages, **k: calls.append(messages) or "What is the first thing?"
    _note(url, 1)
    assert ix.index_record("note", "1").items >= 1
    assert calls == [] and {k for k, _ in _items(url, "1")} == {"chunk"}


def test_revision_change_retires_old_items(env):
    url, mem, ix = env
    _note(url, 1)
    ix.index_record("note", "1")
    _note(url, 1, rev=2, body="Completely new words about rockets.")
    r = ix.index_record("note", "1")
    assert r.status == "indexed" and r.revision == "2"
    assert {rev for _, rev in _items(url, "1")} == {"2"}
    assert _q(url, "SELECT count(*) FROM prospecta_shared.source_refs")[0][0] == 1
    assert _q(url, "SELECT count(*) FROM prospecta_shared.documents")[0][0] == 1


def test_deleted_marker_and_vanished_record_retire(env):
    url, mem, ix = env
    _note(url, 1); _note(url, 2)
    ix.index_record("note", "1"); ix.index_record("note", "2")
    _q(url, "UPDATE host_app.notes SET gone = now() WHERE id = 1")
    assert ix.index_record("note", "1").status == "removed"
    assert _items(url, "1") == []
    assert ix.index_record("note", "1").status == "absent"
    _q(url, "DELETE FROM host_app.notes WHERE id = 2")
    assert ix.index_record("note", "2").status == "removed"
    assert ix.index_record("note", "404").status == "absent"
    assert _q(url, "SELECT count(*) FROM prospecta_shared.memory_items")[0][0] == 0


def test_source_reference_is_not_a_file_or_note(env):
    url, mem, ix = env
    _note(url, 1)
    ix.index_record('note', '1')
    before = _items(url, '1')
    assert before
    mem.retain('A separate note', source='note:1')
    assert mem.remove_documents(['note:1']) == 1
    assert _items(url, '1') == before
    assert ix.index_record('note', '1').status == 'unchanged'


def test_remove_record_explicit(env):
    url, mem, ix = env
    _note(url, 1)
    ix.index_record("note", "1")
    assert ix.remove_record("note", "1").status == "removed"
    assert ix.remove_record("note", "1").status == "absent"
    assert _items(url, "1") == []


def test_reindex_kind(env):
    url, mem, ix = env
    for i in (1, 2, 3):
        _note(url, i)
    assert ix.reindex_kind("note")["indexed"] == 3
    again = ix.reindex_kind("note")
    assert again["indexed"] == 0 and again["unchanged"] == 3
    _note(url, 2, rev=2); _note(url, 3, gone="2026-02-01")
    out = ix.reindex_kind("note")
    assert (out["indexed"], out["unchanged"], out["removed"]) == (1, 1, 1)


def test_coverage_names_missing_stale_orphaned(env):
    url, mem, ix = env
    _note(url, 1, proj="p1"); _note(url, 2, proj="p1"); _note(url, 3, proj="p2"); _note(url, 4, proj="p2")
    for i in (1, 2, 4):
        ix.index_record("note", str(i))
    _note(url, 2, rev=2, proj="p1")                       # stale (host moved on)
    _q(url, "UPDATE host_app.notes SET gone = now() WHERE id = 4")  # orphan: derived but deleted
    cov = {(c.kind, c.project): c for c in ix.coverage("note")}
    p1, p2 = cov[("note", "p1")], cov[("note", "p2")]
    assert (p1.live, p1.indexed) == (2, 1)
    assert p1.stale == [{"record_id": "2", "revision": "2", "indexed_revision": "1"}]
    assert p1.missing == []
    assert p2.missing == [{"record_id": "3", "revision": "1"}]
    assert p2.orphaned == [{"record_id": "4", "indexed_revision": "1"}]
    only = ix.coverage("note", project="p2")
    assert [c.project for c in only] == ["p2"]






# ---- allowed-audience filter -------------------------------------------------

from prospecta.channels.base import QueryPlan, RecallState  # noqa: E402
from prospecta.channels.hybrid import HybridChunks  # noqa: E402

GARDEN = "Gardens need water and sun to grow."


def _ids(url, rid):
    return {str(r[0]) for r in _q(url, "SELECT document_id FROM prospecta_shared.source_refs "
                                       "WHERE record_id = %s", rid)}


def _channel_docs(mem, text, allow):
    """Document ids each channel offers as candidates for `text`."""
    flt = {"_allow": allow} if allow is not None else None
    plan = QueryPlan(text=text)
    out = {}
    with mem._pool.connection() as conn:
        for ch in (HybridChunks(),):
            st = RecallState(conn=conn, bank_id="b", embed=stub_embed, metadata_filter=flt)
            out[ch.name] = {c.document_id for c in ch.retrieve(plan, st)}
        conn.rollback()
    return out


def test_allowed_audience_excludes_record_from_every_channel(env):
    url, mem, ix = env
    _note(url, 1, body=GARDEN, aud="team-a")
    _note(url, 2, body=GARDEN + " Gardens also like tea.", aud="team-b")
    _note(url, 3, body=GARDEN + " Gardens and rain.", aud="")
    ix.reindex_kind("note")
    d1, d2, d3 = _ids(url, "1"), _ids(url, "2"), _ids(url, "3")
    # Sanity: with no filter the other audiences are candidates, in every channel.
    base = _channel_docs(mem, GARDEN, None)
    for name in ("hybrid_chunk",):
        assert base[name], name
    assert (d2 | d3) & set().union(*base.values())
    # Restricted to team-a: nothing else, in any channel.
    got = _channel_docs(mem, GARDEN, {"audience_key": ["team-a"]})
    for name, docs in got.items():
        assert not (docs & (d2 | d3)), name
    assert got["hybrid_chunk"] == d1
    # The empty audience key is visible only when listed.
    got = _channel_docs(mem, GARDEN, {"audience_key": ["team-a", ""]})
    assert got["hybrid_chunk"] == d1 | d3
    assert not any(docs & d2 for docs in got.values())
    # An empty list allows nothing; projects filter the same way.
    assert all(not docs for docs in _channel_docs(mem, GARDEN, {"audience_key": []}).values())
    _note(url, 4, body=GARDEN + " Other project.", proj="p9", aud="team-a")
    ix.index_record("note", "4")
    got = _channel_docs(mem, GARDEN, {"audience_key": ["team-a"], "project": ["p1"]})
    assert not (got["hybrid_chunk"] & _ids(url, "4"))


















# -- concurrent indexing ----------------------------------------------------
import time  # noqa: E402

N_FAKE = 300
EMBED_DELAY = 0.02   # stands in for the embedding provider's latency


def _slow_embed(texts):
    if any("EXPLODE" in t for t in texts):
        raise RuntimeError("model failed")
    time.sleep(EMBED_DELAY)
    return stub_embed(texts)


def _fake_records(url, n=N_FAKE, bad=()):
    with psycopg.connect(url, autocommit=True) as c:
        for i in range(n):
            body = f"Record {i} about topic {i % 7}.\n\nSecond paragraph {i}."
            if i in bad:
                body += " EXPLODE"
            c.execute("INSERT INTO host_app.notes VALUES (%s,1,'T',%s,'ann','p1','2026-01-02','team-a',%s)",
                      (i, body, "2026-02-01" if i % 50 == 49 else None))


def _indexer(url, bank, embed=_slow_embed, concurrency=1):
    mem = Memory(database_url=url, bank_id=bank, embed=embed, schema="prospecta_shared")
    mem.create_bank(bank, embedding_dim=EMBED_DIM)
    return mem, SourceIndexer(mem, SourceConfig("host_app", ("records",)), concurrency)


def _snapshot(url, bank):
    return _q(url, "SELECT metadata->>'record_id', kind, content, ordinal FROM "
                   "prospecta_shared.memory_items WHERE bank_id = %s ORDER BY 1,2,3,4", bank)


def _refs(n=N_FAKE, extra=()):
    return [{"kind": "note", "record_id": str(i)} for i in range(n)] + list(extra)










def test_concurrent_reindex_matches_sequential(env):
    url, mem, ix = env
    _fake_records(url, n=60)
    mem1, ix = _indexer(url, "b1")
    mem2, ix2 = _indexer(url, "b8")
    try:
        a = ix.reindex_kind("note", 1)
        b = ix2.reindex_kind("note", 8)
        assert a == b and a["indexed"] == 59 and a["absent"] == 1
        assert _snapshot(url, "b1") == _snapshot(url, "b8")
    finally:
        mem1.close()
        mem2.close()


# ------------------------------------------------------------------ explain











