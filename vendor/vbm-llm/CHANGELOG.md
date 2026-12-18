# Changelog

## 0.4.1

- Added `VbmLlm.OpenResponses` (`https://www.openresponses.org/specification`): polymorphic `Item` state machines, `ToolChoice.allowedTools`, `fromChatCompletionBody`, semantic SSE streaming state machine, non-streaming JSON decoder, proofs, and non-vacuity witnesses.

## 0.4.0

Add `VbmLlm.OpenAI.Embeddings` for text batches. Requests preserve the model identifier by default, optionally strip one routing prefix, and specify the output width. Replies preserve numeric lexemes, reorder rows by input index, and reject incomplete, duplicate, or wrong-width results. Existing chat APIs are unchanged.

## 0.3.1

- Upgrade to Lean 4.36.0 + Lean 4.35+ module hygiene.

## 0.3.0 — 2026-12-08

- Added typed multimodal `VbmLlm.OpenAI.ContentPart` (`text | imageUrl | inputAudio`), `RequestMessage.userParts`, and optional `Request.modalities` with cache-marker interaction and byte-identical text-only preservation proofs (`880c20d`).

## 0.2.0

- The library is released from the family repository (`lib/vbm-llm`), where its gate, its areas and its signed `vbm-llm/vX.Y.Z` tags now live. It requires `vbm-json` by the relative path `../vbm-json` (released as 0.2.1, with `vbm-simd` 0.2.0): the tree this tag records for its dependencies is a released one. The specification and the proofs are unchanged; the old standalone repository is archived.

## 0.1.0

- The first release, made from the standalone repository.
