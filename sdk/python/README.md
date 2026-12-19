# Prospecta HTTP client

Install this directory alone with `pip install ./sdk/python`. It has no runtime dependencies
outside Python 3.11+ and does not import the legacy `prospecta` package. Configure the database,
providers, allowed audiences and migrations on the server, never in the SDK. Use a trusted
loopback origin or HTTPS. The bearer token grants service access, not a single-bank capability.

```python
import os
from prospecta_client import Client

client = Client(os.environ['PROSPECTA_URL'], token=os.environ['PROSPECTA_SERVICE_TOKEN'])
# Use an existing bank. Creation is a separate administrative operation.
result = client.search(bank='trial', query='lantern', limit=5)
for question in result['results']:
    for hit in question['results']:
        print(hit['document_id'])
```

`create_bank(bank_id=..., embedding_dim=...)`, `retain(bank=..., source=..., content=...)`,
`search(bank=..., query=...)`, `recall(bank=..., query=...)`, `ask(bank=..., question=...)`
and `expand(bank=..., prompt=...)` send JSON fields unchanged. Use strings for ISO dates.
Results are the service's JSON objects, not legacy `Memory` instances. Inspect status,
degradation, fallback and citation fields before using evidence. HTTP errors raise
`ResponseError` with `status` and raw `body` (potentially private). Transport and decoding
exceptions propagate. The timeout is a socket timeout, not an expansion deadline. No automatic
retries, redirects, proxy discovery, database fallback or provider calls.

From the full checkout on a Lean build host, regenerate the bindings from the service's Lean route declarations with
`bash sdk/python/generate.sh > sdk/python/prospecta_client/_routes.py`. After building the
native service, `bash sdk/python/check.sh` checks drift and runs an independently installed
wheel against the same disposable service contract as `bash tests/native_consumer.sh`.
