# `prospecta-cli eval`

```bash
prospecta-cli --bank trial eval questions.md --ablate --depth deep
prospecta-cli --bank trial eval questions.md --synth --judge --json
```

This is a local client of the compiled `eval.run` command. It requires `DATABASE_URL`
and an existing bank. The CLI reads the file; the engine receives its text, never a
server filesystem path. No HTTP route or Python installation is required. Use a
throwaway bank or an isolated restore for evaluation. The engine does not write
configuration, notes, feedback or recall events, including for synthesis. It does
use PostgreSQL row locks to check bank policy, so a read-only replica is not a
substitute for a writable scratch database.

## Questions file

```text
## Q001 | multinote
Which beacons were repaired?
gold: north.md, east.md
gold2: east.md
answer: The northern and eastern beacons.
```

Alternatively use `### Qnnn` blocks with `class:`, `question:` (may continue on
following lines), `gold:` and optional `gold2:` / `answer:` lines. Use one format
per file. Missing questions, missing gold and duplicate IDs are errors. Use
invented fixtures. Keep the JSON report private: it includes per-question ranked
source names, and with synthesis it can contain answer text and cited sources.
Share counts and metrics, not raw reports.

## What is measured

- Explicit retrieval, not automatic expansion or the chat gate. Each question uses
  the same bank authorization, hybrid SQL, distinct-hit selection and reranking as
  `notes.search` at the default search depth unless `--depth standard|deep` overrides
  it. The report includes the resolved depth and relative score cut. Scoring uses
  the selected ranking before display truncation. The `top` field shows ten names.
- Gold is compared by normalized note name, ignoring directory and `.md` suffix.
  The engine scores hit@1, hit@10, mean reciprocal rank and cover@10 for each
  gold set, with primary scores by class and coverage for multi-note questions.
  It uses exact rationals for the verdict and rounds only for display.
- `--ablate` compares against the **same** ordered candidates before the cross-encoder.
  There is no second embedding or SQL search for this comparison. When Stage 2 is
  disabled, `ablations` is empty. Deltas are variant minus full. A loss of at least
  0.03 on hit@1, hit@10 or MRR on either gold set, or on multi-note coverage, earns
  the stage its place. A degraded channel or reranker fallback makes `earns` null
  (inconclusive). Inspect the error counts and per-question fallback reasons.
- `--synth` additionally runs the production ask path, including its optional
  sufficiency retry and verbatim citation checks. It reports citation hits and
  abstentions. `not_in_memory` counts no selected hits; `abstained_with_evidence` counts
  empty claim lists after hits. Both contribute to `false_abstain` on gold questions.
  An unavailable answer is counted separately, not as an abstention. Each synthesis row
  includes `answer_outcome` as defined in [answer synthesis](recall-stages.md#answer-synthesis).
  The evaluator consumes the same typed outcome as `/ask`, not the displayed answer text.
  `synthesis_reason` describes the answer outcome independently of a judge failure in `reason`.
  `semantic_degraded` and `fallback_reason` describe this synthesis retrieval, which can differ
  from the separate ranking trial. A citation hit does not demonstrate that the answer is true.
- `--judge` implies `--synth`. Only available answers with a reference answer
  are eligible. It sends the question, reference and answer to the separately
  configured judge. Only a completed response with a boolean `correct` counts as
  judged. Missing or malformed judgements are unavailable, not incorrect.
  The judge is an external opinion, not a formal correctness proof.

## Providers and timing

Configure embeddings and reranking as for [explicit search](recall-stages.md).
Synthesis uses `PROSPECTA_SYNTH_URL` and `PROSPECTA_SYNTH_MODEL`. Judging requires
`PROSPECTA_JUDGE_URL` and `PROSPECTA_JUDGE_MODEL`, with its own
`PROSPECTA_JUDGE_API_KEY` when needed. No key or endpoint is inherited from synthesis.
Use approved providers only; calls can disclose evidence and incur charges.

`full.stages` reports measured channel and reranking time, not end-to-end CLI time.
The baseline reuses channel timing. `provider_calls` records HTTP model-call latency,
status and `usage.cost` as reported, including retries. A missing price is null, not
zero. No currency or token price is inferred. Embedding time is part of the channel;
embedding costs are not available from the embedding adapter. A single run or a
fixture provider does not establish real-model quality.
