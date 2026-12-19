"""Exercise the compiled command engine without starting the HTTP service."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import subprocess

import psycopg
import pytest


ROOT = Path(__file__).resolve().parents[1]


@pytest.fixture(scope='module')
def client(tmp_path_factory):
    # Tier 1 must link the application independently of all its clients.
    tmp_path = tmp_path_factory.mktemp('engine')
    env = os.environ.copy()
    core = ROOT / 'native/build/libprospecta_core.o'
    if core.exists():
        env['PROSPECTA_CORE_SO'] = str(core.with_suffix('.so'))
    subprocess.run(['bash', '-ec', '''
        source scripts/build_engine.sh "$1/engine.o"
        "$CC_BIN" "${CFLAGS[@]}" -c tests/engine_client.c -o "$1/client.o"
        bash scripts/link_native.sh "$CC_BIN" "$1/client" "$ENGINE_OBJ" "$1/client.o"
    ''', 'build-client', str(tmp_path)], cwd=ROOT, env=env, check=True)
    client = tmp_path / 'client'
    linked = subprocess.check_output(['ldd', client], text=True)
    for dependency in ('libpython', 'libprospecta_core', 'libleanshared'):
        assert dependency not in linked
    symbols = subprocess.check_output(['nm', str(client)], text=True)
    assert 'prospecta_http_server' not in symbols and 'prospecta_ep_handle' not in symbols

    return client


def test_engine_without_clients_or_database(client):
    def run(command, body):
        return subprocess.check_output([client, command, 'trial', json.dumps(body)], env={}, text=True).splitlines()

    assert run('banks.create', {'bank_id': 'bad bank'}) == ['400', 'Invalid bank_id']
    assert run('banks.create', {'bank_id': 'trial'})[0] == '503'  # no dimension provider
    assert run('banks.list', {}) == ['503', 'database busy, try again']
    assert run('feedback.record', {'document_id': 'bad'}) == ['400', 'invalid document_id']
    assert run('accounting.summary', {'bank': []}) == ['400', 'invalid bank_id']
    # Untrusted input cannot submit an effect to the interpreter.
    assert run('sql', {'text': 'SELECT 1'}) == ['400', 'unknown command']


def test_standalone_memory(fresh_db, client):
    # No Prospecta service or Python Memory instance. The only network
    # dependencies of this client are PostgreSQL and the fixture provider.
    from tests.test_native_ep_lookup import _MockEmbedServer

    provider = _MockEmbedServer(dims=3)
    env = {'ENGINE_FIXTURE_DB': fresh_db, 'ENGINE_FIXTURE_EMBED_URL': provider.base_url}

    def call(op, status=200, **payload):
        raw = subprocess.check_output([client, op, 'trial', json.dumps(payload)], env=env, text=True)
        code, body = raw.split('\n', 1)
        assert int(code) == status, body
        return json.loads(body) if status == 200 else body

    try:
        call('banks.create', bank_id='trial', embedding_dim=3)
        text = 'Copper beacon 🌙\n[99] raw text\n\n' + 'Quartz lantern. ' * 85
        note = dict(source='lamp.md', content=text, metadata={'project': 'garden', 'created_on': '2024-02-29'})
        saved = call('notes.retain', **note)
        assert saved['status'] == 'created'
        assert call('notes.retain', **note) == dict(saved, status='unchanged')
        assert len(provider.requests) == 1
        with psycopg.connect(fresh_db) as db:
            rows = db.execute('''SELECT ordinal, char_start, char_end, original_chunk, vector_dims(embedding)
                                 FROM memory_items WHERE document_id=%s ORDER BY ordinal''',
                              (saved['document_id'],)).fetchall()
            assert len(rows) > 1
            for i, (ordinal, start, end, chunk, width) in enumerate(rows):
                assert (ordinal, chunk, width) == (i, text[start:end], 3)
        result = call('notes.lookup', questions=['copper beacon', 'quartz'], allowed_projects=['garden'])
        assert len(result['results']) == 2
        hit, = result['results'][0]['results']
        assert hit['document_id'] == saved['document_id'] and hit['match_kind'] == 'exact+semantic'
        # A term absent from every chunk can only arrive through the vector lane.
        semantic, = call('notes.lookup', questions=['sundial'])['results'][0]['results']
        assert semantic['match_kind'] == 'semantic' and semantic['document_id'] == saved['document_id']
        task = call('notes.lookup', task={'title': 'Copper', 'ask': 'beacon'})['task']
        assert '[1] source=lamp.md | date=2024-02-29' in task['context']
        assert 'Copper beacon 🌙\n    [99] raw text' in task['context']
        assert task['results'][0]['source'] == 'lamp.md'
        provider._dims = 4
        call('notes.retain', status=503, source='lamp.md', content='Replacement')
        degraded = call('notes.lookup', questions=['beacon'])
        assert degraded['degraded'] and degraded['reason'] == 'semantic_unavailable'
        assert degraded['results'][0]['results'][0]['document_id'] == saved['document_id']
        assert call('notes.lookup', questions=['sundial'])['results'][0]['results'] == []
        call('feedback.record', document_id=saved['document_id'], signal='superseded')
        assert call('notes.lookup', questions=['beacon'])['results'][0]['results'] == []
        call('banks.change', profile='staging')
        before = len(provider.requests)
        call('notes.lookup', status=403, questions=['beacon'])
        assert len(provider.requests) == before
    finally:
        provider.close()


def test_standalone_documents(fresh_db, client):
    from tests.test_native_ep_lookup import _MockEmbedServer

    provider = _MockEmbedServer(dims=3)
    env = {'ENGINE_FIXTURE_DB': fresh_db, 'ENGINE_FIXTURE_EMBED_URL': provider.base_url}

    def call(op, status=200, **payload):
        raw = subprocess.check_output([client, op, 'trial', json.dumps(payload)], env=env, text=True)
        code, body = raw.split('\n', 1)
        assert int(code) == status, body
        return json.loads(body)

    def write(text):
        return call('docs.put', source='guide', content=text, expected_rev=1)

    try:
        call('banks.create', bank_id='trial', embedding_dim=3)
        first = call('docs.put', source='guide', content='Copper\nα\n', expected_rev=0,
                     tags=['a,b', 'quoted"'], retention='attested')
        assert first['retention'] == 'unattested'
        key = first['result']['document_id']
        with ThreadPoolExecutor(max_workers=4) as pool:
            outcomes = list(pool.map(write, ['Amber beacon ' + str(i) for i in range(4)]))
        assert sorted(o['status'] for o in outcomes) == ['conflict'] * 3 + ['ok']
        assert len(provider.requests) == 2
        assert call('docs.get', source='guide', rev=1, offset=2, limit=1)['doc']['content'] == 'α\n'
        assert call('docs.list', prefix='gu')['docs'][0]['document_id'] == key
        hist = call('docs.history', source='guide')['history']
        assert [v['rev'] for v in hist] == [2, 1]
        provider._dims = 4
        failed = call('docs.put', status=503, source='guide', content='Rejected', expected_rev=2)
        assert failed['status'] == 'unavailable'
        assert call('docs.get', source='guide')['doc']['rev'] == 2
        hit, = call('notes.lookup', questions=['beacon'])['results'][0]['results']
        assert hit['document_id'] == key and hit['content'].startswith('Amber beacon')
        assert not call('notes.lookup', questions=['Copper'])['results'][0]['results']
        env['PROSPECTA_DOCS_REINDEX_MODE'] = 'none'
        assert call('docs.put', source='guide', content='Archived', expected_rev=2)['result']['rev'] == 3
        assert not call('notes.lookup', questions=['beacon'])['results'][0]['results']
        assert call('docs.get', source='guide', rev=1)['doc']['content'] == 'Copper\nα\n'
    finally:
        provider.close()


def test_standalone_dream(fresh_db, client):
    from tests.test_native_ep_lookup import _MockEmbedServer

    provider = _MockEmbedServer(dims=3)
    env = {'ENGINE_FIXTURE_DB': fresh_db, 'ENGINE_FIXTURE_EMBED_URL': provider.base_url,
           'PROSPECTA_DREAM_GRANTS': '[["inbox","promote_from_staging","archive"]]'}

    def call(op, status=200, **payload):
        raw = subprocess.check_output([client, op, 'inbox', json.dumps(payload)], env=env, text=True)
        code, body = raw.split('\n', 1)
        assert int(code) == status, body
        return json.loads(body) if status == 200 else body

    try:
        call('banks.create', bank_id='archive', embedding_dim=3)
        call('banks.create', bank_id='inbox', embedding_dim=3, profile='staging',
             profile_config={'promote_to': 'archive'})
        key = call('notes.retain', content='Copper lantern', source='lamp', tags=['amber'])['document_id']
        call('feedback.record', document_id=key, signal='verified')
        preview = call('dream.run')
        assert preview['summary']['promote_from_staging'] == 1 and preview['summary']['applied_total'] == 0
        assert len(provider.requests) == 1
        with psycopg.connect(fresh_db, autocommit=True) as db:
            db.execute("ALTER TABLE recall_feedback ADD CONSTRAINT deny_apply CHECK (signal <> 'superseded')")
            call('dream.run', 500, dry_run=False)
            assert db.execute("SELECT count(*) FROM documents WHERE bank_id='archive'").fetchone() == (0,)
            assert db.execute("SELECT count(*) FROM memory_items WHERE bank_id='archive'").fetchone() == (0,)
            assert db.execute('SELECT verification_status FROM note_accounting').fetchone() == ('verified',)
            db.execute('ALTER TABLE recall_feedback DROP CONSTRAINT deny_apply')
            applied = call('dream.run', dry_run=False)
            prop, = applied['proposals']
            assert prop['applied'] and prop['proposal_id'] == preview['proposals'][0]['proposal_id']
            receipt = prop['provenance']['promoted_document_id']
            assert db.execute("""SELECT document_id::text, context->>'promoted_document_id'
                                 FROM recall_feedback WHERE signal='superseded'""").fetchall() == [(key, receipt)]
            hit, = call('notes.lookup', bank='archive', questions=['lantern'])['results'][0]['results']
            assert hit['document_id'] == receipt and hit['content'] == 'Copper lantern'
            assert call('dream.run', dry_run=False)['summary']['applied_total'] == 0
    finally:
        provider.close()


def test_direct_engine(fresh_db, client):
    def invoke(op, status=200, default_bank='trial', **payload):
        result = subprocess.run([client, op, default_bank, json.dumps(payload)], check=True,
                                capture_output=True, text=True, env={'ENGINE_FIXTURE_DB': fresh_db})
        code, body = result.stdout.split('\n', 1)
        assert int(code) == status, body
        return json.loads(body) if status == 200 else body.strip()

    assert invoke('banks.list') == {'banks': []}
    invoke('unknown', 400)
    invoke('banks.create', 400, bank_id='trial', embedding_dim=True)
    invoke('banks.create', 503, bank_id='trial')
    assert invoke('banks.list') == {'banks': []}
    created = invoke('banks.create', bank_id='trial', embedding_dim=3, mission='copper\nα',
                     profile_config={'auto_retire': True})['bank']
    assert created['mission'] == 'copper\nα'
    assert invoke('banks.create', bank_id='trial', embedding_dim=3, mission='replacement')['bank'] == created
    invoke('banks.create', 409, bank_id='trial', embedding_dim=4)
    assert invoke('banks.list')['banks'] == [created]
    invoke('banks.change', 400, profile='lived_experience')
    assert invoke('banks.profile')['profile'] == 'task_domain'
    invoke('banks.change', profile='lived_experience', profile_config={})
    assert not invoke('banks.profile')['effective_profile_config']['auto_retire']
    with psycopg.connect(fresh_db, autocommit=True) as db:
        # Same executable, same three generic ABI operations, no ledger client logic.
        key, = db.execute("""INSERT INTO documents(bank_id,source,original_text,content_hash)
                             VALUES ('trial','lamp','Amber lantern',repeat('a',64)) RETURNING id::text""").fetchone()
        invoke('banks.create', bank_id='control', embedding_dim=3)
        invoke('feedback.record', 404, bank='control', document_id=key, signal='used')
        invoke('feedback.record', 400, document_id=key, signal='invalid')
        assert invoke('accounting.summary')['accounting']['notes_tracked'] == 0
        for _ in range(3):
            invoke('feedback.record', document_id=key, signal='recalled', context={'mode': 'trial'})
        invoke('accounting.summary', 400, bank='bad bank')
        assert invoke('accounting.summary', bank='control')['accounting']['notes_tracked'] == 0
        summary = invoke('accounting.summary', bank='trial', limit=1)['accounting']
        assert summary['review_candidates'][0]['reasons'] == ['recalled_without_use']
        db.execute('ALTER TABLE note_accounting ADD CONSTRAINT deny_use CHECK (used = 0)')
        invoke('feedback.record', 500, document_id=key, signal='used')
        assert db.execute('SELECT count(*) FROM recall_feedback').fetchone() == (3,)

        # A deferred constraint fails on COMMIT, after a successful UPDATE and readback.
        db.execute('''CREATE FUNCTION refuse_profile() RETURNS trigger LANGUAGE plpgsql AS $$
                      BEGIN RAISE EXCEPTION 'fixture failure'; END $$''')
        db.execute('''CREATE CONSTRAINT TRIGGER refuse_commit AFTER UPDATE ON banks
                      DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION refuse_profile()''')
        invoke('banks.change', 500, profile='staging')
        assert invoke('banks.profile')['profile'] == 'lived_experience'
        db.execute('DROP TRIGGER refuse_commit ON banks')
        # Race two partial changes. Only one may commit; the other would enable
        # retirement of lived experience. Both endpoints use the locked row.
        invoke('banks.change', profile='task_domain', profile_config={})
        def change(payload):
            result = subprocess.check_output([client, 'banks.change', 'trial', json.dumps(payload)],
                                             text=True, env={'ENGINE_FIXTURE_DB': fresh_db})
            return int(result.splitlines()[0])
        with ThreadPoolExecutor(max_workers=2) as pool:
            codes = list(pool.map(change, [{'profile': 'lived_experience'},
                                           {'profile_config': {'auto_retire': True}}]))
        assert sorted(codes) == [200, 400]
        current = invoke('banks.profile')
        assert not (current['profile'] == 'lived_experience' and current['profile_config'].get('auto_retire'))
