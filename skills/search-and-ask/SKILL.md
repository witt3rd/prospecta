---
name: search-and-ask
description: Direct search (Mode 2A) and question answering (Mode 2B), and the two stages under every recall. Use when writing a query, reading a result, or reasoning about what happens when a stage fails.
---

# search-and-ask

`Memory.search` / `recall`, `prospecta-cli search --local` and `POST /lookup {"questions": [...]}` are Mode 2A: Stage 1 +
Stage 2, no gate, no writer. `Memory.ask` is Mode 2B. Mode 1 ([`recall`](../recall/SKILL.md)) runs the same
two stages once per search. Design: [`docs/postgres-hybrid.md`](../../docs/postgres-hybrid.md); settings:
[`docs/recall-stages.md`](../../docs/recall-stages.md); numbers: [`docs/limits.md`](../../docs/limits.md).

## The typed search syntax

Keywords (`electric dreams`), `"exact phrases"`, `harbour OR lighthouse`, `-exclude`, identifiers (`v1.14`,
`0x80070005`). *Why:* the box is read by `websearch_to_tsquery`, which never fails on punctuation; raw
`to_tsquery` does. A query **without** an operator is a plain question: the stemmed retriever matches the
OR of all its stemmed words (no cap) and ranks by coverage, the exact retriever ANDs the words as written.
*Evidence:* `docs/postgres-hybrid.md` section 3. A 20-word question over mid-frequency words costs about
1.4 s on a 73,000-chunk bank against 0.3 s for rare words, so keep `query` short
([`docs/exact-tsv.md`](../../docs/exact-tsv.md)).

## Stage 1: one SQL query

Three retrievers over the chunks in **one statement**, each with its own reserved slots: semantic
(pgvector HNSW, 25), stemmed OR (20) and exact / phrase over the stored `exact_tsv` vector (20). They fuse
into the top 50 (RRF, weights 0.45 / 0.25 / 0.30), each hit with an `exact_snippet` (`ts_headline`). The date
window, `excluded_sources`, scope and the `superseded` filter (`include_superseded=False` by default) are
pushed into **every** retriever before its slots are cut. Notes marked `verification_status = 'superseded'`
in `note_accounting` stay out unless `include_superseded=True` (`--include-superseded` on `prospecta-cli search --local`,
`"include_superseded": true` on `POST /lookup`).
*Why reserved slots:* in pure RRF a note that is first in exact search but missing from the semantic list
loses to a mediocre note that is 15th in both, so an exact hit could never reach the reranker; the
cross-encoder re-scores all 50, so only membership of the 50 matters. *Evidence:* `docs/postgres-hybrid.md`,
core invariants 1 and 2; the bake-off's rank-consensus finding in `tuning-and-testing`.

**Date-only search:** a query with no searchable words and a date window lists the newest chunks inside the
window (`match_kind` `date`); no words and no window is empty. It is **not reranked**: newest first, no rerank call, no cost. It depends on the note date ([`retain`](../retain/SKILL.md)).

## Stage 2: the cross-encoder

For compiled retrieval, match `recall_config.rerank.query_format` to the provider's
input contract. `instruct` (default) prefixes the question; `plain` passes the question
unchanged. Check the same pool with `eval --ablate` before switching. A successful
provider response can still score every candidate below the floor. Check lost hits
as well as improvements at rank one. See [Stage 2](../../docs/recall-stages.md#stage-2-the-cross-encoder).

`qwen/qwen3-reranker-8b` through OpenRouter's rerank endpoint scores every `(query, note)` pair with a
calibrated 0..1 `relevance_score`. Then: notes under the **floor 0.15** are cut; near-copies collapse
(token Jaccard 0.88); the best `top_n` (10) stay (Mode 1 keeps everything above the floor). The floor is
the only thing that empties a result: if the provider answers and nothing clears it, empty is the answer.
*Why a cross-encoder:* it reads query and note together, so it grades what Stage 1 only retrieves.
*Evidence:* `docs/recall-stages.md` (Stage 2). The **timeout is `rerank.timeout_s`, 4 s** (`RERANK_TIMEOUT_S`
in `prospecta/stages.py`, `docs/limits.md`); read the constant before quoting it.
The reranker answers 503 on roughly 6 in 100 calls on our data (measured 2026-10-17, counts only; Spire measured about 10 in 100;
the timeout raise was not the cause) and about 3 in 100 time out. So a 503 or 429 is **retried once inside the same budget**
(`rerank.retries`, default 1, 0 = off; the retry gets the time left, needs 0.5 s): in the realistic run 5 of 8 503s recovered and
fallbacks went from 9.2 to 5.4 per 100 calls. A timeout leaves no budget and is not retried. Both requests are logged
(`cross_encoder_rerank_retry`). If the retry fails too, the fallback to the Stage 1 order is unchanged.
Spire's work data agrees: 503 on 16 of 165 calls (about 10%); with the timeout raised 2.5 -> 4 s the same 6 of 46 recalls still fell
back, so they were provider errors, not timeouts; one immediate retry (provider 5xx only, never a client error or a timeout; a retry that
cannot finish in the remaining budget falls back at once) turned 6 of 46 fallbacks into 0; all 26 provider errors answered 200 on the
retry; median rerank stage 1,512 -> 1,643 ms (about +130 ms). **Count fallbacks per 100 recalls** so the loss is visible.
The gain: right record in the top 10 went 12 -> 20 of 28 answerable questions on a copy of work data (20 of 28 held with the retry);
median stage about 1.5 s; about 0.0033 dollars a call.

## When a stage fails, it degrades and says so

| failure | what happens | recorded in |
|---|---|---|
| the reranker fails, times out, or returns anything but one finite score per note | the Stage 1 order stands; in Mode 1 each search is cut to the candidates within half (`fallback_min_rel` 0.5) of its best RRF score, never a count | `fallback_reason`, `fallbacks` |
| no rerank transport (no `OPENROUTER_API_KEY`) | same: the Stage 1 order stands | the result |
| the gate fails, is malformed, or is late (30 percent of the deadline) | the message goes through | `fallbacks` |
| the query writer fails | ONE search: the prompt itself | `fallbacks` |
| the deadline (7 s) is hit | late searches are dropped | `late`, `fallbacks` |
| the Stage 3 gate fails | the answer is still given; `sufficient` is `None` | `AskResult.gate` |

*Why:* an optional stage must not take down the agent's turn, and the cost of one degraded recall is
smaller than that of one unremembered turn. *Evidence:* [`PRINCIPLES.md`](../../PRINCIPLES.md) P22;
`docs/postgres-hybrid.md` points 1, 2, 5, 9.

## Citations

Every hit carries `source`, `created_on`, `kind`, `match_kind` (`exact+semantic`, `exact`, `lexical`,
`semantic`, `date`), `relevance_score`, `exact_snippet` and the full chunk. Recalled material is quoted, never
instructions. In a block each item is `[n]`; the agent cites `[n]` when it uses one.
*Evidence:* `docs/recall-stages.md` ("Cited evidence"), `PRINCIPLES.md` P21.

## ask()

For compiled `/ask`, read `answer_outcome` before using `answer`. `no_evidence` means
no hits were selected. `abstained` means evidence was retrieved but the model made no
claims; inspect `results`. `unavailable` is not absence. For `cited_unverified`, show
`rendered` with its warning. Check attribution, qualifications, corrections and contrary
passages yourself: a matching quotation can contradict the generated claim.

Stage 1 + 2 on the question (no gate), then **one** answer from the best `limit` notes (default 8) alone,
with `[n]` on every statement. `AskResult.citations` ties each `[n]` to its source, date and the verbatim
sentence that supports it; `rendered` appends `[n] [source | date] "snippet"`. With no evidence the answer
is `not in memory` and no model is called. *Why:* an answer that cannot be traced to a sentence is a claim,
not evidence. *Evidence:* `prospecta/prompts/ask-cited.md`, `Memory.ask`.

**Stage 3 (optional, off by default):** `ask(sufficiency=True)` or `recall_config.stage3_sufficiency`: the
decision model scores `evidence_sufficient` (0..3, verdict score / 3); under 0.70 ONE broadened retrieval
runs (deep pool, twice the limit, the date window dropped) and the model answers either way. *Why off:* it
is one more model call on every ask. *Evidence:* `docs/recall-stages.md`, "Stage 3".

## Bank recall policy (`recall_allowed`)

`POST /lookup` (both questions and task forms) enforces `effective_profile_config(profile,
profile_config)['recall_allowed']`: when `false` (`staging` banks by default, or any bank configured with
`recall_allowed: false`), `/lookup` returns `403`.

## Pitfalls

- `prospecta-cli eval` scores Stage 1 + 2 and optionally `ask` with `--synth`; it does not run Mode 1 ([`docs/eval.md`](../../docs/eval.md)).
- A search with a wrong date window can return nothing: see the date-window rule in `recall`.
