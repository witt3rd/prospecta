# Queryable Memory: native engine commands

The archive is separate from note retrieval. `epochs.put` (`POST /epochs/put`) skeletonizes turns without a model. Compaction summaries are excluded; tool excerpts can carry escape pointers to external wire data. The engine never dereferences a URI. A repeated write at the same `(bank, agent_id, session_id, epoch_seq)` may replay the stored projection or append complete turns to an active epoch. Send the full epoch, not just the suffix. `tool` is accepted as an alias for `tool_result`. Earlier text, escape pointers, raw URI, visibility, standing and provenance must be preserved. An incompatible rewrite returns 409. This is an engine write rule, not protection against a privileged SQL writer.

`epochs.get` (`POST /epochs/get`) reads by those coordinates. Inaccessible and missing entries both return 404. `ghost.probe` (`POST /ghost-probe`) additionally requires a recall-enabled bank. An inline `epochs` array with entries requests metadata preview, not a search or model call.

## Epoch receipts

For read-after-write, send the same `acl` and coordinates on PUT and GET. The engine resolves both against the same trusted bank ceiling. A requested reader outside the stored scope is refused before mutation. The server returns `created`, `appended` or `replayed` only after an actual GET-equivalent database read for that reader verifies the projection. The top-level fields and `readback:true` come from that read, not an echo of the request. `Archive.read_after_write` proves this correspondence for the observed rows, not the SQL implementation or future availability. Authentication still identifies the service credential, not a person named in JSON. No model is called.

An ingestion client without `acl` requests the shared view. It can deposit evidence not visible to it (for example retracted history), but gets only `stored_only`, never a readable receipt or contents. This is not a write authorization mechanism. Callers must inspect `outcome`; HTTP 200 alone is insufficient. A successful GET keeps projection fields inside `epoch`. Validation errors remain HTTP 400.

| Command | HTTP | `outcome` | Meaning |
|---|---|---|---|
| `epochs.put` | 200 | `created` | Inserted a new key. |
| `epochs.put` | 200 | `appended` | Extended an active projection at a complete turn boundary. |
| `epochs.put` | 200 | `replayed` | Matched the stored projection without replacing its row version. |
| `epochs.put` | 200 | `stored_only` | Deposit without read authority. Not a round-trip success. |
| `epochs.put` | 403 | `denied` | Explicit reader ineligible before storage. |
| `epochs.put` | 409 | `conflict` | Neither an allowed extension nor an exact replay. Do not overwrite. |
| `epochs.get` | 200 | `found` | Authorized projection returned with a matching text digest. |
| `epochs.get` | 404 | `not_found` | Missing, withdrawn or outside the reader's access. These look identical. |
| `epochs.get` | 503 | `corrupt` | Authorized row failed its text digest or pointer-array shape check. No content returned. |
| Either | 503 | `unavailable` | Storage failed or its receipt could not be confirmed. Not evidence of absence. |

`Archive.write` in [`Archive.lean`](../spec/ProspectaSpec/Engine/Archive.lean) uses insert-if-absent, then a conditional update only on conflict, then an equality check only if nothing changed. At most one statement mutates a row. A replay can incur two extra database round trips; it does not change `xmin` or invalidate an in-flight probe. Receipts describe each statement's observation, not a lock against subsequent writes. If a response is lost, retry the same projection: another writer may already have extended it. Do not assume that `unavailable` means nothing committed.

`replay_requires_match`, `denial_hides_digest` and `found_requires_integrity` cover the Lean receipt and release decisions. They assume truthful database results and the configured ACL. The digest covers projected text, not pointer contents, provenance, or external bytes. This does not verify raw-wire availability or prove SQL concurrency semantics.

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

* `engine:"B"` is an explicit direct read for a bound bank owner with a matching confined reader, an agent selector, a query and no questions. It returns the matching skeletal text as quoted citations, not summaries or raw pointers. `quoted` means nonempty matches, not relevance or truth. The archive ACL and final trace/version checks still apply. No inference provider receives the exchange. Ordinary service credentials and single-epoch grants do not authorize this bulk read.
* Without questions, `auto` chooses A: request witness clues. A witness must abstain (`mentioned:false`) or return a summary and a nonempty verbatim quote.
* With questions, `auto` chooses C: each decision must answer each question exactly once, using listed choices or `UNMENTIONED` / `NEEDS_ANALYSIS`, with integer confidence, analysis and entropy percentages. A concrete choice requires a quote. Contradictions, an unlisted clue, or threshold crossings trigger witnesses. The model cannot assign the epoch identity. This validates structured responses after generation; it does not require provider-side constrained decoding.
* A citation binds the quote to the stored projection, digest and coordinates. The engine checks occurrence, **not** whether a summary is true or follows from the quote. The caller owns raw-wire verification.
* Each worker rechecks the row before transmission. A final database snapshot checks bank and row versions and retractions in the statement recording `ghost_probe_runs`. Trace data contains counts, reason codes, timings and degradation, not prompts or answers. A failed trace or changed evidence withholds results. Changes cannot recall text already delivered to a provider. No trace is possible when storage is unavailable; disabled, denied and preview requests do not run archive inference.

### Interpreting a probe

`visible_epoch_count` with `count_source:"archive"` counts authorized matching candidates at discovery, not all active rows or successful model calls. The trace must confirm those rows and the bank. `inline` counts only caller-supplied preview rows. `unknown` omits the count. A missing count on a degraded response is not zero. Older servers may omit both `outcome` and `count_source`; never default a missing count to zero.

| `outcome` | Meaning |
|---|---|
| `disabled` | Host did not enable probes. No discovery. |
| `preview` | Inline metadata only; not an archive search. |
| `empty` | Confirmed discovery of zero matches. No inference needed. |
| `no_clue` | Positive match count, no cited decision, escalation or witness clue. |
| `decided` | Cited decisions, no escalation. |
| `escalated` | Follow-up was required but no witness supplied a clue. Inspect decisions and reasons. |
| `witnessed` | At least one cited witness clue. Decisions and escalation reasons may also be present. |
| `provider_unavailable` | A required model was not configured. |
| `unavailable` | Storage, search or worker failure. A worker failure alone does not identify a provider fault. |
| `invalid_response` | Unusable worker JSON or failed decision/witness validation. |
| `deadline` | Inference budget exhausted or a worker reported late. |
| `withheld` | Bank denied recall (403), invalid snapshot or changed evidence. No count. |
| `trace_unavailable` | Missing, malformed or inconsistent trace receipt. No count. |

For example, `{"outcome":"provider_unavailable","degraded":true,"count_source":"archive","visible_epoch_count":14}` means discovery worked but inference could not finish. It says nothing about the relevance of those 14 epochs. `reason` keeps the previous diagnostic codes. A failed second pass discards **all** evidence, including earlier decisions. No partial answer is released. Malformed requests remain HTTP 400.

[`ProbeOutcome.lean`](../spec/ProspectaSpec/Engine/ProbeOutcome.lean) defines release from the trace receipt. `only_confirmed_success` and `failed_count_verified` concern that decision, assuming truthful host receipts and PostgreSQL statement semantics. They do not prove database durability, provider honesty or that the archive stayed unchanged after the statement. The existing trace table stores a numeric work count even when discovery fails; a degraded trace with zero work does not establish a clean miss.
