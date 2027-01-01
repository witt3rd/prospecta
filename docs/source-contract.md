# Source contract, shared-database mode and service

Prospecta stays a standalone library. These three features let it run inside a
database another application already owns, and index that application's
records where they live. Prospecta holds no knowledge of the host; it only
reads the contract below.

## Shared-database mode

Set `PROSPECTA_SCHEMA` (or `Memory(schema=...)`, `run_migrations(url, schema=...)`).
Every table, index, function and the `prospecta_schema_version` table live in
that one schema; every connection runs with `search_path = "<schema>", public`.
Nothing is created elsewhere. The `vector` extension must already be installed by
the database owner; in this mode Prospecta never creates an extension (migration
0012's optional `pg_search` index, which no code reads any more, is skipped unless that
extension is installed).

- `run_migrations` creates the schema when missing (an existing one is left alone).
- A configuration check runs before any start (`Memory(...)`, migrations,
  `prospecta-cli health`, the service): the schema must exist, the role needs
  USAGE and CREATE on it, a probe `CREATE TABLE`/`INSERT` (rolled back) must
  succeed, and `vector` must be installed. Otherwise it raises `SchemaError`
  and nothing starts.
- Names: lower-case `[a-z_][a-z0-9_]*`, not `public`, `pg_*` or `information_schema`.
- Unset = the standalone behaviour, unchanged.

Minimum grants for the role: `CONNECT` on the database, `USAGE, CREATE` on the
Prospecta schema, `USAGE` on `public` (for the `vector` type), and `SELECT`
on the source views (below).

## Source contract

### Source host bindings

`scripts/build_serve.sh` links `libprospecta_service_engine.o` for the HTTP service only.
Use `scripts/build_engine.sh`'s default `libprospecta_engine.o` for the CLI and standalone native
clients. Both entry points read the three source settings in Lean once per source command. `libprospecta_core.so` instead provides the low-level **stepped** interface. Its host
must answer `sources` with a successful receipt: schema as tag and one row of two strings
(comma-separated views, worker count). A failed or incomplete receipt returns 503, not a
fallback to process settings. Both paths use the same Lean validation, projection and SQL.
Only a trusted host selects the bank, schema and views. The request may specify a validated
worker count, not a host mode.

Do not compose `native/engine.c` by hand with the stepped shared object: that driver no longer
implements the `sources` instruction. Relink such harnesses with `libprospecta_engine.o`.
The `engine_start` signature alone does not identify the host contract.

Config: `PROSPECTA_SOURCE_SCHEMA` (the schema the host provides) and
`PROSPECTA_SOURCE_VIEWS` (comma list, default `records`). Each view must have
exactly these columns (any type that casts to the one shown; ids may be uuid or int):

| column | type | meaning |
|---|---|---|
| `kind` | text | record family, e.g. note, message |
| `record_id` | text | id, unique within `kind` |
| `revision` | text | opaque string; must change whenever the record's text, title or audience changes (see below) |
| `title` | text | optional |
| `text` | text | the content to index |
| `person` | text | optional filter |
| `project` | text | optional filter |
| `created_date` | date | optional |
| `audience_key` | text | optional access scope; lookups can filter on it |
| `deleted_at` | timestamptz | non-NULL = the record is deleted |

`revision` is compared only for equality; Prospecta never orders or parses it.
Host obligation: change it whenever the record's `text`, `title` or
`audience_key` changes. A record whose revision is unchanged is skipped
(`unchanged`), so a change that does not move the revision is never seen. When
the revision changes, `audience_key` (and `project`, `person`) are re-read from
the view; a changed audience key retires the record's old items and re-derives
them, and the new key takes effect for the next lookup after that reindex.
Until then lookups use the old key (`/coverage` lists the record as `stale`).
Likewise a host tombstone can be reported as `orphaned` while its indexed passage
still reaches retrieval and providers. Coverage does not block disclosure. Do not
rely on a host update alone for immediate revocation. Confirm removal or reindexing
before resuming affected reads. See the [two-origin exercise](agent-consumers.md#two-origins-one-passage).

The service refuses to start if a view is missing, lacks a column or is not readable.

What Prospecta keeps: its own derived items only (chunks and their embeddings), each stamped with
`kind`, `record_id`, `revision` (plus `person`, `project`, `audience_key`,
`created_date` for filters), and one `source_refs` row per record
(kind, record id, revision, filter columns; **no text**). The `documents` row
that anchors the items has `original_text = ''`. Chunks are derived items and do
contain pieces of the text, as they do for any Prospecta index; they are
rebuilt from the view and removed with the record.

### Allowed-audience filter

`allowed_audience_keys` (list of strings) and `allowed_projects` (list of
strings) are optional. When given, a record whose audience key (project) is not
in the list is never a candidate: it cannot appear in a result or a rerank
input. The condition is part of each retriever's query in Stage 1, applied
before its slots are cut. An empty list
allows nothing. A record with an empty or missing audience key
(project) is visible only if the list contains `""`. When a list is absent
there is no restriction (unchanged behavior). In the library the same filter is
`metadata_filter={"_allow": {"audience_key": [...], "project": [...]}}`.

## Indexing interface

`source.check`, `source.index`, `source.remove`, `source.reconcile` and `source.coverage` are standalone
engine commands. The service checks configured views before listening. The server supplies schema,
views and the destination bank; callers supply references, not schema names, SQL or document bodies.
The legacy Python `SourceIndexer` is retired. The host view is read-only. The engine locks one reference, computes the derived items, then
rereads the source before binding its revision. A read error or a change observed during embedding
rolls the transaction back. The view can move after that last check: reconcile again on the next host
change. A failed batch member does not roll back successful siblings.

All idempotent; they take the record's reference, never its text.

- `POST /index` with `kind` and `record_id`: new -> `indexed`; same revision -> `unchanged`;
  changed revision -> the old derived items are retired and rebuilt (`indexed`);
  deleted or gone from the view -> retired (`removed`, or `absent` if never indexed).
- `POST /index` with `kind` and `reindex:true`: apply the same rules to every record of that kind in the views or already indexed.
- `POST /remove` with `kind` and `record_id`: retire the projection now.
- `POST /reconcile` with `references`: re-read the views and apply the single-record rules for each reference.
- `GET /coverage` with optional `kind` and `project`: one entry per (kind, project) with `live`,
  `indexed`, and lists of exact references: `missing` (live in the view, nothing
  derived), `stale` (derived revision differs from the view's), `orphaned`
  (derived, but deleted or gone in the view). The response envelope says `outcome:"empty"`
  if the filtered snapshot has no rows, or `"reported"` otherwise. An empty kind filter result
  still has its zero-count bucket. A report is a structural inventory, not proof of chunk
  contents or embedding quality.

The compiled engine checks that a bound anchor belongs to the bank and record, is unversioned,
contains no original text, matches the reference's kind, ID and revision metadata, and is not
shared by another binding. An inconsistent binding blocks replay, removal and coverage rather
than being reported as a missing record. An explicit `/remove` bypasses host discovery, **not**
these checks. For automatic removal, a failed SQL statement, wrong identity, malformed command
tag or row-count mismatch cannot establish absence. A successful host view that incorrectly
omits a live row is still indistinguishable from a genuine deletion; validate the view before
reconciliation.

## Service

`prospecta-serve` is the sole HTTP server. Build it with `scripts/build_serve.sh` or the
root `Dockerfile` (`deploy/Dockerfile.bare` is a compatibility copy checked by Tier 1). The container starts
the native binary directly and supplies the migrations in `/usr/local/share/prospecta/migrations`.

**Strict processing.** Send the top-level JSON boolean `"require_zdr":true` on each
`POST /retain` (including withdrawal), `POST /lookup` (including task briefs),
`POST /index` (including whole-kind reindex), `POST /reconcile` or `POST /remove`.
For source operations place the flag on the request, not inside each reference.
All three require an attested embedding route in strict mode, even for removal or
an unchanged record. A different routed role cannot attest a missing embedder.
Strict source successes carry `retention:"attested"`; still check the operation's
outcome and per-reference failures. Omission or `false` preserves normal source receipts.
The serving instance checks its own routing policy before the first operation effect.
If it cannot attest, it returns HTTP 503 with `reason:"retention"` and
`retention:"unattested"`, without writing or contacting any provider, including loopback.
A duplicate or non-boolean field is invalid (400). Omission or `false` keeps the normal
policy; it cannot override a prohibited destination. Direct engine callers cannot opt
into the HTTP guarantee. Do not retry without the requirement. [Upgrade every backend](deployment.md#service-processing-boundary)
before sending sensitive content; no preliminary request establishes this guarantee.

`POST /retain` and `POST /lookup` return a top-level `retention` on success,
empty, skipped, degraded and error JSON replies. The [service processing boundary](deployment.md#service-processing-boundary)
checks the deployment before effects. `attested` means the service enforces the
OpenRouter request policy, conditional on the provider and deployment honoring it.
It does not certify account settings or third-party behavior. Internal or unconfigured
processing and non-200 refusals report `unattested`. Unsupported external routes
return 503 `reason: retention` before sending content. Never infer retrieval
completeness or write success from this field: check HTTP status and `outcome` or
`status` independently. A permitted route that fails can still yield attested
`partial` lexical results. Do not treat a missing field as permission.

The application routes are declared in [Engine.Routes](../spec/ProspectaSpec/Engine/Routes.lean).
The service binds those method/path pairs at build time. Unknown routes are not engine commands.
The transport supplies `GET /healthz` separately. Missing selectors and invalid encodings are
distinct: malformed query values must not silently select the default bank or all banks.

The native listener passes the complete request head to [Engine.Http](../spec/ProspectaSpec/Engine/Http.lean).
Lean 4.37 `Std.Http` parses request lines, header fields and URIs, selects framing and connection
persistence, and encodes response heads. Send origin-form targets (e.g. `/lookup`), UTF-8 headers
and fixed-length request bodies. Send at most one `Content-Length`; transfer coding is not supported.
Malformed heads are refused with 400 and a closed connection. The configured header-byte budget
applies to the whole head; there is no separate 64-field truncation. Query values use form decoding
(`+` means space; encode a literal plus as `%2B`). JSON bodies still use VBM JSON, not Lean's JSON
codec. The framing proofs cover the adapter's fixed-length and HEAD decisions, not correctness of
the standard library parser, sockets or peer behavior.

| call | body / query | answer |
|---|---|---|
| `GET /healthz` | | `{"status":"ok"}` (no auth) |
| `POST /lookup` | `{"questions":[...], "limit":10, "kind"?, "project"?, "person"?, "audience_key"?, "allowed_audience_keys"?, "allowed_projects"?, "date_from"?, "date_to"?, "excluded_sources"?, "include_superseded"?:false, "reranker_model"?, "decision_model"?}` | `{"results":[{"question", "results":[{"kind","record_id","revision","score","created_on","match_kind","exact_snippet","relevance_score"}]}]}` |
| `POST /lookup` (a task brief) | `{"task":{"title","ask","done"?,"project"?}, "max_tokens"?, "date_from"?, "date_to"?, "excluded_sources"?, "include_superseded"?:false, "reranker_model"?, "decision_model"?}` (no `limit`) | `{"task":{"queries":[...], "context":"## Recalled Project Context ...", "searches":[{"query","terms","date_from","date_to"}], "results":[{"source","created_on","kind","record_id","revision","project","match_kind","exact_snippet","relevance_score","found_by"}], "fallbacks":[...], "error":null}}` |
| `POST /retain` | `{"content","source","bank"?,"explain"?,"expected_state"?,"metadata"?:{"created_on","project","person","kind"},"tags"?,"create"?}` | `{"document_id","status":"created"|"replaced"|"unchanged"}` |
| `POST /docs/get` | `{"bank"?,"source","rev"?,"offset"?,"limit"?}` (`offset` 1-indexed line >= 1, `limit` >= 1) | `{"status":"ok","doc":{"bank_id","source","document_id","rev","head_rev","content","content_hash","size_bytes","total_lines","line_offset","lines_returned","truncated","metadata","tags","created_at","updated_at","versioned"},...}` |
| `POST /docs/put` | `{"bank"?,"source","content","expected_rev"?,"metadata"?,"tags"?,"author"?,"message"?}` | `{"status":"ok","result":{"bank_id","source","document_id","rev","content_hash","size_bytes","status","versioned"},...}` or `{"status":"conflict",...}` |
| `POST /docs/list` | `{"bank"?,"prefix"?,"limit"?:100,"offset"?:0}` | `{"status":"ok","docs":[...],...}` |
| `POST /docs/history` | `{"bank"?,"source","limit"?:50,"offset"?:0}` | `{"status":"ok","history":[...],...}` |
| `GET /banks` | | `{"banks":[{"bank_id","embedding_dim","embedding_model_id","mission","retain_mission","profile","profile_config","created_at","updated_at"}]}` |
| `POST /banks` | `{"bank_id","embedding_dim"?,"embedding_model_id"?,"mission"?,"retain_mission"?,"profile"?,"profile_config"?}` | `{"bank":{...}}` |
| `GET /banks/profile?bank=` | | `{"bank_id","profile","profile_config","effective_profile_config"}` |
| `POST /banks/profile` | `{"bank"\|"bank_id"?,"profile"?,"profile_config"?}` (at least one of `profile` or `profile_config`) | `{"bank":{...}}` |
| `POST /feedback` | `{"document_id","signal","bank"?,"context"?:{...},"event_id"?:UUID}` | `{"status":"ok","accounting":{"feedback_id","feedback_at","bank_id","document_id","considered","recalled","used","harmful","verification_status","last_feedback_at"}}` |
| `GET /accounting?bank=&limit=` | | `{"status":"ok","accounting":{"notes_tracked","considered","recalled","used","harmful","by_status":{...},"review_candidates":[...]}}` |
| `POST /dream` | `{"bank"?,"target_bank"?,"dry_run"?:true,"cosine_threshold"?:0.90,"jaccard_threshold"?:0.85,"promote_used_min"?:1,"limit"?:500,"include_superseded"?:false,"include_harmful"?:true,"as_of_date"?:"YYYY-MM-DD"}` | `{"status":"ok","bank_id","profile","target_bank_id","dry_run","include_superseded","include_harmful","notes_scanned","clusters_found","summary":{...},"proposals":[...]}` |
| `POST /index` | `{"kind","record_id"}` or `{"kind","reindex":true,"concurrency"?}` | status per above |
| `POST /remove` | `{"kind","record_id"}` | status |
| `POST /reconcile` | `{"references":[{"kind","record_id"} or {"kind","project","title"}], "concurrency"?}` (any number, at least 1) | `{"indexed","unchanged","removed","absent","unreadable":[{"reference","error"}]}` |
| `GET /coverage?kind=&project=` | | `{"coverage":[...]}` |

Every hit says where and when it is from and why it matched (the cited-evidence contract of
`docs/postgres-hybrid.md`): `created_on` (the record's date, `YYYY-MM-DD`), `match_kind`
(`exact+semantic`, `exact`, `lexical`, `semantic`, `date` (a wordless question's date-window listing), or null), `exact_snippet` (the matched words in
context, `<<marked>>`, or null) and `relevance_score` (the cross-encoder's 0..1 score when the bank
runs stage 2 with it, else the fused `score`). `date_from` / `date_to` (`YYYY-MM-DD`, the record's
date, inclusive) and `excluded_sources` (document sources to leave out, the anti-echo list) apply
inside Stage 1 and need the `hybrid_chunk` channel in the bank's config (else 400; every bank created
fresh has it);
`include_superseded` (boolean, default `false`; non-booleans return `400`) controls whether notes
marked `verification_status = 'superseded'` in `note_accounting` are excluded (`false`) or
included (`true`) in Stage 1 for both the questions and task forms;
`reranker_model` / `decision_model` override the stage 2 / decision model for the call.
Both `/lookup` forms enforce the target bank's `effective_profile_config(profile, profile_config)['recall_allowed']`
policy: when `recall_allowed` is `false` (for example, `staging` banks by default), `/lookup` returns
`403` before retrieval. An unknown default bank returns 404 just like an unknown named bank.

**The questions form** runs each question through Stage 1 + Stage 2 (no Stage 0 gate) and returns the
best hit per record identity. See [explicit retrieval receipts](recall-stages.md#explicit-retrieval-receipts)
for `outcome`, `mode` and provider degradation on each question and the batch. `/search` and
`/recall` also accept a single `query` and use the same result contract.

**The compiled `/lookup` task form** uses one explicit query and returns a cited `task` block,
not a list of question groups. It reports the batch outcome and includes semantic fallback in
`task.fallbacks`. It bypasses reranking, rejects `limit` and validates but does not enforce
`max_tokens`. Use `/expand` for automatic task expansion and parallel searches. Do not assume
parity with legacy `Memory.recall_for_task` for token budgeting or event recording.

`/lookup` accepts `"explain": true` (default false; must be a boolean) on the questions form. The
default response is otherwise unchanged. With it, each question's object gains `channels_run` (channels
that ran and did not fail) and `channels_failed` (`[{"channel","reason"}]`, a reason in
words, starting `failed:` for an error or `skipped:` for a channel disabled in the bank's
config or that the library no longer has), and each hit gains `channels`:
`[{"channel","rank","score","weight"}]` for every channel that returned it (rank within the
channel, the channel's raw score, the fusion weight applied). `hybrid_chunk` is the only channel.

### Banks and standalone notes

**A bank per call.** Every JSON body may carry `"bank"` (a `GET` takes `?bank=`). Absent, the call
is about the process's default bank (`PROSPECTA_BANK`), so a host that never sends it sees no
change. One process, one connection pool, any number of banks: a named bank is looked up on every
call. An unknown bank is `404`; `/retain` with `"create": true` makes it first (`Memory.create_bank`,
the embedder's dimension, or `PROSPECTA_EMBEDDING_DIM`, and the new-bank defaults). A bank whose
`embedding_dim` differs from the service's embedder is `409`; an invalid name is `400`. The service
has one bearer token for every bank; it does not authorize per bank.

**Bank identity (`POST /banks`).** The compiled engine returns `outcome:"created"` or
`"existing"` and the stored `bank`. Creation does not patch an existing mission or profile.
The resolved width must match. If `embedding_model_id` is supplied, the stored label must match
exactly, including after losing an insert race. A different or absent stored label is not a
match. HTTP 409 distinguishes `dimension_mismatch` and `model_mismatch`. Omitting the label
requests no model check. This compares recorded labels, not provider identity or vector quality.
It does not relabel, migrate or re-embed data. `GET /banks` retains its `banks` array envelope.

Index creation uses concurrent DDL after the insert. `indexes_unconfirmed` means the bank was
inserted but setup was not confirmed; check the database before retrying. `existing` is **not**
an index audit or repair. The service can also fail before or during dimension discovery,
connection or validation; check HTTP status first, not just `outcome`.

**Bank profiles (`GET /banks/profile`, `POST /banks/profile`).** `GET /banks/profile` (with optional
`?bank=`, defaulting to `PROSPECTA_BANK`) returns `found`, the bank's `profile`, stored
`profile_config`, and `effective_profile_config`. An unknown bank returns `not_found` (404).
`POST /banks/profile` changes `profile` (`task_domain`, `lived_experience`, or `staging`)
and/or `profile_config`. Omitted fields are preserved from the locked row; a supplied config
replaces the stored object. Invalid requests return 400. A policy rejection after locking
returns `rejected` (400), including an inherited `auto_retire:true` on `lived_experience`.

`updated` and `unchanged` require a matching readback and confirmed commit. An unchanged
patch skips the UPDATE. `inconsistent` indicates a contradictory receipt. `commit_unconfirmed`
means no valid commit receipt was received; read back the profile before retrying. No success
or bank payload accompanies either failure. Changing a profile is not authorization for
maintenance. Known `profile_config` keys:
`recall_allowed` (bool), `auto_retire` (bool), `promote_to` (non-empty string), `retention_days`
(positive int), `window` (positive int, restricting dreaming scans to notes dated within
`[as_of - window, as_of]`). When `effective_profile_config['recall_allowed']` is `false` (for example,
`staging` banks by default), Python `Memory` read paths enforce it too: `Memory.search`,
`Memory.recall`, and `Memory.ask` raise `PermissionError`, while `Memory.expand_and_recall` (and
`Memory.recall_for_task`) returns an empty `ExpandedRecall` with `error` set. Python callers can
read a bank's profile, stored `profile_config`, and `effective_profile_config` via
`Memory.bank_profile(bank_id=None)` (returning `{"bank_id", "profile", "profile_config",
"effective_profile_config"}`, or raising `ValueError` if `bank_id` is invalid or unknown).
`Memory.set_channel_config(config, bank_id=None)` and `Memory.set_recall_config(config, bank_id=None)`
likewise default to the instance's bank only when `bank_id is None`, validating explicit `bank_id`
values via `validate_bank_id` (so an empty or invalid `bank_id` raises `ValueError` before any
database call), and raising `ValueError` (`No such bank: ...`, rolling back the transaction) when
the target bank does not exist.

**CLI precedence.** `--database-url`, `--schema`, `--bank`, `--service-url` and `--token` accept
`--name VALUE` and `--name=VALUE`. The last explicit value wins, including an empty value.
An empty environment setting counts as unset. `--` ends global parsing; after the command,
all arguments belong to that command. Without a configured bank, `init` uses `default` and
other commands use `prospecta`. The service URL defaults to `http://127.0.0.1:8080`.
Prefer a protected environment to putting credentials on the command line. Unknown global
options and command names are reported without echoing their contents.

**Native bank commands.** Place global options such as `--bank`, `--database-url` and
`--service-url` before the command. These commands use the HTTP service by default. Pass
`--local` after the command to call the same compiled engine directly using PostgreSQL.
A configured `DATABASE_URL` alone does not change the transport. There is no automatic fallback.

- `prospecta-cli create-bank --local --id ID --embedding-dim N [--profile NAME] [--profile-config JSON]`
- `prospecta-cli --bank ID set-profile --local [--profile NAME] [--profile-config JSON]` preserves omitted fields under lock and returns the effective configuration.
- `prospecta-cli --bank ID feedback --local --document-id UUID --signal SIGNAL [--context JSON] [--json]` records the signal and projection atomically.
- `prospecta-cli --bank ID stats --local [--bank-only] [--accounting] [--json]` reads six counters and optional accounting in one repeatable-read snapshot. **Without `--bank-only` this covers every bank**, even if `--bank` is set. With `--bank-only` the report includes the bank's profile, stored settings and effective settings. Remote `stats` retains the existing service views: bank list, selected profile (`--bank-only`) or selected bank accounting (`--accounting`).

Invalid arguments exit 4, forbidden/missing/conflicting resources exit 3, and operational errors exit 2.

**Native memory commands.** Use `prospecta-cli --bank ID` before each command. Omit
`--local` to use the configured HTTP service. Both paths return the engine envelope with
`--json`, not the retired Python CLI's flattened result list.

- `retain --local (CONTENT|@FILE|--stdin) [--source ID] [--path FILE] [--tags a,b] [--create]`.
  Use `--stdin` for literal text including a leading `@` or `--`. Without an explicit source,
  use `--path`, the input filename, or a content-derived identity. `--path` creates a local
  copy after success, never overwriting an existing file.
- `search --local QUERY [--depth standard|deep] [--limit N] [--include-superseded]`.
  The engine uses fixed RRF k=60; other `--rrf-k` values are refused.
- `dream --local [--apply] [--target-bank ID] [--as-of-date DATE] [--limit N] [--promote-used-min N]`
  also accepts `--cosine-threshold`, `--jaccard-threshold`, `--include-superseded` and
  `--no-include-harmful`. It previews by default. Only `--apply` requests changes.

`prospecta-cli health`, `config` and `migrate` are local operations, without `--local`.

`prospecta-cli --bank ID eval QUESTIONS.md [--ablate] [--synth] [--judge] [--json]`
uses the compiled [evaluation command](eval.md), not the HTTP service. It requires
`DATABASE_URL` and applies the same recall permission checks as search.

`prospecta-cli --bank ID import hindsight` uses a dedicated read-only PostgreSQL source
and the compiled [import command](import-hindsight.md). It is not a service route.

`prospecta-cli migrate-bank` is a local administrative operation, not an HTTP route.
Read the [embedding migration runbook](embedding-migration.md) for the backup requirement,
supported bank profiles, explicit model selection, staged runs and verification.

**Native filesystem commands:**

- `prospecta-cli [--bank ID] sync-docs PATH [--source-prefix PREFIX] [--ext md,txt|*] [--tags t1,t2] [--author NAME] [--message TEXT] [--dry-run] [--json]`
- `prospecta-cli [--bank ID] index PATH [--source-prefix PREFIX] [--json]`
- `prospecta-cli [--bank ID] sweep PATH... [--once|--watch] [--interval SECONDS] [--json]`

These are native local commands, not Python entry points or remote filesystem operations.
They use `DATABASE_URL` and an existing bank. Run them only on a trusted local tree. Directory
traversal skips symlinks and honors `.memoryignore`; it does not remove absent documents.
`sync-docs` defaults to Markdown, text and reStructuredText. It preserves UTF-8 bytes and
compares content, relative path metadata and ordered tags. `--dry-run` previews the same
comparison without writing. Each changed document commits separately against its observed
revision; an intervening edit reports an error rather than being overwritten. Exit 2 means
an operational failure, possibly after other files committed. Replay is idempotent.

`sweep` replaces `Memory.start_sweeper` and `stop_sweeper`. Run it as a separate process.
It scans Markdown once by default, or immediately and then after each interval with `--watch`
(default 86400 seconds, positive whole milliseconds fitting the UInt32 timer). Stop the process
to end watch mode. Completed file transactions survive interruption. A pass interrupted before
recording has no completed-pass entry. A failed file or root does not cancel later ones. A
one-shot sweep exits 2 on errors; watch mode retries on the next pass. `--json` emits one
object per root per pass. See [sweep history](observability.md) for drift semantics.

`sync-docs` defaults to no embedding (a changed head clears stale chunks). Set
`PROSPECTA_DOCS_REINDEX_MODE=sync` for atomic indexing or `async` with a matching running
worker. `index` always uses the ordinary file snapshot engine for Markdown. Configure
`PROSPECTA_EMBED_MODEL` and the same provider settings as the native service for indexing.

**`POST /retain`** writes a note that no host view holds (the chunk-only write path of
`docs/schema.md`; no model is called). `source` is the key and is required:

| call | answer |
|---|---|
| a source never seen | `created` |
| the same `source`, new `content` | `replaced`: the old text under that key is deleted, the new one stored |
| the same `source`, the same `content`, matching ordered tags and supplied metadata keys | `unchanged`: no rewrite or embedding; changed tags or metadata refresh the existing document ID with status `replaced` |
| the same `content` under another `source` | `409`, nothing changes |

`explain:true` adds `outcome` and an opaque `source_state` to the ordinary success receipt. `created` and `unchanged`
match `status`; `refreshed` preserves the ID and rewrites chunks, whereas `replaced` assigns
a new ID for changed content. Omitted metadata keys do not force a refresh. A refresh writes
the new projection; it is not a patch merging arbitrary old keys. A replay checks the locked
candidate's stored text digest, not index completeness or retrieval quality.

**Protection precedes replay.** An existing ordinary note matched by source or digest
must be safe to rewrite, even for an identical retry. The compiled writer locks the
matching parent and its items. A disputed or retracted row, non-shared scope, ACL
principals, scope ID, provenance links (even currently active ones), or an `audience_key`
metadata field blocks ordinary retain. The writer cannot preserve those bindings across
a rewrite. A protected or ambiguous match returns HTTP 409 `state_conflict` without
identifying the existing source or embedding the request. Do not drop `expected_state`,
change the source or retry unconditionally. A state token is not permission to rewrite.
This protects existing rows, not physically deleted records or unrelated text at another source.

**Capture an attributed observation in place.** `POST /retain` with `action:"capture"` uses the existing ordinary tables and retain authority. Supply `bank`, `source`, verbatim `content`, optional ordered `tags`, optional `created_on` (canonical day or null), and `metadata` with nonempty `kind` and explicit string `audience_key` (including `""`). The service indexes the whole observation without Markdown reinterpretation. Document attributes are retained; chunk filters use kind, audience, person, project, era and author. This is not a grant of authority to choose an audience.

A matching capture only confirms the existing ID. The locked match checks original bytes and digest, source, tags, day, person, kind, supplied document attributes, current visibility and matching chunk metadata. It is not an audit of chunk coverage. Additional stored document attributes are preserved. `check_only:true` refuses absence. Otherwise absence permits creation in an existing bank, with the configured model checked against any stored label (`model` or `model@dimension`). A successful receipt has `document_id` and `status` `created` or `unchanged`. Ambiguity, incompatible state or another source with the same digest yields 409 by default, never replacement or consolidation. Require a capture-aware server before enabling clients. No schema change or backfill is required.

**Preview an attributed capture.** Send the same body with `action:"preview_capture"` instead of `"capture"`. Preview on an absent observation only checks the bank's embedding space and counts inputs. It returns `status:"would_create"`, `chunks` and `embedding_chars` (Unicode characters including chunk overlap, not tokens or cost), without an ID, mutation or provider call. Replay returns `unchanged` with the existing ID. `check_only:true` still refuses absence. The same owner authorization, conflict handling and optional `require_zdr` gate apply. The preview takes locks until its transaction finishes. It does not reserve the source, authorize a later write or guarantee batch atomicity. Only use a preview-aware server; check every subsequent capture receipt.

**Additional attribution, not equivalence.** If the locked ordinary row has a different source but identical bytes, digest, ordered tags, date, person, kind and chunk filters (including audience and project), `preview_capture` can report `would_attribute` with `document_id`. The parent and chunks must have unprotected standing and scope. `check_only` refuses a missing attribution. To append the supplied source and attributes, repeat `capture` with `attribute_to` set to that exact ID. A proposed attribution never creates a missing target. An `attributed` receipt confirms a metadata-only append to `document_metadata.also`; an identical repeat returns `unchanged`. Different metadata for the same secondary source on that row is a conflict. `source` and `also` are reserved inside capture metadata. The original source remains the citation; an additional attribution is not a separate retrieval address, a grant, a corroboration claim or evidence of a globally current source revision. Do not use it for changes of audience or independently editable copies.

**Several new origins, one exact passage.** For `preview_capture` and `capture` only, a primary observation may supply a nonempty `origins` array of additional observations. Each supplies `source`, `content`, `metadata` and its own `tags` and `created_on` if applicable. Do not repeat `bank` or transport fields inside entries. Sources must be distinct. Exact text, ordered tags, day and all projected filters must agree, including audience and project. Filtering uses a stable top-level key order; preserve nested author structure and ordering. A digest is only a candidate, never consent or proof of equality. An incompatible group is rejected before embedding. `check_only` and `attribute_to` cannot be combined with `origins`.

The primary is the citation. Additional origin metadata stays in input order in `document_metadata.also`. All source locks precede the digest lock. New bindings check for an existing secondary origin as well as primary sources. One transaction creates one ordinary note, its complete attribution and a single index; `would_create` counts the passage once including overlap. An exact retry in the same order confirms the same ID. This is not a way to extend an existing attribution list; use `attribute_to` for that. A group commit is not a transaction over the caller's entire delivery.

**Inspect current capture membership.** A bound owner with the separate `capture_members` permission can submit `POST /retain` with `{"bank":"trial","action":"capture_members","field":"collection","values":["observatory"]}`. Use a nonempty top-level metadata field and nonempty string values. One read-only membership query matches exact string values, not substrings. It returns `status:"current"` and `members` with `value`, `source`, `document_id`, `content_hash` and `secondary` (an additional origin on the same row). No passage text, embeddings, provider calls or mutation. A successful empty array differs from a missing bank, failed query or conflict. A matched protected, withdrawn or inconsistent projection invalidates the response rather than silently subtracting a member. This checks current storage, not the truth of the attribution or feedback standing.

Earlier projections linked to a successor are excluded. Each additional origin matches **its own** recorded attributes only. A legacy origin missing the field cannot be discovered by it. Neither absent metadata nor an empty response authorizes removal. Reject ambiguous sources; compare complete affected groups before and after delivery. Each read is a snapshot, not a reservation, a multi-request transaction, or proof that a host manifest is current. Use only with a trusted single writer and explicit source authority.

**Revise a single attributed source.** Only a bound bank owner with both `retain` and `revise_capture` may send `POST /retain` with the complete new capture fields, `action:"preview_revision"` or `action:"revise_capture"`, and `revises` set to the exact current predecessor UUID. An absent predecessor never authorizes creation. Use a previously confirmed ID and current authority over the source, not an inference from similarity, an elapsed interval, or a missing file. A preview (`would_revise`, `chunks`, `embedding_chars`) is not a reservation. The changed text must keep the source, audience, project, chunk filters, tags, date, person and kind. Shared attribution, protected scope, superseded feedback, a content collision (including restoration of old bytes), or ambiguous current rows require separate reconciliation. This operation cannot remove sections or establish membership of a whole file.

`revised` returns the new ID. The new ordinary note, its index and the prior row's `retain_params.capture_successor` link commit together. The earlier text, ID, source, attributes, standing, feedback and chunks stay in custody. Earlier projections are excluded from current recall and dream, even with `include_superseded`; this is not feedback, retraction, consolidation or a versioned document. Replay against the immediate predecessor and matching current projection returns `unchanged`; stale competing edits conflict. After an uncertain response retry the identical request, never an unconditional write. Do not mix with older readers or writers that ignore succession links.

**Withdraw a versioned account.** Send `POST /retain` with `action:"withdraw"`, explicit `bank`, `source`, canonical `document_id` and positive integer `expected_rev` instead of `expected_state`. Only an owner listener explicitly enabled for `withdraw_head` can do this. The parent and chunks must be shared (audience metadata is permitted); the ID, source and bank must match the locked versioned head. A stale approval cannot withdraw a newer revision (409). An exact replay confirms the same withdrawal without a second mutation. This withdraws the entire account, not only one revision. Ordinary reads, history and reindexing are withheld. The head, reverse history, provenance and chunks stay in custody. This is not erasure, revocation of previous disclosures or permission to withdraw another source. For correction instead use `/docs/put` with the reviewed `expected_rev` and complete replacement fields; after an uncertain reply compare the exact head before retrying.

**Withdraw an ordinary note.** Send `POST /retain` with `action:"withdraw"`, explicit
`bank`, exact `source` and `document_id` from the retain receipt. Include `expected_state`
from its `source_state` to reject an intervening refresh (409); without it the decision
covers the current state of that ID. Do not include content or actor fields. Only the
[bound bank owner or an exact withdrawal delegate](deployment.md) can act, and only on
ordinary shared notes without narrower parent or item scope. Missing, mismatched and
inaccessible targets return 403 after authentication. A generic service token is insufficient.

HTTP 200 with `outcome:"withdrawn"` and the same `document_id` confirms retracted parent
standing. Retry the exact request after a lost response or `commit_unconfirmed`; standing
alone does not change the state token. Repetition confirms the state, not who changed it.
Text, chunks, links and feedback remain stored. Subsequent ordinary retrieval and dream
preview exclude the note. This does not recall previous disclosures, withdraw independent
copies, or provide a graph operation.

A single unprotected digest match at a different source returns `source_conflict` (409). A damaged locked
candidate returns `corrupt` (500) without repair. Embedding refusal returns `embedding_failed`
(503); a storage or receipt failure inside the locked write returns `unavailable` (500).
`commit_unconfirmed` (500) means a valid COMMIT acknowledgment did not arrive. These errors
carry no document ID. Always check HTTP status: request, bank, connection and clock errors
can precede the locked write. Neither a missing response nor an unconfirmed commit proves rollback.

**Conditional ordinary notes.** On a known supporting compiled engine, send
`"expected_state":"absent"` for a new source, or use the `source_state` from the last
confirmed receipt for that bank and source. This implies an explained receipt. Record the
request including its condition **before** sending. After an uncertain result, resend that
same request; do not substitute a fresh token or drop the condition.

- An already matching **unprotected** note returns `unchanged` without mutation, even if the token is old.
  This confirms the requested state now, not who wrote it or whether an earlier attempt committed.
- Otherwise the engine checks the condition under the source lock before mutation. A stale
  state returns HTTP 409 `state_conflict` without a document ID. Stop and reconcile the
  correction with its owner. The token covers identity, content digest, ordered tags, stored
  metadata, projected fields and update time. An in-place refresh can invalidate it too.
- Omission retains unconditional replacement. Older servers can ignore unknown fields;
  do not rely on this guard through an unverified client or deployment. This is a current-state
  check, not an operation journal: absence after deletion is still absence. Use versioned
  documents and `expected_rev` for revision history.

`metadata` takes only `created_on`
(`YYYY-MM-DD`, the note's date, else today), `project`, `person` and `kind` (all filterable in
`/lookup`); `tags` is a list of strings. A note is never refused for its size: `/retain` has no
body limit (the other routes keep 1 MiB), and it is stored whole, as chunks.

**`/lookup` returns standalone notes.** In the questions form a note with no `record_id` (one from
`/retain`) comes back as `{"kind":"chunk","record_id":null,"revision":null,"source","document_id",
"content", ...}` with the same citation fields as a record. Nobody holds its text elsewhere, so
`content` is its best-matching chunk. The task form already returned them (`kind` is the note's
own kind, `record_id` null), and accepts `excluded_sources` as the questions form does.

### Durable memory identity

For versioned document writes, `metadata.created_on` is an optional canonical `YYYY-MM-DD` source day. Each new head projects it into the same date column used by search. Absent or null on a new revision clears the projection (search falls back to document creation day). Existing heads are not rewritten. A `covered` index status for the same revision confirms chunk count, not recall relevance or provider availability.

**Persistence boundary.** Replacing a client or implementation is not a reason to
convert ordinary notes to versioned documents. Keep ordinary capture on `/retain`
with its existing IDs, text, metadata, chunks and embeddings. Use `/docs/put` when
revision history is part of the actual requirement. The earlier single-store proposal
below concerns future history guarantees, not a migration requirement or authorization.
The P7 cross-source conflict rule still applies to ordinary notes.

The unit of history is **one independently identified account**, not a text hash,
chunk, author or filename. Within a bank a stable source key names that account;
its revisions identify particular states. Two independent observations need separate
keys even when the bytes match. A correction to one advances only that account, with
explicit authority. A quotation must remain traceable to its origin, revision and
passage. A digest verifies bytes, not origin, authority or independent corroboration.
A source label alone is not proof of authorship.

| Responsibility | Disposition |
|---|---|
| Owned text and history | Reuse `documents` + `doc_heads` + `document_revisions` (0023), not another note log. `DocsStore.Write`, `Engine.Documents` and `FFI.DocWrite` keep a stable document ID, advance the head with conflict checks and save the predecessor delta. `FFI.DocRead` checks reconstruction. The versioned unique key is `(bank_id, source)`; distinct keys can share bytes. |
| Capture and editing | Retain note-specific interpretation in Lean: keep the original bytes, note date, frontmatter/body offsets, tags, scope and guarded replay. Document edits can request a new revision even for equal text. Retire the unversioned note replacement and pruning path only when these obligations are met by one writer. No dual writes. |
| Retrieval | Keep P20 chunks, lexical indexes, embeddings and 0028 jobs as replaceable projections. A failed index is not lost history. Ranking can show a passage once but must not erase its eligible origins or disclose restricted ones. Feedback is a judgment, not a change to the original testimony. |
| External records and files | Where the host owns the originals, keep its authoritative history there. `source_refs` and `Engine.SourceSync` index the current view; a tombstone removes a projection, not a durable historical account. A file scan is not authority to rewrite a separately entrusted account. |
| Session archives | Skeletal epochs and escape pointers are derived aids to recovering turns, not substitutes for original bytes. Do not transcribe them into a second authored history or presume the referenced wire data is stored here. |

**Smallest missing capability:** bind an owned revision to its origin and effective
access decision throughout capture, retrieval and historical recovery. Preserve the
fact of correction or withdrawal without granting permission to reveal the old text.
Check current authority and standing as well as the revision's restrictions; historical
access must not be inferred from access to the latest head. An authorized history read
and ordinary recall have different purposes. Neither a caller-supplied metadata field
nor the ability to reconstruct bytes establishes permission.

Why this is not a switch of endpoints (source inspection at `e9dcd05`):

- `Engine.Documents.run`, `readSql`, `historySql` and `listSql` check bank and
  document bindings, not the reader's right to each revision. Migration 0024 adds
  standing and provenance to documents and items, not a historical decision per
  revision. `FFI.DocRead.read` pairs revision metadata with **head** tags. A new
  write can omit metadata; never treat that as consent to widen access.
- `Engine.Notes` guards current-state equality before a stale mutation; document
  CAS checks `expected_rev` first. Neither identifies who committed a lost reply.
  `Engine.Documents.persistWith` indexes full text at offset zero rather than the
  note body at its original offset. `FFI.Lookup.ranked` reports a null revision for
  ordinary chunk hits. A stable document ID alone cannot cite an earlier head.
- Existing note, file and versioned owners can share a source spelling. Never merge
  them on that basis. Feedback is keyed by document, not revision (0022); a correction
  must not inherit verification merely by keeping an ID. Preserve existing identities,
  references and receipts. Do not invent history already lost to replacement.

**Acceptance boundary:** repeat the [two-origin case](agent-consumers.md#two-origins-one-passage)
with owned text. After correction, withdrawal and restart, an authorized reader can
recover A's permitted earlier revision with its attribution, ordinary readers and
providers receive no withdrawn evidence, and B survives independently. An uncertain
retry must neither add a spurious revision nor overwrite a newer correction. Existing
[document checks](testing.md) cover storage and index integrity, not this combined
claim. No new schema, migration, client switch or grant is implied.

### Versioned Context Docs

Use `POST /docs/get`, `/docs/put`, `/docs/list` and `/docs/history` with `bank` and
`source` (or `prefix` for listing). These replace the legacy Python `Memory.doc_*`
methods. The compiled engine owns `doc_heads` and `document_revisions` (migration `0023`).

**Recorded withdrawal.** Ordinary document reads require active standing and valid,
unwithdrawn provenance on the current document and every current chunk. A disputed
or retracted row, malformed link or bank-local withdrawn source hides the entire
account, including earlier revisions. `get` and `history` return `not_found`, lists
omit hidden heads before pagination, and index status returns 404. These results do
not prove the account never existed. A put against a hidden head returns HTTP 403
`withheld` rather than treating it as a new source. Sync and reindex cannot override
this restriction; queued work skips hidden documents. No history is erased.

The check applies at database statement snapshots, including the historical delta
read and the indexing worker's pre-embedding and publication reads. It cannot recall
a request already sent. This is not per-reader authorization, a privileged recovery
path or a policy for independently restricting individual revisions. Ordinary search
still checks each candidate chunk and its parent, not unrelated sibling passages.

- `POST /docs/get` (`{"bank"?, "source", "rev"?, "offset"?, "limit"?}`) performs a HEAD read without replaying deltas
  (or SHA-256-verified reverse-delta reconstruction for `rev >= 1`) and optionally slices by
  1-indexed line `offset` (`>= 1`) and `limit` (`>= 1`), returning `content`, `total_lines`,
  `line_offset`, `lines_returned`, and `truncated`.
- `POST /docs/put` supports optimistic concurrency control via `expected_rev`. Check
  `{"status":"conflict","expected_rev","actual_rev",...}` even on HTTP 200.
  Missing documents return `{"status":"unavailable","reason":"scope",...}` and failed
  `content_sha256` checks return `{"status":"unavailable","reason":"provider",...}`.
- On `docs.get` and `docs.put` the compiled engine also returns `outcome`. Keep checking the
  application result even on HTTP 200. Existing `status`, `reason`, `doc`, `result` and CAS
  fields retain their meanings. Request decoding errors can still return HTTP 400.
  - `found` releases a verified document or slice. `not_found` means no visible matching head;
    `revision_not_found` means a requested revision above the head. `unknown_bank` and
    `invalid_source` are not document absence. A broken binding or damaged head can produce
    `corrupt`. An incomplete or invalid reconstruction within the recorded range returns
    `reconstruction_failed`, **not** an absent revision. Neither result releases text.
  - `created`, `updated` and `unchanged` require a confirmed transaction commit. `conflict`
    keeps `expected_rev` and `actual_rev`. A committed write reports `index_action` from its
    executed plan: `indexed` (synchronous), `queued` (asynchronous), `cleared` (none), or
    `unchanged` (no work). This describes the transaction, not current searchability.
  - `indexing_failed` reports a rejected mode or failed indexing setup/provider. `unavailable`
    includes storage and connection failures. `commit_unconfirmed` means no valid commit
    receipt was received. Check the current head and revision before retrying; never assume
    rollback or retry an unconstrained write blindly. Failed writes report no index action.
- `docs.list` and `docs.history` use zero-based row offsets (unlike `docs.get` line offsets).
  On `status:"ok"`, `outcome:"page"` contains records, `empty` is an empty initial list,
  and `exhausted` means a positive offset returned no records. The engine reads one extra
  row. Only `has_more:true` supplies `next_offset`; repeat the **same** filter and bank with
  that offset. A full page need not have a successor. Calls are separate snapshots: concurrent
  writes can move offsets. This is not a stable cursor or a backup protocol.
  - Lists match literal prefixes, sort by source, and check document bindings for the page
    and its lookahead. A failed binding returns `corrupt`, not a partial list.
  - History returns `versions` and `history` in the same newest-first order. A missing head
    returns `not_found` even at a nonzero offset. The page query checks the source's entire
    ledger in one statement: the document identity, sequence 1 through HEAD and the head
    revision's recorded digest and size. A mismatch returns `history_incomplete` with no page.
    This scans revision metadata for that document on **each** request. It does not replay
    deltas or verify historical text. Use `docs.get` for that. Storage faults return
    `unavailable`; unknown banks and invalid sources are not empty collections. This does
    not add user-specific document authorization or change the deployment trust boundary.
- `POST /docs/index-status` takes `{"bank"?,"source"}` and reports `rev`, `chunks`, `expected`,
  `failures` and `status` (`pending`, `gap` or `covered`). Coverage compares chunk counts against
  the current verified head, not chunk contents or retrieval quality. Deliberately unindexed text can
  also show a gap. A queued job remains `pending` even when counts match. `failures` counts
  recorded deferrals for this job, not crashes or expired leases. A missing head returns 404,
  a broken binding or invalid head returns 500, and an unavailable status read returns 503.
- For `/docs/get`, `/docs/put`, `/docs/history` and `/docs/list`, the service uses the
  same [service processing boundary](deployment.md#service-processing-boundary) as `/retain`.
  The old `PROSPECTA_ZDR_ATTESTED` switch is ignored.
  The standalone engine does not inherit it: `prospecta_engine_run_ex` supplies the caller's
  boolean, and ordinary `prospecta_engine_run` is unattested. JSON fields cannot assert it.
- Native `/docs/put` uses `PROSPECTA_DOCS_REINDEX_MODE`. Apply migration `0028` before switching
  binaries. A changed head always clears stale chunks and cancels prior work in its transaction.
  - `sync` (default) also embeds and replaces chunks before commit. Provider failure returns 503;
    retry the original `expected_rev`. The previous head, chunks and pending work survive rollback.
  - `async` commits the head, history and durable indexing request together. Success means **stored**,
    not searchable yet. The worker processes jobs across banks in the configured schema, only for
    its configured embedding model. Use one trusted provider deployment per schema and model label.
    A declared bank model must match the configured identifier exactly. The worker checks the bank's
    dimension and model, document identity, revision and digest before embedding and again before
    publishing. A changed job ticket prevents late writes even for the same revision. Provider failure
    defers the job for 30 seconds. After interruption, a claim becomes eligible again in five minutes;
    an embedding request can repeat. Restart with `async` and the same model to resume processing.
  - `none` does not request new chunks. Unchanged writes in every mode remain no-ops.
- The local engine command `docs.work` claims one due job in the selected bank. Explicit
  `docs.reindex` requires `source` and `expected_rev` and rebuilds the current revision without
  writing history. Neither is a remote route. Do not repair historical data without authorization,
  a verified backup and a rehearsal. The migration schedules no existing document.
- When migrating from `Memory.flush_docs_reindex`, check `POST /docs/index-status`
  for each source. Require `status: covered` **and** the intended `rev`; coverage of a
  newer head is not confirmation of the earlier write. Indexing mode is service-owned,
  not a constructor or per-call option. The durable worker cannot inherit outstanding
  jobs from an old Python process.

**Recall feedback and accounting.** `POST /feedback` appends one event for the requested
`document_id` in `bank` (default `PROSPECTA_BANK`) and updates `note_accounting` in the same
statement. `considered`, `recalled` and `used` each increment only their own counter and preserve
verification status. `harmful` increments its own counter and sets that status. `verified`,
`unverified` and `superseded` set status without incrementing counters. A superseded note still
has an identity but is normally excluded from recall. Feedback does not run consolidation.

A successful standalone response contains `status:"ok"`, `outcome:"recorded"`, `signal` and
`accounting` including the event ID and timestamp. The engine checks attribution and projection
before commit. A dream's internal feedback stays in the enclosing transaction. Invalid inputs
return 400. `unknown_bank` and `not_found` (404) distinguish a nonexistent bank from a missing
document in that bank. An old ID is never redirected to a replacement at the same source.
`unavailable`, `inconsistent` and `commit_unconfirmed` (500) release no accounting payload.
**Safe retries on a supporting engine (migration 0029).** Pick a fresh UUID `event_id`
for each observation and persist it with the request before sending. Repeat the same
request after a lost acknowledgment. The first confirmed write returns `recorded`;
`replayed` returns the original `accounting.feedback_id` and `feedback_at`, plus the
**current** projection, without incrementing counters or restoring an earlier status.
Both include `accounting.event_id`. An event key is unique within the bank. Reusing it
for a different existing document, signal or context returns `event_conflict` (409)
without accounting. Context equality is PostgreSQL JSONB equality. Missing targets still
return 404. The key expires with the event when its document or bank is deleted; never
redirect a retry to a new identity.

**Unkeyed feedback remains additive.** Omission, including the existing CLI feedback
command, records each submission independently. Null and malformed keys are invalid.
Do not assume older servers honor `event_id` or infer rollback from a lost receipt.

`GET /accounting` returns `notes_tracked`, totals, `by_status` and `review_candidates` within
`accounting`. `outcome:"empty"` means zero tracked notes, not zero documents. `tracked` can
have no review candidates. `limit` (1..500, omitted or empty defaults to 50) applies only to
candidates. Always specify a valid nonempty `bank` for scoped accounting: an omitted or empty
selector requests **all banks**. Invalid selectors or limits return 400; unknown banks return
404. An unavailable or inconsistent report is not an empty success. In contrast, `/coverage`
rejects a blank bank. The legacy Python feedback writer and accounting reader were removed.
When migrating callers, pass the bank explicitly: the Python reader formerly defaulted to
its own bank. Use `POST /feedback` with a stable `event_id` for retryable delivery.

### Offline dreaming (`POST /dream`)

See the [consolidation and reflection plan of record](decisions/0002-consolidation-and-reflection.md).
This endpoint does not reflect on or rewrite versioned stories. It reads an oldest-first batch
of ordinary notes, excluding source anchors. Repeating a request does not advance a cursor.

`POST /dream` runs one offline consolidation pass ([Lean engine](../spec/ProspectaSpec/Engine/Dreaming.lean)) over `bank` (or
`PROSPECTA_BANK`). It clusters near-duplicate notes using stored pgvector embeddings
(`cosine_threshold`, default `0.90`) and `exact_tsv` word sets (`jaccard_threshold`, default
`0.85`), and emits typed proposals:

- `merge`: collapse a near-duplicate cluster onto the best-accounted canonical note (preserving provenance).
- `retire`: mark `harmful` or `recalled_without_use` notes as `superseded` (evidence-gated, never calendar-based).
- `promote_from_staging`: promote `verified` or `used` notes from a `staging` bank into `target_bank` (or `profile_config.promote_to`).

In the compiled engine, an omitted, null or true `dry_run` starts a repeatable-read,
read-only PostgreSQL transaction. Source and target profiles and notes share that snapshot.
The preview terminates with rollback and does not request embeddings for promotion. Duplicate
top-level fields (including conflicting bank or dry-run values) and non-boolean, non-null
flags are rejected with HTTP 400. Only literal `false` requests a writable transaction.
Use an idle database session for a directly embedded engine. Do not schedule `dry_run: false` as a preview.

**Compiled dream receipts.** `transaction` is `rolled_back` after a confirmed preview or
`committed` after a confirmed apply request, even when nothing was actionable. A successful
transaction does not itself imply a change. Read `outcome` and `summary.applied_total`:

| `outcome` | Meaning |
|---|---|
| `empty` | No ordinary rows in this scan's population. Not a count of versioned documents or epochs. |
| `no_eligible` | Rows were scanned but none survived the date, supersession and harmful-note filters. |
| `no_proposals` | Eligible rows existed but the planner proposed nothing. |
| `incomplete` | No proposals in the inspected prefix; more rows exist. |
| `preview` | Proposals returned without application. Inspect `summary.blocked` and individual reasons. |
| `blocked` | Apply requested, but policy blocked all proposals. No effects applied. |
| `applied` | At least one proposal had effects and the transaction committed. Other proposals may be blocked. |

The compiled scan excludes a note before the scan limit if its document or any
chunk fails the [active evidence rule](recall-stages.md#the-active-evidence-rule). A proposal
concerns the whole note, not just the chunk chosen for similarity. `notes_scanned`
is therefore not a count of all historical rows.

Always inspect `scan_complete`, including on `preview`, `blocked` and `applied`. The engine fetches
one extra row in the ordered snapshot to detect further work. Only the first `scan_limit` rows
enter planning. `notes_scanned` counts that prefix before filtering; `notes_eligible` counts its
planner inputs, not proposals. `scan_complete` refers to this statement's ordinary-note population,
not every memory type, future writes or cumulative progress. **No cursor is advanced.** Retrying
with the same limit can revisit the same prefix. A partial scan is not authority for another pass.

Missing authority returns `denied` (403). `rollback_unconfirmed` or `commit_unconfirmed` (500)
withholds the report. A lost commit acknowledgment is not proof of rollback; inspect the ledger
before considering any separately authorized recovery. Other validation, storage or provider
errors can also precede publication. No error is a successful zero-change receipt.

**Compiled engine: apply is denied by default.** `dry_run: false` or CLI `--apply` is intent,
not permission. The engine host supplies `PROSPECTA_DREAM_GRANTS`, a JSON array of exact
operations. These are example tuples for synthetic banks, not a production recommendation:

```json
[["trial","merge"],["trial","retire"],["inbox","promote_from_staging","target"]]
```

- Missing, empty or malformed settings grant nothing. One bad entry invalidates the list.
  No wildcard. Even an empty apply needs a grant for the resolved source. A resolved
  promotion destination (including a profile default) requires the exact source/destination
  grant before the engine reads the target profile.
- Before writing or embedding, the engine checks **all** actions that would be applied.
  A missing grant refuses the entire operation (HTTP 403, CLI exit 3), not a partial apply.
  Merge covers canonical annotation and superseding duplicates. Promotion covers creating
  the target and superseding its origin. Neither permits unrelated retirement. Grants never
  override a policy block. Previews need no grants.
- This is a process-wide ceiling, not per-user authorization, one-time approval or a database
  access control. Anyone able to issue requests to a granted service shares that ceiling.
  Leave shared services ungranted. HTTP request fields and client environment cannot raise
  server grants. For `--local`, the operator controls both the process and database access.
  Changing the service setting requires restarting it. Do not deploy over existing apply
  callers without reviewing compatibility and obtaining separate approval.

Even when `dry_run` is `false`, auto-retirement is gated by
`effective_profile_config(profile, profile_config)['auto_retire']`, so `lived_experience` banks
never auto-retire. When `effective_profile_config(profile, profile_config)['window']` is set (a
positive integer number of days), the planner restricts clustering, retirement, and
staging promotion to notes dated within `[as_of - window, as_of]` (notes without a date or outside
the window are skipped). `as_of_date` (optional ISO `YYYY-MM-DD` string) pins `as_of`
for deterministic window and `retention_days` decisions. The compiled engine defaults to
its UTC date. Invalid strings return `400` on `POST /dream`.
`promote_used_min` (integer `>= 1`, default `1`) sets the minimum `used` count required to propose
`promote_from_staging` for unverified staging notes (`400` otherwise). By default
`include_superseded` is `false` and `include_harmful` is `true`; `limit` accepts `1..5000` (default
`500`).

The legacy Python database executor is retired. For a preview, send `bank` and
`dry_run:true` to `POST /dream` or run `prospecta-cli --bank ID dream --local --json`.
Both use `dream.run`. The remaining Python comparison helpers operate on supplied
snapshots only; they cannot authorize or execute changes.

### Reconcile

`POST /reconcile` takes references and makes Prospecta match the views for each:
present and changed -> indexed; same revision -> left alone (`unchanged`);
row absent or `deleted_at` set -> its derived items are retired (`removed`;
`absent` when no binding currently exists). Counts are per reference, including repeats.
The engine checks each worker's success marker, kind, record ID and canonical receipt shape.
An unknown status, malformed reference, failed read or unconfirmed worker is listed under
`unreadable` in input order and never counted as absent. A lost reply does not prove rollback;
retry against the current view. Successful siblings commit independently.

For `/reconcile` and whole-kind `/index`, `outcome` is `complete` for a nonempty batch with
no failures, `partial` for mixed results, `unavailable` when every slot is unreadable, and
`empty` for an empty enumeration. These outcomes use HTTP 200. A mismatched number of worker
receipts returns HTTP 503 without a tally. Single-record `status` and fields are unchanged.

References are processed on a bounded pool of worker threads that borrow from the
service's shared connection pool. Chunking, embedding and writes run in the worker;
there is no question generation. The size is `PROSPECTA_INDEX_CONCURRENCY`
(default 8, and never more than the connection pool's size); a request may lower or raise it with `"concurrency"` (1..32, else
400). Extra references wait in a queue; none is refused. Results are the same as
a sequential run (same counts, same `unreadable` list in request order, same
derived items). One record is only ever indexed by one worker at a time (a
per-record advisory lock), so overlapping requests for the same records never
duplicate derived items; the later one finds the record `unchanged`. `/index`
with `reindex` uses the same pool.

A reference is `{kind, record_id}` (one record) or `{kind, project, title}`
(document scope): every live row of that kind, project and title is one
document. Its text is the rows' texts joined in (`created_date`, `record_id`)
order, and its revision is a hash of the rows' (`record_id`, `revision`) pairs,
so adding, removing or changing any piece re-derives the whole document and
the new set of pieces replaces the stored set. Deleted rows do not count as
pieces; when none is left the document is retired. It is kept under the record id
`doc:` + JSON `[project, title]`, which is what `/lookup` and `/coverage` show.
Rows of one document must share an `audience_key`; if they differ the reference
is `unreadable` and nothing changes. Document scope reads `person` only when all
rows agree, and `created_date` is the earliest. `/coverage` checks known document anchors against the current
ordered piece revisions. Individual host rows are still separate references. The canonical
`doc:[…]` identifier form is reserved for grouped documents.

Environment: `DATABASE_URL`, `PROSPECTA_SCHEMA`, `PROSPECTA_SOURCE_SCHEMA`,
`PROSPECTA_SOURCE_VIEWS`, `PROSPECTA_BANK` (default `prospecta`),
`PROSPECTA_EMBEDDING_DIM`, `PROSPECTA_SERVICE_HOST` (default 127.0.0.1),
`PROSPECTA_SERVICE_PORT` (8080), `PROSPECTA_SERVICE_TOKEN` (bearer token;
required to listen on a non-loopback address), and the usual embedder/LLM
variables. Only chunk items are written (no model call at index time). The host decides when to call `/index` (for example after a
change) and can use `/coverage` to find what to re-send.

```
docker build -t prospecta-service .
docker run -p 8080:8080 -e DATABASE_URL=... -e PROSPECTA_SCHEMA=prospecta \
  -e PROSPECTA_SOURCE_SCHEMA=host_views -e PROSPECTA_SERVICE_TOKEN=... prospecta-service
```

## Database connections

The service holds one bounded connection pool for the whole process. Every
request (and every indexing worker) borrows a connection for the length of its
work and returns it, on success or error; no thread keeps one. A request that
finds none free waits, up to `PROSPECTA_REQUEST_TIMEOUT` seconds (default 30),
then gets `503`.

| Variable | Default | Meaning |
|---|---|---|
| `PROSPECTA_DB_POOL_MAX` | 10 | most connections the process opens |
| `PROSPECTA_DB_POOL_IDLE_SECONDS` | 60 | an idle connection is closed after this |
| `PROSPECTA_REQUEST_TIMEOUT` | 30 | seconds a request waits for a connection |

When 70 percent of the pool is in use the service logs one warning line naming
the pool size and the count in use, at most once a minute.
