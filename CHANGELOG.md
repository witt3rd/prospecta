# Changelog

All notable changes to Prospecta are recorded here, newest first. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

- Retired internal JSON helpers `jmin_obj_len`, `jmin_obj_key_at`,
  `jmin_obj_val_at`, `jmin_pretty`, `jmin_escape_json_str` and the private
  `prospecta_lean_json_pretty` and `prospecta_lean_json_escape` exports.
  These are not in the distributed C header. Private dynamic callers must
  switch before upgrading. The compact wire format and HTTP API are unchanged.

- Removed seven internal `libprospecta_core.so` exports: `prospecta_lookup_request`,
  `prospecta_dream_request`, `prospecta_feedback_request`, `prospecta_retain_request`,
  `prospecta_doc_request`, `prospecta_ep_retain_sha256_bytes` and
  `prospecta_ep_retain_sha256_hex`. These were not in the distributed
  `prospecta_core.h`. Callers using private headers or looking up these symbols
  dynamically must switch before upgrading. No public C, CLI or HTTP API change.

- Rerank batching and relative cuts for reranking and fallback recall use
  `vbm-rank` 0.3.0. Preserve the public scorecut ABI,
  remove its Python test adapter, and check actual PostgreSQL ranking and
  oversized batch handling independently. ABI checks now use Ruby Fiddle.

## [3.0.0] - 2027-01-01

Prospecta now runs as a standalone native memory engine. Use `prospecta-serve`,
`prospecta-cli` and the public HTTP API. The optional `prospecta-client` wheel
is a transport client, not a drop-in replacement for the Python `Memory` class.

**Upgrading from 2.0.1:** back up first. Apply pending migrations `0027`–`0029`
(epoch search, document indexing jobs and feedback identity). Keep the bank and
embedding space; no corpus import or re-embedding is required. Upgrade all readers
and writers before enabling `revise_capture`. Review [service configuration](docs/deployment.md),
including provider routing and grants, and audit any direct C ABI consumers.

- **Breaking:** removed the root Python `Memory` application, direct storage and
  retrieval implementation, shadow recall, event sink, prompts and wheel. Use
  HTTP or `pip install ./sdk/python`. Existing installations are not upgraded by
  this change. No stored notes, indexes, event history or migrations were changed.

- Narrow membership candidates before expanding secondary origins. Check the
  complete chunk set in one pass; missing chunks still invalidate the snapshot.

- Capture several new, compatible origins of an identical passage in one
  transaction. Preview and index the passage once. New bindings also check
  for conflicting secondary origins.

- Added owner-only `capture_members` to inspect current source identities and
  content digests without returning passage text or calling a provider.

- Added opt-in, predecessor-bound edits for single-origin attributed notes.
  Current search and dream exclude past projections without deleting them.
  Upgrade every reader and writer before granting `revise_capture`.

- Attributed capture can explicitly append an origin to an exact, same-scope
  match by document ID. No change to primary citations, chunks or embeddings.

- `POST /retain` with `action:"preview_capture"` checks for conflicts and reports the
  pending embedding input size without writing notes or calling providers.

- The decision role now accepts OpenRouter's exact System One endpoint with
  mandatory provider preferences. No model or endpoint is enabled by default.

- Breaking legacy Python change: removed provider factories, embedding extras and
  direct OpenRouter transports. Use `prospecta-client` from `sdk/python` or HTTP.
  No change to bank data, model selection in the service or its wire contract.

- `POST /index`, `/reconcile` and `/remove` now accept top-level `require_zdr:true`.
  Unattested source operations fail before reading the host view, writing or contacting providers.

- `POST /retain` with `action:"capture"` checks or creates attributed ordinary notes
  in place. No migration, revision conversion, refresh or replay embedding.

- A separately enabled owner can soft-withdraw a versioned account through `/retain`
  with the reviewed document ID and `expected_rev`. Existing credentials gain no rights.

- Versioned writes use canonical `metadata.created_on` for retrieval windows. Invalid
  dates are refused. Owner listeners may opt into `index_status` for their bank.

- Owner listeners can explicitly enable ordinary capture, profile reads and scoped
  accounting independently. Existing bindings gain no rights. See [deployment](docs/deployment.md#binding-a-service-credential-to-an-actor).

- The optional Python SDK now exposes all 25 registered public operations, including
  scoped GET requests, generated from Lean. The six existing method names remain.
  No database access, provider calls or fallback implementation in the SDK.

- **Breaking legacy Python and FFI change:** retired `prospecta.source` and its
  parallel client driver. Use the [compiled source operations](docs/source-contract.md#indexing-interface).
  Removed `prospecta_source_` and `prospecta_lean_source_` exports ending in
  `clamp_concurrency`, `is_valid_ident`, `validate_config`, `config_from_env`,
  `document_record_id`, `ref_metadata` and `tally_coverage`. Bank ID validation,
  bank indexes and the stepped source receipt remain. The ABI integer is still 1;
  check external dependencies before upgrading. No host data or migrations changed.

- **Breaking legacy ABI change:** removed `prospecta.extensions` and 15 pairs of
  `prospecta_` / `prospecta_lean_` compatibility exports: `doc_put`, `doc_get`,
  `doc_slice_lines`, `resolve_reindex_mode`, `epoch_skeletonize_json`,
  `ghost_probe_compile_json`, `ghost_probe_escalate_json`, `ghost_can_see_epoch_json`,
  and the seven `ext_*_json` helpers. Also removed `prospecta_lean_index_action`.
  The ABI integer remains 1; check external symbol dependencies before upgrading.
  Use the [public operations](docs/public-contract.md) for stored documents, epochs
  and probes. Pure graph and overlay rules are not public service operations.
  No HTTP or CLI operation, stored data, migration or policy proof was removed.

- **Removed legacy Python helpers** `prospecta.docs_store` and `prospecta.docs_reindex`.
  Use `POST /docs/get` for historical line ranges and `/docs/index-status` for coverage.
  The service, CLI, shared library and stored revision format are unchanged.

- `--version`, `--check-core` and `prospecta_core_version()` now report the declared
  release and build toolchain rather than a fixed `1.0.0-lean4.35`. ABI revision remains 1.

- **Removed `prospecta-tui`.** Use `prospecta-cli` for bank selection, accounting,
  search and retain. No Rust toolchain is required. Existing installed copies are not
  uninstalled by this change. No stored memory or service behavior changed.

- Generate the native service and CLI effect switch from the typed Lean instruction.
  The stepped ABI and migration runner keep their existing string operation names.

- Native provider discovery and POST now select endpoint and credential setting names
  from the typed Lean effect. Removed the parallel seven-role string dispatch in C.
  Provider settings, HTTP requests and the stepped instruction format are unchanged.

- Native server, CLI and Docker builds no longer build the stepped FFI library.
  Run `bash scripts/build_core.sh` explicitly for `libprospecta_core.so`, or use
  `--native` for the executable objects only. Compile generated C in C23 mode and
  let the executable linker discard unused functions and data.

- `POST /retain` and `POST /lookup` accept `require_zdr:true`. An unattested listener
  refuses before writes or provider calls, including loopback. Upgrade all replicas
  first: older versions may ignore the field.

- **Breaking (legacy Python):** retired direct SQL in `prospecta.extensions`:
  `soft_retract_source`, `list_retracted_sources`, `query_visible_documents`,
  `query_closed_subgraph`, `merge_entity_records`, `promote_overlay_doc` and
  `advance_dream_watermark`. No stored data or schema changed. `POST /retain`
  with `action:"withdraw"` targets one ordinary note, not an entire provenance key.
  No graph, overlay or watermark service operation replaces these helpers.

- Retired the test-only `prospecta-check` JSON executable and its Python comparison
  suite. `cd spec && lake build` checks the Lean engine, proofs and CLI. The C ABI,
  HTTP service and CLI interfaces are unchanged.

- **Breaking (legacy fixtures):** removed the Python `prospecta.dream` planning helpers
  and their private-use `prospecta_lean_dream_python` export. Use `POST /dream` with
  `dry_run:true` for a read-only preview. The service and CLI contracts are unchanged.

- **Breaking C ABI change:** removed 18 legacy `libprospecta_core.so` wrappers.
  With the common `prospecta_` prefix omitted: `doc_write_plan`, `doc_write_reply`,
  `doc_read_reply`, `doc_page_reply`, `retain_plan`, `retain_locks`, `lookup_sql`,
  `profile_recall_allowed`, `feedback_sql`, `feedback_reply`, `proposal_id`,
  `dream_accept_target`, `dream_promotion_sql`, `dream_snapshot_sql`, `dream_bind`,
  `dream_target_allowed`, `dream_rows`, `index_action` and the latter's `INDEX_*` enum.
  The legacy ABI integer remains 1; it does not guarantee these symbols are present.
  External callers using them must migrate to the [engine operations](docs/public-contract.md)
  before upgrading. No HTTP, CLI or Lean export changes.

- `POST /retain` accepts `action:"withdraw"` for an ordinary shared note from a bound bank owner or exact delegate. Retraction preserves the record and is safe to repeat.

- **Breaking service policy:** `PROSPECTA_ZDR_ATTESTED` no longer grants attestation.
  `/retain` and `/lookup` include retention receipts. Unsupported external destinations
  block application operations. OpenRouter requests require ZDR routing; internal
  loopback processing is unattested. Review [deployment prerequisites](docs/deployment.md#service-processing-boundary)
  including account Safety Retention settings before any upgrade.

- **Breaking correction:** compiled ordinary retain refuses protected or ambiguous
  matches with `409 state_conflict`, including identical retries. Content replacement
  and metadata refresh cannot discard recorded withdrawal, scope or provenance on
  the matched document or its items. No new withdrawal operation is introduced.

- Ordinary evidence now requires shared scope without a principal grant. Optional
  [actor-bound listeners](docs/deployment.md#binding-a-service-credential-to-an-actor)
  restrict document and archive access and can resolve a single project procedure
  against its verified parent. Grants are deployment-bound, not live membership.
- Archive writes distinguish verified same-reader readback from `stored_only`.
  Authorized owners can request [direct quotations](docs/queryable-memory.md)
  without secondary inference.
- Read-only dream previews support continuation on unchanged banks. Matching
  remains page-local. Expansion reports `drop_reason` for token-budget omissions.
- CLI health distinguishes bank readiness from a functioning infrastructure
  probe and reports incompatible embedding widths separately.

- Automatic recall now intersects each generated search's date window with the
  caller's inclusive bounds before retrieval and revalidation. Search receipts show
  effective dates. Disjoint windows return no evidence for that search.

- Versioned documents: ordinary reads and metadata pages now withhold accounts with
  recorded disputed or retracted standing, malformed provenance or a withdrawn link
  on the document or any current chunk. Hidden heads cannot be overwritten or
  reindexed through normal operations. Stored history remains intact.

- **Breaking (legacy Python library):** removed `Memory.set_profile_config`,
  `Memory.record_feedback`, `Memory.recall_accounting` and the separate Python
  feedback SQL and report helpers. Use `POST /banks/profile`, `POST /feedback`
  and `GET /accounting?bank=ID`. Supply the bank explicitly: an omitted accounting
  selector requests all banks. Existing feedback and profile data are unchanged.

- **Breaking (TUI):** use `PROSPECTA_SERVICE_URL` and the matching compiled CLI.
  No direct PostgreSQL mode, `.env` loading, `--database-url`, SQL ranking, raw document,
  event/thread or dashboard views and dumps. `--smoke` lists service banks;
  `--dump-accounting BANK` displays engine accounting, not a historical event trace.
  Search uses engine visibility and configured providers and dumps full passages.
  `--dump-retain` now uses the CLI's default source rather than a shared test key.

- **Breaking (legacy Python library):** removed `Memory.dream`, `prospecta.dream.run_dream`,
  database snapshot loading and the Python promotion callback. Use `POST /dream` or
  `prospecta-cli dream --local --json` for read-only previews. The compiled engine denies
  application by default. Do not substitute a grant for an old caller's `dry_run=False`.

- **Breaking (legacy Python library):** removed `Memory.doc_put`, `doc_get`, `doc_list`,
  `doc_history`, `flush_docs_reindex`, the `docs_reindex_mode` constructor argument and
  the underlying Python document database operations and worker. Before upgrading, finish
  outstanding Python jobs and switch callers to the [compiled document API](docs/source-contract.md#versioned-context-docs).
  No stored revision format or HTTP operation changed.

- Removed the old C migration render, version and builder entry points, manual idle sweep
  and CLI URL accessor, plus the unused Python note-file parser and `column_expression` alias.
  Migrations and imports now use the engine's shared transaction receipt checks.

- Generate 57 string ABI forwarders in the existing Lean export step. The TUI reads native
  retain JSON. Removed the unused Python sliding-window chunker, `stages.parse_json_object`
  and `bank_defaults.retire_block_code`; the Lean-backed paragraph chunker remains.

- Removed the retired C endpoint adapters, their Python mock servers, unused JSON builders
  and private Python epoch and vocabulary wrappers. Production routes are unchanged.

- Public requests reject duplicate JSON keys (including nested objects) and repeated recognized
  query selectors with HTTP 400. See the [route audit](docs/public-contract.md).

- Compiled dream reports distinguish eligibility, bounded scan coverage, preview, blocked
  proposals and confirmed application. No report is released on unconfirmed transaction closure.
  Existing limits, grant requirements and scheduling are unchanged.

- Explicit retrieval reports per-question and aggregate outcomes. Reranker fallback now marks
  degradation independently of embedding loss. Missing default banks return 404 rather than
  empty success, including on `/ask`.

- Source synchronization rejects inconsistent bindings and unconfirmed host reads. Reconciliation
  counts only correctly attributed worker replies and distinguishes partial from complete batches.

- Feedback verifies bank, document and signal before committing. Accounting now distinguishes
  zero tracked notes from a nonempty ledger with no review candidates, and refuses inconsistent
  receipts rather than returning partial totals.

- Compiled retention rejects damaged locked text and unconfirmed transaction receipts.
  `POST /retain` accepts `explain:true` to distinguish metadata refresh from source replacement
  without changing the default success envelope.

- Bank creation now refuses an explicitly requested embedding model that differs from or
  is missing on an existing bank (409). The CLI displays the returned profile. Profile
  changes distinguish committed updates from no-ops and withhold unconfirmed readbacks.

- Document lists and histories report whether a next page exists. A missing document no
  longer looks like an exhausted history at a positive offset. Structurally incomplete
  histories withhold both the full and compact pages.

- Document reads distinguish missing sources and future revisions from damaged history and
  broken bindings. Confirmed writes report the indexing action separately from live coverage.
  See [document receipts](docs/source-contract.md).

- Epoch writes distinguish creation, append and replay. Reads now report authorized
  digest mismatches as HTTP 503 rather than absence; inaccessible and missing epochs
  still return the same 404. Storage failures return 503. See [epoch receipts](docs/queryable-memory.md).

- Ghost probes distinguish inline preview, confirmed absence, inference results and failures.
  A failed inference can report an authorized positive match count after revalidation;
  missing or inconsistent trace confirmation releases neither count nor evidence.

- `notes.expand` and `POST /expand` now report `outcome`, failed search indices and per-search
  fallbacks. Only well-formed successful worker receipts contribute evidence. Policy denial
  and failed final rechecks retain 403/503 and now return structured `withheld` replies.

- `/ask` no longer reports a clean `not in memory` when semantic retrieval failed and
  synthesis returned no supported claims from the remaining lexical evidence. It reports
  `unavailable` with a null answer. The evaluator no longer scores that outcome as abstention.
  See [answer and degradation semantics](docs/recall-stages.md).

- Native source commands use Lean process settings; the stepped shared object keeps explicit
  per-instance source receipts. Relink custom native drivers with `libprospecta_engine.o`, not
  `engine.c` plus `libprospecta_core.so`. See [source host bindings](docs/source-contract.md#source-host-bindings).

### Changed
- **Breaking for compiled dream apply callers:** `POST /dream`, `dream.run` and CLI `dream --apply` now deny application without matching host grants. Previews are read-only and require no grant. Review scheduled callers before upgrading. See [scope and limitations](docs/source-contract.md#offline-dreaming-post-dream).

## [2.0.1] - 2026-12-12

### Fixed
- **Thread-safe concurrent `libcurl` embeddings (`native/embed_client.c`):** Allocate a per-call `CURL *` easy handle inside `prospecta_embed_texts` (with one-time `pthread_once` `curl_global_init`) instead of sharing a single `CURL *` handle across concurrent HTTP worker threads, preventing `libcurl` crashes and response corruption under parallel `/retain` and `/lookup` load. Added a 16-thread concurrent regression test in `tests/test_native_embed_client.py`.

## [2.0.0] - 2026-12-12

### Breaking changes
- **Removed client-specific `POST /lung-memory/1` adapter and `deploy/lung-memory/`** (P2 — Standalone first): Prospecta now exposes only its own standalone REST API with zero client-specific knowledge. Clients should use `POST /lookup`, `POST /retain`, `POST /docs/{get,put,list,history}`, `POST /feedback`, `GET /accounting`, `POST /epochs/put`, and `POST /ghost-probe`.
- **Zero-Python sole HTTP server:** Bare-metal C23 `prospecta-serve` (`libprospecta_core.so` + `libpq` + `libcurl` + `pthread`) is the sole HTTP server (`python -m prospecta.service` unconditionally execs `prospecta-serve`).

### Added
- **Standalone versioned doc routes & Lean-verified line-range reading:** `POST /docs/get` (with optional 1-indexed `offset >= 1` and `limit >= 1`, returning `total_lines`, `line_offset`, `lines_returned`, `truncated`), `POST /docs/put` (`expected_rev` CAS + reverse line-level deltas), `POST /docs/list`, and `POST /docs/history`, backed by proved Lean 4.36 `DocsStore.sliceDocLines` via FFI (also exposed on `Memory.doc_get` and `prospecta.docs_store.slice_doc_lines`).
- **Queryable Memory (`0025`–`0026`, behind `PROSPECTA_QUERYABLE_MEMORY=1`):** Deterministic rumor-free Skeletal Epochs (`POST /epochs/put`, `POST /epochs/get`) with lossless byte-range `EscapePointer`s and ACL/provenance-gated Ghost Probing (`POST /ghost-probe`, Approaches C & A).
- **Unified ACLs, provenance soft-retraction, closed-subgraph KG, and 4-gate CoW overlays (`0024`):** Formally proved in Lean 4.36 (`AclPolicy`, `Provenance`, `GraphView`, `OverlayDream`).
- **Documentation overhaul:** Rewrote `README.md`, `PRINCIPLES.md` (added P23–P26), `AGENTS.md`, `docs/schema.md` (`0001`–`0026`), and `docs/source-contract.md` from `spec/ProspectaSpec/` as source of truth.

### Earlier 1.x changes (pre-2.0.0)

Migration `0023` (`0023_versioned_docs.sql`) adds `documents.versioned`, replaces the unconditional `(bank_id, content_hash)` unique constraint with partial unique indexes (`versioned = FALSE` on `(bank_id, content_hash)` and `versioned = TRUE` on `(bank_id, source)`), and adds `doc_heads` and `document_revisions` for reverse-delta versioned context storage (`prospecta/docs_store.py`, O(1) HEAD reads, `content_sha256`-verified reverse-delta reconstruction, and `expected_rev` CAS). `Memory` gains `doc_put`, `doc_get`, `doc_list`, `doc_history`, and `flush_docs_reindex`, with configurable `sync` | `async` | `none` chunk re-indexing (`prospecta/docs_reindex.py`, `PROSPECTA_DOCS_REINDEX_MODE` default `"sync"`, `Memory(..., docs_reindex_mode=...)`, or per-call `reindex=`). `POST /lung-memory/1` exposes `doc_get`, `doc_put` (returning `status: "conflict"` with `expected_rev`/`actual_rev` on CAS mismatch), `doc_list`, and `doc_history`, and `prospecta sync-docs PATH` (`prospecta/cli/sync_docs.py`) provides one-way local-to-DB context syncing with `--dry-run`, `--source-prefix`, `--ext`, `--tags`, `--author`, `--message`, and `--json`. See `docs/schema.md` and `docs/source-contract.md`.

Migration `0021` (`0021_bank_profiles.sql`) adds `banks.profile` (`task_domain`, `lived_experience`, or `staging`) and `banks.profile_config` (`jsonb`, default `{}`), with per-profile policy defaults and validation in `prospecta/bank_defaults.py` (`effective_profile_config`, `Memory.bank_profile`, `Memory.set_profile_config`). `GET /banks` and `POST /banks` expose `profile` and `profile_config`, `GET /banks/profile?bank=` returns `{"bank_id", "profile", "profile_config", "effective_profile_config"}` (and `Service.set_bank_profile` reads preserved `profile_config` via `Memory.bank_profile`), `create-bank` accepts `--profile` and `--profile-config`, and `/lung-memory/1` (`recall` pre-check and `PermissionError` from `Memory` during `recall` or `search` mapped to `unavailable` / `scope`), `POST /lookup` (both pre-check via the shared `Service._recall_allowed_error_message` helper and mapping `PermissionError` from `Memory.recall` / `Memory.recall_for_task` to `403`), `prospecta search` (exiting `4` on `ValueError`, `3` on `PermissionError`, and `2` on unexpected errors) and `prospecta eval` (exiting `4` on `ValueError`, `3` on `PermissionError` or unknown bank `ValueError`, and `2` on unexpected errors), and Python `Memory` read paths (`Memory.search`, `Memory.recall`, and `Memory.ask` raise `PermissionError`; `Memory.expand_and_recall` and `Memory.recall_for_task` return an empty `ExpandedRecall` with `error` set) enforce `effective_profile_config['recall_allowed']` (refusing `staging` banks by default, `403` on `/lookup`); `Memory.set_channel_config` and `Memory.set_recall_config` validate explicit `bank_id` values via `validate_bank_id` (defaulting only when `bank_id is None`, so empty or invalid `bank_id` raises `ValueError` before any database call) and raise `ValueError` (rolling back) when the target bank does not exist; `GET /coverage` and `GET /accounting` preserve blank query values (`?bank=`, `?limit=`) and return `400` rather than falling back to defaults; `create-bank` (validating `--profile` via `validate_bank_profile` and rejecting explicit empty `--profile ""` with exit `4`), `migrate-bank` (validating source and target bank IDs via `validate_bank_id` with exit `4`, mapping `BankConfigConflict`, `PermissionError`, or unknown bank `ValueError` to exit `3`, and unexpected errors to `2`), `set-profile` (printing `{"bank_id", "profile", "profile_config", "effective_profile_config"}`), `stats` (`cmd_stats` and `run_stats`, both mapping `ValueError`/`PermissionError` to exit `3`), `retain` (exiting `4` on invalid inputs / `ValueError`, `3` on `PermissionError` or unknown bank, and `2` on unexpected errors), and `feedback` (mapping unknown bank/document `ValueError` to exit `3`) also validate bank IDs (`validate_bank_id`, rejecting explicit empty `--bank ""` with exit `4` rather than defaulting to `prospecta`) and map `PermissionError` or `BankConfigConflict` to exit `3` (unexpected errors to `2`).

Migration `0022` (`0022_recall_accounting.sql`) adds `recall_feedback` (append-only per-note signal ledger) and `note_accounting` (per-note `considered`, `recalled`, `used`, `harmful` counters and `verification_status`). `Memory.record_feedback`, `Memory.recall_accounting`, `POST /feedback` (delegating to `Memory.record_feedback`), `GET /accounting` (delegating to `Memory.recall_accounting`), `prospecta feedback`, `prospecta stats --bank-only` and `prospecta.cli.bank.run_stats` (including `profile`, `profile_config`, and `effective_profile_config`), `prospecta stats --accounting --json` (delegating `--accounting` to `Memory.recall_accounting(bank_id=..., all_banks=not bank_only)`), and `POST /lung-memory/1` `record_feedback` / `accounting` (delegating to `Memory.record_feedback` and `Memory.recall_accounting`) expose feedback recording and accounting summaries; `/lung-memory/1` also automatically emits best-effort `considered`/`recalled` signals via `Memory.record_feedback` on `recall` and `search`. Stage 1 excludes `superseded` notes by default unless `include_superseded=True` is passed (`Memory.recall`, `Memory.expand_and_recall`, `Memory.ask`, `_index.search`, `prospecta search --include-superseded`, and `POST /lookup` questions and task forms).

Offline dreaming (`prospecta/dream.py`, `Memory.dream`, `prospecta dream`, and `POST /dream`) clusters near-duplicate notes via pgvector cosine similarity and `exact_tsv` Jaccard similarity and emits `merge`, `retire`, and `promote_from_staging` proposals. `dry_run` defaults to `true`, `retire` proposals are gated by `effective_profile_config['auto_retire']` (so `lived_experience` banks never auto-retire), `effective_profile_config['window']` restricts dreaming scans to notes dated within `[as_of - window, as_of]`, `as_of_date` (`YYYY-MM-DD`, `--as-of-date` on `prospecta dream`) pins the reference date for windowed/retention passes, and `promote_used_min` (`>= 1`, default `1`, `--promote-used-min` on `prospecta dream`) tunes the `used` threshold for `promote_from_staging` (both `prospecta dream` and `POST /dream` delegate to `Memory.dream`, with `POST /dream` returning `403` on `PermissionError`, `404` for an unknown bank, `400` on other `ValueError` inputs, and `503` on `RuntimeError`, and `prospecta dream` exiting `4` on invalid inputs/arguments, `3` on `PermissionError` or unknown bank, and `2` on unexpected errors).

`POST /lung-memory/1` gains `{"op":"delete_bank","bank"}` (only `lung-scratch-*` banks: documents, bank row and the bank's partial indexes go; any other name is `unavailable scope`), and a recall or search naming a bank that does not exist is now `{"status":"unavailable","reason":"scope","detail":"unknown bank: <name>"}` (checked for all banks before anything runs) instead of an empty result. Docs say a recall takes about 5 s; use a 30 s timeout.

The default query-writer model is now `openrouter/deepseek/deepseek-v4.1-flash-1017` (was `openrouter/google/gemini-2.5-flash-lite`,
which has no endpoint under a zero-data-retention OpenRouter workspace). Override with `PROSPECTA_QUERY_WRITER_MODEL`.

The HTTP service can be a memory provider for a client that is not Python: every call takes an optional `bank` (absent: the
default bank, so nothing changes for a host that never sends it), `POST /retain` saves a standalone note keyed by `source`
(`created`, `replaced` or `unchanged`; the same text under another source is 409; no body limit), and `/lookup`'s questions
form now returns standalone notes (`kind: "chunk"`, with `source`, `document_id` and `content`) instead of dropping them.
See `docs/source-contract.md`.

`POST /lung-memory/1` makes the service a memory provider for lung: it speaks lung's `lung-memory/1` wire (recall by task,
search, retain by source; replies exactly as lung's decoder reads them, `unavailable` with a reason for a failure, 400 only for
a request that is none of the three ops). `retention` is `attested` only with `PROSPECTA_ZDR_ATTESTED=1`. See
`docs/source-contract.md` and `deploy/lung-memory/README.md`.

One bank's size no longer slows another's Stage 1: `create_bank` now also builds the bank's two partial GIN indexes
(`memory_items_body_tsv_<bank>_chunk_gin`, `memory_items_exact_tsv_<bank>_chunk_gin`, `CREATE INDEX CONCURRENTLY`), and
`prospecta migrate` builds any that are missing for banks that already exist (additive: no rewrite, no lock on writes;
the shared GIN indexes stay as the fallback). See `docs/bank-isolation.md`.

A date-only search (no searchable words, a date window) is listed newest first and no longer reranked: no rerank call, no cost.

The default cross-encoder rerank timeout (`rerank.timeout_s`) is now 4 s, up from 2.5 s. Banks that store their own value keep it.

The cross-encoder reranker now retries once on an HTTP 503 or 429 inside the same time budget (`rerank.retries`, default 1, 0 turns it off); the fallback to the Stage 1 order is unchanged.

The cited block now indents every line of a snippet and a note and flattens header values, so a newline in a note cannot forge a numbered header.

## [1.0.0]

Prospecta 1.0 is one design with one read path and one write path. The design is
[`docs/postgres-hybrid.md`](docs/postgres-hybrid.md); the settings are in
[`docs/recall-stages.md`](docs/recall-stages.md).

### What 1.0 is

- **One write path: chunks, no model.** `retain` cuts a note into chunks of at most 1000
  characters, embeds them and writes them in one transaction. The note is kept verbatim. No
  model is called at write time.
- **One read path.**
  - **Stage 1, `hybrid_chunk`:** one SQL query over the chunks runs three retrievers: semantic
    (pgvector HNSW), stemmed text, and exact / phrase text. The exact retriever reads the stored
    `exact_tsv` vector (migration 0020). They fuse into the top 50, each hit with an
    `exact_snippet`; the date window, anti-echo list and scope apply inside every retriever.
  - **Stage 2, cross-encoder:** `qwen/qwen3-reranker-8b` scores every candidate against the
    query (0 to 1). A score floor, a near-copy collapse and a timeout fall back to the Stage 1
    order, so a reranker failure never loses results.
  - **Stage 0 gate and Mode 1 query expansion:** for a chat message a decision model skips
    acknowledgements and live-state questions; a query writer turns the prompt into several
    structured searches that each run Stages 1 and 2, merged into one cited block inside a 7 s
    deadline.
  - **Mode 2A** (`search`, `recall`, `prospecta search`, `POST /lookup {"questions"}`): Stage 1 + 2,
    no gate, no writer. **Mode 2B** (`ask`): Stage 1 + 2, then an answer with `[n]` citations
    tied to verbatim snippets.
  - **Stage 3 sufficiency** is optional and off by default: `ask` widens its search once when the
    evidence falls short.
- **The cited-evidence contract.** Every hit and every block handed to a model carries `source`,
  `created_on`, `kind`, `match_kind`, `relevance_score`, `exact_snippet` and the full chunk.

### Removed since 0.1

- The question-indexing write path and the question lane (the write path is chunk-only).
- The graph, linker and entities, and the link CLI.
- Map-reduce.
- The in-process BM25 and keyword channels.
- `recall_synth` and `formulate_queries`.
- The legacy Sonnet / Jev rerank, gate, reader and hops.
- The `dense_chunk` and `meta` channels, and `floor_union`.
- The legacy three-channel read path.

### What an operator must know

- **No migration beyond 0020 (schema version 20).** 0019 adds `banks.link_config` (unused now);
  0020 adds the stored `memory_items.exact_tsv` column and its GIN index.
  **0020 rewrites `memory_items` under an `ACCESS EXCLUSIVE` lock** held for the whole rewrite
  (172 s on a synthetic 73,000-chunk bank): reads and writes of that table wait. Read
  [`docs/exact-tsv.md`](docs/exact-tsv.md) before applying it to a database that holds a bank.
- **Existing banks keep working, unchanged.** A bank whose `channel_config` is empty or unset runs
  `hybrid_chunk` with its defaults. Legacy `recall_config` keys the library no longer reads are
  ignored, and stored channel entries naming removed channels are skipped. Old tables and rows
  (entities, links, question items and the like) stay as history and are never read. Nothing
  rewrites a stored bank config.
- **A newly created bank** (`prospecta init`, `create-bank`, the service, `migrate-bank`,
  `import hindsight`) stores `channel_config = [{"name": "hybrid_chunk", "enabled": true,
  "weight": 1, "params": {}}]` and `recall_config = {"rerank": {"enabled": true, "stage":
  "cross_encoder"}}` (`prospecta/bank_defaults.py`). The rerank model, floor, `top_n` and timeout
  are not stored; they come from the code defaults and the environment.
- **Models and environment.** Resolution is per-call, then the bank's `recall_config`, then the
  environment, then the default:

  | setting | environment variable | default |
  |---|---|---|
  | decision model (Stage 0 gate, Stage 3) | `PROSPECTA_DECISION_MODEL` (older alias `PROSPECTA_JEV_MODEL`) | `typesafe/jev-1.14` |
  | reranker model (Stage 2) | `PROSPECTA_RERANKER_MODEL` | `qwen/qwen3-reranker-8b` |
  | query-writer model (Mode 1) | `PROSPECTA_QUERY_WRITER_MODEL` | `openrouter/google/gemini-2.5-flash-lite` |

  The reranker and the decision model are reached through OpenRouter with `OPENROUTER_API_KEY`;
  without it retrieval still works (Stage 1 order stands, chat messages are not gated).
  `PROSPECTA_JEV=off` disables the decision model in the CLI.
- **pgvector 0.8 or newer** is required (Stage 1 uses iterative index scans).
- **Upgrading from 0.x:**
  1. Stop everything that uses the database (gateways, the service, sweepers). Back it up
     (`prospecta backup`; [`docs/backup-restore.md`](docs/backup-restore.md)).
  2. Install 1.0.0 into the venv (`pip install -U prospecta`).
  3. With nothing else running, run `prospecta migrate` by hand. Any process that calls
     `run_migrations` (`prospecta migrate`, `prospecta init`, the service at start-up) applies
     0020, so a service must not be the first to start on 1.0.
  4. Restart.
- **Rollback.** Restore the pre-upgrade backup to be safe; the migrations are not undone. An older
  library can still read the database, but a bank created by 1.0 stores `link_config` as `{}`,
  which the older library reads as "entities on" (and links off), so it will start extracting
  entities for that bank.

### Version

`pyproject.toml` is the only place the library version is stated (the TUI under `tui/` has its
own version). There is no `__version__` and no `--version` flag.

## Earlier history

Versions before 1.0 were development releases (tag `v0.1.0`) that had the question-indexing write
path, the entity graph and a three-channel read path; the `git log` is their history. The
pre-hybrid explainer is kept at the tag `archive/explainer-v1`.
