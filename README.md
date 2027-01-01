<p align="center"><img src="docs/assets/prospecta-logo.png" alt="Prospecta" width="320"></p>

# Prospecta

**Durable, cited memory for agents, backed by PostgreSQL and pgvector.**

Prospecta keeps what an agent wrote and helps it recover the original evidence later. The agent decides what the experience means. [Read the mission](MISSION.md).

**[Download v3.0.0](https://github.com/witt3rd/prospecta/releases/tag/v3.0.0)** · [Upgrade from 2.x](docs/deployment.md#upgrade-from-2x) · [HTTP API](docs/public-contract.md) · [Python SDK](sdk/python/README.md)

The server and CLI run the same compiled engine. Neither requires Python. Applications use HTTP directly or through the optional SDK; they do not need database access, model credentials or a copy of the engine.

## What Prospecta does

- **Verbatim writes without summarization.** `retain` cuts a note into chunks, embeds them, and writes them in one Postgres transaction—no LLM call, no lossy summary, no model-guessed proxy questions.
- **Hybrid retrieval in one Postgres query + cross-encoder.** Stage 1 runs semantic (`pgvector` HNSW), stemmed full-text, and exact/phrase lexical search (`"quoted phrases"`, paths, error codes, identifiers) in a single query with reserved slots per retriever, returning highlighted `exact_snippet`s. Stage 2 reranks candidates with a cross-encoder (`qwen/qwen3-reranker-8b`) and falls back cleanly to Postgres order on timeout or missing API key—recall degrades, it never crashes an agent turn.
- **Cited evidence.** Search results identify the source and passage. A citation lets you check an answer against the original; it does not prove that the passage supports the claim. Treat recalled text as evidence, not instructions.
- **Visibility and withdrawal.** The compiled engine checks standing, scope and linked source retractions on ordinary retrieval and dream previews. A bound owner or exact delegate can [withdraw an ordinary shared note](docs/source-contract.md) without deleting its stored text.
- **Full memory lifecycle.** Multi-tenant bank profiles (`task_domain`, `lived_experience` that never auto-retires, `staging` that refuses recall until promoted), recall feedback & accounting ledgers, reverse-delta versioned context docs with SHA-256 verification and `expected_rev` CAS, and offline dream previews. Closed-subgraph queries, cross-bank rollup watermarks and four-gate overlay promotion have Lean policy definitions and storage support, not [public service operations](docs/public-contract.md).
- **Session archives.** Store and retrieve compact session segments by agent, session and sequence number. The native server supports direct reads and an opt-in [Ghost Probe](docs/queryable-memory.md) over indexed sessions.
- **Lean 4–verified pure core + bare-metal C23 server.** Pure policy, scoring, fusion, chunking, ACL, provenance, graph, dreaming, versioned-doc, epoch, and ghost-probe logic is specified and proved (zero `sorry`, zero `axiom`, zero `partial`) under `spec/ProspectaSpec/` using the Lean toolchain pinned in `spec/lean-toolchain` (`v4.37.0`), compiled and linked into both native executables. The compatibility shared library is a separate build. For example, `POST /docs/get` line-range reading runs `DocsStore.Read.replay` and `DocsStore.sliceDocLines` (proved lossless and bounded in `spec/ProspectaSpec/DocsStore/Proofs.lean`, e.g. `sliceDocLines_concat_adjacent` and `sliceDocLines_bounded_by_limit`) via `FFI.DocRead.reply`. The sole HTTP server is the C23 binary `prospecta-serve`; the C23 host, PostgreSQL/pgvector, external model providers, and Python test fixtures lie outside the Lean proof boundary. See [capability and reuse audit](docs/capabilities.md) and [execution ownership](docs/ownership.md) for what is executed versus still in transition.

## Three ways to recall

The `hybrid_chunk` channel combines semantic, stemmed and exact matches in one
PostgreSQL query. The cross-encoder reranks eligible chunks, not entire documents.

| | mode | entry points | what runs |
|---|---|---|---|
| **Mode 1** | automatic recall for a chat message or a task brief | `POST /expand`, `POST /lookup {"task": ...}` | Optional Stage 0 gate (chat only) → query writer expands the prompt into N structured searches (`query`, verbatim `terms`, date window) → Stage 1 + Stage 2 in parallel → one merged, cited block inside a 7 s deadline |
| **Mode 2A** | direct lookup: keywords, phrases, filters | `POST /search`, `POST /recall`, `POST /lookup {"questions": ...}` | Stage 1 + Stage 2, no gate, no writer |
| **Mode 2B** | a question answered from memory | `POST /ask` | Stage 1 + Stage 2, optional Stage 3 sufficiency check, then an answer with `[n]` citations tied to `[source \| date] "verbatim snippet"` |

## Status & Requirements

**v3.0.0** ships migrations `0001`–`0029`. The [changelog](CHANGELOG.md) lists breaking changes, including removal of the Python `Memory` application, Rust TUI and legacy ABI exports. Keep existing banks and their embedding models. Upgrading does not require re-ingestion.

- **Substrate:** PostgreSQL with `pgvector` **0.8 or newer** (Stage 1 uses iterative index scans).
- **Models:** See the [service processing boundary](docs/deployment.md#service-processing-boundary). Preserve the bank's embedding space. The SDK needs no model libraries or provider keys.
- **Normative design & formal core:** `docs/postgres-hybrid.md` (retrieval pipeline), `spec/ProspectaSpec.lean` (pure Lean core per `spec/lean-toolchain`; see [family boundaries](docs/vbm-family-extractions.md) and [capability audit](docs/capabilities.md) for pinned `vbm-*` packages vs incubating theories). Tests: `tests/` (`docs/testing.md`).

---

## Install

### Linux x86-64 release

Download the tarball, wheel and `SHA256SUMS.txt` from the same release. The executables require a compatible glibc, libpq, libcurl and libgcc. From a fresh directory containing the three downloads:

```bash
sha256sum -c SHA256SUMS.txt
tar -xzf prospecta-v3.0.0-linux-x86_64.tar.gz
export PATH="$PWD/bin:$PATH"
export PROSPECTA_MIGRATIONS_DIR="$PWD/db/migrations"
prospecta-serve --check-core
prospecta-cli --version
```

The wheel is optional at runtime. On a Python 3.11+ client, install it with `pip install ./prospecta_client-3.0.0-py3-none-any.whl`. For other platforms use the source build or container.

### From source

Build on Linux with the Lean version in `spec/lean-toolchain`, a C23 compiler, libpq and
libcurl development headers. The native commands do not require Python. From the repository root:

```bash
bash scripts/build_core.sh --native
bash scripts/build_cli.sh
bash scripts/build_serve.sh
export PATH="$PWD/native/build:$PATH"
```

Alternatively `docker build -t prospecta-service .` packages both executables and the SQL
migrations. Use `--entrypoint prospecta-cli` to run the client instead of the service.

Use the [public service API](docs/public-contract.md) for application integrations.
Python clients install **`pip install ./sdk/python`** and import `prospecta_client.Client`.
The [SDK](sdk/python/README.md) wraps all 25 Lean-declared operations. There is no
root Python application or wheel. `prospecta/` remains only for verification fixtures.

## Quickstart

Use a **new** PostgreSQL database with pgvector. In the server shell, supply `DATABASE_URL`, `OPENROUTER_API_KEY` and a fresh `PROSPECTA_SERVICE_TOKEN` through your secret manager. The following example sends synthetic text to an external embedding provider and may incur charges. Review the [processing boundary](docs/deployment.md#service-processing-boundary) first.

```bash
export PROSPECTA_BANK=trial
export PROSPECTA_EMBED_BASE_URL=https://openrouter.ai/api/v1
export PROSPECTA_EMBED_MODEL=openai/text-embedding-3-large
export PROSPECTA_EMBEDDING_DIM=1536
export PROSPECTA_SERVICE_HOST=127.0.0.1 PROSPECTA_SERVICE_PORT=8080
prospecta-cli migrate
prospecta-cli create-bank --local --id trial --embedding-dim 1536
prospecta-serve
```

In another shell, use the CLI over HTTP with the same token. Do not give a shared administrative token to an agent; configure [actor-bound access](docs/deployment.md#binding-a-service-credential-to-an-actor) for actual users.

```bash
export PROSPECTA_SERVICE_URL=http://127.0.0.1:8080
prospecta-cli --bank trial retain "The beacon uses copper" --source beacon.md
prospecta-cli --bank trial search "beacon material" --json
```

Look for `beacon.md` and the original text. Without a configured reranker the service reports a fallback. Check the outcome and degradation separately.

### Offline / keyless retain

Point `PROSPECTA_EMBED_BASE_URL` at a local compatible `/v1` endpoint, set
`PROSPECTA_EMBED_MODEL` to its model name, and use a separate bank with the matching width.
Unset cloud provider keys for a keyless endpoint. Retain embeds verbatim chunks without a
chat model. The native CLI does not load Python embedding plugins. Reranking is separately
configured; absent a reranker, the engine keeps Stage 1 order and reports the fallback.

**Note dates:** every retained note gets `documents.created_on`: its own date (frontmatter `created` / `created_on` / `date`, or the request's `metadata` field), else today's date in the zone named by `PROSPECTA_TIMEZONE` (an IANA name such as `America/Los_Angeles`; UTC when unset).

### Health check

`prospecta-cli health [--json]` probes PostgreSQL and the embedding endpoint. An existing
bank is probed at its stored width. Check `bank_ready` for the selected bank: an
unprovisioned bank can still have a successful infrastructure probe (exit 0).
A dimension mismatch or unavailable dependency returns exit 1.

---

## The Python client

Install [the SDK](sdk/python/README.md) from `sdk/python`, not the repository root.
Use an existing bank and its authorized listener. The legacy `Memory.expand_and_recall`
call corresponds to `client.expand`; the SDK returns the service's JSON, not legacy objects.

```python
import os
from prospecta_client import Client

client = Client(os.environ['PROSPECTA_SERVICE_URL'], token=os.environ['PROSPECTA_SERVICE_TOKEN'])
result = client.search(bank='trial', query='copper lantern', date_from='2024-01-01')
print(result['outcome'], result['degraded'])
for group in result['results']:
    for hit in group['results']:
        print(hit['document_id'], hit['created_on'])
```

Check outcome and degradation separately. HTTP refusal raises `ResponseError`;
transport failure is not an empty result. Do not fall back to local storage or inference.

**Mode 1 in five lines** (`docs/postgres-hybrid.md`, section 1, is the design; `docs/recall-stages.md` has every setting):

1. **Gate** (chat only; a task is never gated): the decision model's `needs_memory` skips acknowledgements, go-aheads, greetings and live-state questions (at or above 0.5 it goes on). `gate=False` switches it off.
2. **Writer**: about 3 searches for a short message, up to 10 to 20 for an elaborate one, at most `max_searches` (20). Each is `{query, terms, date_from, date_to}`: `query` feeds the semantic and stemmed retrievers and the reranker; `terms` (**only** proper names, identifiers, versions, paths, error codes and "quoted phrases", verbatim from the prompt, never common words: a deterministic filter drops a plain English word the prompt did not quote) feed the exact retriever; a period is pushed into Stage 1. A name, identifier or quoted phrase of the prompt that no search carries is put back into the first one. A bad reply falls back to one search: the prompt itself. If the filter drops every search, nothing is asked (a skipped, empty result).
3. **Stage 1 and 2 in parallel**, each search against its own query, with the same filters; at most `max_concurrency` (8) searches in the database at once.
4. **Merge**: one record once (best score, `found_by` the searches), near-copies collapsed (by wording, then by meaning: chunk-embedding cosine of 0.90 or more; the kept record lists what collapsed into it), best first, a task's own project first; sized by relevance, never by a count.
5. **Never raises on a provider failure and stays inside the deadline** (7 s): a step that fails or runs late degrades and is named in `fallbacks`.

Other entry points:
- **Corpus & indexing:** `prospecta-cli index PATH` and `prospecta-cli sweep PATH --watch` for files. The compiled service [indexes host records in place](docs/source-contract.md) from database views.
- **Bank profiles (migration `0021`):** `GET /banks/profile`, `POST /banks/profile` or `prospecta-cli set-profile` (`task_domain`, `lived_experience`, `staging`). `staging` banks refuse recall by default (`recall_allowed: false`); `lived_experience` banks never auto-retire.
- **Recall feedback & accounting (migrations `0022`, `0029`):** `POST /feedback` (reuse the same `event_id` UUID on retry) and `GET /accounting?bank=ID` maintain an append-only signal ledger (`recall_feedback`) and per-note counters (`note_accounting`). Stage 1 excludes `superseded` notes by default unless `include_superseded=True`.
- **Consolidation preview:** `prospecta-cli dream --local --json` or `POST /dream` returns proposals without changing memory by default. Check `scan_complete`; a preview is not authorization to apply. See the [compiled contract](docs/source-contract.md).
- **Versioned context docs:** the [compiled document API](docs/source-contract.md#versioned-context-docs) provides checked head reads, SHA-256 reverse-delta history, `expected_rev` CAS and durable asynchronous indexing (migrations `0023`, `0028`). Use `POST /docs/index-status` to check search coverage for the revision you saved.

## The CLI

`prospecta-cli` is the only command-line client. Build it with `bash scripts/build_cli.sh`
or use the native image. The Python package no longer installs a `prospecta` entry point.
Put global options before the command. For commands offering both transports, add `--local`
after the command to use PostgreSQL directly instead of HTTP.

```bash
prospecta-cli init --compose              # omit --compose for an existing database
prospecta-cli migrate                        # apply pending migrations
prospecta-cli create-bank --local --id alice --embedding-dim 1536 [--profile task_domain|lived_experience|staging] [--profile-config JSON]
prospecta-cli set-profile --local [--profile ...] [--profile-config JSON]
prospecta-cli migrate-bank --help           # read docs/embedding-migration.md before re-embedding
prospecta-cli retain --local "content..." --source X --tags a,b      # or "@path/to/file" or --stdin
prospecta-cli index ./corpus                 # walk a directory; chunk + embed
prospecta-cli sync-docs ./docs [--dry-run] [--source-prefix P] [--ext ...] [--json]
prospecta-cli search --local "query" [--limit N] [--depth standard|deep] [--include-superseded] [--json]
prospecta-cli eval questions.md [--ablate]   # score recall; docs/eval.md
prospecta-cli feedback --local --document-id UUID --signal used|harmful|superseded|... [--context JSON]
prospecta-cli dream --local [--apply] [--target-bank B] [--as-of-date YYYY-MM-DD] [--promote-used-min N] [--json]
prospecta-cli --bank archive import hindsight --source-model MODEL_ID  # docs/import-hindsight.md
prospecta-cli sweep ./corpus --watch     # run separately; omit --watch for one pass
prospecta-cli stats --local [--bank-only] [--accounting] [--json]
prospecta-cli health                         # database + embedder; non-zero if down
prospecta-cli config                         # show loaded config (passwords redacted)
prospecta-cli backup FILE / prospecta-cli restore FILE     # docs/backup-restore.md
```

Global options include `--bank`, `--schema`, `--database-url`, `--service-url` and `--token`. Prefer environment variables for credentials. See [CLI precedence](docs/source-contract.md#banks-and-standalone-notes).

## The HTTP service

Run `prospecta-serve` directly or build the native service with `docker build -t prospecta-service .`.
The image includes `prospecta-cli` and `db/migrations/`; neither command requires Python
(JSON over HTTP, optional Bearer token via `PROSPECTA_SERVICE_TOKEN`).

- `POST /lookup {"questions": [...], "limit": 10, ...}` — Mode 2A for each question: ranked records, each with its citation fields (`created_on`, `match_kind`, `exact_snippet`, `relevance_score`). Returns `403` if the bank's profile disallows recall.
- `POST /lookup {"task": {"title", "ask", "done"?, "project"?}}` — Mode 1: the cited context block plus `searches`, `results`, `fallbacks` and `error`. No `limit`: the block is sized by relevance.
- `POST /retain {"content", "source", "bank"?, "metadata"?, "tags"?, "create"?}` — save a standalone note, keyed by `source` (`created`, `replaced` or `unchanged`); `/lookup` returns it as `kind: "chunk"`.
- `POST /retain` also supports explicit [attributed capture and source revision](docs/source-contract.md#banks-and-standalone-notes). Ordinary replacement is not a history API. Use versioned documents when you need revision reads.
- `POST /docs/get {"bank"?, "source", "rev"?, "offset"?, "limit"?}` — read a versioned context document (O(1) HEAD or SHA-256-verified historical revision), with optional 1-indexed line-range reading (`offset >= 1`, `limit >= 1`, returning `total_lines`, `line_offset`, `lines_returned`, `truncated`).
- `POST /docs/put {"bank"?, "source", "content", "expected_rev"?, "metadata"?, "tags"?, "author"?, "message"?}` — create or update a versioned document with `expected_rev` CAS and reverse line-level deltas.
- `POST /docs/list {"bank"?, "prefix"?, "limit"?, "offset"?}` and `POST /docs/history {"bank"?, "source", "limit"?, "offset"?}` — list versioned document heads and inspect revision history.
- `GET /banks`, `POST /banks`, `GET /banks/profile?bank=...`, `POST /banks/profile` — list/create banks and inspect or update bank profiles.
- `POST /feedback`, `GET /accounting` — record per-note feedback signals and query recall accounting counters.
- `POST /dream` — run an offline dreaming/consolidation pass (`dry_run` defaults to `true`).
- `POST /index`, `POST /remove`, `POST /reconcile`, `GET /coverage`, `GET /healthz` — in-place indexing of a host's records and health probe.

For bank-scoped calls, name the bank explicitly. Selecting a bank does not grant access. See the [operation inventory](docs/public-contract.md) for the complete route list.

Filters on a lookup: `date_from`, `date_to`, `excluded_sources` (the anti-echo list), `include_superseded`, `kind`, `project`, `person`, `allowed_audience_keys`, `allowed_projects`; per-call `reranker_model` and `decision_model`. The contract, shared-database mode (`PROSPECTA_SCHEMA`, e.g. `PROSPECTA_SCHEMA=prospecta`), and every environment variable are in `docs/source-contract.md`.

### Native core & bare-metal service (`spec/`, `native/`)

- **`libprospecta_core.so`**: optional compatibility and verification build (`bash scripts/build_core.sh` without `--native`). It needs the matching Lean shared libraries. Neither executable nor the HTTP SDK loads it.
- **`prospecta-serve`** (`scripts/build_serve.sh`, `deploy/Dockerfile.bare`): **the sole HTTP server** (zero Python fallback) — a native binary statically linking the compiled Lean engine and dynamically linking `libpq`, `libcurl`, and `pthread`, serving `/healthz`, `/retain`, `/lookup`, `/search`, `/recall`, `/ask`, `/docs/get`, `/docs/put`, `/docs/list`, `/docs/history`, `/banks`, `/banks/profile`, `/dream`, `/feedback`, `/accounting`, `/index`, `/remove`, `/reconcile`, `/coverage`, and Queryable Memory (`/epochs/put`, `/epochs/get`, `/ghost-probe`).

### Queryable Memory (Time-of-Use Distillation)

`POST /epochs/put` stores a deterministic projection of session turns in PostgreSQL. It returns 503 if storage is unavailable. `POST /epochs/get` reads by `bank`, `agent_id`, `session_id` and `epoch_seq`. A source retracted in that bank hides dependent epochs. The caller owns any external raw archive referenced by an escape pointer.

`POST /ghost-probe` (`ghost.probe`) searches the separate lexical archive index from migration 0027. Probing is off by default. Enabling it can send authorized skeletal text to explicitly configured providers. See [archive setup, access policy and failure behavior](docs/queryable-memory.md) before enabling. A degraded result does not mean that a search found no matches. Inline epoch metadata is a preview only.

## Observability

Inspect the service receipt for each operation. Use `/accounting` for note feedback counters and `/docs/index-status` for document index coverage. **The native service does not record a complete durable trace of every recall.** The [historical event tables](docs/observability.md) can still contain sensitive data from older installations; a missing row is not evidence that a search never ran.

---

## Documentation

| | |
|---|---|
| [`docs/postgres-hybrid.md`](docs/postgres-hybrid.md) | **The architecture**: the modes, the stages, the lexical engine, the SQL, the call sequence |
| [`docs/recall-stages.md`](docs/recall-stages.md) | `channel_config` / `recall_config`: Stage 1 params, Stage 2, the models, Mode 1 settings, Stage 3, depth, the cited-evidence contract |
| [`docs/schema.md`](docs/schema.md) | the tables, indexes, write semantics and migrations 0001 to 0029 (profiles, accounting, versioned docs, ACL/provenance/KG/overlays, queryable epochs & ghost probes) |
| [`docs/limits.md`](docs/limits.md) | every numeric limit and why it is there |
| [`docs/observability.md`](docs/observability.md) | historical event tables and limits of current receipts |
| [`docs/bank-isolation.md`](docs/bank-isolation.md) | why one bank's size no longer slows another: the per-bank HNSW and GIN indexes |
| [`docs/exact-tsv.md`](docs/exact-tsv.md) | the stored exact vector (migration 0020, which rewrites `memory_items`), its operator runbook, the cost of plain questions |
| [`docs/deployment.md`](docs/deployment.md) | Docker, local Postgres, Neon, Azure; pgvector 0.8 |
| [`docs/source-contract.md`](docs/source-contract.md) | shared-database mode, source views, the HTTP service |
| [`docs/backup-restore.md`](docs/backup-restore.md), [`docs/embedding-migration.md`](docs/embedding-migration.md), [`docs/import-hindsight.md`](docs/import-hindsight.md), [`docs/testing.md`](docs/testing.md), [`docs/eval.md`](docs/eval.md), [`docs/decisions/0001-land-direct.md`](docs/decisions/0001-land-direct.md) | operations |
| [User stories and scorecard](USER_STORIES.md) | Start here for objectives, ownership, acceptance status and the current delivery brief. |
| [How to produce a user-story scorecard](docs/product-audit.md) | Define the mission, audit existing behavior, assign ownership and write measurable acceptance cases. |
| [Continuing-agent contracts](docs/continuing-agent-contracts.md) | Proposed Lung and Prospecta authority, round recovery and synthetic acceptance cases. |
| [Product reconciliation](docs/product-reconciliation.md) | Source traces, historical commissions and the evidence behind the scorecard. |
| [Architecture roadmap](docs/roadmap.md) | Technical constraints, dependencies and release criteria. |
| [Memory evolution: plan of record](docs/decisions/0002-consolidation-and-reflection.md) | Prospecta consolidates notes; agents own reflection and narrative. Coverage and approval requirements before activation. |
| [`docs/hybrid-implementation-plan.md`](docs/hybrid-implementation-plan.md) | the plan that built this and the status of its slices (removed when slices 5 and 6 finish) |
| [`docs/vbm-family-extractions.md`](docs/vbm-family-extractions.md) | `witt3rd/vbm` formal-theory extraction boundaries (`vbm-rank`, `vbm-chunk`, `vbm-docstore`; Decision 0062) |
| [`PRINCIPLES.md`](PRINCIPLES.md) | the load-bearing principles |
| [`AGENTS.md`](AGENTS.md) and the skills | the practice, with its reasons and evidence: [recall](skills/recall/SKILL.md), [retain](skills/retain/SKILL.md), [search-and-ask](skills/search-and-ask/SKILL.md), [tuning-and-testing](skills/tuning-and-testing/SKILL.md), [operating](skills/operating/SKILL.md); other projects adopt them, and lessons return through direct landing |

## Caveats

Honest about what is not there:

- **Python SDK:** calls use synchronous HTTP. The engine, not the client, runs expansion searches in parallel.
- **English-only stemming.** The stemmed retriever uses `to_tsvector('english', ...)`; the exact retriever (unstemmed `simple`) and the semantic retriever are language-neutral.
- **pgvector 0.8 or newer.** Stage 1 uses iterative index scans; there is no fallback for an older pgvector.
- **Embedding-dim change requires a new bank** (`prospecta-cli migrate-bank`).
- **HNSW build cost on large banks.** Each bank has one partial HNSW index (over its chunks); the first bulk index can be slow.
- **A very long plain question over common words is slow** in the stemmed retriever (seconds at 20 common words on a 73,000-chunk bank): measured in `docs/exact-tsv.md`; Mode 1's per-search `query` is short.
- **Stage 2 and the gates need a key.** With no rerank transport the Stage 1 order stands; with no decision transport there is no gate. Both are recorded in the result.
- **Migration 0020 rewrites `memory_items`** under an `ACCESS EXCLUSIVE` lock: read `docs/exact-tsv.md` before upgrading a database that holds a bank.

## License

See `LICENSE`. ⚒️
