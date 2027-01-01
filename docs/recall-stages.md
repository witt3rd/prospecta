# Recall configuration: channels, stages, models, cited evidence

A bank's recall is configured by two JSON columns: `banks.channel_config` (which channels
find the candidates: Stage 1) and `banks.recall_config` (what runs after them: Stage 2, the
Mode 1 settings, Stage 3, the models, the depth). `docs/postgres-hybrid.md` is the design; this
page is the reference for the settings.

**A bank created fresh stores** (`prospecta/bank_defaults.py`):

```python
channel_config = [{"name": "hybrid_chunk", "enabled": True, "weight": 1, "params": {}}]
recall_config  = {"rerank": {"enabled": True, "stage": "cross_encoder"}}
```

Everything not named is the code default below: the model, the floor, `top_n` and the timeout
are not stored, so a changed default (or `PROSPECTA_RERANKER_MODEL`) reaches every bank that
does not pin its own. Change a bank with `Memory.set_channel_config([...])` and
`Memory.set_recall_config({...})` (they replace the whole value; `{}` turns every stage off).

**One channel, and what a stored config may hold.** `hybrid_chunk` is the only channel, and the
keys below are the only `recall_config` keys. A **new** config (`set_channel_config`,
`set_recall_config`) is checked: another channel name or another key raises `ValueError`. A
**stored** one is never rewritten and never an error: a `channel_config` that is empty, or names
only channels the library no longer has, runs `hybrid_chunk` with its defaults; an entry that
names a removed channel (`dense_chunk`, `meta`, `bm25`, `keyword`, `question`, `graph`) is
ignored beside it and listed in the recall trace's `skipped`; a `recall_config` key the library
does not read (`gate`, `reader`, `link_completeness`, `fusion`, `evidence`, `rerank.blend`, a
`rerank.stage` other than `cross_encoder`, ...) is ignored, silently. A bank that stored a rerank
stage the library does not have therefore keeps the Stage 1 order. (`hybrid_chunk` with
`"enabled": false` is an explicit choice and stays off: nothing is retrieved, and
`expand_and_recall` returns an `error`.)

| `recall_config` key | what | page section |
|---|---|---|
| `rerank` | Stage 2: `enabled`, `stage` (`cross_encoder`), `model`, `query_format` (compiled engine), `top_n`, `min_score`, `timeout_s`, `retries`, `deduplicate_near_copies`; `min_rel_score` (the pool cut) | Stage 2 |
| `expansion` | Mode 1: `max_searches`, `max_concurrency`, `deadline_s`, `max_tokens`, `fallback_min_rel`, `near_copy_cosine` | Mode 1 settings |
| `stage0_gate` | Mode 1 gate: `enabled`, `needs_memory_threshold` | Mode 1 settings |
| `stage3_sufficiency` | Stage 3: `enabled`, `threshold` | Stage 3 |
| `models` | `decision_model`, `query_writer_model` | Models |
| `depth` | the bank's default rerank-pool cut, `standard` or `deep` | Recall depth |

## Stage 1: the `hybrid_chunk` channel

One query over the bank's `kind = 'chunk'` items with three retrievers, each keeping its own
reserved slots (`docs/postgres-hybrid.md`, sections 3 to 6). Channel `params`, all optional
integers >= 1:

| param | default | |
|---|---|---|
| `semantic_limit` | 25 | slots of the semantic (HNSW) retriever |
| `stemmed_limit` | 20 | slots of the stemmed lexical retriever (`body_tsv`) |
| `exact_limit` | 20 | slots of the exact / phrase retriever (`exact_tsv`) |
| `fused_limit` | 50 | candidates the fusion keeps |
| `hnsw_ef_search` | 100 | candidates the HNSW scan reads before it keeps scanning |

Per-call filters of `search`, `recall`, `ask`, `expand_and_recall` and `POST /lookup`, pushed into
all three retrievers: `date_from` / `date_to` (the note's date, inclusive), `excluded_sources`
(the anti-echo list of `documents.source` values) and `metadata_filter`; they apply to every bank.
Needs pgvector 0.8 or newer (`docs/deployment.md`).

### The active evidence rule

With migration 0024, each compiled retrieval lane filters before ranking. Every hit,
including a date-listing hit, requires active standing on both the document and matched
chunk. A `provenance_refs` link to a bank-local `retracted_sources.source_key` on
either row excludes the hit. Disputed and retracted rows stay stored but are not
active evidence, even with `include_superseded:true`. The check follows recorded
links, not inferred relationships. It does not authenticate the reader.

The engine rechecks the selected rows before and after sending evidence to a
provider. A failed check withholds that result; it cannot recall an earlier send.
The check is a database snapshot, not a lock across the network call.

## Standalone engine: explicit search and answers

`notes.search`, `notes.recall`, and `notes.lookup` (question form) run explicit retrieval. `notes.ask` and
`POST /ask` take **one** `question` (also `query` or a one-element `questions` array). They do not run the
automatic chat gate or expansion writer. Task lookup is separate. The direct engine and HTTP service use the
same commands. These model transports are opt-in: configuring them allows authorized note excerpts to leave
PostgreSQL for the specified providers. Use full HTTPS URLs and a separate credential per endpoint; the engine
never copies an embedding credential. Local fixtures may use keyless `http://127.0.0.1:PORT/path`.

| Full endpoint environment variable | Protocol | Optional bearer key | Model setting |
|---|---|---|---|
| `PROSPECTA_RERANK_URL` | cross-encoder `/rerank` | `PROSPECTA_RERANK_API_KEY` | `PROSPECTA_RERANKER_MODEL` |
| `PROSPECTA_DECISION_URL` | System One score, optional Stage 3 | `PROSPECTA_DECISION_API_KEY` | `PROSPECTA_DECISION_MODEL` |
| `PROSPECTA_SYNTH_URL` | non-streaming OpenAI chat completions | `PROSPECTA_SYNTH_API_KEY` | `PROSPECTA_SYNTH_MODEL` (required for synthesis) |

### Explicit retrieval receipts

`/lookup`, `/search` and `/recall` report `outcome` for the batch and for each question, in input
order. The group `mode` is `text`, `window` (date listing) or `skip` (no searchable terms and no
window). Only `text` attempts embedding. A skipped question reports no `channels_run` when explained.

| `outcome` | Interpretation |
|---|---|
| `skipped` | No question required a candidate query. |
| `empty` | At least one search ran, no hits survived selection and no degradation was reported. |
| `evidence` | Hits survived without reported degradation. |
| `partial` | Hits survived but at least one question lost semantic retrieval or reranking. |
| `incomplete` | No hits survived and at least one search degraded. Do not infer absence. |

Both the batch and question expose `degraded` and `semantic_degraded`. `reason` prioritizes
`semantic_unavailable`, then the first reranker failure. Each affected question retains its
`fallback_reason` for reranking even if semantic retrieval also failed. A disabled reranker is not
a failed one. In a mixed batch, skipped slots do not count as searched or failed. Check each
question before interpreting its results. These receipts describe the requested scope and ranking,
not a guarantee that every relevant passage was recovered.

A missing bank, including the configured default, returns `unknown_bank` (404), not successful
empty retrieval or an answer abstention. Denied recall returns `withheld` (403); evidence or policy
that cannot be reconfirmed after provider latency returns `withheld` (503). Retrieval and transaction
receipt failures can return `unavailable` (503). These errors release no questions, results or
citations, even for earlier successful questions. This cannot recall data already sent to providers.

### Answer synthesis

The reranker must score every candidate once. `fallback_reason` reports a missing or failed reranker;
`score` retains the fusion score and `relevance_score` carries the cross-encoder score when available.
`/ask` also returns `results`, `answer`, `citations`, `rendered`, `sufficient`, `gate`, and `retried`.
Read `answer_outcome` on compiled answer receipts. `status: ok` is not a judgement of truth.
`answer` retains the raw cited interpretation; display `rendered` or show its warning alongside
that text. Only `cited_unverified` carries `citation_check: verbatim_passage`.

| Evidence and provider outcome | `/ask` response |
|---|---|
| No selected hits, no semantic failure | `no_evidence`, `answer: "not in memory"` for this selection only, no citations |
| Hits supplied, synthesis returned no claims | `abstained`, evidence retained in `results`, no citations or absence claim |
| Claims bound to passages | `cited_unverified`, `status: ok`; evidence may contradict the generated interpretation |
| Semantic retrieval failed and no claims remain | `unavailable`, `answer: null`, `reason: semantic_unavailable` |
| Lexical passages bind claims while semantic retrieval is down | `cited_unverified`, `degraded: true`, `reason: semantic_unavailable` |
| Missing synthesis configuration, failed call or invalid citation | `unavailable`, `answer: null`, no citations; `reason` is `synthesis_unavailable`, `synthesis_failed` or `invalid_cited_answer` |

`semantic_degraded: true` records a semantic outage even when a more specific synthesis failure
occupies `reason`. Reranker fallback is independent and reported in `fallback_reason`. No hits
means no synthesis call. Failure to bind even one claim withholds the whole answer, not the
retrieval results. These outcomes can all have HTTP status 200; inspect the body. The engine requests JSON `claims`, each with `text`, a one-based `n`, and a `quote` found verbatim
in that evidence chunk. It supplies the actual source and document ID. This checks **passage occurrence, not
entailment**. It rechecks scope and evidence after model calls and rejects changed evidence with HTTP 503.

## Stage 2: the cross-encoder

`rerank = {"enabled": true, "stage": "cross_encoder", ...}` (`CrossEncoderReranker`). Every
pooled note (header plus best chunk) is scored against the query by a cross-encoder through
OpenRouter's rerank endpoint, which returns a calibrated `relevance_score` per note. Wire shape,
verified against <https://openrouter.ai/docs/api/api-reference/rerank/submit-a-rerank-request.md>
(read 2026-10-17) and one live call: `POST https://openrouter.ai/api/v1/rerank`, body
`{model, query, documents, top_n}`, reply
`{model, provider, results: [{index, relevance_score, document}], usage: {total_tokens, cost}}`.
The compiled engine reads `banks.recall_config.rerank.query_format`. Omission or
`"instruct"` sends the existing `Instruct: ...\nQuery: <query>` string. `"plain"` sends
just the query, unchanged. For example, the rerank section for a plain-query
cross-encoder can be `{"enabled":true,"stage":"cross_encoder","query_format":"plain"}`.
The format applies to that bank even with a model override; no model name selects it.
Batch sizing uses the actual formatted query. Documents and score thresholds do not
change. Unknown values, including null, fail validation. On a stored invalid format,
text search with candidates reports `invalid_rerank_config` and retains Stage 1 order
without calling the reranker; evaluation rejects the configuration. This option does
not configure the legacy Python reranker.

Default model `qwen/qwen3-reranker-8b` (served by Fireworks, $0.20 per M tokens). `top_n` sent is
the number of documents in the request, because the cuts below need every score.

After scoring, in this order: notes under `min_score` (default 0.15) are cut; near-copies
collapse into the highest-scored one (`deduplicate_near_copies`, default true: token Jaccard of
the evidence text above 0.88; Jaccard because no embedding is at hand at this stage, it is
deterministic and costs no call); the best `top_n` (default 10) stay. These are the only ways the
stage removes a note and it never adds one; the record lists what each cut removed
(`n_below_min_score`, `collapsed` as dropped -> kept document, `n_over_top_n`). The grade of a
kept note (0..1) lands in `RecalledMemory.scores["rerank"]` and is its `relevance_score`. If the
provider answers and nothing reaches the floor, the result is empty: that is the answer.

A 503 or 429 is tried once more (`rerank.retries`, default 1; 0 turns it off) inside the same
`timeout_s`: the retry gets the time left and only runs with at least 0.5 s left, so the whole call is never
longer than `timeout_s`; each request of a multi-request pool retries on its own. Both attempts are logged
(`cross_encoder_rerank` and `cross_encoder_rerank_retry`, the first with its error). A timeout is not retried.

Any provider error, timeout (`timeout_s`, default 4 s), HTTP 429/503, or reply that is not
exactly one finite score per note keeps the Stage 1 order for the whole pool and records
`fallback_reason` (the call is still logged with its error); **the stage never raises into
recall.** With no rerank transport on the Memory (no `OPENROUTER_API_KEY`) the stage cannot run
and the Stage 1 order stands, with the reason recorded. Requests carry at most 32K estimated
tokens (the model reads 41K; see `docs/limits.md`); a larger pool goes out as parallel requests
whose scores merge. Accounting: each request is one `llm_calls` row (`model` as the provider
reports it, `tokens_in` = `usage.total_tokens`, `cost_usd` = `usage.cost`, `duration_ms`,
`error`); the stage record carries the configured `model`, the totals, `latency_ms` and
`fallback_reason`.

**Date-only questions are not reranked.** A search whose items all came from the date-only listing (`match_kind` `date`: no searchable words, a date window) is a listing, newest first. Stage 2 makes no call (no cost), the order stands, `min_score` and the near-copy collapse are not applied, `reranked` is false and `fallback_reason` is `date-only listing: nothing to rank`; this is not a failure and Mode 1 adds nothing to `fallbacks`. A mixed search still reranks.

Configure `PROSPECTA_RERANK_URL` on the service under the [processing policy](deployment.md#service-processing-boundary). The following in-process configuration example is historical.

```python
mem.set_recall_config({
  "rerank": {"enabled": True, "stage": "cross_encoder", "model": "qwen/qwen3-reranker-8b",
             "top_n": 10, "min_score": 0.15, "timeout_s": 4.0, "deduplicate_near_copies": True},
  "models": {"decision_model": "typesafe/jev-1.14"},
})
```

`rerank.min_score` is the absolute floor on the cross-encoder's score; it is not
`rerank.min_rel_score`, which cuts the rerank *pool* relative to the best fused score (see Recall
depth).

## Models

All configurable; the first that applies:

- **Reranker model**: the per-call `reranker_model=` (`search`, `recall`, `recall_for_task`, `ask`,
  `/lookup`), then the `Memory(reranker_model=)` argument, then `recall_config.rerank.model`, then
  `PROSPECTA_RERANKER_MODEL`, then `qwen/qwen3-reranker-8b`.
- **Decision model** (System One: the Stage 0 gate and the Stage 3 sufficiency gate): the per-call
  `decision_model=`, then `Memory(decision_model=)`, then `recall_config.models.decision_model`,
  then `PROSPECTA_DECISION_MODEL` (alias `PROSPECTA_JEV_MODEL`, read at import), then
  `typesafe/jev-1.14`. The service accepts the exact OpenRouter System One URL under the [processing policy](deployment.md#service-processing-boundary).
- **Query-writer model** of `expand_and_recall` (and so of `recall_for_task`): the per-call
  `query_writer_model=`, then `recall_config.models.query_writer_model`, then
  `PROSPECTA_QUERY_WRITER_MODEL`, then `openrouter/deepseek/deepseek-v4.1-flash-1017`; it is passed to
  the `llm` callable as a `model=` hint when the callable accepts one. There is no automatic writer
  fallback model: a failed writer degrades (see `fallbacks`). To use another model, for example
  `openrouter/deepseek/deepseek-v4-flash-0731`, or any model on a non-zero-data-retention key, set
  `PROSPECTA_QUERY_WRITER_MODEL`; Prospecta does not enforce zero data retention, the deployment's key does.

## Standalone engine: automatic recall

`notes.expand` and `POST /expand` accept `{"prompt":"check AX77","agent_last":"..."}` for chat or
`{"task":{"title":"Check AX77","ask":"Locate the decision","project":"garden"}}` for a task.
Use `bank`, `allowed_projects`, `allowed_audience_keys`, `metadata_filter`, `excluded_sources`,
`include_superseded`, `date_from` and `date_to` to constrain retrieval. The top-level `project` sets
ordering, not authorization. This command returns `searches`, `queries`, `items` and a numbered `block`;
it never synthesizes an answer. `notes.lookup` retains its existing direct task-lookup semantics.

Each search intersects the caller's inclusive date bounds with the writer's cleaned
window before retrieval and revalidation. An omitted bound adds no restriction.
`searches` and the cited block report the effective bounds. A lower bound later than
the upper bound denotes an empty intersection: that slot contributes no items and
makes no embedding or reranking call. Other slots can still return evidence. Verify
[server support](agent-consumers.md#automatic-recall-host-window) before relying on
this behavior; older servers allowed writer dates to replace caller bounds.

Chat gating uses the opt-in `PROSPECTA_DECISION_URL`. Tasks bypass the gate. For query generation set
`PROSPECTA_QUERY_WRITER_URL` (full chat-completions URL), `PROSPECTA_QUERY_WRITER_MODEL` and optionally
`PROSPECTA_QUERY_WRITER_API_KEY`. Enabling these transports sends the prompt and, for chat, the previous
assistant turn to the configured providers. A missing or failed gate allows expansion. A missing or failed
writer uses one prompt search; a reply filtered down to no usable terms or queries skips recall. Inspect
`skipped_reason`, `fallbacks`, `failed`, `late` and `deadline_hit`. Provider errors are not proof of no matches.

Use **`outcome`**, not the length of `items`, to interpret `notes.expand` and `POST /expand`:

| Outcome | Meaning |
|---|---|
| `skipped` | No search ran: `empty_prompt`, `gate` or `no_terms`. A gate or writer may have run. |
| `empty` | At least one search completed, with no fallback or late slot, and no selected evidence. This is a scoped result, not proof of absence. |
| `evidence` | Selected evidence passed final revalidation without a reported fallback or late slot. |
| `partial` | Usable, revalidated evidence with at least one fallback, failed search or late slot. |
| `incomplete` | A search completed but no evidence survived and the run was degraded. Do not report a clean miss. |
| `unavailable` | Preparation or fan-out failed, or no search completed and no deadline was reported. |
| `deadline` | No search completed and at least one search missed the deadline. Check `failed` for other failures. |
| `withheld` | Policy denied recall (403), or authorization or evidence could not be reconfirmed (503). No candidate payload, query or citation is returned. |

The first seven retain the existing HTTP 200 envelope (`status: ok` means the request was handled).
`searches` lists completed searches with their original one-based `index` and individual `fallbacks`.
`failed` and `late` list slot indices, not renumbered successes. A missing batch receipt may have no
usable indices. A worker failure alone does not reveal its cause. `deadline_hit` remains true when
some searches were late but others completed. `dropped` counts intentional display-budget omissions,
not failed searches. Withheld replies keep the HTTP error code and `error` field; the direct command
returns the structured refusal as JSON. Other validation, transport and database errors may lack an
outcome and must not be interpreted as `empty`.

The server runs child searches concurrently up to the configured concurrency and pool size. A caller
supplying only a borrowed connection runs them serially. `deadline` is in seconds; the default is 7.
The engine budgets provider calls and drops late searches. Cleanup and final authorization checks can
extend elapsed time beyond that budget. It rechecks bank settings and selected rows after joining;
stale evidence is refused rather than returned. These checks establish source identity, not claim support.

## Mode 1 settings (`expansion`, `stage0_gate`)

`Memory.expand_and_recall(prompt, kind="chat" | "task", ...)` and `Memory.recall_for_task(...)`
(`docs/postgres-hybrid.md`, section 1, is the design; `docs/limits.md` has the numbers). Per
call, else the bank's `recall_config`, else the default:

| setting | call argument | bank `recall_config` | default |
|---|---|---|---|
| deadline for everything | `deadline=` | `expansion.deadline_s` | 7 s |
| hard maximum of searches | `max_searches=` | `expansion.max_searches` | 20 |
| searches in the database at once | `max_concurrency=` | `expansion.max_concurrency` | 8 (and the pool size) |
| token valve | `max_tokens=` | `expansion.max_tokens` | 0 (off) |
| Stage 1 order cut when no rerank | | `expansion.fallback_min_rel` | 0.5 x the best |
| near-copies collapsed by meaning (chunk-embedding cosine at or above; a number in (0, 1]) | `near_copy_cosine=` | `expansion.near_copy_cosine` (env `PROSPECTA_NEAR_COPY_COSINE`) | 0.90 |
| gate threshold / switch | `needs_memory_threshold=`, `gate=` | `stage0_gate.needs_memory_threshold`, `.enabled` | 0.5 / on |
| score floor of Stage 2 | `min_score=` | `rerank.min_score` | 0.15 |
| models | `query_writer_model=`, `decision_model=`, `reranker_model=` | `models.*`, `rerank.model` | see Models |

`decision=callable` injects the caller's own gate (a number in 0..1, a bool, a `GateDecision` or a
mapping with `needs_memory`); `gate=False` switches it off; with neither a callable nor a
`Memory(jev=)` the gate does not run (recorded in `fallbacks`). Mode 1 reranks with the
cross-encoder only, and only when the bank's `rerank.stage` is `cross_encoder` **and** the Memory
has a rerank transport; otherwise each search keeps its Stage 1 order cut to the candidates within
`fallback_min_rel` of its best RRF score.

For compiled task recovery use `POST /expand` with `task`. Its `max_tokens` is an
estimate for evidence, not a bound on the full rendered block. It charges each item
`floor(content characters / 4) + 41`, always keeps the first available item and stops
before the next item would exceed a positive budget. Zero disables the valve.
`POST /lookup` with `task` instead runs a single composed query; it validates but does
not enforce `max_tokens` and takes no `limit`.

## Cited evidence and the modes

Compiled `/lookup` and `/search` chunk results include `char_start` and `char_end`
when stored coordinates are available and match the passage length. Slice the
original, unnormalized document at `[char_start, char_end)` in Unicode code points,
including any frontmatter and CRLF in the count. These locate the full chunk, not
its highlighted snippet. Missing coordinates are not position zero. External
record references do not claim a span in a locally stored document.

Every `RecalledMemory` carries the cited-evidence contract next to `source` and `original_chunk`:
`created_on` (`YYYY-MM-DD`), `kind` (`documents.source_kind`), `match_kind` (`exact+semantic`,
`exact`, `lexical`, `semantic`, `date`; from the retrievers that found the note; `date` is a note
listed only because it lies in a wordless question's date window), `relevance_score` (the cross-encoder's 0..1 score when it graded the note, else the
fused `score`) and `exact_snippet` (`ts_headline` of the matched words, `<<marked>>`, from the
`hybrid_chunk` channel); Mode 1 adds `found_by`. `prospecta.cited.format_cited_rag_block(items)`
renders items as the cited, non-instructional block (`[n] source=... | date=... | kind=... |
match=...`, an `Exact match snippet:` line when one fired, then the full chunk).

- **Mode 2A, search** (`Memory.search`, `recall`, `POST /lookup`): Stage 1 + Stage 2, no Stage 0
  gate. `date_from`, `date_to` and `excluded_sources` are pushed into the channel's three
  retrievers.
- **Mode 1, automatic recall by query expansion** (`expand_and_recall`, `recall_for_task`): the gate
  (chat only), the query writer (the prompt becomes N structured searches), every search through
  Stage 1 and Stage 2 against its own query in parallel, one merge, one cited block, inside a
  deadline. It returns an `ExpandedRecall` (`block`, `items`, `searches`, `runs`, `fallbacks`,
  `timings_ms`, `accounting`; `.queries`) and never raises. Calls and one `recall` event are
  recorded for a task by default (`record=`), not for a chat.
- **Mode 2B, ask** (`Memory.ask(question)`): Stage 1 + Stage 2, then the synthesis model answers
  from the top notes alone and cites `[n]` per statement. `AskResult.citations` ties each `[n]` to
  its source, date and the verbatim sentence of the chunk that supports it; `rendered` appends
  them as `[n] [source | date] "snippet"`. With no evidence the answer is `not in memory` and no
  model is called.

### Stage 3: the sufficiency gate

Off by default. `recall_config.stage3_sufficiency = {"enabled": true, "threshold": 0.70}` (or
`ask(sufficiency=True, sufficiency_threshold=...)`): the decision model answers the System One
`evidence_sufficient` score question (0..3) over the excerpts; the verdict is that score / 3.
Under the threshold ONE broadened retrieval runs (rerank pool at `deep`, twice the limit, the date
window dropped; `excluded_sources` and the metadata filter stay), its notes join the evidence, and
the verdict is taken again; the model answers either way. A gate that fails (no `Memory(jev=)`,
provider error) never blocks the answer: `AskResult.gate` holds the error and `sufficient` is
`None`.

## Recall depth

Two depths set the rerank pool cut (the size of the reranker's input):

| depth | pool cut (x best fused score) | use |
|---|---|---|
| `standard` (default) | 0.15 | automatic per-turn recall |
| `deep` | 0.05 | explicit recall, set / discovery questions, Stage 3's broadened retry |

The parameter is named exactly **`depth`**, with the values `"standard"` and `"deep"` (anything
else raises `ValueError`; `None` / omitted = not set). Precedence, first that applies:

1. the per-call `depth`;
2. an explicit `recall_config.rerank.min_rel_score` (a raw cut, kept for back-compat);
3. the bank default `recall_config.depth` (`mem.set_recall_config({"depth": "deep", ...})`);
4. `standard`.

Where it is accepted: `Memory.recall(queries, ..., depth="deep")`, `Memory.search(text, ...,
depth="deep")`, `expand_and_recall(..., depth=)`, `ask(..., depth=)`; the CLI
`prospecta-cli search --local QUERY --depth {standard,deep}` and `prospecta-cli eval QUESTIONS.md --depth ...`.
The trace is `recall_events.depth` (migration 0015; NULL on rows written before it).

## Accounting

`recall_events.cost_usd`, `tokens_in`, `tokens_out`, `n_llm_calls` sum the recall's model calls;
each call also lands in `llm_calls` with `model`, `tokens_in`, `tokens_out`, `cost_usd`
(`docs/observability.md`). An LLM callable reports usage by returning
`prospecta.stages.LLMResult` (`make_accounted_llm()` does); a bare string works and leaves the
usage NULL.
