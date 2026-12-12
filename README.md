<p align="center"><img src="docs/assets/prospecta-logo.png" alt="Prospecta" width="320"></p>

# Prospecta

**Formally verified, Postgres-backed long-term memory for AI agents.**

Most agent memory systems ask an LLM to summarize or extract facts on every write (slow, lossy, and prone to drift) and retrieve with vector search alone (which loses exact identifiers, error codes, and provenance). Prospecta takes the opposite approach: **store notes verbatim with no LLM on the write path, retrieve with native Postgres hybrid search plus cross-encoder reranking, return only cited evidence, and prove the security and policy invariants in Lean 4.**

## What Prospecta does

- **Verbatim, model-free writes.** `retain` cuts a note into chunks, embeds them, and writes them in one Postgres transaction—no LLM call, no lossy summary, no model-guessed proxy questions.
- **Hybrid retrieval in one Postgres query + cross-encoder.** Stage 1 runs semantic (`pgvector` HNSW), stemmed full-text, and exact/phrase lexical search (`"quoted phrases"`, paths, error codes, identifiers) in a single query with reserved slots per retriever, returning highlighted `exact_snippet`s. Stage 2 reranks candidates with a cross-encoder (`qwen/qwen3-reranker-8b`) and falls back cleanly to Postgres order on timeout or missing API key—recall degrades, it never crashes an agent turn.
- **Cited evidence, never unattributed prose.** Every recalled hit and synthesized answer carries its `source`, `created_on`, `match_kind`, `relevance_score`, and a verbatim highlighted snippet, formatted as quoted material rather than instructions.
- **Unified ACLs, provenance, and closed-subgraph KG.** Every document, chunk, entity, and link carries a visibility scope (`confined`, `scoped`, `shared`) checked by one proven gate across recall, dreaming, overlay promotion, graph queries, and ghost probing. Derived items carry provenance chains and monotone standing (`active` / `disputed` / `retracted`): soft-retracting a source hides every derived item that depends on it, and graph views return closed subgraphs with no dangling edges or scope escalation.
- **Full memory lifecycle.** Multi-tenant bank profiles (`task_domain`, `lived_experience` that never auto-retires, `staging` that refuses recall until promoted), recall feedback & accounting ledgers, reverse-delta versioned context docs with SHA-256 verification and `expected_rev` CAS, offline dreaming (duplicate clustering + watermarked rollups with strict scope meet), and 4-gate copy-on-write overlay promotion (`sanitized`, `floorPreserved`, `evalCertified`, `grantRecorded`).
- **Queryable Memory for agent sessions.** Deterministic skeletal epochs archive session transcripts without LLM calls—stripping inherited compaction summaries to stop rumor echoes while preserving lossless byte-range escape pointers back to the raw wire archive—and ACL/provenance-gated Ghost Probing queries archived sessions on demand with sentinel-augmented MCQs (`UNMENTIONED`, `NEEDS_ANALYSIS`) and exact-rational escalation thresholds.
- **Lean 4.36 verified core + bare-metal C23 server.** All pure policy, scoring, fusion, chunking, ACL, provenance, graph, dreaming, versioned-doc, epoch, and ghost-probe logic is specified and proved (zero `sorry`, zero `axiom`) in Lean 4.36 (`spec/ProspectaSpec/`), compiled into `libprospecta_core.so`. The sole HTTP server is the zero-Python C23 binary `prospecta-serve`; a Python library/CLI calls the same verified core via FFI, and `tui/` provides a Rust + Ratatui terminal UI over Postgres's durable event tables.

## Three ways to recall

| | mode | entry points | what runs |
|---|---|---|---|
| **Mode 1** | automatic recall for a chat message or a task brief | `Memory.expand_and_recall`, `Memory.recall_for_task`, `POST /lookup {"task": ...}` | Optional Stage 0 gate (chat only) → query writer expands the prompt into N structured searches (`query`, verbatim `terms`, date window) → Stage 1 + Stage 2 in parallel → one merged, cited block inside a 7 s deadline |
| **Mode 2A** | direct lookup: keywords, phrases, filters | `Memory.search`, `Memory.recall`, `prospecta search`, `POST /lookup {"questions": ...}` | Stage 1 + Stage 2, no gate, no writer |
| **Mode 2B** | a question answered from memory | `Memory.ask` | Stage 1 + Stage 2, optional Stage 3 sufficiency check, then an answer with `[n]` citations tied to `[source \| date] "verbatim snippet"` |

## Status & Requirements

**v1.5.0** (migrations `0001`–`0026`). Release notes: `CHANGELOG.md` and [GitHub Releases](https://github.com/witt3rd/prospecta/releases) (prebuilt `linux-x86_64` tarballs with `prospecta-serve`, `prospecta-check`, and `libprospecta_core.so`). A freshly created bank runs the full hybrid + cross-encoder pipeline out of the box with no configuration.

- **Substrate:** PostgreSQL with `pgvector` **0.8 or newer** (Stage 1 uses iterative index scans).
- **Models:** Embedder and `llm` are injected callables (no provider SDK in core). Stage 2 reranking (`qwen/qwen3-reranker-8b`, 4 s timeout, 1 retry on 503/429), Stage 0/3 gating (`typesafe/jev-1.14`), and Mode 1 query expansion (`openrouter/deepseek/deepseek-v4.1-flash-1017`, override `PROSPECTA_QUERY_WRITER_MODEL`) use OpenRouter when `OPENROUTER_API_KEY` is set—without it, Stage 1 retrieval still works and records the fallback.
- **Normative design & formal core:** `docs/postgres-hybrid.md` (retrieval pipeline) and `spec/ProspectaSpec.lean` (Lean 4.36 verified core; general-purpose `vbm-rank`, `vbm-chunk`, `vbm-docstore` theories extracted to `witt3rd/vbm`). Tests: `tests/` (`docs/testing.md`).

---

## Install

```bash
pip install prospecta                       # the library and the CLI (this also installs litellm)

# Capable defaults via LiteLLM (any provider it supports)
pip install 'prospecta[defaults]'

# Or single-provider minimal-deps embedders
pip install 'prospecta[embedder]'                      # local sentence-transformers, no API key
                                                       # (embed-sentence-transformers is a backward-compatible alias)
pip install 'prospecta[embed-openai]'                  # direct OpenAI HTTP
pip install 'prospecta[embed-openai-compatible]'       # infinity-emb, vLLM, etc.
```

The library code imports no provider SDK; `prospecta.defaults` and `prospecta.embed.*` do (`PRINCIPLES.md`, P3, P17).

## Quickstart

Three commands from `pip install` to the first useful recall, once the environment is set (run from a checkout that has the bundled `docker-compose.yml`; `.env.example` has the two database variables):

```bash
export OPENAI_API_KEY="sk-..."
export POSTGRES_PASSWORD=changeme
export DATABASE_URL="postgresql://prospecta:changeme@localhost:5432/prospecta"
prospecta init                    # docker compose up + migrate + create the default bank
prospecta retain "Kelly was born March 4th 1990" --source kelly.md
prospecta search "Kelly birthday"
```

`prospecta init` is idempotent — re-runs detect already-up containers, already-applied migrations, and the already-created default bank. For a database you already have, `prospecta init --no-substrate` with its `DATABASE_URL`; when sharing a Postgres database, set `PROSPECTA_SCHEMA` (e.g. `PROSPECTA_SCHEMA=prospecta`) to scope Prospecta tables to their own schema. `docs/deployment.md` covers Docker, a local Postgres, Neon and Azure.

### Offline / keyless retain

The CLI embedder is selectable via `PROSPECTA_EMBEDDER`. `retain` makes no model call, so the write path needs **no API key** with local sentence-transformers embeddings:

```bash
pip install 'prospecta[embedder]'
prospecta create-bank --id local --embedding-dim 384   # all-MiniLM-L6-v2 is 384-dim
PROSPECTA_EMBEDDER=sentence-transformers \
PROSPECTA_BANK=local \
prospecta retain "Kelly was born March 4th 1990" --source kelly.md
```

`PROSPECTA_EMBEDDER` accepts `default`/`litellm` (the LiteLLM multi-provider default) or `sentence-transformers`/`st` (offline). `PROSPECTA_EMBED_MODEL` selects the model id (sentence-transformers default `all-MiniLM-L6-v2`).

**One default embedder:** the LiteLLM default is `openai/text-embedding-3-large` cut to **1536** dimensions, also what `migrate-bank` writes and the width of new banks. The CLI reads the bank's `embedding_dim` and embeds queries at that width (`PROSPECTA_EMBED_DIM` overrides); `prospecta health` prints `PROSPECTA DOWN` if the embedder's width differs from the bank's. A bank's `embedding_dim` is fixed at creation and must match the embedder's output dimensionality: a sentence-transformers bank is **not** interchangeable with an OpenAI (1536-dim) bank.

With `OPENROUTER_API_KEY` set the CLI also builds the Stage 2 rerank transport, the decision model (Jev, System One) and the accounted LLM that writes the `ask` answer. `PROSPECTA_JEV=off` opts out of Jev.

**Note dates:** every retained note gets `documents.created_on`: its own date (frontmatter `created` / `created_on` / `date`, or the `metadata=` kwarg), else today's date in the zone named by `PROSPECTA_TIMEZONE` (an IANA name such as `America/Los_Angeles`; UTC when unset).

### Health check

`prospecta health` probes the database (`DATABASE_URL`) and the configured embedder (including that `sentence_transformers` imports when selected). It prints one line and exits 0 with `PROSPECTA OK: ...` (naming the embedder probed), or exits 1 with `PROSPECTA DOWN: ...`.

---

## The library

```python
from prospecta import Memory
from prospecta.defaults import make_default_embedder, make_default_llm
from prospecta.stages import JevScore, openrouter_jev_transport, openrouter_rerank_transport

m = Memory(
    database_url="postgres://localhost:5432/prospecta",
    bank_id="default",
    embed=make_default_embedder(),                    # or your own: (list[str]) -> list[list[float]]
    llm=make_default_llm(),                           # or your own: (messages, *, json_mode, model=None) -> str
    jev=JevScore(openrouter_jev_transport()),         # Stage 0 gate and Stage 3 (optional)
    rerank_transport=openrouter_rerank_transport(),   # Stage 2 (optional)
)

m.create_bank("default", embedding_dim=1536)   # once (prospecta init does it); a new bank needs no more configuration

# Write: the note is cut into chunks and embedded; no model call
m.retain("Kelly was born March 4th 1990. Her birthday party in 2026 was epic.",
         source="kelly.md", tags=["family", "kelly"], metadata={"created_on": "2026-03-05"})

# Mode 2A: search. Phrases, OR, -exclude and identifiers work; the filters apply inside Stage 1
hits = m.search('"electric dreams" 0x80070005', date_from="2024-01-01", excluded_sources=["turn:41"])
hits[0].source, hits[0].created_on, hits[0].match_kind, hits[0].relevance_score, hits[0].exact_snippet

# Mode 2B: ask. Every statement carries [n]; optional Stage 3 widens the search once if the evidence falls short
res = m.ask("how are deletes handled?", sufficiency=True)
print(res.rendered)       # the answer, then   [n] [source | date] "verbatim supporting snippet"

# Mode 1: automatic recall, a chat message or a task brief
got = m.expand_and_recall("do you remember who I saw it with?", agent_last="You mentioned the Spring show.",
                          excluded_sources=["turn:41", "turn:42"], date_from="2024-01-01")
got = m.recall_for_task(title="Library tree view", ask="Build it", done="folders page in", project="atlas")
print(got.block)          # the searches that ran, "cite [n]", then the numbered items
got.searches, got.items, got.fallbacks, got.timings_ms, got.accounting    # what ran, what was found, what degraded, ms, tokens and cost
```

**Mode 1 in five lines** (`docs/postgres-hybrid.md`, section 1, is the design; `docs/recall-stages.md` has every setting):

1. **Gate** (chat only; a task is never gated): the decision model's `needs_memory` skips acknowledgements, go-aheads, greetings and live-state questions (at or above 0.5 it goes on). `decision=callable` injects your own; `gate=False` switches it off.
2. **Writer**: about 3 searches for a short message, up to 10 to 20 for an elaborate one, at most `max_searches` (20). Each is `{query, terms, date_from, date_to}`: `query` feeds the semantic and stemmed retrievers and the reranker; `terms` (**only** proper names, identifiers, versions, paths, error codes and "quoted phrases", verbatim from the prompt, never common words: a deterministic filter drops a plain English word the prompt did not quote) feed the exact retriever; a period is pushed into Stage 1. A name, identifier or quoted phrase of the prompt that no search carries is put back into the first one. A bad reply falls back to one search: the prompt itself. If the filter drops every search, nothing is asked (a skipped, empty result).
3. **Stage 1 and 2 in parallel**, each search against its own query, with the same filters; at most `max_concurrency` (8) searches in the database at once.
4. **Merge**: one record once (best score, `found_by` the searches), near-copies collapsed (by wording, then by meaning: chunk-embedding cosine of 0.90 or more; the kept record lists what collapsed into it), best first, a task's own project first; sized by relevance, never by a count.
5. **Never raises on a provider failure and stays inside the deadline** (7 s): a step that fails or runs late degrades and is named in `fallbacks`.

Mode 1 runs on every bank: it needs Stage 1's `hybrid_chunk`, which a bank with an empty `channel_config` runs with its defaults. (Only a config that disables it, `{"name": "hybrid_chunk", "enabled": false}`, makes `expand_and_recall` return an `error`.)

Other entry points:
- **Corpus & indexing:** `Memory.index_directory` (walks a corpus; frontmatter `created`, `person`, `source_kind` become the note's date, person and kind), `Memory.start_sweeper` (drift safety net), `Memory.set_channel_config` / `set_recall_config` (`docs/recall-stages.md`), `Memory.bank_stats`. The `SourceIndexer` indexes a host's records in place from database views (`docs/source-contract.md`).
- **Bank profiles (migration `0021`):** `Memory.bank_profile`, `Memory.set_profile_config` (`task_domain`, `lived_experience`, `staging`). `staging` banks refuse recall by default (`recall_allowed: false`); `lived_experience` banks never auto-retire.
- **Recall feedback & accounting (migration `0022`):** `Memory.record_feedback` and `Memory.recall_accounting` maintain an append-only signal ledger (`recall_feedback`) and per-note counters (`note_accounting`). Stage 1 excludes `superseded` notes by default unless `include_superseded=True`.
- **Offline dreaming:** `Memory.dream` (`prospecta/dream.py`) clusters near-duplicates via pgvector cosine and `exact_tsv` Jaccard similarity and emits `merge`, `retire` (gated by `auto_retire`), and `promote_from_staging` proposals (`dry_run=True` by default).
- **Versioned context docs (migration `0023`):** `Memory.doc_put`, `Memory.doc_get`, `Memory.doc_list`, `Memory.doc_history`, and `Memory.flush_docs_reindex` (`prospecta/docs_store.py`, O(1) HEAD reads, SHA-256 reverse-delta history, `expected_rev` CAS, and `PROSPECTA_DOCS_REINDEX_MODE=sync|async|none`).

## The CLI

```bash
prospecta init                           # docker compose up + migrate + create the default bank
prospecta migrate                        # apply pending migrations (0001–0026)
prospecta create-bank --id alice --embedding-dim 1536 [--profile task_domain|lived_experience|staging] [--profile-config JSON]
prospecta set-profile [--profile ...] [--profile-config JSON]
prospecta migrate-bank --source-bank alice   # re-embed alice into alice-v2: another embedder or dimension (docs/embedding-migration.md)
prospecta retain "content..." --source X --tags a,b      # or "@path/to/file"
prospecta index ./corpus                 # walk a directory; chunk + embed
prospecta sync-docs ./docs [--dry-run] [--source-prefix P] [--ext ...] [--json]
prospecta search "query" [--limit N] [--depth standard|deep] [--include-superseded] [--json]
prospecta eval questions.md [--ablate]   # score recall; docs/eval.md
prospecta feedback --document-id UUID --signal used|harmful|superseded|... [--context JSON]
prospecta dream [--apply] [--target-bank B] [--as-of-date YYYY-MM-DD] [--promote-used-min N] [--json]
prospecta import hindsight postgres://...   # docs/import-hindsight.md
prospecta sweep ./corpus --watch         # background sweeper for filesystem drift
prospecta stats [--bank-only] [--accounting] [--json]
prospecta health                         # database + embedder; non-zero if down
prospecta config                         # show loaded config (passwords redacted)
prospecta backup FILE / restore FILE     # docs/backup-restore.md
```

The global options are `--database-url` (else `DATABASE_URL`) and `--bank` (else `PROSPECTA_BANK`, default `prospecta`).

## The HTTP service

Bare-metal C23 `prospecta-serve` (`scripts/build_serve.sh`, `deploy/Dockerfile.bare`) is **the sole HTTP server** (zero Python fallback); `python -m prospecta.service` is a tiny exec shim that unconditionally `os.execv`s `prospecta-serve` (JSON over HTTP, optional Bearer token via `PROSPECTA_SERVICE_TOKEN`).

- `POST /lookup {"questions": [...], "limit": 10, ...}` — Mode 2A for each question: ranked records, each with its citation fields (`created_on`, `match_kind`, `exact_snippet`, `relevance_score`). Returns `403` if the bank's profile disallows recall.
- `POST /lookup {"task": {"title", "ask", "done"?, "project"?}}` — Mode 1: the cited context block plus `searches`, `results`, `fallbacks` and `error`. No `limit`: the block is sized by relevance.
- `POST /retain {"content", "source", "bank"?, "metadata"?, "tags"?, "create"?}` — save a standalone note, keyed by `source` (`created`, `replaced` or `unchanged`); `/lookup` returns it as `kind: "chunk"`.
- `POST /docs/get {"bank"?, "source", "rev"?, "offset"?, "limit"?}` — read a versioned context document (O(1) HEAD or SHA-256-verified historical revision), with optional 1-indexed line-range reading (`offset >= 1`, `limit >= 1`, returning `total_lines`, `line_offset`, `lines_returned`, `truncated`).
- `POST /docs/put {"bank"?, "source", "content", "expected_rev"?, "metadata"?, "tags"?, "author"?, "message"?}` — create or update a versioned document with `expected_rev` CAS and reverse line-level deltas.
- `POST /docs/list {"bank"?, "prefix"?, "limit"?, "offset"?}` and `POST /docs/history {"bank"?, "source", "limit"?, "offset"?}` — list versioned document heads and inspect revision history.
- `POST /lung-memory/1 {"op": ...}` — compatibility adapter for `lung-memory/1` (`recall`, `search`, `retain`, `record_feedback`, `accounting`, `doc_get`, `doc_put`, `doc_list`, `doc_history`, `delete_bank`). See `docs/source-contract.md`.
- `GET /banks`, `POST /banks`, `GET /banks/profile?bank=...`, `POST /banks/profile` — list/create banks and inspect or update bank profiles.
- `POST /feedback`, `GET /accounting` — record per-note feedback signals and query recall accounting counters.
- `POST /dream` — run an offline dreaming/consolidation pass (`dry_run` defaults to `true`).
- `POST /index`, `POST /remove`, `POST /reconcile`, `GET /coverage`, `GET /healthz` — in-place indexing of a host's records and health probe.

Every call may name its `bank` (`?bank=` on a GET); absent means `PROSPECTA_BANK`.

Filters on a lookup: `date_from`, `date_to`, `excluded_sources` (the anti-echo list), `include_superseded`, `kind`, `project`, `person`, `allowed_audience_keys`, `allowed_projects`; per-call `reranker_model` and `decision_model`. The contract, shared-database mode (`PROSPECTA_SCHEMA`, e.g. `PROSPECTA_SCHEMA=prospecta`), and every environment variable are in `docs/source-contract.md`.

### Native core & bare-metal service (`spec/`, `native/`)

- **`libprospecta_core.so`** (`scripts/build_core.sh`): compiles the Lean 4 `ProspectaSpec.FFI.*` modules (`spec/`) and C23 shim (`native/prospecta_core_shim.c`) into `native/build/libprospecta_core.so`, loaded by Python via `prospecta/_core_ffi.py`.
- **`prospecta-serve`** (`scripts/build_serve.sh`, `deploy/Dockerfile.bare`): **the sole HTTP server** (zero Python fallback) — a bare-metal C23 binary linking `libprospecta_core.so`, `libpq`, `libcurl`, and `pthread`, serving `/healthz`, `/retain`, `/lookup`, `/search`, `/recall`, `/ask`, `/docs/get`, `/docs/put`, `/docs/list`, `/docs/history`, `/banks`, `/banks/profile`, `/dream`, `/feedback`, `/accounting`, `/index`, `/remove`, `/reconcile`, `/coverage`, `/lung-memory/1`, and Queryable Memory (`/epoch/put`, `/epoch/get`, `/ghost-probe`). `python -m prospecta.service` unconditionally execs `prospecta-serve` and fails loudly if missing.

### Queryable Memory (Time-of-Use Distillation)

Instead of lossy upfront summarization, Prospecta stores deterministic **Skeletal Epochs** (`POST /epoch/put`, `GET /epoch/get`) — compact indexed turns with a lossless `EscapePointer` referencing raw wire archives outside Postgres.
At recall time, **Ghost Probe** (`POST /ghost-probe`) runs targeted queries over visible epochs with hard Lean 4 + SQL ACL and provenance non-leak enforcement so unauthorized or retracted sources never enter the prompt.
**Approach C (Single-Pass Grammar-Gated Hybrid Escalation)** answers structured probes in one grammar-constrained pass and escalates only on uncertainty, while **Approach A (Unstructured Funnel)** provides a free-form fallback when grammar-gated decoding is unavailable.
An opt-in per-bank **Ambient Pre-Turn Trigger Gate** (default **OFF**) can invoke Ghost Probe automatically before a turn, and any probe timeout degrades gracefully (`degraded: true`) without blocking the caller.

## Observability

Every load-bearing event is recorded in Postgres event tables, a durable audit trail rather than ephemeral stderr: `retain_events`, `recall_events` (the queries, the surfaced notes, the per-stage trace with the rerank's cuts and fallback reason, cost and tokens) with `recall_event_candidates`, `llm_calls` (every model call with its purpose, model, tokens, cost and, opt-out, the verbatim prompt and response), `sweep_passes` and `sweeper_state`. `docs/observability.md` is the inspection guide with the `psql` cheat sheet, the tracer, and the opt-outs.

[`tui/`](tui/README.md) is a Rust + Ratatui terminal UI that makes the trace legible without SQL: bank and document browsing, a live event stream with end-to-end thread views, a per-bank health dashboard, lexical search and a manual retain form. Install with `cargo install --path tui`.

---

## Documentation

| | |
|---|---|
| [`docs/postgres-hybrid.md`](docs/postgres-hybrid.md) | **The architecture**: the modes, the stages, the lexical engine, the SQL, the call sequence |
| [`docs/recall-stages.md`](docs/recall-stages.md) | `channel_config` / `recall_config`: Stage 1 params, Stage 2, the models, Mode 1 settings, Stage 3, depth, the cited-evidence contract |
| [`docs/schema.md`](docs/schema.md) | the tables, indexes, write semantics and migrations 0001 to 0026 (profiles, accounting, versioned docs, ACL/provenance/KG/overlays, queryable epochs & ghost probes) |
| [`docs/limits.md`](docs/limits.md) | every numeric limit and why it is there |
| [`docs/observability.md`](docs/observability.md) | the event tables, the `psql` cheat sheet, tracers |
| [`docs/bank-isolation.md`](docs/bank-isolation.md) | why one bank's size no longer slows another: the per-bank HNSW and GIN indexes |
| [`docs/exact-tsv.md`](docs/exact-tsv.md) | the stored exact vector (migration 0020, which rewrites `memory_items`), its operator runbook, the cost of plain questions |
| [`docs/deployment.md`](docs/deployment.md) | Docker, local Postgres, Neon, Azure; pgvector 0.8 |
| [`docs/source-contract.md`](docs/source-contract.md) | shared-database mode, source views, the HTTP service |
| [`docs/backup-restore.md`](docs/backup-restore.md), [`docs/embedding-migration.md`](docs/embedding-migration.md), [`docs/import-hindsight.md`](docs/import-hindsight.md), [`docs/testing.md`](docs/testing.md), [`docs/eval.md`](docs/eval.md), [`docs/decisions/0001-land-direct.md`](docs/decisions/0001-land-direct.md) | operations |
| [`docs/hybrid-implementation-plan.md`](docs/hybrid-implementation-plan.md) | the plan that built this and the status of its slices (removed when slices 5 and 6 finish) |
| [`docs/vbm-family-extractions.md`](docs/vbm-family-extractions.md) | `witt3rd/vbm` formal-theory extraction boundaries (`vbm-rank`, `vbm-chunk`, `vbm-docstore`; Decision 0062) |
| [`PRINCIPLES.md`](PRINCIPLES.md) | the load-bearing principles |
| [`AGENTS.md`](AGENTS.md) and the skills | the practice, with its reasons and evidence: [recall](skills/recall/SKILL.md), [retain](skills/retain/SKILL.md), [search-and-ask](skills/search-and-ask/SKILL.md), [tuning-and-testing](skills/tuning-and-testing/SKILL.md), [operating](skills/operating/SKILL.md); other projects adopt them, and lessons come back as PRs |

## Caveats

Honest about what is not there:

- **Sync only (Python library).** All `retain` / `search` / `ask` calls block; Mode 1 runs its searches on threads inside one call.
- **English-only stemming.** The stemmed retriever uses `to_tsvector('english', ...)`; the exact retriever (unstemmed `simple`) and the semantic retriever are language-neutral.
- **pgvector 0.8 or newer.** Stage 1 uses iterative index scans; there is no fallback for an older pgvector.
- **Embedding-dim change requires a new bank** (`prospecta migrate-bank`).
- **HNSW build cost on large banks.** Each bank has one partial HNSW index (over its chunks); the first bulk index can be slow.
- **A very long plain question over common words is slow** in the stemmed retriever (seconds at 20 common words on a 73,000-chunk bank): measured in `docs/exact-tsv.md`; Mode 1's per-search `query` is short.
- **Stage 2 and the gates need a key.** With no rerank transport the Stage 1 order stands; with no decision transport there is no gate. Both are recorded in the result.
- **Migration 0020 rewrites `memory_items`** under an `ACCESS EXCLUSIVE` lock: read `docs/exact-tsv.md` before upgrading a database that holds a bank.

## License

See `LICENSE`. ⚒️
