# Prospecta HTTP client

Install `prospecta_client-3.0.0-py3-none-any.whl` from the [v3.0.0 release](https://github.com/witt3rd/prospecta/releases/tag/v3.0.0) with `python -m pip install ./prospecta_client-3.0.0-py3-none-any.whl`, or run `pip install ./sdk/python` from the source checkout. The client needs only Python 3.11+ and the standard library. It does not replace `Memory` in place: use `Client` methods and inspect JSON receipts.

Configure PostgreSQL, providers and migrations on the server. Use HTTPS or trusted loopback. Give the client the credential for its [authorized listener](https://github.com/witt3rd/prospecta/blob/v3.0.0/docs/deployment.md#binding-a-service-credential-to-an-actor), not a shared administrative bearer. The `bank` argument selects a bank; it does not grant access.

```python
import os
from prospecta_client import Client

client = Client(os.environ['PROSPECTA_SERVICE_URL'], token=os.environ['PROSPECTA_SERVICE_TOKEN'])
# Use an existing bank. Creation is a separate administrative operation.
result = client.search(bank='trial', query='lantern', limit=5)
for question in result['results']:
    for hit in question['results']:
        print(hit['document_id'])
```

The methods come from the engine's public route table. `banks()` lists the catalog.
`create_bank` and `change_profile` require `bank_id=...`; all other calls require
`bank=...`. GET selectors are URL-encoded. POST fields pass through unchanged.
Use strings for ISO dates. The SDK never supplies an identity or grants access.

| Operation | Methods |
|---|---|
| Bank administration | `banks`, `create_bank`, `bank_profile`, `change_profile` |
| Notes, evidence and answers | `retain`, `lookup`, `search`, `recall`, `ask`, `expand` |
| Review | `feedback`, `accounting`, `dream` |
| Host views | `index`, `remove`, `reconcile`, `coverage` |
| Session archive | `epochs_put`, `epochs_get`, `ghost_probe` |
| Versioned documents | `docs_put`, `docs_get`, `docs_list`, `docs_history`, `docs_index_status` |

```python
note = client.retain(bank='trial', source='demo', content='Copper lantern',
                     expected_state='absent', require_zdr=True)
result = client.lookup(bank='trial', questions=['lantern'], require_zdr=True)
```

Use `require_zdr=True` on every strict `retain`, `lookup`, `index`, `reconcile` or
`remove` call, only against upgraded replicas. On `reconcile` pass it alongside
`references`, not inside the list. Check `retention` and the operation outcome.
Other operations do not support this requirement. Never retry without it.
For authorized withdrawal use `retain(action='withdraw', bank=..., source=...,
document_id=..., expected_state=...)`; `remove` is for a host projection, not withdrawal.
For documents use `source`, `rev` and `expected_rev`, not legacy field aliases.

Results are the service's JSON objects, not legacy `Memory` instances. Inspect status,
degradation, fallback and citation fields before using evidence. HTTP errors raise
`ResponseError` with `status` and raw `body` (potentially private). Transport and decoding
exceptions propagate. The timeout is a socket timeout, not an expansion deadline. No automatic
retries, redirects, proxy discovery, database fallback or provider calls.

From the full checkout on a Lean build host, regenerate the bindings from the service's Lean route declarations with
`bash sdk/python/generate.sh > sdk/python/prospecta_client/_routes.py`. After building the
native service, `bash sdk/python/check.sh` checks drift and runs an independently installed
wheel against the same disposable service contract as `bash tests/native_consumer.sh`.
