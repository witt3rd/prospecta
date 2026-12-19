# Agent consumer cutover

The service is the contract. A consumer supplies an explicit bank and receives JSON, not a
connection, SQL fragments, model callbacks or an in-process `Memory`. A service token is not
a per-bank ACL. Use a trusted deployment boundary. No consumer should fall back to another
bank or a local database when the service is unavailable.

## Cutover scope: Animus and Hermes

Follow the [memory evolution plan of record](decisions/0002-consolidation-and-reflection.md).
Keep current operations running. Replacing the service does not migrate direct library consumers.
For Animus, test both the recall backend and the corpus delta loader against an isolated bank.
Compare cursor recovery, duplicate provenance, source replacements, embedding compatibility and
recall before switching. The agent's existing ingestion is not a Prospecta consolidation job.
For Hermes, exercise the plugin paths below separately for Forge and Augur. Neither cutover
implicitly opts a bank into maintenance or external inference.

## Exercised at the HTTP boundary

`tests/native_consumer.sh` uses a fresh service, a disposable pgvector database and invented
notes. Its default client is curl. The optional `sdk/python/check.sh` runs the same assertions
through a wheel installed in a separate environment. Neither test imports the legacy application.

| Caller need | POST | Evidence checked |
|---|---|---|
| Provision | `/banks` | Reject incorrect bearer; return requested `bank_id` and dimension |
| Save conversation | `/retain` | Same `document_id` on replay; same text with a different source conflicts; only one embedding request |
| Explicit search | `/search` | `results[0].results` contains source evidence, Unicode text, snippet and rerank score; date filter excludes it |
| Recall isolation | `/recall` | Another bank returns no hits for the same query |
| Answer | `/ask` | Synthesis with numbered reference, verbatim passage, source and matching document ID |
| Automatic recall | `/expand` | A missing query writer is reported, fallback still produces cited evidence, `excluded_sources` removes it |

Rank and synthesis fixtures check protocol and evidence binding, not relevance or entailment.
For automatic recall, use the [outcome contract](recall-stages.md#standalone-engine-automatic-recall)
to distinguish a clean miss from incomplete, late or withheld results. Do not infer a clean
miss from an empty block. An HTTP success can still carry unavailable or degraded results. A transport failure is not
an empty successful search. Never log the raw response as a diagnostic.

## Remaining Hermes dependencies

Source inspection: `hermes-prospecta` at `0c4a44b` (pins Prospecta v1.1.0). The separately
checked-out `07853c4` pins v1.0.0. Neither checkout was upgraded. Do not switch either by
substituting a package name. The following are acceptance requirements, not claims of parity.

| Consumer locator | Requirement before removing its old dependency |
|---|---|
| `__init__.py` `_existing_note`, `_retain`, `sync_turn` | Use idempotent retain instead of a SQL precheck. Preserve the plugin's duplicate/no-dual-write behavior and distinguish a conflict from an outage. Check changed metadata and missing sources separately. |
| `_read_turn_sources`, `_recover_last_answer`, `_echo_sources` | After restart recover the last two sources for that session, including ordering. Test same-prefix session IDs and bank isolation. Passing a known exclusion list is not recovery. |
| `_search_tool`, `_recall_tool`, `_cited_hit` | Preserve tool JSON, deep search, date windows, stage fallback and explicit sufficiency on/off; map actual result envelopes without implementing ranking. |
| `prefetch_contract.py` `_Run.recall`, `text_of` | Preserve one gate, timezone-relative windows, deadline, exclusions, no-record behavior, fallback notices and distinctions between skipped, empty and unavailable. Legacy per-run status, costs and timings are not established by an `/expand` success. |
| `__init__.py` `_start_shadow`, `_start_dual_write`, `_shadow_submit` | Preserve separately configured banks and providers, origin comparisons and failure isolation. Do not replace background shadowing with blocking requests or transmit private content to another provider implicitly. |
| `initialize`, `_check_recall_stages`, `_start_connection_watch`, `health.py` | Move migrations and provider setup to service operations. Verify existing embedding spaces including local providers, health reporting, lifecycle and observed stage configuration. |
| `cli.py` `_cmd_stats`, `_cmd_sweep_once`, `_cmd_import`, `importer.py` | Use native operational commands with explicit scope. Require a configured corpus for sweep. The plugin's foreign dump format is not equivalent to importing a live Hindsight database. |

Before cutover run the actual plugin against an isolated service and compare tool results,
restart behavior, deadlines and failure paths. Keep the previous deployment available until
consumer acceptance and a rehearsed rollback. Do not use production notes in these fixtures.
