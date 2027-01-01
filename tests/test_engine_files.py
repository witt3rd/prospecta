"""A snapshot is the unit of file ingestion, not a single parsed part."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import subprocess

import psycopg
import pytest

from tests.test_engine import client
from tests.test_native_ep_lookup import _MockEmbedServer


def test_file_selection_before_effects():
    from tests.engine_steps import Steps

    for path, ignored in [('note.md', False), ('internal/secret.md', True),
                          ('repo/.git/config.md', True), ('readme.txt', True)]:
        payload = dict(path=path, relative=path, ignore='internal/')
        with Steps('files.select', payload) as p:
            assert p.reply()['selected'] == (not ignored)
        if ignored:
            # No bytes, SQL or provider receipts should be needed to refuse.
            with Steps('files.index', payload) as p:
                assert p.reply()['status'] == 'skipped'


@pytest.fixture
def files(client, fresh_db):
    embed = _MockEmbedServer(dims=3)
    env = dict(ENGINE_FIXTURE_DB=fresh_db, ENGINE_FIXTURE_EMBED_URL=embed.base_url)

    def call(command='files.index', status=200, **payload):
        raw = subprocess.check_output([client, command, 'trial', json.dumps(payload)], env=env, text=True)
        code, body = raw.split('\n', 1)
        assert int(code) == status, body
        return json.loads(body) if status == 200 else body

    try:
        call('banks.create', bank_id='trial', embedding_dim=3)
        with psycopg.connect(fresh_db, autocommit=True) as db:
            yield call, db, embed
    finally:
        embed.close()


def test_snapshot_identity_and_repair(files):
    call, db, embed = files
    raw = '---\r\ntags:\r\n  - copper\r\n  - brass\r\ncreated: 2024-02-29\r\nperson: Unit\r\ntype: log\r\n---\r\nCafé 🌙\r\n' + 'Copper lamp. ' * 65
    request = dict(path='/fixture/notes/guide.md', relative='notes/guide.md', source_prefix='shelf',
                   content=raw, chunk_size=100, chunk_overlap=20)
    assert call(**request, ignore='notes/')['status'] == 'skipped'
    assert call(path='a.txt', content='anything')['status'] == 'skipped'
    assert not embed.requests
    with ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(lambda _: call(**request), range(4)))
    assert sorted(r['status'] for r in results) == ['new'] + ['unchanged'] * 3
    assert len(embed.requests) == 1
    ids = {r['document_ids'][0] for r in results}
    assert len(ids) == 1
    source, digest, tags, date, person, kind, text = db.execute('''SELECT source,content_hash,tags,
        created_on::text,person,source_kind,original_text FROM documents''').fetchone()
    assert (source, digest, tags) == ('shelf/notes/guide.md', hashlib.sha256(raw.encode()).hexdigest(), ['copper', 'brass'])
    assert (date, person, kind) == ('2024-02-29', 'Unit', 'log')
    rows = db.execute('SELECT char_start,char_end,original_chunk,metadata FROM memory_items ORDER BY ordinal').fetchall()
    assert len(rows) > 1 and text.startswith('Café 🌙')
    for i, (start, end, chunk, md) in enumerate(rows):
        assert text[start:end] == chunk and len(chunk) <= 100
        assert (md['chunk_index'], md['start_char'], md['end_char']) == (i, start, end)
        assert md['source_path'] == request['path']
    key, = ids
    call('feedback.record', document_id=key, signal='verified')
    db.execute('DELETE FROM memory_items WHERE ordinal=0')
    repair = call(**request)
    assert repair['status'] == 'replaced' and repair['document_ids'] == [key]
    assert db.execute('SELECT verification_status FROM note_accounting WHERE document_id=%s',
                      (key,)).fetchone() == ('verified',)
    assert db.execute('SELECT count(*) FROM memory_items').fetchone() == (len(rows),)
    assert call('notes.lookup', questions=['lamp'])['results'][0]['results'][0]['source'] == source


def test_file_scope_and_rollback(files):
    call, db, embed = files
    path = 'guide.md'
    call('docs.put', source=path, content='Version one')
    call('notes.retain', source=path, content='Ordinary')
    call(path=path, content='Initial file')
    assert call(path=path, content='Initial file')['status'] == 'unchanged'
    embed._dims = 4
    call(status=503, path=path, content='Bad replacement')
    assert db.execute('SELECT count(*) FROM documents').fetchone() == (3,)
    assert db.execute("SELECT count(*) FROM memory_items WHERE original_chunk='Initial file'").fetchone() == (1,)
    embed._dims = 3
    call('notes.retain', source=path, content='Ordinary update')
    assert call(path=path, content='Initial file')['status'] == 'unchanged'
    call(status=409, path='other.md', content='Ordinary update')
    assert call('files.remove', sources=[path])['removed'] == 1
    assert db.execute('SELECT original_text FROM documents ORDER BY versioned').fetchall() == [
        ('Ordinary update',), ('Version one',)]
