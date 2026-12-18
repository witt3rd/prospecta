"""Automatic recall: a standalone client and HTTP use the same compiled command."""
import json
import subprocess
import threading
import time

import pytest

from tests.test_engine import client
from tests.test_engine_answer import models
from tests.test_native_ep_parity import _http_req


@pytest.fixture
def writer(models):
    models.env.update(PROSPECTA_QUERY_WRITER_URL=models.env['PROSPECTA_SYNTH_URL'].replace('/chat/completions', '/writer'),
                      PROSPECTA_QUERY_WRITER_MODEL='fixture-writer')
    models.searches = [{'query': 'copper', 'terms': ['session', 'report']}, {'query': 'lantern'}]
    models.gate = 1
    models.barrier = None
    models.delay = 0
    models.rank_hook = None

    def respond(path, req):
        models.requests.append((path, req))
        if path == '/systemone':
            return 200, {'answers': {'needs_memory': {'noul': models.gate}}}
        if path == '/writer':
            content = json.dumps({'searches': models.searches}) if models.searches is not None else 'invalid'
            return 200, {'choices': [{'finish_reason': 'stop', 'message': {'role': 'assistant', 'content': content}}]}
        assert path == '/rerank'
        if models.barrier:
            models.barrier.wait(timeout=3)
        if models.rank_hook:
            models.rank_hook()
        if models.delay:
            time.sleep(models.delay)
        return 200, {'results': [{'index': i, 'relevance_score': 0.97 if 'Copper' in doc else 0.71}
                                 for i, doc in enumerate(req['documents'])]}
    models.respond = respond
    return models


def test_direct_auto(client, fresh_db, writer):
    env = dict(writer.env, ENGINE_FIXTURE_DB=fresh_db)

    def call(op, status=200, **payload):
        raw = subprocess.check_output([client, op, 'trial', json.dumps(payload)], env=env, text=True, timeout=15)
        code, body = raw.split('\n', 1)
        assert int(code) == status, body
        return json.loads(body) if status == 200 else body

    call('banks.create', bank_id='trial', embedding_dim=3)
    for source, content, project in [('lamp', 'Copper lamp AX77', 'garden'), ('copy', 'Quartz lantern', 'garden'),
                                     ('excluded', 'Excluded lantern', 'garden'), ('private', 'Hidden lamp', 'other')]:
        call('notes.retain', content=content, source=source, metadata={'project': project, 'created_on': '2024-02-29'})
    writer.gate = 0
    assert call('notes.expand', prompt='ok')['skipped']
    assert [p for p, _ in writer.requests] == ['/systemone']
    writer.requests.clear()
    result = call('notes.expand', task={'title': 'Inspect AX77', 'ask': 'check the lamp', 'project': 'garden'},
                  excluded_sources=['excluded'], allowed_projects=['garden'])
    assert [p for p, _ in writer.requests] == ['/writer', '/rerank', '/rerank'], result
    assert all(s not in json.dumps(writer.requests) for s in ['Hidden lamp', 'Excluded lantern'])
    assert result['searches'][0]['terms'] == ['AX77']
    winner, = result['items']
    assert winner['source'] == 'lamp' and winner['found_by'] == [1, 2]
    assert winner['collapsed_sources'] == ['copy']
    assert '[1] source=lamp' in result['block'] and 'found_by=1,2' in result['block']
    assert call('notes.expand', gate=False, prompt='lamp', min_score=0.99)['items'] == []
    writer.gate = 'invalid'
    writer.searches = None
    fallback = call('notes.expand', prompt='inspect AX77')
    assert fallback['queries'] == ['inspect AX77'] and fallback['searches'][0]['terms'] == ['AX77']
    assert fallback['fallbacks'] == ['gate_failed', 'writer_fallback']
    writer.searches = [{'terms': ['session', 'IMPORTANT']}]
    filtered = call('notes.expand', gate=False, prompt='find my report')
    assert filtered['skipped'] and not filtered['queries']
    writer.searches = [{'query': 'copper', 'date_from': '2024-02', 'date_to': '2024-02'},
                       {'query': 'lantern', 'date_from': '2024-02-31'}]
    first = call('notes.expand', prompt='lamp', gate=False, max_searches=1)
    assert first['queries'] == ['copper'] and first['searches'][0]['date_to'] == '2024-02-29'
    # Make the semantic lane unavailable: a match now has to come from
    # the exact terms, even though the query would be a date-only listing.
    env.pop('ENGINE_FIXTURE_EMBED_URL')
    writer.searches = [{'query': 'the', 'terms': ['AX77'], 'date_from': '2024-01-01'}]
    by_id = call('notes.expand', prompt='lamp', gate=False)
    assert [(i['source'], i['match_kind']) for i in by_id['items']] == [('lamp', 'exact')]
    assert 'semantic_unavailable' in by_id['fallbacks']
    writer.requests.clear()
    writer.searches = [{'query': 'the', 'date_from': '2024-01-01'}]
    dates = call('notes.expand', prompt='lamp', gate=False, allowed_projects=['garden'], excluded_sources=['excluded'])
    assert dates['items'] and all(i['match_kind'] == 'date' for i in dates['items'])
    assert [path for path, _ in writer.requests] == ['/writer']
    # First job completes, then a retraction reaches PostgreSQL during the
    # second rerank. Only the final joined recheck can invalidate the first.
    writer.searches = [{'query': 'copper'}, {'query': 'quartz'}]
    key = by_id['items'][0]['document_id']
    calls = []

    def withdraw():
        calls.append(1)
        if len(calls) == 2:
            call('feedback.record', document_id=key, signal='superseded')

    writer.rank_hook = withdraw
    refused = call('notes.expand', 503, prompt='lamp', gate=False)
    assert 'Copper' not in refused and len(calls) == 2
    writer.rank_hook = None
    control = call('notes.expand', prompt='lamp', gate=False)
    assert [i['source'] for i in control['items']] == ['copy']
    # Without provider endpoints the ordinary lexical path is still usable.
    for setting in ('PROSPECTA_QUERY_WRITER_URL', 'PROSPECTA_DECISION_URL', 'PROSPECTA_RERANK_URL'):
        env.pop(setting)
    writer.requests.clear()
    local = call('notes.expand', prompt='quartz')
    assert local['items'][0]['source'] == 'copy' and local['degraded']
    assert {'writer_fallback', 'gate_unavailable', 'reranker_unavailable'} <= set(local['fallbacks'])
    assert not writer.requests
    env.update(writer.env)
    call('banks.change', profile='staging')
    writer.requests.clear()
    call('notes.expand', 403, prompt='lamp')
    assert not writer.requests


def test_parallel_auto(fresh_db, writer, tmp_path):
    binary = tmp_path / 'prospecta-serve'
    subprocess.run(['bash', 'scripts/build_serve.sh', str(binary)], check=True)
    env = dict(writer.env, DATABASE_URL=fresh_db, PROSPECTA_BANK='trial', PROSPECTA_SERVICE_PORT='0',
               PROSPECTA_SERVICE_HOST='127.0.0.1', PROSPECTA_SKIP_MIGRATE='1', PROSPECTA_DB_POOL_MAX='2',
               PROSPECTA_EMBED_MODEL='fixture', PROSPECTA_EMBED_BASE_URL=writer.env['ENGINE_FIXTURE_EMBED_URL'])
    proc = subprocess.Popen([binary], env=env, stderr=subprocess.PIPE, text=True)
    try:
        assert 'embedder enabled' in proc.stderr.readline()
        port = int(proc.stderr.readline().rsplit(':', 1)[1])
        assert _http_req(port, 'POST', '/retain', dict(source='guide', content='Copper lantern', create=True))[0] == 200
        writer.barrier = threading.Barrier(2)
        for _ in range(3):
            code, out = _http_req(port, 'POST', '/expand', dict(prompt='lantern', max_concurrency=2))
            assert code == 200 and not out['degraded'], out
            assert out['items'][0]['found_by'] == [1, 2]
        assert not writer.barrier.broken
        writer.barrier = None
        writer.delay = 0.6
        code, out = _http_req(port, 'POST', '/expand', dict(prompt='lamp', gate=False, deadline=0.25))
        assert code == 200 and out['degraded'] and out['deadline_hit'], out
        assert not out['items']
        writer.delay = 0
        assert _http_req(port, 'POST', '/expand', dict(prompt='lamp'))[1]['items']
        # More jobs than connections must not exhaust the pool or reorder attribution.
        writer.searches = [{'query': 'lamp ' + str(n)} for n in range(12)]
        code, out = _http_req(port, 'POST', '/expand', dict(prompt='lamp', max_concurrency=8))
        assert code == 200 and not out['degraded'], out
        assert out['items'][0]['found_by'] == list(range(1, 13))
    finally:
        proc.terminate()
        proc.wait(timeout=10)
