"""Cross-bank dream effects must share the source transaction (disposable pgvector)."""
import psycopg
import pytest

from tests._stub_embedder import EMBED_DIM


def test_python_dream_promotion_transaction(memory_with_bank, fresh_db):
    mem = memory_with_bank
    mem.create_bank('target', embedding_dim=EMBED_DIM)
    with psycopg.connect(fresh_db, autocommit=True) as db:
        db.execute("""UPDATE banks SET profile='staging', profile_config='{"promote_to":"target"}'
                      WHERE bank_id='test'""")
        key = mem.retain('Amber lantern', source='guide', tags=['amber'], metadata={'hue': 'gold'})
        mem.record_feedback(document_id=key, signal='verified')
        events = []
        mem._tracer = lambda event, data: events.append((event, data['bank_id'], data['document_id']))
        db.execute("ALTER TABLE recall_feedback ADD CONSTRAINT deny_apply CHECK (signal <> 'superseded')")
        with pytest.raises(psycopg.errors.CheckViolation):
            mem.dream(dry_run=False)
        assert db.execute("SELECT count(*) FROM documents WHERE bank_id='target'").fetchone() == (0,)
        assert db.execute("SELECT count(*) FROM memory_items WHERE bank_id='target'").fetchone() == (0,)
        assert db.execute("SELECT verification_status FROM note_accounting WHERE document_id=%s",
                          (key,)).fetchone() == ('verified',)
        assert events == []
        db.execute('ALTER TABLE recall_feedback DROP CONSTRAINT deny_apply')
        report = mem.dream(dry_run=False)
        assert report.summary()['applied_promote_from_staging'] == 1
        receipt = report.proposals[0].provenance['promoted_document_id']
        assert events == [('retain', 'target', receipt)]
        assert db.execute("""SELECT id::text, tags, document_metadata->>'hue',
                             document_metadata->>'promoted_from_document_id',
                             document_metadata->>'promoted_from_source', document_metadata->>'promoted_from_bank'
                             FROM documents WHERE bank_id='target'""").fetchall() == [
            (receipt, ['amber'], 'gold', key, 'guide', 'test')]
        context, = db.execute("SELECT context FROM recall_feedback WHERE signal='superseded'").fetchone()
        assert context['promoted_document_id'] == receipt
        assert context['provenance'] == report.proposals[0].provenance
        assert mem.dream(dry_run=False).summary()['applied_total'] == 0


def test_python_dream_rechecks_evidence(memory_with_bank, fresh_db, monkeypatch):
    from prospecta import _retain

    mem = memory_with_bank
    mem.create_bank('target', embedding_dim=EMBED_DIM)
    with psycopg.connect(fresh_db, autocommit=True) as db:
        db.execute("""UPDATE banks SET profile='staging', profile_config='{"promote_to":"target"}'
                      WHERE bank_id='test'""")
        key = mem.retain('Amber lantern', source='guide')
        mem.record_feedback(document_id=key, signal='verified')
        promote = _retain.promote

        def retract_before_write(*args):
            mem.record_feedback(document_id=key, signal='harmful')
            return promote(*args)

        monkeypatch.setattr(_retain, 'promote', retract_before_write)
        with pytest.raises(RuntimeError, match='evidence changed'):
            mem.dream(dry_run=False)
        assert db.execute("SELECT count(*) FROM documents WHERE bank_id='target'").fetchone() == (0,)
        assert db.execute("SELECT verification_status FROM note_accounting WHERE document_id=%s",
                          (key,)).fetchone() == ('harmful',)


def test_python_dream_existing_source_refuses_promotion(memory_with_bank, fresh_db):
    mem = memory_with_bank
    mem.create_bank('target', embedding_dim=EMBED_DIM)
    with psycopg.connect(fresh_db, autocommit=True) as db:
        db.execute("""UPDATE banks SET profile='staging', profile_config='{"promote_to":"target"}'
                      WHERE bank_id='test'""")
        db.execute("""INSERT INTO documents(bank_id, source, original_text, content_hash)
                      VALUES ('target','guide','Copper lantern',repeat('0',64))""")
        key = mem.retain('Silver lantern', source='guide')
        mem.record_feedback(document_id=key, signal='verified')
        with pytest.raises(RuntimeError, match='promotion target'):
            mem.dream(dry_run=False)
        assert db.execute("SELECT original_text FROM documents WHERE bank_id='target'").fetchall() == [('Copper lantern',)]
        assert db.execute("SELECT count(*) FROM recall_feedback WHERE signal='superseded'").fetchone() == (0,)
