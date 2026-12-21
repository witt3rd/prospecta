# Schema

The Postgres schema as the migrations `0001` to `0029` build it
(`db/migrations/`). It is the reference for anyone who queries or operates the
database; the retrieval design is `docs/postgres-hybrid.md` and the formal policy core is
`spec/ProspectaSpec.lean`. Everything below was verified against migrations `0001`–`0026`
(pgvector 0.8+).

## Layout in one screen

```
banks ──< documents ──< memory_items            kind = 'chunk' (the retrieval unit; ACL + provenance)
  │            ├──< source_refs                  (records indexed in place from host views)
  │            └──< recall_feedback, note_accounting (signal ledger & per-note counters)
  ├──< doc_heads ──< document_revisions          (versioned context docs, reverse deltas, CoW overlays)
  ├──< retracted_sources, dream_watermarks       (soft-retraction ledger & cross-bank rollup watermarks)
  ├──< entity_links                              (typed closed-subgraph KG edges with ACL + provenance)
  ├──< skeletal_epochs, ghost_probe_runs         (Queryable Memory: deterministic epochs & probe traces)
  ├──< retain_events, recall_events ──< recall_event_candidates, llm_calls
  └──< sweep_passes, sweeper_state

unused, kept for the rows of banks that once used them (see "Unused tables and columns"):
  memory_items.kind = 'question', memory_item_entities >── memory_entities ──< memory_entity_aliases,
  memory_links, memory_link_pairs, memory_link_state, memory_alias_state, formulate_events
prospecta_schema_version                         (the migration ledger)
```

Every table is keyed by `bank_id` (directly, or through its `document_id` / `item_id`) and
deleting a bank cascades to everything it owns, except `llm_calls.bank_id` and
`retain_events.document_id`, which are set to NULL.

## The migration runner

The standalone engine, native startup, CLI and Python adapter use the same `schema.migrate`
program in [Migrations.lean](../spec/ProspectaSpec/Engine/Migrations.lean). The deployment
supplies a trusted directory or in-memory catalog through the host, **not** command JSON.
Scripts must be UTF-8 SQL without transaction control. `schema.discover` selects numbered
files and orders them numerically. Duplicate versions are refused before applying any SQL.
[Schema.lean](../spec/ProspectaSpec/Engine/Schema.lean) checks shared-schema privileges,
rolls back a write probe and qualifies shared version reads to avoid falling through to public.

`prospecta-cli migrate` applies the numbered SQL
files in order, once each, recording them in `prospecta_schema_version`. Concurrent runners
serialise on one advisory lock. Hand-written SQL, no ORM; a migration is additive unless it
says otherwise (only `0020` rewrites a table).

Three migrations have a second half that cannot run inside a transaction
(`CREATE INDEX CONCURRENTLY`); `run_migrations` does it right after the commit and on every
later run, so re-running `prospecta-cli migrate` repairs an interrupted build: `0004` (backfill of
`kind`, the `(bank_id, kind)` index and the per-bank chunk HNSW index), `0005` (the
`created_on` / `person` indexes) and `0020` (the `exact_tsv` GIN index). (`0018`, the keyword
index, had one too; it is no longer built.) `0020` also has a placeholder,
`{{EXACT_TSV_EXPRESSION}}`, expanded by `Engine.Migrations.render`. The engine selects pending
versions by ledger membership, not the maximum. Only a confirmed `COMMIT` receipt starts
post-commit work. A lost receipt is not proof that the database rolled back: check the ledger
and rerun. This relies on truthful libpq receipts, the trusted scripts and session affinity;
no formal claim is made about SQL semantics or durability.

The post-commit jobs are compiled engine commands (`build.chunks`, `build.filters`,
`build.exact`, `build.lexical`) in [Builders.lean](../spec/ProspectaSpec/Engine/Builders.lean).
Both migration clients run them on dedicated autocommit sessions, never as HTTP routes. They
poll the same four advisory keys in order, sleeping outside PostgreSQL on contention, and
release in reverse order. A ledger row means the transactional migration committed, **not**
that the concurrent index build finished. Rerun after interruption, including when all SQL
versions were skipped. Chunk batches skip locked rows, so a later run may still find work.

**Shared-database mode.** With `PROSPECTA_SCHEMA` (or `Memory(schema=...)`) every connection
pins `search_path` to that schema, every object lands in it, the migration ledger included,
and no extension is created (`vector` must exist; `pg_search` is used only if already
installed). See `docs/source-contract.md`.

## Tables

### banks

One row per bank. A bank is the unit of isolation: its own embedding width, its own recall
config, its own indexes.

| column | type | meaning |
|---|---|---|
| `bank_id` | text PK | `[A-Za-z0-9_-]{1,63}` |
| `embedding_dim` | integer, not null | vector width, **fixed at creation** (changing it is a new bank: `docs/embedding-migration.md`) |
| `embedding_model_id` | text | informational |
| `mission`, `retain_mission` | text | free text the caller keeps with the bank |
| `config` | jsonb `'{}'` | unused by the library |
| `channel_config` | jsonb `'[]'` (0008) | Stage 1's channel: `hybrid_chunk` and its params (`docs/recall-stages.md`). `[]` means its defaults |
| `recall_config` | jsonb `'{}'` (0009) | rerank, expansion, gate, Stage 3, models, depth (`docs/recall-stages.md`) |
| `link_config` | jsonb `'{}'` (0019) | **unused**: nothing reads or writes it (the linker was removed) |
| `profile` | text `'task_domain'` (0021) | `'task_domain'` (default), `'lived_experience'`, or `'staging'` (`CHECK` constraint) |
| `profile_config` | jsonb `'{}'` (0021) | per-profile policy overrides (`recall_allowed`, `auto_retire`, `promote_to`, `retention_days`, `window`) |
| `created_at`, `updated_at` | timestamptz | |

A bank created by `Memory.create_bank` (or by `prospecta-cli init`, `prospecta-cli create-bank`, the service,
`migrate-bank` and `import hindsight`) gets explicit values in the `INSERT`
(`prospecta/bank_defaults.py`): `channel_config = [hybrid_chunk]`, `recall_config = {"rerank":
{"enabled": true, "stage": "cross_encoder"}}`, `profile = 'task_domain'` (unless specified) and
`profile_config = {}` (validated when supplied); `link_config` is left at its column default. The
column `DEFAULT`s stay `[]` and `{}`, and no migration writes bank config, so a bank that exists
keeps exactly what it stored (the library never rewrites a stored config); a bank inserted by
anything but `create_bank` runs the same `hybrid_chunk` with its defaults, with no rerank stage.

**Bank profiles and `profile_config` (`prospecta/bank_defaults.py`).** `effective_profile_config(profile, profile_config)`
merges per-profile policy defaults with the stored `profile_config` (`Memory.set_profile_config`
validates and updates them):
- `task_domain`: `recall_allowed = true`, `auto_retire = true`
- `lived_experience`: `recall_allowed = true`, `auto_retire = false` (`auto_retire` can never be enabled on `lived_experience`)
- `staging`: `recall_allowed = false`, `auto_retire = true` (staging banks are excluded from recall unless overridden, and feed `promote_from_staging` in `prospecta/dream.py`)

### documents

The source of truth for what was retained: the verbatim note.

| column | type | meaning |
|---|---|---|
| `id` | uuid PK | |
| `bank_id` | text → banks | |
| `source` | text | the caller's identifier of the origin (a path, a URL, `turn:41`); opaque to the library; the anti-echo filter and re-retain key on it |
| `original_text` | text, not null | the full note, never truncated; `''` for the empty anchor of a source-view record |
| `content_hash` | text | sha256 of the text; unique per `(bank_id, content_hash)` when `versioned = false` |
| `versioned` | boolean `false` (0023) | `true` for versioned context docs (`doc_heads`/`document_revisions`); `false` for unversioned `retain`/source-view docs |
| `tags` | text[] | GIN-indexed |
| `document_metadata`, `retain_params` | jsonb | the caller's metadata over the frontmatter-derived `created`, `created_on`, `person` |
| `created_on` | date (0005, 0013) | the note's own date (the `metadata=` argument, else frontmatter; keys `created_on`, `created`, `date`), else **today in `PROSPECTA_TIMEZONE`** (UTC when unset): `retain` always stamps it |
| `person`, `source_kind` | text (0005) | from frontmatter `person`, `source_kind` / `type`; `source_kind` is the cited `kind` |
| `created_at`, `updated_at` | timestamptz | when the row was written |

Indexes: `(bank_id, source)`, `(bank_id, created_at DESC)`, `(bank_id, created_on)`,
`(bank_id, person)`, GIN on `tags`, and two partial unique indexes (`0023`, replacing the
unconditional `(bank_id, content_hash)` constraint):
`documents_bank_unversioned_content_hash_uidx` on `(bank_id, content_hash) WHERE versioned = FALSE`
and `documents_bank_versioned_source_uidx` on `(bank_id, source) WHERE versioned = TRUE` (so
versioned context documents can share identical content across distinct `(bank_id, source)` paths).

The **note date** every date filter and every citation uses is
`COALESCE(documents.created_on, documents.created_at::date)`.

### memory_items

What is searched. One row per chunk.

| column | type | meaning |
|---|---|---|
| `id` | uuid PK | |
| `bank_id`, `document_id` | → banks, → documents | |
| `kind` | text `'question'` (0004) | **`'chunk'`** (a slice of its document, written by `retain` and the directory index): the only kind written. `'question'` rows (an anticipated question) were written by a call that was removed and stay in the banks that have them; nothing reads them, and the column default is still `'question'`, for the rows that predate the column |
| `content` | text | the chunk text |
| `original_chunk` | text | the chunk text again: what Stage 2 reads and what is cited |
| `embedding` | vector (no fixed width) | the embedding of `content`; a trigger checks its width against `banks.embedding_dim` |
| `ordinal`, `char_start`, `char_end` | integer (0004) | the chunk's position and its offsets in `documents.original_text` |
| `content_tsv` | tsvector, generated | `to_tsvector('english', content)`: not read by the library (Stage 1 reads `body_tsv` and `exact_tsv`); the TUI's search tab reads it |
| `body_tsv` | tsvector, generated (0002) | `to_tsvector('english', COALESCE(original_chunk, ''))`: **the stemmed retriever of Stage 1** |
| `exact_tsv` | tsvector, generated (0020) | the keyword word rule over `original_chunk` in the `simple` configuration (unstemmed; a path is also split at its slashes): **the exact / phrase retriever of Stage 1** |
| `metadata` | jsonb | the document's metadata; `record_id`, `kind`, `revision`, `project`, `audience_key` for source-view records; filtered with `@>` |
| `tags`, `context`, `update_mode`, `llm_generated` | | provenance: `llm_generated` is true only for the model-written questions of old banks; `update_mode` is `'append'` |
| `created_at`, `updated_at` | timestamptz | |

Chunks: at most **1000 characters**, cut at paragraph boundaries, with **100 characters** of
overlap from `retain` and **200** by default from `index_directory` (`chunk_size`,
`chunk_overlap`; `prospecta/_chunker.py`). No model is called to write them.

Indexes: `(bank_id, created_at DESC)`, `(bank_id, kind)`, `(document_id)`, GIN on `tags`,
`content_tsv`, `body_tsv`, `exact_tsv` (`memory_items_exact_tsv_gin`, built concurrently), and,
**per bank, one partial HNSW index** on `(embedding::vector(N)) vector_cosine_ops` with `m = 16`,
`ef_construction = 64`: `memory_items_embedding_<bank>_chunk_idx`
(`WHERE bank_id = '<bank>' AND kind = 'chunk'`), where `N` is the bank's `embedding_dim` and a
hyphen in the bank id becomes an underscore (a name over 63 bytes is shortened with an md5
suffix). `create_bank` builds it (`CREATE INDEX CONCURRENTLY`, so it cannot run in a
transaction). A bank created before the question items and the bank-wide index were removed may
hold two more, `memory_items_embedding_<bank>_idx` and `…_<bank>_question_idx`, and a database
may still hold the keyword expression index `memory_items_keyword_gin` (0018): nothing uses
them, nothing drops them, and dropping them is the operator's call. A query uses them only when its text repeats the same
`embedding::vector(N)` cast and the literal `bank_id` / `kind` predicates, which is why Stage 1
is planned per call (`prepare=False`). **There is no `halfvec` and no partitioning.**

Trigger: `memory_items_embedding_dim_check` (before insert or update of `embedding` /
`bank_id`) raises if `vector_dims(embedding)` differs from the bank's `embedding_dim`.

### source_refs (0017)

The ledger of records indexed **in place** from host-provided views
(`docs/source-contract.md`): one row per `(bank_id, kind, record_id)` with the indexed
`revision`, the filter columns the view supplied (`person`, `project`, `created_date`,
`audience_key`) and the `document_id` of an empty anchor document. It holds no record text.

### recall_feedback and note_accounting (0022, 0029)

Evidence-gated recall accounting for documents, used by `POST /feedback`, `GET /accounting`, and offline dreaming
(`prospecta/dream.py`):

- **`recall_feedback`**: append-only ledger (`id` bigserial PK, `bank_id` → `banks` cascade,
  `document_id` → `documents` cascade, `signal` text, `context` jsonb `'{}'`, `created_at`
  timestamptz). Valid signals: `'considered'`, `'recalled'`, `'used'`, `'harmful'`,
  `'verified'`, `'unverified'`, `'superseded'`. Indexes: `(bank_id, document_id, created_at DESC)`
  and `(bank_id, created_at DESC)`. Nullable `event_id` UUID identifies one caller
  observation; a partial unique index on `(bank_id, event_id)` excludes unkeyed rows.
  See [feedback retries](source-contract.md) for the distinction from the generated `id`.
- **`note_accounting`**: per-note counters and status keyed by `(bank_id, document_id)` (both
  foreign keys cascade on delete): `considered`, `recalled`, `used`, `harmful` (integer >= 0,
  default `0`), `verification_status` (`'unverified'` default, `'verified'`, `'harmful'`, or
  `'superseded'`), and `last_feedback_at` (timestamptz). Index:
  `note_accounting_bank_status_idx` on `(bank_id, verification_status, harmful DESC, recalled DESC)`.

Stage 1 (`_STAGE1_SQL`) excludes notes whose `note_accounting.verification_status = 'superseded'`
by default unless `include_superseded=True` is requested.

### doc_heads and document_revisions (0023)

Versioned context document store (`prospecta/docs_store.py`) backed by reverse deltas:

- **`doc_heads`**: O(1) HEAD pointer and metadata per `(bank_id, source)` (`PRIMARY KEY (bank_id, source)`,
  `bank_id` → `banks` cascade, `document_id` → `documents` cascade): `head_rev` (`integer >= 1`),
  `content_hash` (`text`), `size_bytes` (`integer >= 0`), `metadata` (`jsonb '{}'`), `tags`
  (`text[] '{}'`), `created_at`, and `updated_at` (`timestamptz`). Indexes:
  `doc_heads_bank_updated_idx` on `(bank_id, updated_at DESC)` and `doc_heads_document_idx` on
  `(document_id)`.
- **`document_revisions`**: append-only reverse-delta revision log keyed by `(bank_id, source, rev)`
  (`PRIMARY KEY (bank_id, source, rev)`, `FOREIGN KEY (bank_id, source)` → `doc_heads` cascade,
  `document_id` → `documents` cascade): `rev` (`integer >= 1`), `content_sha256` (`text`),
  `size_bytes` (`integer >= 0`), `reverse_delta` (`text`, `''` at HEAD), `author` (`text`),
  `message` (`text`), `metadata` (`jsonb '{}'`), and `created_at` (`timestamptz`). Indexes:
  `document_revisions_bank_source_rev_desc_idx` on `(bank_id, source, rev DESC)` and
  `document_revisions_document_idx` on `(document_id)`.

HEAD reads (`rev is None` or `rev == head_rev`) are O(1) directly from `documents` + `doc_heads`.
Historical reads (`rev < head_rev`) walk backwards from HEAD (`head_rev - 1` down to `rev`),
applying line-level JSON reverse deltas (`compute_reverse_delta` / `apply_reverse_delta`) and
verifying the reconstructed text against `content_sha256` (raising `RevisionIntegrityError` on
mismatch). Writes (`doc_put`) serialize per `(bank_id, source)` via `pg_advisory_xact_lock`,
enforce optimistic concurrency control via `expected_rev` CAS (raising `RevisionConflictError` on
mismatch), update `documents` (`versioned = TRUE`) and `doc_heads`, and record the reverse delta
on `rev = head_rev - 1` plus the new HEAD row (`reverse_delta = ''`).

### Event tables

All append-only except `sweeper_state`; see `docs/observability.md` for what each carries and
how to read it.

| table | one row per |
|---|---|
| `retain_events` | `retain` call: `document_id`, `items_count`, `duration_ms`, `error`; `index_text_caller_supplied` is written `false` and `index_text_generated` stays NULL (columns kept for the rows of a write that could carry question strings) |
| `recall_events` | recall: `queries`, `mode` (written `hybrid`), `n_results`, `results` (0003; a 200-character preview per hit), the trace columns `plan`, `channels`, `fusion`, `rerank` (0007), `cost_usd`, `tokens_in`, `tokens_out`, `n_llm_calls` (0009), `depth` (0015); `synthesis` (0003), `hops` (0007) and `citations` (0011) stay NULL: the calls that wrote them were removed |
| `recall_event_candidates` (0007) | candidate a channel returned for a recall: `recall_event_id`, `query_index`, `document_id`, `item_id`, `channel`, `rank`, `score` |
| `llm_calls` | model call: `prompt_name` (the purpose), `messages_count`, `json_mode`, `duration_ms`, `error`, `prompt_text`, `response_text` (0003, opt-out), `model`, `tokens_in`, `tokens_out`, `cost_usd` (0007) |
| `sweep_passes`, `sweeper_state` | background sweep: files seen / indexed / pruned, errors, duration; `sweeper_state` is the last pass per `(bank_id, corpus_path)` |

### Unused tables and columns

The code that wrote and read these was removed; they stay in the schema because an applied
migration is never edited, and because banks that ran that code hold rows in them. **No code
reads or writes them.** A new bank leaves them empty; a document delete cascades through them
as before.

| what | made by | was |
|---|---|---|
| `memory_entities`, `memory_item_entities`, `memory_entity_aliases`, `memory_alias_state` | 0006, 0014 | entities and aliases extracted by the linker |
| `memory_links`, `memory_link_pairs`, `memory_link_state` | 0006, 0016 | typed links between items, the pair cache and the link state |
| `banks.link_config` | 0019 | the linker's switches |
| `formulate_events` | 0001, 0003 | one row per `formulate_queries` call |
| `memory_items.kind = 'question'` rows (and `content_tsv`, which only the TUI's search tab reads) | 0001, 0004 | model-written or caller-written questions, and the vector over them |
| `retain_events.index_text_generated` / `raw_llm_response` / `index_text_caller_supplied`, `recall_events.synthesis` / `hops` / `citations` | 0001, 0003, 0007, 0011 | columns of calls that were removed (the NOT NULL one is written `false`) |
| `memory_items_keyword_gin` | 0018 | the keyword channel's index (no database builds it any more) |
| the `pg_search` BM25 index and the SQL function `prospecta_doc_date` | 0012, 0006, 0013 | the BM25 channel and the linker's temporal links |

## Write semantics

**Compiled `notes.retain`** ([Notes.lean](../spec/ProspectaSpec/Engine/Notes.lean)) locks
source then digest, and checks the selected ordinary document's text against its stored hash
before deciding. A vacant source inserts without pruning; unchanged text and matching inputs
need no mutation. Refresh keeps the ID, changed text replaces the ordinary source with a new ID,
and a digest bound elsewhere conflicts. Versioned documents, file-owned rows and source anchors
are excluded from this replacement policy. The document and its chunks commit together. See the
[HTTP receipt contract](source-contract.md) for failures and retry constraints.

**Legacy Python `retain(content, source=...)`** (`prospecta/_retain.py`), in one transaction:

1. `content_hash = sha256(content)`. A transaction advisory lock on `(bank, hash)` serialises
   writers of the same text.
2. A document with the same hash and the **same source** exists: **replace**. The document row
   is kept (`updated_at`, tags and metadata refreshed), its `memory_items` are deleted and
   written again.
3. The same hash under a **different source**: `DocumentSourceConflictError`. The library
   treats `source` as opaque and does not re-bind a document; the caller routes.
4. A new hash: a new document row, whatever the source. (`index_directory` goes further: a file
   whose content changed replaces the earlier document of that source.)
5. The note is cut into chunks (frontmatter excluded), embedded in one call, and written as
   `kind = 'chunk'` items, and nothing else. **No model is called.**
6. `documents.created_on` is always set (see above); a `retain_events` row is written.

**File snapshots** (`files.select`, `files.index`, `files.summary`, `files.remove`) are local engine
commands. Paths are labels, never requests for the service to open a server file. The filesystem
adapter supplies one UTF-8 snapshot, or file bytes and the outputs of a caller-provided parser. The
built-in `.md` and `.markdown` path uses the Lean frontmatter subset (simple scalars and lists,
not arbitrary YAML), normalizes line endings for parsing and indexes the body. The single-document
digest covers the original bytes including frontmatter. Source metadata and offsets refer to the
indexed body. Files use the same paragraph chunker as notes, with file defaults 1000/200 characters;
chunk boundaries can therefore differ from the old sliding-window importer.

`retain_params.origin = file` identifies new file-owned rows. Legacy file chunks with positional
metadata can be adopted on reindex. A file with multiple parser outputs commits as a unit; an
incomplete embedding batch preserves the previous set. A missing chunk triggers repair under the
same document ID and preserves its accounting. The engine refuses a digest already owned by another
source rather than silently moving it. Ignored or unreadable inputs are not deletion requests.

**Deleting** with `files.remove` targets file-owned rows only. `Memory.remove_documents` uses
`notes.remove` for ordinary notes and files. Neither removes versioned heads or source-view anchors.
`source.remove` retires its own derived anchor. Dependent items and their link and entity rows cascade.

## Gotchas

1. **HNSW is per bank.** The partial index is why Stage 1 needs the literal bank and kind and
   the `embedding::vector(N)` cast, and why creating a bank is not instant on a big table.
   Dropping a bank leaves its index to be dropped by hand.
2. **`exact_tsv` is stored, and adding it rewrote the table.** Migration `0020` computes it for
   every row (`ACCESS EXCLUSIVE`, every index rebuilt). Before applying it to a live database
   read `docs/exact-tsv.md`.
3. **`body_tsv`, `exact_tsv` and `content_tsv` are generated.** They are never written to;
   changing `original_chunk` or `content` recomputes them. Their word rules are fixed in the
   migration: changing the rule is a new migration and a rewrite.
4. **`created_on` is always set**, so a note without a date of its own carries the day it was
   retained; a date filter then selects by retention day for such notes.
5. **`embedding_dim` is immutable.** A bank cannot be re-embedded in place: `migrate-bank`
   re-chunks and re-embeds it into `<bank>-v2` beside it.

## Migrations

| # | what it adds |
|---|---|
| 0001 | `banks`, `documents`, `memory_items` (+ `content_tsv`, the dimension trigger), the event tables, the ledger |
| 0002 | `memory_items.body_tsv` + GIN |
| 0003 | durable event detail: `retain_events.index_text_generated`, `recall_events.results` / `synthesis`, `llm_calls.prompt_text` / `response_text`, `formulate_events.error_kind` |
| 0004 | `memory_items.kind`, `ordinal`, `char_start`, `char_end`; `(bank_id, kind)`; per-kind HNSW indexes (post-commit) |
| 0005 | `documents.created_on`, `person`, `source_kind` + indexes (post-commit) |
| 0006 | entities, entity-item join, typed links, link state, `prospecta_doc_date` (unused: its code was removed) |
| 0007 | recall trace: `plan`, `channels`, `fusion`, `rerank`, `hops`; `recall_event_candidates`; `llm_calls.model` / tokens / cost |
| 0008 | `banks.channel_config` |
| 0009 | `banks.recall_config`; `recall_events` cost and token totals |
| 0010 | comments only |
| 0011 | `recall_events.citations` |
| 0012 | optional `pg_search` BM25 index on chunk items; a no-op where `pg_search` is not installable (unused: its code was removed) |
| 0013 | `prospecta_doc_date` reads `documents.created_on` |
| 0014 | `memory_entity_aliases`, `memory_alias_state` (unused) |
| 0015 | `recall_events.depth` |
| 0016 | `memory_link_pairs` (unused) |
| 0017 | `source_refs` |
| 0018 | a version marker; it once owed the keyword expression index `memory_items_keyword_gin` (post-commit). That index is no longer built, a database that has it keeps it (unused) |
| 0019 | `banks.link_config` (unused; its SQL comment cites a page that was deleted with the code it described) |
| 0020 | `memory_items.exact_tsv` + GIN (**rewrites `memory_items`**) |
| 0021 | `banks.profile` (`task_domain`, `lived_experience`, `staging`) and `banks.profile_config` (additive) |
| 0022 | `recall_feedback` and `note_accounting` tables + indexes (additive) |
| 0023 | `documents.versioned` + partial unique indexes (`versioned = FALSE` on `(bank_id, content_hash)`, `versioned = TRUE` on `(bank_id, source)`), `doc_heads`, and `document_revisions` (additive) |
| 0024 | ACL visibility scopes, provenance chains, and standing on `documents`, `memory_items`, `memory_entities`, `memory_links`, and `doc_heads`; `retracted_sources`, `dream_watermarks`, and `entity_links` tables (additive) |
| 0025 | `skeletal_epochs` table (deterministic session epochs + lossless byte-range `EscapePointer`s) and epoch linkage on `memory_items` (additive) |
| 0026 | `ghost_probe_runs` table (durable trace of ACL/provenance-gated Ghost Probe runs, escalations, and timings) (additive) |
| 0027 | `prospecta_epoch_terms` and `skeletal_epochs_active_terms`, a partial GIN index for [archive discovery](queryable-memory.md). Builds over existing active epochs and can block concurrent writes. |
| 0028 | `doc_index_jobs`: one pending [native document index request](source-contract.md) per `(bank_id, source)`, cascading from `doc_heads`. Stores revision, digest, embedding configuration, ticket, retry time and failure count, not another text copy. No backfill. |
| 0029 | `recall_feedback.event_id` and bank-scoped unique index for keyed retries. No backfill. Index creation scans the ledger; plan for a write lock during migration. |
