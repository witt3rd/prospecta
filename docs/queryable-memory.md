# Queryable Memory: native engine commands

The archive is separate from note retrieval. `epochs.put` (`POST /epochs/put`) skeletonizes turns without a model. Compaction summaries are excluded; tool excerpts can carry escape pointers to external wire data. The engine never dereferences a URI. A repeated write at the same `(bank, agent_id, session_id, epoch_seq)` may replay the stored projection or append complete turns to an active epoch. Send the full epoch, not just the suffix. `tool` is accepted as an alias for `tool_result`. Earlier text, escape pointers, raw URI, visibility, standing and provenance must be preserved. An incompatible rewrite returns 409. This is an engine write rule, not protection against a privileged SQL writer.

`epochs.get` (`POST /epochs/get`) reads by those coordinates. Inaccessible and missing entries both return 404. `ghost.probe` (`POST /ghost-probe`) additionally requires a recall-enabled bank. An inline `epochs` array with entries requests metadata preview, not a search or model call.

## Before enabling

1. Rehearse migration **0027** on a verified restore. It creates a function and a partial GIN index on active skeletal text. An ordinary index build blocks concurrent writes to that table; measure lock time and disk usage before a live upgrade. No transcript rewrite or embedding backfill is required.
2. Review access. By default, only shared entries are readable. `PROSPECTA_ARCHIVE_ACL` is trusted JSON keyed by bank, for example `{"trial":{"principal":"reader","authorized_scopes":["work"],"allow_shared":false}}`. A request must also supply a matching `acl` with the principal and requested scopes to read non-shared entries. A caller may narrow access with `allow_shared:false` or `retracted_sources`. Stored bank-local retractions always apply. This is a deployment ceiling, **not** end-user authentication. Only give access to clients trusted for the configured identity. Do not share that bearer or deployment across mutually untrusted principals.
3. Approve provider disclosure. `PROSPECTA_QUERYABLE_MEMORY=1` enables probes. Set `PROSPECTA_WITNESS_URL`, `PROSPECTA_WITNESS_MODEL` and optionally `PROSPECTA_WITNESS_API_KEY`. For decision passes set the corresponding `PROSPECTA_PROBE_URL`, `PROSPECTA_PROBE_MODEL` and `PROSPECTA_PROBE_API_KEY`. URLs are full HTTPS chat-completions endpoints, not base URLs. Providers receive the query, compiled questions and one authorized skeletal text per call, not the stored pointer fields, ACL, digest or provenance. Text itself can contain sensitive data. No credentials or model endpoints are inherited from ordinary recall.

## Probe contract

```json
{"bank":"trial","query":"lantern","agent_id":"unit","deadline_ms":2000,
 "questions":[{"id":"q","prompt":"Was the lantern amber?","options":["yes","no"]}]}
```

Discovery matches any lowercased alphanumeric/underscore token from the query or question prompts, optionally restricted by `agent_id` and `session_id`. This is lexical overlap, **not semantic retrieval**. Term hashes keep index keys bounded; they are neither authentication nor evidence. Common terms can match many epochs. The deadline limits inference, not final database checks or cleanup.

* Without questions, `auto` chooses A: request witness clues. A witness must abstain (`mentioned:false`) or return a summary and a nonempty verbatim quote.
* With questions, `auto` chooses C: each decision must answer each question exactly once, using listed choices or `UNMENTIONED` / `NEEDS_ANALYSIS`, with integer confidence, analysis and entropy percentages. A concrete choice requires a quote. Contradictions, an unlisted clue, or threshold crossings trigger witnesses. The model cannot assign the epoch identity. This validates structured responses after generation; it does not require provider-side constrained decoding.
* A citation binds the quote to the stored projection, digest and coordinates. The engine checks occurrence, **not** whether a summary is true or follows from the quote. The caller owns raw-wire verification.
* Each worker rechecks the row before transmission. A final database snapshot checks bank and row versions and retractions in the statement recording `ghost_probe_runs`. Trace data contains counts, reason codes, timings and degradation, not prompts or answers. A failed trace or changed evidence withholds results. Changes cannot recall text already delivered to a provider. No trace is possible when storage is unavailable; disabled, denied and preview requests do not run archive inference.

`visible_epoch_count` on a successful database probe counts authorized matching candidates, not all active rows in the bank. A missing count on a degraded response is not zero. Use `degraded` and `reason` to distinguish a failed run from a completed search with no matches. The tests in `tests/test_engine_archive.py` use synthetic evidence, disposable PostgreSQL and local model fixtures, not live model evaluations.
