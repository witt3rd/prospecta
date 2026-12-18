"""Epoch commands executed by the compiled application with synthetic receipts."""
import hashlib
import json
from pathlib import Path

from tests.engine_steps import Steps


def test_migration_0025_exists_and_is_additive():
    root = Path(__file__).resolve().parents[1] / 'prospecta/db/migrations'
    sql = (root / '0025_queryable_epochs.sql').read_text()
    assert 'CREATE TABLE IF NOT EXISTS skeletal_epochs' in sql
    assert 'escape_pointers JSONB' in sql
    assert 'ALTER TABLE memory_items' in sql and 'idx_memory_items_lineage' in sql
    assert 'USING gin' in (root / '0027_epoch_search.sql').read_text()


def test_queryable_memory_flag_default_off():
    for flag in ['', '0', 'false', 'unknown', '1', 'TRUE', 'yes', 'on']:
        with Steps('ghost.probe', {'query': 'beacon'}) as p:
            p.advance('archive', tag=flag)
            if flag in ('1', 'TRUE', 'yes', 'on'):
                p.expect('connect')
            else:
                assert p.reply()['reason'] == 'feature_disabled'


def test_epoch_put_and_get_enforces_acl_and_retraction():
    key = dict(agent_id='agent-1', session_id='sess-9', epoch_seq=1)
    request = dict(key, raw_wire_uri='fixture://wire', max_tool_chars=16,
                   visibility_scope='confined', acl_principals=['agent-1'],
                   provenance_refs=[{'source_key': 'src-a', 'content_hash': 'h1'}], turns=[
                       {'role': 'compaction_summary', 'turn_index': 0, 'content': 'drop me'},
                       {'role': 'user', 'turn_index': 1, 'content': 'check hypothesis'},
                       {'role': 'tool', 'turn_index': 2, 'content': 'X' * 40, 'wire_uri': 'fixture://wire',
                        'byte_start': 10, 'byte_end': 90, 'sha256': 'fixture'}])
    with Steps('epochs.put', request) as p:
        p.advance('connect')
        args = p.advance('sql', tag='INSERT 0 1')['params']
        saved = p.reply()
    assert 'drop me' not in saved['skeletal_text'] and 'check hypothesis' in saved['skeletal_text']
    assert saved['content_sha256'] == hashlib.sha256(saved['skeletal_text'].encode()).hexdigest()
    assert len(saved['escape_pointers']) == 1
    row = args[:14] + ['1']
    row[10] = json.dumps(request['acl_principals'])
    grants = json.dumps({'trial': {'principal': 'agent-1'}})
    for principal, withdrawn, expected in [('agent-1', [], 200), ('agent-2', [], 404), ('agent-1', ['src-a'], 404)]:
        with Steps('epochs.get', dict(key, acl={'principal': principal}, retracted_sources=withdrawn)) as p:
            p.advance('archive', rows=[[grants]])
            p.advance('sql', rows=[row])
            reply = p.reply(expected)
            if expected == 200:
                assert reply['epoch']['content_sha256'] == saved['content_sha256']
            else:
                assert reply == 'epoch not found'
