"""Standalone engine + real pgvector + deterministic model transports."""
import http.server
import json
import subprocess
import threading

import psycopg
import pytest

from tests.test_engine import client
from tests.test_native_ep_lookup import _MockEmbedServer
from tests.test_native_ep_parity import _http_req


class Models:
    def __init__(self):
        self.requests = []
        self.mode = 'normal'
        self.before_reply = None

    def respond(self, path, req):
        self.requests.append((path, req))
        if path == '/systemone':
            if self.mode == 'bad_gate':
                return 200, {'answers': {'p0': {'score': True}}}
            count = sum(route == path for route, _ in self.requests)
            n = 3 if self.mode == 'retry_once' and count > 1 else 2
            return 200, {'answers': {'p0': {'score': n}}}
        if path == '/rerank':
            if self.mode in ('retry_once', 'bad_gate', 'still_low'):
                return 200, {'results': [{'index': i, 'relevance_score': 0.8}
                                         for i in range(len(req['documents']))]}
            if self.mode == 'retry':
                self.mode = 'normal'
                return 503, {}
            scores = [{'index': i, 'relevance_score': 0.95 if 'copper' in text.lower() else 0.04}
                      for i, text in enumerate(req['documents'])]
            if self.mode == 'duplicate':
                scores[-1]['index'] = 0
            if self.mode == 'partial':
                scores.pop()
            if self.mode == 'below':
                for score in scores:
                    score['relevance_score'] = 0.1
            return 200, {'results': list(reversed(scores))}
        if self.before_reply:
            self.before_reply()
        claim = {'text': 'The lamp is copper.', 'n': 1, 'quote': 'Copper lamp'}
        if self.mode == 'invented':
            claim['quote'] = 'Silver lamp'
        if self.mode == 'bad_index':
            claim['n'] = 2
        if self.mode == 'uncited':
            claim.pop('n')
        if self.mode == 'injected':
            claim['text'] = 'The lamp is copper. [99]'
        msg = {'role': 'assistant', 'content': json.dumps({'claims': [claim]})}
        if self.mode == 'refusal':
            msg['refusal'] = 'cannot answer'
        return 200, {'choices': [{'index': 0, 'message': msg,
                                  'finish_reason': 'length' if self.mode == 'truncated' else 'stop'}]}


@pytest.fixture
def models():
    service = Models()

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            req = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            status, result = service.respond(self.path, req)
            raw = json.dumps(result).encode()
            self.send_response(status)
            self.send_header('Content-Length', str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def log_message(self, *args):
            pass

    with http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        base = f'http://127.0.0.1:{server.server_port}'
        embed = _MockEmbedServer(dims=3)
        service.env = dict(ENGINE_FIXTURE_EMBED_URL=embed.base_url,
                           PROSPECTA_RERANK_URL=base + '/rerank', PROSPECTA_SYNTH_URL=base + '/chat/completions',
                           PROSPECTA_DECISION_URL=base + '/systemone', PROSPECTA_SYNTH_MODEL='fixture-synth')
        try:
            yield service
        finally:
            embed.close()
            server.shutdown()
            thread.join(timeout=5)


def test_direct_answer(client, fresh_db, models):
    env = dict(models.env, ENGINE_FIXTURE_DB=fresh_db)

    def invoke(op, status=200, **payload):
        response = subprocess.check_output([client, op, 'trial', json.dumps(payload)], env=env, text=True, timeout=15)
        code, body = response.split('\n', 1)
        assert int(code) == status, body
        return json.loads(body) if status == 200 else None

    def ask(**fields):
        return invoke('notes.ask', question='lamp', **fields)

    invoke('banks.create', bank_id='trial', embedding_dim=3)
    assert ask()['answer'] == 'not in memory'
    assert not models.requests
    for name, text in [('a', 'Copper lamp'), ('b', 'Quartz lamp'), ('c', 'Hidden lamp')]:
        invoke('notes.retain', source=name, content=text, metadata={'project': 'hidden' if name == 'c' else 'garden'})
    models.mode = 'retry'
    report = ask(metadata_filter={'project': 'garden'}, limit=1)
    assert [p for p, _ in models.requests] == ['/rerank', '/rerank', '/chat/completions']
    assert report['answer'] == 'The lamp is copper. [1]'
    citation, = report['citations']
    assert (citation['n'], citation['source'], citation['snippet']) == (1, 'a', 'Copper lamp')
    hit, = report['results'][0]['results']
    assert hit['relevance_score'] == 0.95 and hit['document_id'] == citation['document_id']
    assert 'Hidden lamp' not in json.dumps(models.requests)
    assert 'Quartz lamp' not in json.dumps(models.requests[-1])
    assert models.requests[0][1]['top_n'] == 2
    assert models.requests[-1][1]['model'] == 'fixture-synth'
    models.mode = 'below'
    models.requests.clear()
    assert ask()['answer'] == 'not in memory'
    assert [p for p, _ in models.requests] == ['/rerank']
    for models.mode in ['partial', 'duplicate']:
        result = invoke('notes.search', query='lamp')['results'][0]
        assert result['fallback_reason'] == 'reranker_failed' and len(result['results']) == 3
    for models.mode in ['invented', 'bad_index', 'truncated', 'refusal', 'uncited', 'injected']:
        rejected = ask()
        assert rejected['answer'] is None and rejected['reason'] == 'invalid_cited_answer', models.mode
        assert not rejected['citations']
    models.mode = 'normal'
    env.pop('PROSPECTA_SYNTH_URL')
    assert ask()['reason'] == 'synthesis_unavailable'
    env.update(models.env)
    models.before_reply = lambda: invoke('feedback.record', signal='superseded', document_id=citation['document_id'])
    invoke('notes.ask', 503, question='lamp')
    models.before_reply = None
    assert ask()['answer'] == 'not in memory'
    invoke('banks.change', profile='staging')
    models.requests.clear()
    invoke('notes.ask', 403, question='lamp')
    assert not models.requests


def test_sufficiency_retry_is_scoped(client, fresh_db, models):
    env = dict(models.env, ENGINE_FIXTURE_DB=fresh_db)

    def call(op, **payload):
        raw = subprocess.check_output([client, op, 'trial', json.dumps(payload)], env=env, text=True)
        status, body = raw.split('\n', 1)
        assert status == '200', body
        return json.loads(body)

    call('banks.create', bank_id='trial', embedding_dim=3)
    for name, content, project, day in [('first', 'Copper lamp', 'garden', '2026-01-01'),
                                         ('older', 'Amber lamp', 'garden', '2024-01-01'),
                                         ('hidden', 'Hidden lamp', 'other', '2024-01-01'),
                                         ('excluded', 'Excluded lamp', 'garden', '2024-01-01'),
                                         ('retired', 'Retired lamp', 'garden', '2024-01-01')]:
        note = call('notes.retain', source=name, content=content, metadata={'project': project, 'created_on': day})
        if name == 'retired':
            call('feedback.record', document_id=note['document_id'], signal='superseded')
    for mode, verdict in [('retry_once', True), ('still_low', False), ('bad_gate', None)]:
        models.mode = mode
        models.requests.clear()
        result = call('notes.ask', question='lamp', date_from='2025-01-01', excluded_sources=['excluded'],
                      allowed_projects=['garden'], sufficiency=True, decision_model='fixture-gate')
        assert result['sufficient'] is verdict and result['retried'] == (verdict is not None), result
        assert result['answer'] == 'The lamp is copper. [1]'
        gates = [r for path, r in models.requests if path == '/systemone']
        assert len(gates) == (1 if verdict is None else 2)
        assert gates[0]['model'] == 'fixture-gate'
        assert 'Amber lamp' not in json.dumps(gates[0])
        assert ('Amber lamp' in json.dumps(gates[-1])) == (verdict is not None)
        assert all(x not in json.dumps(models.requests) for x in ['Hidden lamp', 'Excluded lamp', 'Retired lamp'])
        assert len([p for p, _ in models.requests if p == '/chat/completions']) == 1


def test_http_answer(fresh_db, models, tmp_path):
    binary = tmp_path / 'prospecta-serve'
    subprocess.run(['bash', 'scripts/build_serve.sh', str(binary)], check=True)
    with psycopg.connect(fresh_db, autocommit=True) as db:
        db.execute("INSERT INTO banks(bank_id,embedding_dim) VALUES ('trial',3)")
    env = dict(models.env, DATABASE_URL=fresh_db, PROSPECTA_BANK='trial', PROSPECTA_SERVICE_PORT='0',
               PROSPECTA_SERVICE_HOST='127.0.0.1', PROSPECTA_SKIP_MIGRATE='1',
               PROSPECTA_EMBED_MODEL='fixture', PROSPECTA_EMBED_BASE_URL=models.env['ENGINE_FIXTURE_EMBED_URL'])
    proc = subprocess.Popen([binary], env=env, stderr=subprocess.PIPE, text=True)
    try:
        assert 'embedder enabled' in proc.stderr.readline()
        port = int(proc.stderr.readline().rsplit(':', 1)[1])
        assert _http_req(port, 'POST', '/retain', dict(source='guide', content='Copper lamp'))[0] == 200
        code, reply = _http_req(port, 'POST', '/ask', dict(question='lamp'))
        assert code == 200 and reply['citations'][0]['source'] == 'guide', reply
        assert reply['rendered'].startswith('The lamp is copper. [1]')
    finally:
        proc.terminate()
        proc.wait(timeout=10)
