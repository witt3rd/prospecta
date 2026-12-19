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
from prospecta_client import Client, ResponseError

_, origin, token, route, data = sys.argv
client = Client(origin, token=token)
try:
    method = getattr(client, 'create_bank' if route == 'banks' else route)
    print(json.dumps(method(**json.loads(data))))
    print(200)
except ResponseError as error:
    print(error.body.decode())
    print(error.status)
PY
SH
chmod +x "$work/client"
bash tests/native_consumer.sh "$work/client"
