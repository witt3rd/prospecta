#!/usr/bin/env bash
# Optional SDK check. Nothing in the engine build or test suite invokes this.
set -euo pipefail
cd "$(dirname "$0")/../.."
bash sdk/python/generate.sh | cmp - sdk/python/prospecta_client/_routes.py
work=$(mktemp -d)
trap 'rm -r -- "$work"' EXIT
uv build --wheel --out-dir "$work" sdk/python
uv venv "$work/env"
uv pip install --python "$work/env/bin/python" --no-deps "$work"/*.whl
cat > "$work/client" <<'SH'
#!/bin/bash
exec "${0%/*}/env/bin/python" -I - "$@" <<'PY'
import json
import sys
from urllib.parse import parse_qsl
from prospecta_client import Client, ResponseError

_, origin, token, route, data = sys.argv
client = Client(origin, token=token)
try:
    verb, target = route.split(':', 1)
    path, _, query = target.partition('?')
    name = {'POST:banks': 'create_bank', 'POST:banks/profile': 'change_profile',
            'GET:banks/profile': 'bank_profile'}.get(route.split('?')[0], path.replace('/', '_').replace('-', '_'))
    fields = dict(parse_qsl(query, keep_blank_values=True)) if verb == 'GET' else json.loads(data)
    # The SDK requires an explicit bank even when the wire fixture uses the host default.
    if name not in ('banks', 'create_bank', 'change_profile'):
        fields.setdefault('bank', 'trial')
    print(json.dumps(getattr(client, name)(**fields)))
    print(200)
except ResponseError as error:
    print(error.body.decode())
    print(error.status)
PY
SH
chmod +x "$work/client"
bash tests/native_consumer.sh "$work/client"
