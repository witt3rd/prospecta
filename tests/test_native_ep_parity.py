from __future__ import annotations

import json
import os
import subprocess
import urllib.error
import urllib.request
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def _http_req(port: int, method: str, path: str, body: dict | None = None) -> tuple[int, dict]:
    url = f"http://127.0.0.1:{port}{path}"
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(
        url,
        data=data,
        method=method,
        headers={"Content-Type": "application/json"} if data is not None else {},
    )
    try:
        with urllib.request.urlopen(req, timeout=5) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read().decode("utf-8"))


def test_native_epoch_archive_and_retraction(fresh_db, tmp_path):
    import hashlib
    import psycopg

    binary = tmp_path / 'prospecta-serve'
    subprocess.run(['bash', 'scripts/build_serve.sh', str(binary)], cwd=ROOT, check=True)
    with psycopg.connect(fresh_db, autocommit=True) as db:
        db.execute("INSERT INTO banks(bank_id, embedding_dim) VALUES ('trial', 3), ('other', 3)")
        proc = subprocess.Popen([binary], stderr=subprocess.PIPE, text=True, env={
            'DATABASE_URL': fresh_db, 'PROSPECTA_SKIP_MIGRATE': '1', 'PROSPECTA_BANK': 'trial',
            'PROSPECTA_SERVICE_PORT': '0', 'PROSPECTA_SERVICE_HOST': '127.0.0.1',
            'PROSPECTA_QUERYABLE_MEMORY': '1',
        })
        try:
            assert 'embedder disabled' in proc.stderr.readline()
            port = int(proc.stderr.readline().rsplit(':', 1)[1])
            ref = dict(agent_id='agent-1', session_id='sess-1', epoch_seq=0)
            payload = dict(**ref, turns=[
                dict(role='user', turn_index=0, content='Check status'),
                dict(role='assistant', turn_index=1, content='All green')],
                provenance_refs=[dict(source_key='report', content_hash='fixture')])
            for _ in range(2):
                status, saved = _http_req(port, 'POST', '/epochs/put', payload)
                assert status == 200
            assert db.execute('SELECT count(*) FROM skeletal_epochs').fetchone() == (1,)
            db.execute("INSERT INTO retracted_sources(bank_id,source_key) VALUES ('other','report')")
            status, result = _http_req(port, 'POST', '/epochs/get', ref)
            assert status == 200
            text = result['epoch']['skeletal_text']
            assert '[user#0] Check status' in text and '[assistant#1] All green' in text
            assert hashlib.sha256(text.encode()).hexdigest() == saved['content_sha256']
            db.execute("INSERT INTO retracted_sources(bank_id,source_key) VALUES ('trial','report')")
            assert _http_req(port, 'POST', '/epochs/get', ref)[0] == 404
        finally:
            proc.terminate()
            proc.wait(timeout=10)
