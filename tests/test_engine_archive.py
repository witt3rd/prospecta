"""Archive-to-evidence tests: native client, real pgvector, offline provider."""
import hashlib
import json
import subprocess
import time

import psycopg
import pytest

from tests.test_engine import client
from tests.test_engine_answer import models
from tests.test_native_ep_parity import _http_req


@pytest.fixture
def archive(client, fresh_db, models):
    base = models.env['PROSPECTA_SYNTH_URL'].removesuffix('/chat/completions')
    models.env = dict(ENGINE_FIXTURE_DB=fresh_db, PROSPECTA_QUERYABLE_MEMORY='1',
                      PROSPECTA_PROBE_URL=base + '/decision', PROSPECTA_PROBE_MODEL='fixture-decision',
                      PROSPECTA_WITNESS_URL=base + '/witness', PROSPECTA_WITNESS_MODEL='fixture-witness')
    models.hook = None

    def respond(path, req):
        data = json.loads(req['messages'][-1]['content'])
        models.requests.append((path, data))
        if models.hook:
            models.hook(path)
        if models.mode == 'timeout':
            time.sleep(0.5)
        if path == '/witness':
            result = {'summary': 'A lantern was mentioned.', 'quote': 'lantern'}
            if models.mode == 'invented':
                result['quote'] = 'invented words'
        else:
            assert path == '/decision'
            opt = 'yes' if 'amber' in data['epoch'] else 'no'
            if models.mode == 'invalid':
                opt = 'not-an-option'
            if models.mode == 'needs':
                opt = 'NEEDS_ANALYSIS'
            result = {'unlisted_clue': 'ESCALATE' if models.mode == 'clue' else 'NONE',
                      'epoch_key': 'provider-cannot-choose-this',
                      'answers': [dict(question_id='q', chosen_option=opt, confidence_pct=80,
                                       needs_analysis_pct=0, entropy_pct=50 if models.mode == 'split' else 0,
                                       quote='lantern')]}
        return 200, {'choices': [{'finish_reason': 'stop', 'message': {'role': 'assistant',
                                                                      'content': json.dumps(result)}}]}

    def call(op, status=200, **payload):
        raw = subprocess.check_output([client, op, 'trial', json.dumps(payload)], env=models.env,
                                      text=True, timeout=10)
        code, body = raw.split('\n', 1)
        assert int(code) == status, body
        return json.loads(body) if status == 200 else body.strip()

    models.respond = respond
    models.call = call
    call('banks.create', bank_id='trial', embedding_dim=3)
    call('banks.create', bank_id='control', embedding_dim=3)
    with psycopg.connect(fresh_db, autocommit=True) as db:
        models.db = db
        yield models


def key(n):
    return dict(agent_id='device', session_id='session', epoch_seq=n)


def put(a, n, body, status=200, **kw):
    return a.call('epochs.put', status, **key(n), turns=[
        dict(turn_index=0, role='compaction_summary', content='inherited rumor'),
        dict(turn_index=1, role='user', content=body)], raw_wire_uri='fixture://wire', **kw)


QUESTION = {'id': 'q', 'prompt': 'Was the lantern amber?', 'options': ['yes', 'no']}


def test_archive_visibility_and_retraction(archive):
    a = archive
    for i, (text, options) in enumerate([
        ('amber lantern', {}), ('hidden lantern', dict(visibility_scope='confined', acl_principals=['keeper'])),
        ('scoped lantern', dict(visibility_scope='scoped', scope_id='room')),
        ('disputed lantern', dict(standing='disputed')), ('withdrawn lantern', dict(standing='retracted')),
        ('denied lantern', dict(provenance_refs=[{'source_key': 'ledger'}])),
        ('another lantern', dict(bank='control')), ('unrelated notebook', {})]):
        put(a, i, text, **options)
    assert not a.requests
    assert a.db.execute('SELECT count(*) FROM memory_items').fetchone() == (0,)
    assert a.db.execute("SELECT count(*) FROM pg_indexes WHERE indexname='skeletal_epochs_active_terms'").fetchone() == (1,)
    a.db.execute("INSERT INTO retracted_sources(bank_id,source_key) VALUES ('trial','ledger')")
    acl = dict(principal='keeper', authorized_scopes=['room'])
    a.call('epochs.get', 404, **key(1), acl=acl)
    before = a.db.execute('SELECT xmin::text FROM skeletal_epochs WHERE epoch_seq=0').fetchone()
    put(a, 0, 'amber lantern')
    assert a.db.execute('SELECT xmin::text FROM skeletal_epochs WHERE epoch_seq=0').fetchone() == before
    put(a, 0, 'different text', 409)
    put(a, 1, 'hidden lantern', 409)  # cannot widen an existing ACL
    put(a, 5, 'denied lantern', 409)  # cannot remove provenance
    a.env['PROSPECTA_QUERYABLE_MEMORY'] = '0'
    assert a.call('ghost.probe', query='lantern')['reason'] == 'feature_disabled'
    assert not a.requests
    a.env['PROSPECTA_QUERYABLE_MEMORY'] = '1'
    result = a.call('ghost.probe', query='lantern', acl=acl)
    assert not result['degraded'] and result['engine'] == 'A', result
    assert len(a.requests) == 1 and a.requests[0][1]['epoch'] == '[user#1] amber lantern'
    assert 'fixture://wire' not in json.dumps(a.requests)
    citation, = result['citations']
    assert citation['raw_wire_uri'] == 'fixture://wire' and citation['quote'] == 'lantern'
    assert citation['content_sha256'] == hashlib.sha256(b'[user#1] amber lantern').hexdigest()
    a.env['PROSPECTA_ARCHIVE_ACL'] = json.dumps({'trial': acl})
    a.call('epochs.get', **key(1), acl=acl)
    a.requests.clear()
    visible = a.call('ghost.probe', query='lantern', acl=dict(acl, allow_shared=False))
    assert {c['epoch_seq'] for c in visible['citations']} == {1, 2}
    assert len(a.requests) == 2
    a.requests.clear()
    a.call('banks.change', profile='staging')
    a.call('ghost.probe', 403, query='lantern', acl=acl)
    assert not a.requests


def test_growing_journal(archive):
    a = archive
    first = dict(role='user', content='Copper 🌙', turn_index=0)
    tool = dict(role='tool', content='lantern', turn_index=1)
    ref = dict(**key(0), raw_wire_uri='fixture://wire')
    saved = a.call('epochs.put', **ref, turns=[first])
    a.call('epochs.put', 409, **ref, turns=[dict(first, content='Copper 🌙 forged continuation')])
    extended = a.call('epochs.put', **ref, turns=[first, tool])
    assert extended['skeletal_text'] == saved['skeletal_text'] + '\n[tool_result#1] lantern'
    a.call('epochs.put', 409, **ref, turns=[first])
    a.call('epochs.put', 409, **ref, turns=[dict(first, content='changed'), tool])
    assert a.call('epochs.get', **key(0))['epoch']['content_sha256'] == extended['content_sha256']
    assert not a.requests
    assert a.call('ghost.probe', query='lantern')['citations'][0]['content_sha256'] == extended['content_sha256']
    ptr = dict(tool, wire_uri='fixture://wire', byte_start=10, byte_end=50, sha256='fixture')
    saved = a.call('epochs.put', **key(1), max_tool_chars=2, turns=[ptr])
    assert saved['escape_pointers']
    a.call('epochs.put', 409, **key(1), max_tool_chars=2, turns=[dict(ptr, byte_start=9), first])
    a.call('epochs.put', **key(1), max_tool_chars=2, turns=[ptr, first])


def test_http_probe_and_index(archive, fresh_db, tmp_path):
    binary = tmp_path / 'prospecta-serve'
    subprocess.run(['bash', 'scripts/build_serve.sh', str(binary)], check=True)
    a = archive
    put(a, 0, 'amber lantern')
    # On one row PostgreSQL prefers the standing index. Check a selective
    # query with ordinary planner settings against a populated archive.
    with a.db.transaction(force_rollback=True):
        a.db.execute("""INSERT INTO skeletal_epochs(bank_id, agent_id, session_id, epoch_seq,
                        skeletal_text, token_estimate, content_sha256)
                        SELECT 'trial','unit','history',n,'stone '||n,3,
                               encode(sha256(convert_to('stone '||n, 'UTF8')), 'hex')
                        FROM generate_series(1, 5000) n""")
        a.db.execute('ANALYZE skeletal_epochs')
        plan = a.db.execute("""EXPLAIN ANALYZE SELECT * FROM skeletal_epochs WHERE bank_id='trial'
                               AND standing='active' AND prospecta_epoch_terms(skeletal_text)
                               && prospecta_epoch_terms('lantern')""").fetchall()
        assert 'skeletal_epochs_active_terms' in str(plan)
    env = dict(a.env, DATABASE_URL=fresh_db, PROSPECTA_BANK='trial', PROSPECTA_SERVICE_HOST='127.0.0.1',
               PROSPECTA_SERVICE_PORT='0', PROSPECTA_SKIP_MIGRATE='1')
    proc = subprocess.Popen([binary], env=env, stderr=subprocess.PIPE, text=True)
    try:
        assert 'embedder disabled' in proc.stderr.readline()
        port = int(proc.stderr.readline().rsplit(':', 1)[1])
        a.mode = 'needs'
        code, result = _http_req(port, 'POST', '/ghost-probe', dict(query='lantern', questions=[QUESTION]))
        assert code == 200 and not result['degraded'] and result['citations'][0]['quote'] == 'lantern'
        assert [path for path, _ in a.requests] == ['/decision', '/witness']
    finally:
        proc.terminate()
        proc.wait(timeout=10)


def test_corrupt_snapshot_and_failed_trace_withhold_answers(archive):
    a = archive
    put(a, 0, 'amber lantern')
    a.db.execute("UPDATE skeletal_epochs SET skeletal_text='changed lantern'")
    invalid = a.call('ghost.probe', query='lantern')
    assert invalid['degraded'] and not invalid['citations'] and not a.requests
    put(a, 1, 'blue lantern')
    a.db.execute("ALTER TABLE ghost_probe_runs ADD CONSTRAINT no_results CHECK (degraded)")
    denied = a.call('ghost.probe', query='blue')
    assert denied['reason'] == 'trace_unavailable' and not denied['clues'] and not denied['citations']


def test_decision_and_witness(archive):
    a = archive
    put(a, 0, 'amber lantern')
    for mode, reason in [('normal', None), ('needs', 'needs_analysis'), ('split', 'split_entropy'),
                         ('clue', 'unlisted_clue')]:
        a.mode = mode
        a.requests.clear()
        result = a.call('ghost.probe', query='lantern', questions=[QUESTION])
        assert result['engine'] == 'C' and not result['degraded'], result
        assert result['answers'][0]['epoch_key'] != 'provider-cannot-choose-this'
        assert a.requests[0][1]['questions'][0]['options'] == ['yes', 'no', 'UNMENTIONED', 'NEEDS_ANALYSIS']
        assert [p for p, _ in a.requests] == (['/decision', '/witness'] if reason else ['/decision'])
        if reason:
            assert reason in result['escalated'][0]['reasons']
    a.mode = 'normal'
    put(a, 1, 'blue lantern')
    result = a.call('ghost.probe', query='lantern', questions=[QUESTION])
    assert len(result['clues']) == 2
    assert all('contradiction' in e['reasons'] for e in result['escalated'])
    trace = a.db.execute('''SELECT engine, candidate_count, escalated_count, escalation_reasons, degraded
                            FROM ghost_probe_runs ORDER BY created_at DESC LIMIT 1''').fetchone()
    assert trace == ('C', 2, 2, [['contradiction'], ['contradiction']], False)


def test_archive_failure_is_not_an_empty_success(archive):
    a = archive
    put(a, 0, 'amber lantern')
    assert not a.call('ghost.probe', query='quartz')['degraded'] and not a.requests
    for mode, questions in [('invalid', [QUESTION]), ('invented', []), ('timeout', [])]:
        a.mode = mode
        result = a.call('ghost.probe', query='lantern', questions=questions, deadline_ms=120 if mode == 'timeout' else 2000)
        assert result['degraded'] and not result['citations'] and not result['answers'] and not result['clues']
    a.env.pop('PROSPECTA_WITNESS_URL')
    assert a.call('ghost.probe', query='lantern')['reason'] == 'archive_probe_unavailable'
    assert a.db.execute('SELECT count(*) FROM ghost_probe_runs WHERE degraded').fetchone() == (4,)


def test_archive_retracted_during_inference(archive):
    a = archive
    put(a, 0, 'amber lantern', provenance_refs=[{'source_key': 'origin'}])
    put(a, 1, 'blue lighthouse')
    a.hook = lambda _: a.db.execute("INSERT INTO retracted_sources(bank_id,source_key) VALUES ('trial','origin')")
    result = a.call('ghost.probe', query='lantern')
    assert result['reason'] == 'archive_changed' and not result['clues'] and not result['citations']
    assert a.db.execute('SELECT degraded FROM ghost_probe_runs').fetchone() == (True,)
    a.hook = None
    a.requests.clear()
    a.call('epochs.get', 404, **key(0))
    assert not a.call('ghost.probe', query='lantern')['citations'] and not a.requests
    assert a.call('epochs.get', **key(1))['epoch']['epoch_seq'] == 1
