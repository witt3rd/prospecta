"""Post-commit repairs: compiled continuations, then standalone real PG."""
import json
import subprocess

import psycopg

from tests.engine_steps import Steps
from tests.test_engine import client  # noqa: F401


KEYS = [str(0x70726F73706563 + i) for i in range(1, 5)]


def lock(p, key, granted=True):
    s = p.expect('sql')
    assert 'pg_try_advisory_lock' in s['text'] and s['params'] == [key]
    p.resume(rows=[['t' if granted else 'f']])


def unlock(p, keys):
    for key in reversed(keys):
        s = p.expect('sql')
        assert 'pg_advisory_unlock' in s['text'] and s['params'] == [key]
        p.resume(rows=[['t']])


def test_contention_and_failure_release_only_held_prefix():
    with Steps('build.chunks', {'batch': 10}) as p:
        lock(p, KEYS[0])
        lock(p, KEYS[1], False)
        assert p.expect('sleep')['ms'] == 50
        p.resume()
        lock(p, KEYS[1])
        assert p.expect('sql')['params'] == [KEYS[2]]
        p.resume(success=False)
        unlock(p, KEYS[:2])
        p.reply(503)


def test_failed_replacement_never_drops_live_index():
    with Steps('build.exact', {'rebuild': True}) as p:
        for key in KEYS:
            lock(p, key)
        assert 'pg_index' in p.expect('sql')['text']
        p.resume(rows=[['1']])
        assert p.expect('sql')['text'].endswith('_new"')
        p.resume()
        assert 'CREATE INDEX CONCURRENTLY' in p.expect('sql')['text']
        p.resume(success=False)
        unlock(p, KEYS)
        p.reply(500)


def test_standalone_repairs_and_replays(client, fresh_db):
    def run(op, **payload):
        raw = subprocess.check_output([client, op, 'trial', json.dumps(payload)],
                                      env={'ENGINE_FIXTURE_DB': fresh_db}, text=True)
        status, body = raw.split('\n', 1)
        assert status == '200', body
        return json.loads(body)

    run('banks.create', bank_id='trial', embedding_dim=3)
    with psycopg.connect(fresh_db, autocommit=True) as db:
        db.execute('DROP INDEX memory_items_body_tsv_trial_chunk_gin')
        db.execute('DROP INDEX memory_items_exact_tsv_gin')
    assert run('build.lexical')['built'] == 1
    assert run('build.lexical')['built'] == 0
    assert run('build.exact')['created']
    assert run('build.exact', rebuild=True)['rebuilt']
    assert not run('build.exact')['created']
    assert run('build.chunks', batch=1)['banks'] == 1
    assert run('build.filters', batch=1)['backfilled'] == 0
