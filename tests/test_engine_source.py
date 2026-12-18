"""Real host views and pgvector; only the embedding provider is a fixture."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import subprocess

import psycopg
import pytest

from tests.test_engine import client
from tests.test_native_ep_lookup import _MockEmbedServer
from tests.test_native_ep_parity import _http_req


def test_read_failure_never_runs_retirement():
    from tests.engine_steps import Steps

    request = {'kind': 'note', 'record_id': "item'42"}
    with Steps('source.index', request) as program:
        program.advance('sources', tag='host_app', rows=[['records', '8']])
        assert program.advance('sql', tag='BEGIN')['text'] == 'BEGIN'
        assert 'pg_advisory_xact_lock' in program.advance('sql')['text']
        assert 'source_refs' in program.advance('sql', rows=[['opaque', 'existing']])['text']
        read = program.advance('sql', success=False)
        assert '"host_app"."records"' in read['text'] and "item'42" not in read['text']
        assert read['params'] == ['note', "item'42"]
        assert program.advance('sql', tag='ROLLBACK')['text'] == 'ROLLBACK'
        assert program.reply(500) == 'source view read failed'
    with Steps('source.index', request) as program:
        program.advance('sources', tag='host_app', rows=[['not.an.identifier', '8']])
        assert 'invalid source view' in program.reply(409)
    with Steps('source.remove', dict(request, bank='other')) as program:
        assert 'fixed by the host' in program.reply(400)


@pytest.fixture
def host(fresh_db, client):
    provider = _MockEmbedServer(dims=3)
    env = dict(ENGINE_FIXTURE_DB=fresh_db, ENGINE_FIXTURE_EMBED_URL=provider.base_url,
               PROSPECTA_SOURCE_SCHEMA='host_app', PROSPECTA_SOURCE_VIEWS='records, extra')

    def call(op, status=200, **payload):
        result = subprocess.check_output([client, op, 'trial', json.dumps(payload)], text=True, env=env, timeout=15)
        code, body = result.split('\n', 1)
        assert int(code) == status, body
        return json.loads(body) if status == 200 else body

    try:
        with psycopg.connect(fresh_db, autocommit=True) as db:
            db.execute('''CREATE SCHEMA host_app;
                CREATE TABLE host_app.entries (record_id text PRIMARY KEY, revision text, title text,
                    body text, audience text, created date, gone timestamptz);
                CREATE VIEW host_app.records AS SELECT 'note' AS kind, record_id, revision, title,
                    body AS text, NULL::text AS person, 'garden' AS project, created AS created_date,
                    audience AS audience_key, gone AS deleted_at FROM host_app.entries;
                CREATE VIEW host_app.extra AS SELECT * FROM host_app.records WHERE false;
                INSERT INTO host_app.entries VALUES ('a','r:01','Guide','Copper lantern','red','2024-03-01',NULL)''')
            call('banks.create', bank_id='trial', embedding_dim=3)
            yield call, db, env, provider
    finally:
        provider.close()


def test_direct_source_lifecycle(host):
    call, db, env, provider = host
    assert call('source.check')['configured']
    ref = dict(kind='note', record_id='a')
    assert call('source.coverage')['coverage'][0]['missing'] == [dict(record_id='a', revision='r:01')]
    first = call('source.index', **ref)
    assert first == dict(**ref, status='indexed', revision='r:01', items=1)
    assert call('source.index', **ref)['status'] == 'unchanged'
    assert len(provider.requests) == 1
    assert db.execute('SELECT original_text,content_hash FROM documents').fetchone() == (
        '', hashlib.sha256(b'note\x00a\x00r:01').hexdigest())
    assert db.execute('SELECT original_chunk FROM memory_items').fetchone() == ('Guide\n\nCopper lantern',)

    def search(key):
        return call('notes.lookup', questions=['lantern'], allowed_audience_keys=[key])['results'][0]['results']

    assert not search('blue')
    assert search('red')[0]['revision'] == 'r:01'
    db.execute("UPDATE host_app.entries SET revision='r:02', body='Silver lantern', audience='blue'")
    assert call('source.coverage')['coverage'][0]['stale'] == [
        dict(record_id='a', revision='r:02', indexed_revision='r:01')]
    provider._dims = 4
    call('source.index', 503, **ref)
    assert db.execute('SELECT revision FROM source_refs').fetchone() == ('r:01',)
    assert db.execute('SELECT original_chunk FROM memory_items').fetchone() == ('Guide\n\nCopper lantern',)
    provider._dims = 3
    with ThreadPoolExecutor(max_workers=4) as pool:
        states = list(pool.map(lambda _: call('source.index', **ref)['status'], range(4)))
    assert sorted(states) == ['indexed', 'unchanged', 'unchanged', 'unchanged']
    assert not search('red') and search('blue')[0]['revision'] == 'r:02'
    # A standalone note and a versioned head may share this display name.
    call('notes.retain', source='note:a', content='Ordinary note')
    call('docs.put', source='note:a', content='Versioned note')
    assert call('source.coverage')['coverage'][0]['indexed'] == 1
    assert call('dream.run')['notes_scanned'] == 1
    db.execute('DROP VIEW host_app.extra')
    call('source.index', 500, **ref)
    assert db.execute('SELECT count(*) FROM source_refs').fetchone() == (1,)
    env['PROSPECTA_SOURCE_VIEWS'] = 'records'
    db.execute('UPDATE host_app.entries SET gone=now()')
    assert call('source.coverage')['coverage'][0]['orphaned'] == [dict(record_id='a', indexed_revision='r:02')]
    assert call('source.index', **ref)['status'] == 'removed'
    assert call('source.remove', **ref)['status'] == 'absent'
    assert db.execute('SELECT original_text FROM documents ORDER BY versioned').fetchall() == [
        ('Ordinary note',), ('Versioned note',)]
    assert db.execute('SELECT count(*) FROM memory_items').fetchone() == (2,)


def test_changed_view_during_embedding_is_not_published(host):
    from tests.test_native_embed_client import _MockEmbedServer as CallbackServer

    call, db, env, _ = host
    ref = dict(kind='note', record_id='a')
    call('source.index', **ref)
    db.execute("UPDATE host_app.entries SET revision='2', body='Silver lantern'")

    def change(req, _):
        db.execute("UPDATE host_app.entries SET revision='3', audience='green'")
        return 200, {'data': [{'index': 0, 'embedding': [1, 0, 0]}]}

    server = CallbackServer(change)
    try:
        env['ENGINE_FIXTURE_EMBED_URL'] = server.base_url
        call('source.index', 409, **ref)
        assert db.execute('SELECT revision FROM source_refs').fetchone() == ('r:01',)
        assert db.execute('SELECT original_chunk FROM memory_items').fetchone() == ('Guide\n\nCopper lantern',)
        assert call('source.index', **ref)['revision'] == '3'
        assert db.execute('SELECT audience_key FROM source_refs').fetchone() == ('green',)
    finally:
        server.close()


def test_document_scope_and_reconciliation(host):
    call, db, env, provider = host
    doc = dict(kind='note', project='garden', title='Guide')
    db.execute("INSERT INTO host_app.entries VALUES ('β','r🌙','Guide','First','red','2024-02-29',NULL)")
    refs = [doc, {}, doc, dict(kind='note'), dict(kind='note', record_id='missing')]
    result = call('source.reconcile', references=refs)
    assert (result['indexed'], result['unchanged'], result['absent']) == (1, 1, 1), result
    assert [x['reference'] for x in result['unreadable']] == [{}, {'kind': 'note'}]
    expected = hashlib.sha256(json.dumps([['β','r🌙'], ['a','r:01']]).encode()).hexdigest()
    assert db.execute('SELECT record_id,revision FROM source_refs').fetchone() == ('doc:["garden", "Guide"]', expected)
    assert db.execute('SELECT original_chunk FROM memory_items').fetchone() == ('Guide\n\nFirst\n\nCopper lantern',)
    assert call('source.coverage')['coverage'][0]['indexed'] == 1
    db.execute("UPDATE host_app.entries SET audience='blue',revision='new' WHERE record_id='β'")
    assert call('source.reconcile', references=[doc])['unreadable']
    assert db.execute('SELECT revision FROM source_refs').fetchone() == (expected,)
    db.execute("DELETE FROM host_app.entries WHERE record_id='β'")
    assert call('source.coverage')['coverage'][0]['stale'][0]['indexed_revision'] == expected
    assert call('source.reconcile', references=[doc])['indexed'] == 1
    db.execute('DELETE FROM host_app.entries')
    assert call('source.reconcile', references=[doc])['removed'] == 1
    assert call('source.coverage', kind='note')['coverage'][0]['live'] == 0
    env['PROSPECTA_SOURCE_SCHEMA'] = 'not.an.identifier'
    call('source.check', 409)


def test_http_source_commands(host, fresh_db, tmp_path):
    _, db, env, provider = host
    binary = tmp_path / 'prospecta-serve'
    subprocess.run(['bash', 'scripts/build_serve.sh', str(binary)], check=True)
    opts = dict(env, DATABASE_URL=fresh_db, PROSPECTA_SKIP_MIGRATE='1', PROSPECTA_SERVICE_PORT='0',
                PROSPECTA_BANK='trial', PROSPECTA_SERVICE_HOST='127.0.0.1', PROSPECTA_DB_POOL_MAX='2',
                PROSPECTA_EMBED_MODEL='fixture', PROSPECTA_EMBED_BASE_URL=provider.base_url)
    bad = subprocess.run([binary], env=dict(opts, PROSPECTA_SOURCE_VIEWS='missing'),
                         timeout=8, capture_output=True, text=True)
    assert bad.returncode != 0 and 'source contract' in bad.stderr
    proc = subprocess.Popen([binary], env=opts, stderr=subprocess.PIPE, text=True)
    try:
        assert 'embedder enabled' in proc.stderr.readline()
        port = int(proc.stderr.readline().rsplit(':', 1)[1])
        ref = {'kind': 'note', 'record_id': 'a'}
        code, result = _http_req(port, 'POST', '/reconcile', {'references': [ref]*9, 'concurrency': 4})
        assert code == 200 and result['indexed'] == 1 and result['unchanged'] == 8, result
        assert len(provider.requests) == 1
        assert _http_req(port, 'GET', '/coverage?kind=note&project=garden')[1]['coverage'][0]['indexed'] == 1
        assert _http_req(port, 'GET', '/coverage?bank=')[0] == 400
        assert _http_req(port, 'POST', '/remove', ref)[1]['status'] == 'removed'
        assert _http_req(port, 'POST', '/index', dict(kind='note', reindex=True))[1]['indexed'] == 1
        db.execute('DELETE FROM host_app.entries')
        assert _http_req(port, 'POST', '/index', dict(kind='note', reindex=True))[1]['removed'] == 1
        assert _http_req(port, 'POST', '/reconcile', dict(references=[ref], concurrency=33))[0] == 400
    finally:
        proc.terminate()
        proc.wait(timeout=10)
