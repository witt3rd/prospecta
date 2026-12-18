# OpenAI-compatible text embeddings

Pinned [OpenRouter POST /embeddings](https://openrouter.ai/docs/api/api-reference/embeddings/submit-an-embedding-request) Markdown with OpenAPI, SHA-256 `98b7cb042780b11815c010c23ade7bbd6a11f2f27ed3bdc9cc63f331652dbc8a`.

Opt in with `VbmLlm.OpenAI.Embeddings.request model inputs width`. The default treats the model as opaque. Set `routed := true` only for a router-qualified identifier: remove one leading `openrouter/`. Send a nonempty array of nonempty strings, positive `dimensions` and `encoding_format: float`. No token IDs, multimodal inputs or base64 replies in this profile.

Pass the same request to `decode` with a parsed reply. Read `data[].index` as a plain natural and `embedding` as numeric lexemes. Sort by index; reject missing, duplicate or extra indices and wrong widths. Ignore other fields. Conversion to finite machine floats, model selection, HTTP and retries are outside this contract.
