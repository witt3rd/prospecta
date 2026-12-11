# `vbm-*` Family Extraction Boundaries (Decision 0062)

This document records the general-purpose Lean 4.36.0 theories inside `spec/ProspectaSpec/` that are incubating for extraction into standalone `vbm-*` packages per Decision 0062, along with the domain-specific boundary that stays in Prospecta.

All candidate declarations are tagged in their Lean docstrings with `incubating: candidate vbm-*` so extraction tools and reviewers can locate them directly.

## Candidate Families

### 1. `vbm-rank` — Ranking, Weighted RRF Fusion, Score Cuts & Token Batching

- **Tagged modules & declarations:**
  - `spec/ProspectaSpec/Fusion/Types.lean`: `Candidate`, `FusedDoc`, `sortBy`, `fuse`
  - `spec/ProspectaSpec/Scorecut/Types.lean`: `bestScore?`, `relCut`, `splitBatches`
- **General-purpose theory:**
  - Exact rational weighted reciprocal-rank fusion (`w / (k + rank)`), per-channel best-rank deduplication, deterministic tie-breaking, and positive-score filtering.
  - Relative score-cutoff filtering (`rel * best` with non-positive guardrails) and greedy token-budget batch splitting (`splitBatches` preserving lone oversized items).
- **Prospecta-specific boundary (stays in `ProspectaSpec`):**
  - Default constants (`defaultRrfK = 60`, `sonnetContextTokens`, `reservedTokens`, `rerankBatchTokens`, `poolMinRelStandard`, `poolMinRelDeep`), `RecallDepth` resolution, and Postgres channel names.

### 2. `vbm-docstore` / `vbm-memory` — Versioned CAS Document Store & Reverse Deltas

- **Tagged modules & declarations:**
  - `spec/ProspectaSpec/DocsStore/Types.lean`: `DeltaOp`, `ReverseDelta`, `DocState`, `applyReverseDelta`, `docPut`, `docGet`
- **General-purpose theory:**
  - Optimistic concurrency control (`expectedRev` CAS), monotonic revision progression, line-level reverse-delta encoding/application (`eq` / `rep` / `ins`), and lossless backwards reconstruction (`docGet`).
- **Prospecta-specific boundary (stays in `ProspectaSpec`):**
  - Postgres `documents` / `document_revisions` SQL schema, `bank_id` scoping, and source-blankness / integrity-hash policies.

### 3. `vbm-chunk` — Deterministic Paragraph & Overlap Text Chunking

- **Tagged modules & declarations:**
  - `spec/ProspectaSpec/ChunkerRegistry/Types.lean`: `ParagraphChunk`, `paragraphSpans`, `splitLong`, `chunkParagraphs`
- **General-purpose theory:**
  - Paragraph boundary detection, whitespace-aware splitting of over-long spans, greedy unit packing with clamped character overlap, and exact slice invariant (`content == original_text[charStart:charEnd]`).
- **Prospecta-specific boundary (stays in `ProspectaSpec`):**
  - `defaultMaxChars`, `defaultOverlap`, and the channel registry (`hybridChunkName`, `validateChannelConfig`, `effectiveChannelConfig`, `ignoredChannels`, `buildChannels`).

## Extraction & Pinning Plan

1. **Incubation (current):** Theories live in `spec/ProspectaSpec/` with `incubating: candidate vbm-*` docstrings and are verified by `lake build` and `prospecta-check`.
2. **Extraction:** Once an external consumer needs a theory, extract the tagged declarations and their `Proofs.lean` theorems into the corresponding `vbm-*` repository (`vbm-rank`, `vbm-docstore`, `vbm-memory`, `vbm-chunk`) and publish a signed release tag.
3. **Pinning:** Replace the extracted definitions in `ProspectaSpec` with `vendor/<name>` pins in `.land/pins.lock` via `land-pin`, keeping only Prospecta's domain defaults and SQL/FFI bindings local.
