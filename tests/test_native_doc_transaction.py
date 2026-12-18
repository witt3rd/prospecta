"""Exercise transaction boundaries on real pgvector, with an offline provider."""
import subprocess
from pathlib import Path

import psycopg
import pytest

from prospecta.docs_store import RevisionIntegrityError, doc_put

from tests import test_native_ep_lookup as http_fixture


def test_doc_index_transaction(fresh_db, tmp_path):
    root = Path(__file__).resolve().parents[1]
    binary = tmp_path / 'prospecta-serve'
    subprocess.run(['bash', 'scripts/build_serve.sh', str(binary)], cwd=root, check=True)
    with psycopg.connect(fresh_db, autocommit=True) as db:
        db.execute("INSERT INTO banks(bank_id, embedding_dim) VALUES ('trial', 3)")
        embed = http_fixture._MockEmbedServer(dims=3)
        proc = subprocess.Popen([binary], stderr=subprocess.PIPE, text=True, env={
            'DATABASE_URL': fresh_db, 'PROSPECTA_SKIP_MIGRATE': '1', 'PROSPECTA_BANK': 'trial',
            'PROSPECTA_EMBED_MODEL': 'stub', 'PROSPECTA_EMBED_BASE_URL': embed.base_url,
            'PROSPECTA_SERVICE_PORT': '0', 'PROSPECTA_SERVICE_HOST': '127.0.0.1',
        })
        try:
            assert 'embedder enabled' in proc.stderr.readline()
            port = int(proc.stderr.readline().rsplit(':', 1)[1])

            def put(text, rev):
                return http_fixture.TestNativeEpLookup._http_post(port, '/docs/put', {
                    'source': 'guide', 'content': text, 'expected_rev': rev})[0]

            def state():
                return db.execute('''SELECT h.head_rev, d.original_text, i.original_chunk,
                        (SELECT count(*) FROM document_revisions WHERE document_id = d.id)
                    FROM doc_heads h JOIN documents d ON d.id = h.document_id
                    LEFT JOIN memory_items i ON i.document_id = d.id''').fetchall()

            assert put('first', 0) == 200
            assert http_fixture.TestNativeEpLookup._http_post(port, '/retain', {
                'source': 'guide', 'content': 'separate note'})[0] == 200
            embed._dims = 4
            assert put('second', 1) == 503
            assert state() == [(1, 'first', 'first', 1)]
            embed._dims = 3
            assert put('second', 1) == 200
            assert state() == [(2, 'second', 'second', 2)]
            assert put('', 2) == 200
            assert state() == [(3, '', None, 3)]
            # Simulate a non-versioned writer changing the head behind the ledger.
            db.execute("UPDATE documents SET original_text='damaged' WHERE versioned")
            for text in ('', 'next'):
                assert put(text, 3) == 500
                with pytest.raises(RevisionIntegrityError), db.transaction():
                    doc_put(db, bank_id='trial', source='guide', content=text, expected_rev=3)
                assert state() == [(3, 'damaged', None, 3)]
                assert db.execute('SELECT reverse_delta FROM document_revisions WHERE rev=3').fetchone() == ('',)
        finally:
            proc.terminate()
            proc.wait(timeout=10)
            embed.close()
