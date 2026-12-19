"""Durable indexing across separate client processes, with a disposable bank."""
import json
import subprocess
import threading
import time
from concurrent.futures import ThreadPoolExecutor

import psycopg
import pytest

from tests.test_engine import client, ROOT  # noqa: F401
from tests import test_native_ep_lookup as http_fixture
from tests.test_native_ep_lookup import _MockEmbedServer


@pytest.fixture
def store(fresh_db, client):
    provider = _MockEmbedServer(dims=3)
    env = {'ENGINE_FIXTURE_DB': fresh_db, 'ENGINE_FIXTURE_EMBED_URL': provider.base_url}

    def call(op, status=200, mode='async', bank='trial', **fields):
        raw = subprocess.check_output([client, 'docs.' + op, bank, json.dumps(fields)], text=True,
                                      env=dict(env, PROSPECTA_DOCS_REINDEX_MODE=mode), timeout=15)
        code, body = raw.split('\n', 1)
        assert int(code) == status, body
        return json.loads(body) if status == 200 else body

    try:
        with psycopg.connect(fresh_db, autocommit=True) as db:
            db.execute("INSERT INTO banks(bank_id,embedding_dim) VALUES ('trial',3)")
            yield db, provider, call
    finally:
        provider.close()


def test_recovery_and_explicit_repair(store):
    db, provider, call = store
    args = dict(source='guide', content='Copper beacon')
    assert call('put', **args)['result']['rev'] == 1
    assert call('put', **args)['result']['status'] == 'unchanged'
    assert call('index_status', source='guide')['status'] == 'pending'
    assert not provider.requests
    assert call('work', bank='other')['status'] == 'idle'
    provider._dims = 2
    assert call('work')['status'] == 'retry'
    assert call('index_status', source='guide')['failures'] == 1
    assert call('work')['status'] == 'idle'
    provider._dims = 3
    db.execute('UPDATE doc_index_jobs SET available_at=now()')
    assert call('work') == {'status': 'indexed', 'chunks': 1}
    assert call('index_status', source='guide')['status'] == 'covered'
    db.execute('DELETE FROM memory_items')
    assert call('index_status', source='guide')['status'] == 'gap'
    call('reindex', 409, source='guide', expected_rev=2)
    assert call('reindex', source='guide', expected_rev=1)['chunks'] == 1
    assert call('index_status', source='guide')['rev'] == 1
    assert db.execute('SELECT count(*) FROM document_revisions').fetchone() == (1,)
    call('put', source='guide', content='Next head')
    assert db.execute('SELECT count(*) FROM memory_items').fetchone() == (0,)
    call('put', mode='none', source='guide', content='Private head')
    assert call('work')['status'] == 'idle'
    assert db.execute('SELECT count(*) FROM memory_items').fetchone() == (0,)


def test_intent_and_publication_rollback(store):
    db, provider, call = store
    db.execute('ALTER TABLE doc_index_jobs ADD CONSTRAINT stop_queue CHECK (false)')
    assert call('put', source='guide', content='Copper')['status'] == 'unavailable'
    assert db.execute('SELECT count(*) FROM doc_heads').fetchone() == (0,)
    db.execute('ALTER TABLE doc_index_jobs DROP CONSTRAINT stop_queue')
    call('put', source='guide', content='Copper')
    db.execute("UPDATE doc_index_jobs SET provider_model='other'")
    assert call('work')['status'] == 'idle'
    db.execute("UPDATE doc_index_jobs SET provider_model='fixture'")
    db.execute("UPDATE banks SET embedding_model_id='changed'")
    assert call('work')['status'] == 'retry'
    call('reindex', 503, source='guide', expected_rev=1)
    assert call('put', source='guide', content='Wrong model')['status'] == 'unavailable'
    assert not provider.requests
    db.execute('UPDATE banks SET embedding_model_id=NULL')
    db.execute('UPDATE doc_index_jobs SET available_at=now()')
    db.execute('ALTER TABLE memory_items ADD CONSTRAINT stop_chunk CHECK (false)')
    call('work', 500)
    assert call('index_status', source='guide')['status'] == 'pending'
    assert db.execute('SELECT count(*) FROM memory_items').fetchone() == (0,)
    db.execute('ALTER TABLE memory_items DROP CONSTRAINT stop_chunk')
    db.execute('UPDATE doc_index_jobs SET available_at=now()')
    assert call('work')['status'] == 'indexed'
    provider._dims = 2
    call('reindex', 503, source='guide', expected_rev=1)
    assert db.execute('SELECT original_chunk FROM memory_items').fetchall() == [('Copper',)]


@pytest.mark.parametrize('replace', [True, False])
def test_worker_loses_publication_rights(store, replace):
    db, provider, call = store
    call('put', source='guide', content='Amber')
    entered, release = threading.Event(), threading.Event()
    handler = provider._server.RequestHandlerClass
    send = handler.do_POST

    def blocked(self):
        entered.set()
        assert release.wait(12)
        send(self)

    handler.do_POST = blocked
    with ThreadPoolExecutor() as pool:
        late = pool.submit(call, 'work', 409)
        try:
            assert entered.wait(5)
            assert call('work')['status'] == 'idle'
            if replace:
                assert call('put', source='guide', content='Jade', expected_rev=1)['result']['rev'] == 2
            else:
                db.execute('UPDATE doc_index_jobs SET available_at=now()')
            handler.do_POST = send
            assert call('work')['status'] == 'indexed'
        finally:
            release.set()
        late.result()
    assert db.execute('SELECT original_chunk FROM memory_items').fetchall() == [('Jade' if replace else 'Amber',)]
    assert call('work')['status'] == 'idle'


def test_server_recovers_committed_work_on_start(store, fresh_db, tmp_path):
    db, provider, call = store
    call('put', source='guide', content='Restart')
    binary = tmp_path / 'server'
    subprocess.run(['bash', 'scripts/build_serve.sh', str(binary)], cwd=ROOT, check=True)
    proc = subprocess.Popen([binary], stderr=subprocess.PIPE, text=True, env={
        'DATABASE_URL': fresh_db, 'PROSPECTA_SKIP_MIGRATE': '1', 'PROSPECTA_BANK': 'trial',
        'PROSPECTA_DOCS_REINDEX_MODE': 'async', 'PROSPECTA_EMBED_MODEL': 'fixture',
        'PROSPECTA_EMBED_BASE_URL': provider.base_url, 'PROSPECTA_SERVICE_PORT': '0',
        'PROSPECTA_SERVICE_HOST': '127.0.0.1'})
    try:
        assert 'embedder enabled' in proc.stderr.readline()
        port = int(proc.stderr.readline().rsplit(':', 1)[1])
        end = time.monotonic() + 8
        while db.execute('SELECT count(*) FROM doc_index_jobs').fetchone()[0] and time.monotonic() < end:
            time.sleep(.05)
        assert db.execute('SELECT original_chunk FROM memory_items').fetchall() == [('Restart',)]
        code, body = http_fixture.TestNativeEpLookup._http_post(port, '/docs/index-status', {'source': 'guide'})
        assert code == 200 and body == {'status': 'covered', 'rev': 1, 'chunks': 1, 'expected': 1, 'failures': 0}
    finally:
        proc.terminate()
        proc.wait(timeout=10)
