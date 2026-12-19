"""Exercise transaction boundaries on real pgvector, with an offline provider."""
from concurrent.futures import ThreadPoolExecutor
import subprocess
from pathlib import Path

import psycopg
import pytest

from prospecta.docs_store import RevisionIntegrityError, doc_put

from tests import test_native_ep_lookup as http_fixture


@pytest.fixture
def native_store(fresh_db, tmp_path):
    root = Path(__file__).resolve().parents[1]
    binary = tmp_path / 'prospecta-serve'
    subprocess.run(['bash', 'scripts/build_serve.sh', str(binary)], cwd=root, check=True)
    with psycopg.connect(fresh_db, autocommit=True) as db:
        db.execute("INSERT INTO banks(bank_id, embedding_dim) VALUES ('trial', 3)")
        embed = http_fixture._MockEmbedServer(dims=3)
        proc = subprocess.Popen([binary], stderr=subprocess.PIPE, text=True, env={
            'DATABASE_URL': fresh_db, 'PROSPECTA_SKIP_MIGRATE': '1', 'PROSPECTA_BANK': 'trial',
            'PROSPECTA_DREAM_GRANTS': '[["trial","merge"],["trial","retire"],["trial","promote_from_staging","target"]]',
            'PROSPECTA_EMBED_MODEL': 'stub', 'PROSPECTA_EMBED_BASE_URL': embed.base_url,
            'PROSPECTA_SERVICE_PORT': '0', 'PROSPECTA_SERVICE_HOST': '127.0.0.1',
        })
        try:
            assert 'embedder enabled' in proc.stderr.readline()
            port = int(proc.stderr.readline().rsplit(':', 1)[1])

            yield db, embed, port
        finally:
            proc.terminate()
            proc.wait(timeout=10)
            embed.close()


def test_doc_index_transaction(native_store):
    db, embed, port = native_store

    def put(text, rev):
        return http_fixture.TestNativeEpLookup._http_post(port, '/docs/put', {
            'source': 'guide', 'content': text, 'expected_rev': rev})[0]

    def state():
        return db.execute('''SELECT h.head_rev, d.original_text, i.original_chunk,
                (SELECT count(*) FROM document_revisions WHERE document_id = d.id)
            FROM doc_heads h JOIN documents d ON d.id = h.document_id
            LEFT JOIN memory_items i ON i.document_id = d.id WHERE h.source='guide' ''').fetchall()

    def write(**fields):
        return http_fixture.TestNativeEpLookup._http_post(port, '/docs/put', {
            'source': 'contract', 'content': 'α\nb\n', **fields})

    # Pin the native contract before replacing the implementation. Omitted CAS
    # permits a write; supplied tags/metadata deliberately request a revision.
    status, clash = write(expected_rev=3)
    assert (status, clash['status'], clash['actual_rev']) == (200, 'conflict', 0)
    assert state() == []
    status, first = write(author='fixture')
    assert status == 200 and first['doc']['author'] == 'fixture'
    assert first['result']['size_bytes'] == 5 and first['result']['status'] == 'created'
    for fields, rev, outcome in [({}, 1, 'unchanged'), ({'metadata': {}}, 2, 'updated'),
                                 ({'tags': []}, 3, 'updated'), ({'expected_rev': 3}, 3, 'unchanged')]:
        status, reply = write(**fields)
        result = reply['result']
        assert (status, result['rev'], result['status']) == (200, rev, outcome)
        assert result['document_id'] == first['result']['document_id']
    assert write(expected_rev=0)[1]['actual_rev'] == 3
    assert len(embed.requests) == 3
    def page(op, **fields):
        status, reply = http_fixture.TestNativeEpLookup._http_post(port, '/docs/' + op, fields)
        assert status == 200
        return reply

    assert page('list', prefix='con%')['docs'] == []
    assert page('list', prefix='con_')['docs'] == []
    assert page('list', prefix='con')['docs'][0]['head_rev'] == 3
    assert page('history', source='missing')['reason'] == 'scope'
    assert page('history', source='contract', offset=3)['history'] == []
    hist = page('history', source='contract', offset=1, limit=2)
    assert [x['rev'] for x in hist['history']] == [2, 1]
    assert [x['version'] for x in hist['versions']] == [2, 1]
    assert hist['history'][0]['author'] is None and 'author' not in hist['versions'][0]
    assert hist['history'][1]['author'] == 'fixture'
    assert put('first', 0) == 200
    assert http_fixture.TestNativeEpLookup._http_post(port, '/retain', {
        'source': 'guide', 'content': 'separate note'})[0] == 200
    embed._dims = 4
    assert put('second', 1) == 503
    assert state() == [(1, 'first', 'first', 1)]
    embed._dims = 3
    # A successful SQL command touching zero rows is not a successful effect.
    db.execute("""CREATE RULE skip_head AS ON UPDATE TO doc_heads DO INSTEAD NOTHING""")
    assert http_fixture.TestNativeEpLookup._http_post(port, '/docs/put', {
        'source': 'guide', 'content': 'second', 'expected_rev': 1})[1]['status'] == 'unavailable'
    db.execute('DROP RULE skip_head ON doc_heads')
    assert state() == [(1, 'first', 'first', 1)]
    assert db.execute("SELECT reverse_delta FROM document_revisions WHERE source='guide'").fetchone() == ('',)
    assert put('second', 1) == 200
    assert state() == [(2, 'second', 'second', 2)]
    assert put('', 2) == 200
    assert state() == [(3, '', None, 3)]
    def read_first():
        return http_fixture.TestNativeEpLookup._http_post(port, '/docs/get', {
            'source': 'guide', 'rev': 1, 'offset': 1, 'limit': 1})[1]

    assert read_first()['doc']['content'] == 'first'
    # A full replacement in the final delta must not hide a damaged intermediate.
    with db.transaction(force_rollback=True):
        db.execute("UPDATE document_revisions SET size_bytes=0 WHERE source='guide' AND rev=2")
        # Only committed rows are visible to the separate HTTP process.
        assert read_first()['doc']['content'] == 'first'
    db.execute("UPDATE document_revisions SET size_bytes=0 WHERE source='guide' AND rev=2")
    assert read_first()['reason'] == 'provider'
    db.execute("UPDATE document_revisions SET size_bytes=6 WHERE source='guide' AND rev=2")
    assert read_first()['doc']['content'] == 'first'
    # Simulate a non-versioned writer changing the head behind the ledger.
    db.execute("UPDATE documents SET original_text='damaged' WHERE versioned AND source='guide'")
    for text in ('', 'next'):
        assert put(text, 3) == 500
        with pytest.raises(RevisionIntegrityError), db.transaction():
            doc_put(db, bank_id='trial', source='guide', content=text, expected_rev=3)
        assert state() == [(3, 'damaged', None, 3)]
        assert db.execute("SELECT reverse_delta FROM document_revisions WHERE rev=3 AND source='guide'").fetchone() == ('',)


def test_native_hybrid_sql_variants(native_store):
    db, embed, port = native_store
    post = http_fixture.TestNativeEpLookup._http_post
    for source, day in [('early', '2024-02-01'), ('late', '2024-02-02')]:
        status, _ = post(port, '/retain', dict(source=source, content='Copper beacon ' + source,
                                             metadata={'created_on': day, 'project': source}))
        assert status == 200

    def lookup(q, **filters):
        status, body = post(port, '/lookup', dict(questions=[q], **filters))
        assert status == 200, body
        return body['results'][0]['results']

    before = len(embed.requests)
    assert [r['source'] for r in lookup('the', date_from='2024-02-01')] == ['late', 'early']
    assert lookup('...') == []
    assert len(embed.requests) == before
    exact = lookup('"Copper beacon"', allowed_projects=['early'])
    assert [(r['source'], r['match_kind']) for r in exact] == [('early', 'exact+semantic')]
    assert lookup('beacon', allowed_projects=[]) == []
    for allowed in ([], ['early']):
        status, reply = post(port, '/lookup', dict(task={'title': 'Copper', 'ask': 'beacon'},
                                                  allowed_projects=allowed))
        assert status == 200
        assert [r['source'] for r in reply['task']['results']] == allowed
    db.execute("UPDATE banks SET profile='staging' WHERE bank_id='trial'")
    before = len(embed.requests)
    assert post(port, '/lookup', {'questions': ['beacon']})[0] == 403
    assert len(embed.requests) == before
    db.execute("UPDATE banks SET profile='task_domain' WHERE bank_id='trial'")
    embed._dims = 4  # incompatible vector: lexical retrieval still works
    assert [r['source'] for r in lookup('beacon OR lantern', excluded_sources=['early'])] == ['late']
    assert lookup('unrelated') == []
    db.execute('ALTER TABLE banks RENAME COLUMN profile TO unavailable_profile')
    before = len(embed.requests)
    assert post(port, '/lookup', {'questions': ['beacon']})[0] == 503
    assert len(embed.requests) == before


def test_dream_input_boundary(native_store):
    db, _, port = native_store
    post = http_fixture.TestNativeEpLookup._http_post
    for source in ['amber', 'copper']:
        assert post(port, '/retain', {'source': source, 'content': source})[0] == 200
    db.execute("""UPDATE memory_items SET embedding = CASE WHEN content LIKE '%amber%'
                  THEN '[0.0000001,0,0]' ELSE '[0,-0.125,0]' END::vector""")
    db.execute("UPDATE documents SET created_on='2000-02-28'")
    for field, value in [('as_of_date', '1900-02-29'), ('as_of_date', '2000-02-29T00:00'),
                         ('limit', 1.0), ('promote_used_min', True), ('cosine_threshold', 0),
                         ('jaccard_threshold', 1.01), ('dry_run', 0), ('include_superseded', 'yes')]:
        assert post(port, '/dream', {field: value})[0] == 400
    # A positive cutoff must not round to zero: the two notes are disjoint
    # in both vector and exact-token space. Neither may supersede the other.
    for key in ['cosine_threshold', 'jaccard_threshold']:
        code, report = post(port, '/dream', {key: 1e-9, 'as_of_date': '2000-02-29', 'dry_run': False})
        assert code == 200 and report['summary']['notes_scanned'] == 2, report
        assert report['clusters_found'] == 0 and report['summary']['applied_total'] == 0
    db.execute("""UPDATE banks SET profile_config='{"retention_days":1}' WHERE bank_id='trial'""")
    code, preview = post(port, '/dream', {'as_of_date': '2000-03-01'})
    assert code == 200 and preview['dry_run'] and preview['summary']['retire'] == 2, preview
    assert all(p['evidence']['age_days'] == 2 for p in preview['proposals'])
    # Corrupt policy must not be silently ignored when applying a dream.
    db.execute("""UPDATE banks SET profile_config='{"auto_retire":"no","retention_days":1}'
                  WHERE bank_id='trial'""")
    assert post(port, '/dream', {'dry_run': False})[0] == 500
    assert db.execute('SELECT count(*) FROM recall_feedback').fetchone() == (0,)


def test_dream_merge_provenance_and_rollback(native_store):
    db, _, port = native_store
    post = http_fixture.TestNativeEpLookup._http_post
    ids = [post(port, '/retain', {'source': source, 'content': source})[1]['document_id']
           for source in ['Copper beacon', 'Amber torch', 'Green lamp']]
    db.execute("UPDATE memory_items SET embedding='[1,0,0]'::vector WHERE bank_id='trial'")
    assert post(port, '/feedback', {'document_id': ids[0], 'signal': 'verified'})[0] == 200
    code, preview = post(port, '/dream', {'dry_run': True})
    assert code == 200 and preview['summary']['applied_total'] == 0
    merge, = preview['proposals']
    assert merge['kind'] == 'merge' and merge['evidence']['max_cosine'] == 1
    assert merge['provenance']['source_document_ids'] == ids
    db.execute("ALTER TABLE recall_feedback ADD CONSTRAINT reject_merge CHECK (signal <> 'superseded')")
    assert post(port, '/dream', {'dry_run': False})[0] == 500
    assert db.execute("SELECT count(*) FROM documents WHERE document_metadata ? 'merged_from_ids'").fetchone() == (0,)
    db.execute('ALTER TABLE recall_feedback DROP CONSTRAINT reject_merge')
    code, applied = post(port, '/dream', {'dry_run': False})
    assert code == 200 and applied['summary']['applied_merge'] == 1
    assert applied['proposals'][0]['proposal_id'] == merge['proposal_id']
    assert db.execute("SELECT document_metadata->'merged_from_ids' FROM documents WHERE id=%s",
                      (ids[0],)).fetchone() == (ids[1:],)
    assert db.execute("""SELECT document_id::text, context->>'canonical_document_id', context->>'proposal_id'
                         FROM recall_feedback WHERE signal='superseded' ORDER BY id""").fetchall() == [
        (key, ids[0], merge['proposal_id']) for key in ids[1:]]


def test_dream_promotion_rechecks_after_target_lock(native_store):
    import time

    db, _, port = native_store
    post = http_fixture.TestNativeEpLookup._http_post
    db.execute("INSERT INTO banks(bank_id, embedding_dim) VALUES ('target', 3)")
    db.execute("""UPDATE banks SET profile='staging', profile_config='{"promote_to":"target"}'
                  WHERE bank_id='trial'""")
    key = post(port, '/retain', {'source': 'lamp', 'content': 'Amber lantern'})[1]['document_id']
    assert post(port, '/feedback', {'document_id': key, 'signal': 'verified'})[0] == 200
    with ThreadPoolExecutor(max_workers=1) as pool:
        with db.transaction():
            db.execute("SELECT pg_advisory_xact_lock(hashtextextended('retain-source:target:lamp', 0))")
            dream = pool.submit(post, port, '/dream', {'dry_run': False})
            deadline = time.monotonic() + 5
            while not db.execute('''SELECT EXISTS (SELECT 1 FROM pg_locks
                                   WHERE locktype='advisory' AND NOT granted
                                   AND pg_backend_pid() = ANY(pg_blocking_pids(pid)))''').fetchone()[0]:
                assert time.monotonic() < deadline, 'promotion did not wait for the source lock'
                time.sleep(0.01)
            assert post(port, '/feedback', {'document_id': key, 'signal': 'harmful'})[0] == 200
        assert dream.result()[0] == 503
    assert db.execute("SELECT count(*) FROM documents WHERE bank_id='target'").fetchone() == (0,)
    assert db.execute("SELECT verification_status FROM note_accounting WHERE document_id=%s",
                      (key,)).fetchone() == ('harmful',)


def test_dream_promotion_is_atomic(native_store):
    db, _, port = native_store
    post = http_fixture.TestNativeEpLookup._http_post
    db.execute("INSERT INTO banks(bank_id, embedding_dim) VALUES ('target', 3)")
    db.execute("""UPDATE banks SET profile='staging', profile_config='{"promote_to":"target"}'
                  WHERE bank_id='trial'""")
    note = post(port, '/retain', {'source': 'lamp', 'content': 'Copper lantern', 'tags': ['copper']})[1]
    key = note['document_id']
    assert post(port, '/feedback', {'document_id': key, 'signal': 'verified'})[0] == 200
    db.execute("UPDATE banks SET embedding_model_id='other-model' WHERE bank_id='target'")
    assert post(port, '/dream', {'dry_run': False})[0] == 503
    assert db.execute("SELECT count(*) FROM documents WHERE bank_id='target'").fetchone() == (0,)
    db.execute("UPDATE banks SET embedding_model_id=NULL WHERE bank_id='target'")
    db.execute("ALTER TABLE recall_feedback ADD CONSTRAINT reject_apply CHECK (signal <> 'superseded')")
    assert post(port, '/dream', {'dry_run': False})[0] == 500
    assert db.execute("SELECT count(*) FROM documents WHERE bank_id='target'").fetchone() == (0,)
    db.execute('ALTER TABLE recall_feedback DROP CONSTRAINT reject_apply')
    code, report = post(port, '/dream', {'dry_run': False})
    assert code == 200, report
    assert report['summary']['applied_promote_from_staging'] == 1
    receipt = report['proposals'][0]['provenance']['promoted_document_id']
    assert db.execute("SELECT id::text FROM documents WHERE bank_id='target'").fetchone() == (receipt,)
    assert db.execute("SELECT context->>'promoted_document_id' FROM recall_feedback WHERE signal='superseded'").fetchone() == (receipt,)
    # A later staging revision cannot overwrite the first promotion.
    later = post(port, '/retain', {'source': 'lamp', 'content': 'Silver lantern'})[1]
    assert post(port, '/feedback', {'document_id': later['document_id'], 'signal': 'verified'})[0] == 200
    assert post(port, '/dream', {'dry_run': False})[0] == 503
    assert db.execute("SELECT original_text FROM documents WHERE bank_id='target'").fetchall() == [('Copper lantern',)]
    assert db.execute("""SELECT tags, document_metadata->>'promoted_from_document_id',
                         document_metadata->>'promoted_from_bank' FROM documents
                         WHERE bank_id='target'""").fetchall() == [(['copper'], key, 'trial')]


def test_dream_note_boundary_and_apply(native_store):
    from prospecta.dream import fetch_dream_notes

    db, _, port = native_store
    post = http_fixture.TestNativeEpLookup._http_post
    assert post(port, '/docs/put', {'source': 'ledger', 'content': 'Amber', 'expected_rev': 0})[0] == 200
    note = post(port, '/retain', {'source': 'lamp', 'content': 'Copper lantern'})[1]
    key = note['document_id']
    assert post(port, '/feedback', {'document_id': key, 'signal': 'harmful'})[0] == 200
    _, _, notes = fetch_dream_notes(db, bank_id='trial', limit=1)
    assert [n.document_id for n in notes] == [key]

    def dream(dry):
        code, report = post(port, '/dream', {'dry_run': dry, 'limit': 1})
        assert code == 200, report
        assert report['summary']['notes_scanned'] == 1
        return report

    assert dream(True)['summary']['applied_total'] == 0
    db.execute("UPDATE banks SET profile='lived_experience' WHERE bank_id='trial'")
    assert dream(False)['summary']['blocked'] == 1
    assert db.execute('SELECT count(*) FROM recall_feedback').fetchone() == (1,)
    db.execute("UPDATE banks SET profile='task_domain' WHERE bank_id='trial'")
    assert dream(False)['summary']['applied_retire'] == 1
    assert db.execute("SELECT document_id::text FROM recall_feedback WHERE signal='superseded'").fetchall() == [(key,)]
    assert dream(False)['summary']['applied_total'] == 0


def test_feedback_projection_transaction(native_store):
    from tests.test_native_ep_parity import _http_req

    db, _, port = native_store
    post = http_fixture.TestNativeEpLookup._http_post
    note = post(port, '/retain', {'source': 'guide', 'content': 'Copper lantern'})[1]
    key = note['document_id']

    def record(signal, bank='trial'):
        return post(port, '/feedback', {'document_id': key, 'bank': bank, 'signal': signal})

    def summary():
        status, reply = _http_req(port, 'GET', '/accounting?bank=trial')
        assert status == 200
        return reply['accounting']

    assert summary()['notes_tracked'] == 0
    db.execute("INSERT INTO banks(bank_id, embedding_dim) VALUES ('other', 3)")
    assert record('used', 'other')[0] == 404
    assert db.execute('SELECT count(*) FROM recall_feedback').fetchone() == (0,)
    with ThreadPoolExecutor(max_workers=4) as pool:
        assert all(code == 200 for code, _ in pool.map(record, ['recalled'] * 8))
    assert summary()['recalled'] == 8
    assert summary()['review_candidates'][0]['reasons'] == ['recalled_without_use']
    assert record('used')[0] == 200
    assert summary()['review_candidates'] == []
    assert record('harmful')[1]['accounting']['verification_status'] == 'harmful'
    assert record('verified')[0] == 200
    assert summary()['review_candidates'][0]['reasons'] == ['harmful_feedback']
    db.execute('ALTER TABLE note_accounting ADD CONSTRAINT no_more_use CHECK (used < 2)')
    assert record('used')[0] == 500
    assert db.execute('SELECT count(*) FROM recall_feedback').fetchone() == (11,)
    assert summary()['used'] == 1


def test_retain_locked_decisions(native_store):
    db, embed, port = native_store

    def retain(text, source='guide', **kw):
        return http_fixture.TestNativeEpLookup._http_post(port, '/retain', {
            'source': source, 'content': text, **kw})

    with ThreadPoolExecutor(max_workers=6) as pool:
        same = list(pool.map(retain, ['copper'] * 6))
        assert sorted(b['status'] for _, b in same) == ['created'] + ['unchanged'] * 5
        assert len(embed.requests) == 1
        original = same[0][1]['document_id']
        assert all(b['document_id'] == original for _, b in same)
        assert retain('copper', 'elsewhere')[0] == 409
        assert len(embed.requests) == 1
        changed = retain('copper', metadata={'project': 'lab'}, tags=['one', 'two'])[1]
        assert changed == {'document_id': original, 'status': 'replaced'}
        assert retain('copper', tags=['one', 'two'])[1]['status'] == 'unchanged'
        assert retain('copper', tags=['two', 'one'])[1]['status'] == 'replaced'
        assert len(embed.requests) == 3
        embed._dims = 4
        assert retain('failed update')[0] == 503
        assert db.execute('SELECT original_chunk FROM memory_items').fetchall() == [('copper',)]
        embed._dims = 3
        different = list(pool.map(lambda i: retain(f'beacon {i}', 'other'), range(6)))
        assert sorted(b['status'] for _, b in different) == ['created'] + ['replaced'] * 5
        assert db.execute("SELECT count(*) FROM documents WHERE source='other'").fetchone() == (1,)
        assert db.execute('SELECT count(*) FROM memory_items').fetchone() == (2,)

    # The projection may trim boundaries for indexing, never for the source digest.
    text = '---\r\nperson: ["red, blue", green]\r\ncreated: 2024-02-29\r\ntype: field\r\n---\r\nCafé 🌙\r\n'
    assert retain(text, 'unicode')[0] == 200
    stored = db.execute('''SELECT d.original_text, d.person, d.created_on::text, d.source_kind,
        i.original_chunk, i.char_start, i.char_end FROM documents d JOIN memory_items i
        ON i.document_id=d.id WHERE d.source='unicode' ''').fetchone()
    assert stored[:5] == (text, 'red, blue', '2024-02-29', 'field', 'Café 🌙')
    assert text[stored[5]:stored[6]] == stored[4]
    assert retain(text, 'unicode', metadata={'person': 'override'})[1]['status'] == 'replaced'
    assert db.execute("SELECT person FROM documents WHERE source='unicode'").fetchone() == ('override',)
