"""Migration commands are independent of the service and Python runner."""
import subprocess

import psycopg

from prospecta.db.migrate import MIGRATIONS_DIR, get_schema_version, run_migrations
from tests.engine_steps import Steps
from tests.test_engine import client  # noqa: F401


def test_scripts_only_from_trusted_catalog():
    with Steps('schema.migrate', {'sql': 'NOT A SCRIPT'}, '') as p:
        p.expect('migrations')
        p.resume(success=False)
        p.reply(400)
    with Steps('schema.migrate', {}, '') as p:
        p.resume(rows=[['1', 'first', 'SELECT 1'], ['1', 'second', 'SELECT 2']])
        p.reply(400)


def test_no_post_commit_on_rollback_tag():
    with Steps('schema.migrate', {}, '') as p:
        p.resume(rows=[['4', 'previous', 'DO NOT REPLAY']])
        for sql, tag in [('BEGIN', 'BEGIN'), ('pg_advisory_xact_lock', 'SELECT 1'),
                         ('CREATE TABLE', 'CREATE TABLE'), ('SELECT version', 'SELECT 1'), ('COMMIT', 'ROLLBACK')]:
            assert sql in p.expect('sql')['text']
            p.resume(tag=tag, rows=[['4']] if sql == 'SELECT version' else [])
        assert 'commit' in p.reply(500)


def migrate(client, db, directory, schema=''):
    raw = subprocess.check_output([client, 'schema.migrate', schema, '{}'], text=True,
                                  env={'ENGINE_FIXTURE_DB': db, 'ENGINE_FIXTURE_MIGRATIONS': str(directory)})
    return tuple(map(int, raw.split()))


def test_standalone_shared_ledger_does_not_inherit_public(client, fresh_db):
    assert get_schema_version(fresh_db) == 27
    assert get_schema_version(fresh_db, schema='new_scope') is None
    assert migrate(client, fresh_db, MIGRATIONS_DIR, 'new_scope') == (0, 27, 0, 27)
    assert migrate(client, fresh_db, MIGRATIONS_DIR, 'new_scope') == (0, 0, 27, 27)
    assert run_migrations(fresh_db, schema='new_scope')['skipped'] == list(range(1, 28))
    with psycopg.connect(fresh_db) as db:
        assert db.execute('SELECT count(*) FROM new_scope.prospecta_schema_version').fetchone() == (27,)
        assert db.execute('SELECT count(*) FROM public.prospecta_schema_version').fetchone() == (27,)


def test_standalone_atomic_failure_and_retry(client, fresh_db, tmp_path):
    (tmp_path / '100_second.sql').write_text('INSERT INTO markers VALUES (1); SELECT 1/0;')
    (tmp_path / '99_first.sql').write_text('CREATE TABLE markers (n int);')
    assert migrate(client, fresh_db, tmp_path) == (6, 0, 0, 0)
    with psycopg.connect(fresh_db) as db:
        assert db.execute("SELECT to_regclass('markers')").fetchone() == (None,)
    assert get_schema_version(fresh_db) == 27
    (tmp_path / '100_second.sql').write_text('INSERT INTO markers VALUES (1);')
    assert migrate(client, fresh_db, tmp_path) == (0, 2, 0, 100)
    assert migrate(client, fresh_db, tmp_path) == (0, 0, 2, 100)
    with psycopg.connect(fresh_db) as db:
        assert db.execute('SELECT n FROM markers').fetchall() == [(1,)]
