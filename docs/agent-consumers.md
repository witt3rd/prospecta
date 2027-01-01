# Agent consumer cutover

**One API:** the [Lean route table](../spec/ProspectaSpec/Engine/Routes.lean) defines the
service contract. Direct HTTP and the [generated SDK](../sdk/python/README.md)
(`prospecta-client`, import `prospecta_client.Client`) are equally valid. No client may
use direct Prospecta SQL, run migrations, import the legacy application, or implement
Prospecta ranking or provider routing. Do not install the SDK as a drop-in `Memory`, remove
an operating feed, or route a failed request back to legacy retrieval.

### Application retirement and installed consumers

Removing `Memory` from this repository does **not** update installed environments.
The two target Hermes gateways, Animus conversation reader and separate corpus
writer use the SDK. Do not repoint installed environments to the repository root.
Forge's `deploy/scripts/index-substrate.py`, `deploy/scripts/substrate-index.py`
and historical theme ingest helpers name interfaces already absent before this
removal (`defaults`, `embed` or `cli._common`). No matching scheduled invocation
was found in the checked cron and unit definitions. That is not proof of non-use:
these are unsupported, not converted maintenance commands. Do not run them.
No consumer is authorized to use storage credentials as a fallback.

### Consumer evidence (SDK `953887e`)

The installed SDK and curl each passed the same 25-operation success and adverse
matrix against the direct engine, including strict retain/lookup refusal on loopback.
This establishes route coverage, not consumer adoption. No deployment is implied.

| Consumer revision checked | Actual state and remaining dependency |
|---|---|
| Animus reader `ad2dd2f` | SDK reader deployed across five domain centers. The conversation environment no longer includes the old application or database driver. |
| Animus corpus `b39307f` | SDK-only indexer deployed with a separate bank-bound writer listener (`c4ac307`). The live launcher confirmed a known observation without writing. On disposable PostgreSQL with controlled TLS, a slow commit and a lost receipt held the cursor; retry confirmed all 74 additions without duplicate embedding. No live migration or ledger reseed. The host's cost estimate and pacing are not an account balance check. |
| [Hermes `9a52839`](https://github.com/witt3rd/hermes-prospecta/commit/9a52839c3ebfec39b11d9b6d53ac55680fe4222c) | SDK-only plugin on main. Two live gateways verified with separate [owner listeners](deployment.md#binding-a-service-credential-to-an-actor) and natural capture receipts. Earlier `db26a33` evidence below describes the superseded adapter. |
| Lung `56cc4873` | `MemoryWire.lean` targets the native HTTP API, including `source`, `rev` and `expected_rev`. It does not need a Python runtime. |
| Beings `6330c87` | Provisioning now uses HTTP bank creation and create-only document writes, not the retired CLI. Archive, reflection, daemon and mail callers also use HTTP. This describes source, not every installed timer override. |
| Spire Venue `84d05b7965` | `server/src/memory/prospecta-client.ts` still declares `path`, `revision`, `expected_revision` and `/graph/view`. These are not the public contract. Translating only `path` can drop the expected revision guard. The institutional activation hold remains separate. |

### In-place capture rehearsal

The compiled service recognized a pre-existing synthetic ordinary row with extra attribution,
leaving document and chunk IDs, row versions, metadata and embedding unchanged. A new note
was indexed once in the same bank. The installed delta loader initially exposed a rejected
structured author; capture now preserves that JSON value. An uncertain write replayed without
a second embedding and advanced the disposable cursor; a conflicting edit and a file retirement
held it. This verifies neither every historical record nor the deployed feed. A missing
section in a still-active file is not detected by comparing the remaining notes.

### Hermes process restart

With `hermes-agent` `415c8e0acd` and installed plugin `9a52839`, Hermes' own discovery,
`MemoryManager` and `SessionDB` ran in isolated processes. An explicit note and a completed
turn survived shutdown. A fresh process searched both, returned a qualified cited answer,
recovered the prior assistant reply and excluded that recent turn from automatic context.
Another profile using the first bank's owner credential against a different bank received
403 on reads and writes. No legacy package, database driver, model SDK or provider key was
present in the consumer. This used synthetic data and a loopback service, not either live
gateway. The former `4d37121` Python import-surface test no longer represents this plugin.

### Hermes owner rehearsal

On `91cd221`, an owner could withdraw and read but ordinary retain, bank profile and accounting
returned 403. An administrative bearer working was not evidence of a usable owner installation.
The same installed wheel and SDK `953887e` ran with two disposable banks, distinct owner tokens
and explicit `retain`, `profile` and `accounting` entries. Status, stats, Unicode replay, source
conflict, cited answer, empty-bank abstention, turn capture and provider recreation with two
persisted exclusions passed. Automatic recall reported partial retrieval with loopback providers.
After listener replacement with only `retain` enabled, diagnostics returned 403, cross-bank search
returned 403, fresh capture succeeded, and withdrawal removed the note from search and automatic
context. Replaying it reached standing enforcement (409), not a credential denial.

This used the Hermes provider interface, not a full gateway restart. Verify host installation,
processing authority, backup ownership, prior session exclusions, capture continuity and rollback
before switching a profile. No live credential, grant, gateway or schedule changed.

## Cutover scope: Animus and Hermes

Source baseline: Prospecta `cf53d12`; Animus `718c718` (`script/animus/pyproject.toml`
pins `647ba70`, `corpus/cookie_prospecta/pyproject.toml` pins `f8c64e7`);
`hermes-prospecta` `0c4a44b` pins `647ba70`, while the inspected checkout `07853c4`
pins `f8c64e7`. The two plugin revisions have the same runtime Python sources.
These are repository dependencies, not a live installation inventory.

- **Prospecta:** executable Lean owns storage, eligibility, chunking, ranking, provider
  calls, evidence, write decisions and failure meanings. Fix missing shared semantics
  there, not in a client. The SDK passes fields and replies over HTTP. It must not
  open PostgreSQL, translate private callbacks, retry writes or reimplement `Memory`.
- **Hosts:** select a trusted service and explicit bank, supply authorized scope and
  stable source identities, manage session state and deadlines, and render the actual
  reply. A service bearer is not individual or per-bank authorization. A filter is
  not proof of entitlement. Do not share a bearer across untrusted principals.
- **Operators:** provision compatible banks and providers, migrations, backups and
  health checks outside agent startup. Verify embedding model and space, not just
  dimension. No implicit model activation, maintenance grant or schedule change.

## Exercised at the HTTP boundary

`tests/native_consumer.sh` exercises the compiled service with disposable PostgreSQL
and loopback providers. `sdk/python/check.sh` exercises all 25 public operations through
an independently installed wheel against the direct engine. Neither requires the legacy
Python application. The six calls below are the common consumer subset, not the full API.

| Existing SDK call (always supply the bank) | Consumer contract |
|---|---|
| `create_bank(bank_id=..., embedding_dim=...)` | Provisioning only. Check the returned bank and model; an existing bank is not reconfigured. |
| `retain(bank=..., source=..., content=..., tags=...)` | Use a stable, nonempty source. For new notes use `expected_state="absent"`; for an intended change use the previous `source_state`. Repeat the same guarded payload after uncertainty. `unchanged` confirms current equality, not authorship. Reconcile HTTP 409 `source_conflict` or `state_conflict`; neither is an outage or a successful merge. Verify server support before relying on the guard. |
| `search(bank=..., query=...)` | Read `results[0].results` in order, including `content`, source, document ID, date, score, match and snippet where present. Use `limit`, `depth`, ISO dates and exclusions as needed. Do not recompute a rank or use an empty list alone as a verdict. |
| `recall(bank=..., query=...)` | Explicit retrieval, not automatic context or a generated answer. The fixture checks a separate bank returns no evidence. |
| `ask(bank=..., question=..., sufficiency=...)` | Use `answer_outcome`, `rendered`, `citations`, `results[0].results`, `sufficient`, `gate` and `retried`. Keep the warning: matching a quote does not establish support. Abstention, no evidence and unavailability differ. |
| `expand(bank=..., prompt=..., gate=False, ...)` | When the host already gated, do not gate twice. Pass `agent_last`, `excluded_sources`, remaining `deadline` in seconds and `max_tokens` as applicable. Use `block`, `items`, `queries`, `outcome`, `fallbacks`, `failed`, `late` and `deadline_hit`, not legacy run objects. |

Use the [retrieval outcomes](recall-stages.md#standalone-engine-automatic-recall) and
[service contract](source-contract.md). A socket timeout is not the engine deadline.
Catch `ResponseError` and transport/decoding errors at the host boundary. Respect denial
and withholding; never retry with wider scope. Surface degraded evidence as such. Do
not log raw error bodies, claims, queries or passages. Absent telemetry is unknown,
not zero cost, proof of ranking or proof that nothing was recorded.

### Why legacy parity is not acceptance

At `cf53d12` a separate differential exercise used seven invented notes in one
throwaway bank, the installed SDK and that revision's legacy `Memory` methods. SQL
seeded audience metadata and later withdrew one document, one chunk and one linked
provenance source. Before withdrawal, explicit results agreed across scoped/unscoped
reads with supersession opt-in on/off. Afterwards, legacy search returned all three
withdrawn records in all four cases; the SDK returned none of them and kept the
correction and independent contrary observation. Supersession opt-in restored only
the superseded control among excluded records on the scoped service path.

The withdrawn marker reached 12/12 legacy rerank calls and 4/4 synthesis calls;
it reached **zero** service provider requests after withdrawal. Both expansion blocks
selected only the active correction; inspecting final text alone missed the disclosure.
The service reported `writer_fallback`. These were deterministic fixtures, not tests
of the pinned packages, either running host, real provider quality or production data.
Repeat this check at the actual host boundary, including outgoing provider inputs.

### Explicit search integrations

[Animus `60cc036`](https://github.com/witt3rd/animus-engine/commit/60cc036289e4b981b1c46985897761738a96b1a1)
is on `feat/sdk-explicit-search`, not merged. [Hermes `80303a5`](https://github.com/witt3rd/hermes-prospecta/commit/80303a5953175073d75d22824326f61bdf321639)
landed on plugin `main`. Neither was deployed. Both pin `sdk/python` at `a007ec1`;
explicit search requires `PROSPECTA_SERVICE_URL` and the service's configured token.
Before activation verify service identity, bank, embedding space, approved providers
and the deployed engine's withdrawal support. A package pin does not upgrade the server.

The actual edited Animus CLI, related-note check and Hermes tool handler ran against
an isolated `a007ec1` service with the installed SDK, no legacy package, driver or
client database URL. Only the external Hermes base class was substituted. Audience,
date, cited evidence, category, refusal, outage and provider-marker checks passed.
Animus rejects incomplete lists; Hermes exposes partial evidence and does not shadow
explicit search. This does not cover host startup, writes, answer recall, prefetch,
or the live agents. Their legacy dependencies remain. The earlier comparison below
used temporary adaptations, not these source changes.

### Explicit search rehearsal

At Prospecta `bdac2dc`, the installed SDK wheel served both hosts' explicit search
calls against a disposable compiled service and PostgreSQL 16. The consumer process
had no database URL, driver or legacy `prospecta` package. Only the fixture operator
seeded scope and standing in SQL. The rehearsal used the source revisions above,
with isolated host logging, paths and Hermes base class. Request and result mapping
changed **in memory**, not in the consumer repositories. This exercised the functions
below, not gateway startup, the full Animus CLI or a deployed migration.

- **Animus:** `search_hits` used `allowed_audience_keys` and returned the expected
  Unicode passage, source, date, relevance and snippet. Empty scope returned nothing;
  unlabelled-only excluded the group passage from ranking; adding its key admitted it.
  The existing bounded call returned unavailable after 0.5 s for a 0.1 s budget
  plus 0.4 s grace against a two-second delay. That is a caller wait bound, not
  server cancellation. The list-only adapter refused degraded replies rather than
  presenting them as clean misses. A richer UI can expose partial evidence explicitly.
- **Hermes:** `ProspectaProvider.handle_tool_call` → `_search_tool` → `_cited_hit`
  used `Client.search` with shadowing off, preserving result order, document ID,
  source, date, Unicode text, match, snippet and score. Deep search, a single-day
  window, empty, skipped, invalid depth and a socket timeout were exercised. Replace
  the private-trace `reranked` flag with the engine's outcome, degradation and reason.
  Reranker failure returned `partial` with `reranker_failed`, not a healthy result.
- **Both:** a staging bank produced refusal. Neither the retracted document nor the
  provenance-withdrawn passage appeared in returned hits or the loopback rerank
  inputs. A separate control detected both markers before withdrawal. This checks
  recorded restrictions, not the caller's authority to select an audience.

**Related-note counterexample:** Animus `memory/notes.py:227` discarded a valid note
because the returned evidence unit was `kind="chunk"`. Passing `kind="note"` and
`allowed_audience_keys=[""]` to `search` **instead of** filtering the response fixed
that case. The real candidate builder returned the one expected file, not a duplicate
verdict. The other category and both withdrawn markers stayed out of the ranker.
This requires an accurate `kind` in **item metadata** (`Lookup/Postgres.lean:scope`;
Animus `loader/view.py:item_metadata`). It is not a fallback for unclassified rows,
a reason to relabel chunks or evidence that the deployed corpus is fully labelled.
Filtering before ranking also deliberately changes which candidates compete for slots.
No new SDK or engine operation was needed for these cases.

## Animus dependencies

Paths below are relative to Animus. `memory/` means `script/animus/animus/memory/`;
`loader/` means `corpus/cookie_prospecta/cookie_prospecta/`.

| Consumer locator | Required change or boundary |
|---|---|
| `memory/prospecta_backend.py:148–180,306–376,410–435` | Animus derives the permitted audience. Pass **`allowed_audience_keys=keys`** to search and expand, not `metadata_filter={"_allow":...}` (search returned 400). `[]` permits nothing; `[""]` includes unlabelled records; omission is unrestricted. A failed scope lookup must not become omission. Map `content` and `relevance_score` to host display fields. Keep the host's bounded failure path. |
| `memory/recall.py:58–60`, `memory/notes.py:215–231` | Expansion does not promise arbitrary legacy metadata. Explicit ordinary search returns `kind="chunk"`, not the host's `"note"` category (`FFI/Lookup.lean:ranked`). Do not silently lose all related-note suggestions or relabel every chunk. Request `kind="note"` before ranking as in the [explicit search rehearsal](#explicit-search-rehearsal); verify the target corpus carries that metadata. Similarity never authorizes merging. |
| `loader/bank.py:ensure_bank`, `guards.py:LatencyProbe`, `chunking.py`, `load.py:_write` | Remove client migrations, index management, private chunker imports, embedding and SQL inserts. Operators verify the existing bank before any switch. Animus retains its spend, disk and stop controls. A service round trip is not a Stage 1 latency measurement; recalibrate or retain the existing operational guard until replaced. |
| `script/memory/memory_daemon.py:delta_pass`, `corpus/run-delta.sh`, `loader/cli.py:438–512`, `load.py:Known,_groups,_merge`, `view.py:113–146`, `supersede.py:plan_rows` | Animus owns extraction, revisions, independent origin facts and the cursor. Confirm every intended key and authorized change before advancing. Rehearse interruption, lost acknowledgement, changed sources, shared text across audiences and rollback. Do not copy hash-only merging, direct deletion or inferred retirement into the SDK. |

**Ingestion blocker:** ordinary `retain` accepts only `created_on`, `project`, `person`
and `kind` in caller metadata (`FFI/Retain.lean:validateMeta`). It cannot carry the
loader's `audience_key` or `also` history. Dropping an audience can turn restricted
material into unlabelled material. Different sources with the same text conflict.
The read exercise above did **not** establish a safe write path. The [host source
contract](source-contract.md) is a current index, not an independent archive.

### Two origins, one passage

At `ef9893a`, the compiled service ran against disposable PostgreSQL 16 + pgvector
with loopback embeddings and reranking. Two invented records A (red) and B (blue)
held byte-identical testimony. This tested service operations, not a consumer switch.

- **Ordinary notes:** both audience-bearing writes returned 400 without inserting a
  row. In a separate unscoped control, A was accepted, B returned 409 `source_conflict`
  and a guarded replacement of A left only the new text. Do not drop scope to make a
  write succeed.
- **Host view:** `/index` created two distinct anchors for the same passage. Red-only
  and blue-only `/search` returned just their own record ID and revision, not a copy
  of the original. An empty allow list returned nothing. Both records reached the
  reranker for a joint reader but only one was returned; which one varied across
  fresh banks. Joint `/expand` returned one source with no `collapsed_sources` in
  the completed run. A ranked result is not an inventory of corroborating origins.
- **Correction:** changing A from `r2` to `r1` made coverage stale. Before indexing,
  red still saw `r2`. Afterwards `/expand` showed A's amendment to red and B's
  original to blue; joint search returned both references. The missing writer was
  reported as `writer_fallback`, so expansions were degraded, not clean successes.
- **Removal:** after the host cleared A's text and set `deleted_at`, coverage showed
  A as orphaned. Red search, expansion and the reranker still received the indexed
  reference or passage **until `/index` confirmed removal**. Then red search was
  empty, red expansion incomplete with no items, and blue retained B's original
  passage and unchanged anchor. This was a host tombstone, not a recorded Prospecta
  provenance withdrawal. No withdrawal ledger entry was created.
- **Recovery:** the first restart check used a stale Docker port and failed to
  connect. Repeating the exercise with the remapped port after restarting both
  PostgreSQL and the service reproduced the post-removal results. One source binding
  remained, its anchor had zero original bytes, and neither bank had document
  revision history. B's identical text cannot establish A's prior attribution.

`Engine/SourceSync.lean` replaces or removes derived anchors; `Lookup/Postgres.lean`
checks indexed scope, not the live view. `Engine/Rerank.lean` and `Stages/Types.lean`
allow near-copy suppression. These outcomes do not establish authority to choose a
scope, nor do they test the separate versioned document store. A host relying on this
index must retain the authoritative revisions and prevent stale disclosure while a
restriction is pending. For Prospecta-owned memory the missing result is recovery of
an authorized origin's own prior account independently of current search eligibility.
No new bulk endpoint, automatic deletion or SDK database adapter follows from this.

## Automatic recall: host window

**Cutover blocked at `af61369`.** Hermes `80303a5`, `prefetch_contract.py:_Run.recall`,
requires the same relative window for every search. The host tells the agent
“Only notes dated {date_from} to {date_to} were searched” (`contract/recall-contract-v1.md`).
An isolated rehearsal used that method with a fixed `past_week` decision and clock,
an injected SDK `expand` call, a compiled service, disposable PostgreSQL and loopback
providers. It inspected the service reply before host formatting, not an agent turn.

The host supplied February 1–8, 2025 inclusive. With an undated writer search,
the ranker and cited block received only the February 4 control (2/2). With the
same query and a writer-supplied January 2023 window, both received the January 12,
2023 passage instead (2/2); the engine still reported `evidence`. All four calls
passed prior-turn context to the writer, requested no second gate and kept the two
excluded turn sources and the withdrawn control out of reranking. No legacy library
or database driver was installed in the caller environment.

**Correction after `d730967`.** `Engine/RecallMerge.lean:restrict` now intersects
both windows for `child` and `Engine/Recall.lean:joined`. In a paired SDK replay
against the same disposable bank, the old binary sent January 12 to the ranker;
the corrected binary made no ranking call for that slot and returned `empty` with
no items or block. The undated and narrower February 3–5 controls both kept February 4.
`tests/fixtures/search-contract.sh` checks effective bounds, ranking inputs and hits.
This exercise covered the service reply, not a migrated host or a deployed server.

### Automatic recall integrations

**Animus read migration — ready for review, not activation.** [Candidate `7563caa`](https://github.com/witt3rd/animus-engine/commit/7563caaf831de052dab9387723bdc8543fd6714d)
on `feat/sdk-explicit-search` includes `master` at `ee21180`. The tested merge tree
`6b92183b2f7069a92ec75192b37320ff02fc03cb` leaves the corpus loader, daemon and
service units unchanged. The SDK tree at its `a007ec1` pin matches Prospecta `5fda5ef`.
The lock check and 39 focused caller, backend and engagement-state tests passed.

The source tree and independently installed Animus wheel both exercised `search_hits`,
related-note selection, CLI reference output and `recall_step` against compiled
Prospecta `5fda5ef` (server SHA-256 `1407ec8040d4884394ed802a154cc2e63e3b9dd2510c995b72e99638da8192ec`),
disposable PostgreSQL 16.16 / pgvector 1.0.0 and loopback providers. The isolated
Python 3.13 client had the SDK, not `prospecta`, `pgvector`, `psycopg` or a database URL.
Explicit search preserved Unicode and date, an empty audience returned nothing, and
a classifier skip made no provider calls. The writer received the prior turn. Before
and after service restart the authorized marker reached the reranker; the other group
and withdrawn markers did not. A separate allowed lookup recovered the group record.
A malformed ranker response surfaced partial automatic evidence and refused explicit
search. Staging denial, invalid credentials and an offline service surfaced unavailability.

**Remaining adoption conditions.** This was a focused dependency install, not the full
GPU application suite, live bank or gateway. Confirm the trusted service origin, bank,
credentials, embedding space and approved processing routes before rollout. This exercise
does not establish strict ZDR on `/search` or `/expand`. Preserve capture and corpus
updates and rehearse switch-back before retiring the old path. At `ee21180`, Animus
still pins the legacy library at `647ba70` and calls `Memory.expand_and_recall` and
`Memory.search` (`prospecta_backend.py:362,422`). The candidate is not merged.
Hermes `db26a33` still calls `Memory.ask` at `__init__.py:1941`.

[Animus `5697f6c`](https://github.com/witt3rd/animus-engine/commit/5697f6c62fa237de12e9c25e31c674523dd317a7)
on `feat/sdk-explicit-search` removes the legacy Prospecta package from `script/animus`,
not from the separate corpus loader. [Hermes `db26a33`](https://github.com/witt3rd/hermes-prospecta/commit/db26a339576a1aecd79018b1e4815841f2405136)
on plugin `main` removes local expansion and ahead-of-turn evidence reuse. Every
consulted turn requests fresh evidence. Hermes still uses legacy components for
startup, its default decision transport, restart source lookup, answers and writes.
Neither change was deployed. Require a service with `668b87a` or its equivalent;
verify the target bank, provider settings, authorization and retention before switching.

The edited Animus `recall_step` and Hermes `prefetch` ran against compiled `668b87a`,
disposable PostgreSQL and loopback providers. The caller had the SDK but no legacy
library or database driver. Hermes used a stand-in abstract base, an injected gate
transport, fixed profile day and in-memory session context. Both passed the prior
turn to the writer and disabled the service gate. After positive marker controls,
all six observed rerank requests contained the eligible control and none contained
the withdrawn, other-audience, excluded-turn or outside-window markers. A conflicting
writer window yielded a clean scoped miss. Both hosts labelled writer fallback,
abandoned slow calls and distinguished refusal from absence. The fixture ended with
zero `recall_events` and `llm_calls`; that does not attest provider retention. This
was not a live gateway restart, rollback or checkpoint exercise.

## Remaining Hermes dependencies

Paths below are relative to `hermes-prospecta`; methods are in `__init__.py` unless noted.

| Consumer locator | Required change or boundary |
|---|---|
| `_search_tool`, `_recall_tool`, `_cited_hit` | Use `search` and **`ask`**, respectively, not `recall` for the answer tool. Preserve date windows, depth and explicit sufficiency settings. Present actual citations and degraded outcomes. Remove `_trace` dependence; do not guess `reranked` from a score or manufacture a successful answer. |
| `prefetch_contract.py:_Run.recall,text_of`, `_contract_deps` | Use `expand` under the existing host budget and single gate. Replace imported prompt constants and private model transports with host presentation or engine decisions. Require the [host-window correction](#automatic-recall-host-window). Verify no-record and permitted disclosure independently; `record=False` is not a service guarantee. |
| `_existing_note`, `_retain`, `sync_turn`, `_keep_exchange` | Replace hash prechecks and direct writes with guarded retain. Persist the original turn identity across uncertain delivery; generating a new timestamp on retry changes the source. Do not report an empty ID as success, ignore a metadata change or queue a second write on a conflict. Distinguish a queued turn from confirmed storage. |
| `_read_turn_sources`, `_recover_last_answer`, `_echo_sources` | Hermes owns the last answer and session-to-source association. Recover the last two confirmed source IDs in order after restart and pass them as exclusions. Test same-prefix sessions and bank separation. No SDK method reconstructs this association. Check host session persistence before requesting an engine capability. |
| `_start_shadow`, `_start_dual_write`, `_shadow_submit` | These are migration arrangements, not default SDK operations. For an explicitly required parallel run, prove origin correspondence, separate provider authorization, failure isolation and recovery after a lost receipt. Do not send material to a second destination by default. |
| `initialize`, `_check_recall_stages`, `_start_connection_watch`, `health.py`, `cli.py`, `importer.py:161–232` | Retire plugin-owned database pools, migrations and provider setup. Use service operations for health and scoped statistics. Keep backup, restore, sweep and import in operator tooling. A foreign dump with aliases and historical timestamps is not a live Hindsight database; no equivalent import is established. |

**Minimum change:** replace runtime imports and call sites in both hosts; configure a
compatible service per trust and embedding boundary. Do not add an SDK endpoint to
reproduce SQL inspection, model callbacks or a host session index. No indispensable
new Hermes engine operation was established by inspection. The unresolved shared
requirement is to store and recover independently attributable, audience-scoped
observations without widening disclosure. The ordinary note writer alone is insufficient.
The [durable memory identity decision](source-contract.md#durable-memory-identity)
selects the existing revision store, not a client-side workaround or a switch to raw
`/docs/*` calls.

**Release boundary:** exercise Forge and Augur independently, including restart, an
unavailable provider and one agent changing endpoints while the other continues.
Check that new writes survive rollback and that old contexts cannot reintroduce
withdrawn evidence. Rollback is not permission to resume unsafe reads. The
[consumer acceptance record](../USER_STORIES.md) remains unverified for both hosts.
No rollout, grant, timer change, new SDK surface or engine feature is authorized here.
