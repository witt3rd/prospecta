"""Legacy shadow-read contract against a bank created by the compiled client."""
from __future__ import annotations

from pathlib import Path
import subprocess

import psycopg
import pytest

from tests.test_native_ep_lookup import _MockEmbedServer
from prospecta.memory import Memory
from tests._stub_embedder import stub_embed

NEW_DIM = 64


def embed64(texts):
    """Deterministic 64-dim stub (the 'new model'): 32-d stub, twice."""
    return [v + [-x for x in v] for v in stub_embed(texts)]


def _paras(n, size, tag=""):
    return "\n\n".join(f"P{i}{tag} " + ("word " * size).strip() for i in range(n))


@pytest.fixture
def old_bank(memory_with_bank):
    """'test' 32-d bank: 5 docs (3 multi-chunk)."""
    m = memory_with_bank
    bodies = [_paras(1, 10, "a"), _paras(12, 30, "b"), _paras(20, 30, "c"),
              _paras(2, 20, "d"), _paras(15, 30, "e")]
    for i, body in enumerate(bodies):
        m.retain(body, source=f"src{i}")
    cli = Path("native/build/prospecta-cli")
    if not cli.exists():
        subprocess.run(["bash", "scripts/build_cli.sh"], check=True)
    provider = _MockEmbedServer(dims=NEW_DIM)
    try:
        subprocess.run([cli, "migrate-bank", "--source-bank", "test", "--embedding-dim", str(NEW_DIM),
                        "--confirm-backup"], check=True, env={"DATABASE_URL": m.database_url,
                        "PROSPECTA_EMBED_BASE_URL": provider.base_url, "PROSPECTA_EMBED_MODEL": "fixture"})
    finally:
        provider.close()
    return m


def test_shadow_recall_stores_old_and_new_events(old_bank, fresh_db):
    m = Memory(database_url=fresh_db, bank_id="test", embed=stub_embed,
               shadow_bank_id="test-v2", shadow_embed=embed64)
    try:
        res = m.recall(["What is doc 1?"], limit=5)
    finally:
        m.close()
    assert res and all(r.bank_id == "test" for r in res)  # caller sees old only
    with psycopg.connect(fresh_db) as c:
        rows = c.execute(
            "SELECT bank_id, n_results, trace -> 'shadow' FROM recall_events "
            "ORDER BY bank_id").fetchall()
    assert [r[0] for r in rows] == ["test", "test-v2"]
    old, new = rows[0][2], rows[1][2]
    assert old["id"] == new["id"] and old["role"] == "old" and new["role"] == "new"
    assert old["peer_bank"] == "test-v2" and new["peer_bank"] == "test"
    assert new["error"] is None and rows[1][1] > 0
    assert 0.0 < old["jaccard"] <= 1.0  # origin ids line up across banks


def test_shadow_failure_never_breaks_recall(old_bank, fresh_db):

    def boom(texts):
        raise RuntimeError("shadow embedder down")

    m = Memory(database_url=fresh_db, bank_id="test", embed=stub_embed,
               shadow_bank_id="test-v2", shadow_embed=boom)
    try:
        res = m.recall(["What is doc 1?"], limit=5)
    finally:
        m.close()
    assert res
    with psycopg.connect(fresh_db) as c:
        err = c.execute(
            "SELECT trace -> 'shadow' ->> 'error' FROM recall_events "
            "WHERE bank_id='test-v2'").fetchone()[0]
    assert "shadow embedder down" in err


def test_no_shadow_by_default_writes_one_event(old_bank, fresh_db):
    old_bank.recall(["What is doc 1?"], limit=3)
    with psycopg.connect(fresh_db) as c:
        assert c.execute("SELECT count(*) FROM recall_events").fetchone()[0] == 1


def test_shadow_config_validation(fresh_db):
    with pytest.raises(ValueError):
        Memory(database_url=fresh_db, bank_id="a", shadow_bank_id="b")
    with pytest.raises(ValueError):
        Memory(database_url=fresh_db, bank_id="a", shadow_bank_id="a", shadow_embed=embed64)
