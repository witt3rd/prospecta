# `vbm-*` Family Extraction Boundaries (Decision 0062)

This document records the general-purpose Lean theories (`spec/lean-toolchain`, currently `v4.37.0`) inside `spec/ProspectaSpec/` that are incubating for extraction into standalone `vbm-*` packages per Decision 0062, alongside an audit of what is pinned in `.land/pins.lock` versus actually executed on the compiled engine path (see [capability audit](capabilities.md) and [execution ownership](ownership.md)). A pin in `.land/pins.lock` is not adoption evidence; each cut must verify semantics, callers, and compiled execution before deleting local code.

All candidate declarations are tagged in their Lean docstrings with `incubating: candidate vbm-*` so extraction tools and reviewers can locate them directly.

## Pinned Upstream vs Executed Here (`.land/pins.lock` Audit)

| Upstream pin | What is pinned (`vendor/`) | What executes in Prospecta today | Gaps, duplication & local boundaries |
|---|---|---|---|
| `vbm-json/v0.2.4`, `vbm-simd/v0.2.2` | `LeanJson` parser/printer and `VbmSimd`/`LeanJsonSimd` | `FFI.NativeJson.parseView` calls `LeanJson.parseFast`; rendering calls `LeanJson.printBytes`; `scripts/build_core.sh` links `LeanJson` IR units. | **No explicit `LeanJsonSimd`/`VbmSimd` execution** in the linked engine object (`docs/capabilities.md`). `native/json_min.c` still provides handwritten C JSON string builders (`jmin_sb_*`) and views alongside `json_view.c`; tape vs value semantics, duplicate keys, UTF-8, and concurrency need measurement before switching. |
| `vbm-llm/v0.4.1` | OpenAI request/response and embeddings codecs (`VbmLlm.OpenAI.Embeddings`) | `FFI.Embeddings.encode`/`response` and `Engine` modules use `VbmLlm.OpenAI.Embeddings.request`/`rows`/`validate` and `VbmLlm` wire helpers. | `vbm-llm` supplies codecs only, not HTTP transport or concurrency: `native/embed_client.c` still owns libcurl POSTs, endpoint normalization, batching, and curl timeouts. |
| `vbm-docstore/v0.1.0`, `vbm-memory` (transitive) | `VbmDocstore.sha256`, `VbmDocstore.Delta`, `VbmDocstore.Store`, `VbmMemory.Scope` | `FFI.Digest.digestBytes` calls `VbmDocstore.sha256`, and `scripts/build_core.sh` links `VbmDocstore/{Types,Delta}.c` and `VbmMemory/Scope.c`. | `native/prospecta_core_shim.c` (`prospecta_ep_retain_sha256_*`) forwards to `FFI.Digest`; local `DocsStore.Read`/`Write` still owns optional `expected_rev` CAS (whereas `VbmDocstore.Store.put` requires a revision) and line-level reverse deltas (`eq`/`rep`/`ins`). Domain authorization (`AclPolicy`) and durable document indexing (`doc_index_jobs`, migration `0028`) remain local; `VbmMemory` being linked is not domain-policy adoption. |
| `vbm-rank`, `vbm-chunk` (unpinned) | Present upstream (`VbmRank.Rrf.rrfTerm`, `VbmChunk.Paragraph`) | Not pinned in `.land/pins.lock`; local `ProspectaSpec.Fusion`, `Scorecut`, and `ChunkerRegistry` execute. | Upstream `VbmRank.Rrf.rrfTerm` is unweighted `1/(k+rank)` over document IDs without relative score cuts; local `Fusion` uses weighted per-chunk RRF (`w/(k+rank)`) with `Scorecut.relCut` and `splitBatches`. Upstream `VbmChunk.Paragraph` partitions contiguous **byte** ranges, whereas local `ChunkerRegistry` uses overlapping **character** offsets (`sliceChars`, `charStart`/`charEnd`) matching Python `text[s:e]`. |

See [P23 checks for existing stories](p23-story-traces.md) for caller traces, contract differences and proposed comparisons before replacing these implementations.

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
4. **Caller tracing & migration tests:** Before retiring any local module or C helper, trace every remaining caller (compiled C23 engine, CLI, `prospecta/` Python, `tui/src/db/`, `sdk/python/`) per [execution ownership](ownership.md) and preserve non-Python regression evidence (for example, `tests/test_engine_migrations.py` for standalone atomic migration replay and schema isolation, and `tests/test_doc_line_slice.py` / `tests/native_abi.sh` for FFI parity and symbol reachability).
