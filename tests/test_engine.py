"""Exercise the compiled command engine without starting the HTTP service."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import subprocess

import psycopg


ROOT = Path(__file__).resolve().parents[1]


def test_direct_engine(fresh_db, tmp_path):
    # This is a separate link: no endpoint sources, CLI or Python library.
    subprocess.run(['bash', '-ec', '''
        source scripts/build_engine.sh "$1/engine.o"
        "$CC_BIN" "${CFLAGS[@]}" -c tests/engine_client.c -o "$1/client.o"
        bash scripts/link_native.sh "$CC_BIN" "$1/client" "$ENGINE_OBJ" "$1/client.o"
    ''', 'build-client', str(tmp_path)], cwd=ROOT, check=True)
    client = tmp_path / 'client'
    linked = subprocess.check_output(['ldd', client], text=True)
    for dependency in ('libpython', 'libprospecta_core', 'libleanshared'):
        assert dependency not in linked
    symbols = subprocess.check_output(['nm', str(client)], text=True)
    assert 'prospecta_http_server' not in symbols and 'prospecta_ep_handle' not in symbols

    def invoke(op, status=200, bank='trial', **payload):
        result = subprocess.run([client, op, bank, json.dumps(payload)], check=True,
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
