# vbm-rank: specification

Status: written BEFORE implementation (hub guideline: spec first).

## Purpose
Reciprocal rank fusion (RRF), multi-channel weighted ranking, deterministic tie-breaking, and score cutoffs in exact rational arithmetic.

## Core first
`VbmRank` imports Lean's `Init` only (enforced by Tier 1). It uses `Nat`, `Int`, `Rat`, `String`, `List`, and `Except`.

## Conventions
- All definitions live in namespace `VbmRank`.
- Every operation is total; invalid parameters return `Except.error Refusal` (never panic, never silently clamp invalid bounds).
- All scores and weights are exact `Rat` values (no floating-point arithmetic, no rounding drift).
- Ranks within a ranked list are 1-based `Nat` indices (`1 ≤ rank`) or 0-based positions converted consistently (`rank = idx + 1`).
- Deterministic tie-breaking: when two items have equal fused or weighted scores, ties are broken deterministically by `DocId` lexicographical order (`a.id ≤ b.id`).

## Types

### `DocId`
```lean
abbrev DocId := String
```
Opaque document identifier used as the merge key and deterministic tie-breaker.

### `Refusal`
```lean
inductive Refusal where
  | emptyChannels
  | zeroRrfK
  | negativeWeight (channel : String) (weight : Rat)
  | allWeightsZero
  | negativeCutoff (cutoff : Rat)
  | inputExceedsLimit (count maxItems : Nat)
```
Typed refusal for invalid RRF parameters, invalid channel weights, invalid cutoffs, or inputs exceeding configured limits.

### `Limits`
```lean
structure Limits where
  maxChannels : Nat       -- default 64
  maxItemsPerChannel : Nat -- default 10000
  maxOutputItems : Nat    -- default 10000
```
`Limits.default` provides bounded resource limits for untrusted inputs.

### `RrfConfig`
```lean
structure RrfConfig where
  k : Nat
  valid_pos : 0 < k
```
Validated RRF smoothing constant `k > 0`, constructed via `RrfConfig.make (k : Nat) : Except Refusal RrfConfig`.

### `RankedItem`
```lean
structure RankedItem where
  id : DocId
  score : Rat
```
A document identifier paired with its exact `Rat` score.

### `Channel`
```lean
structure Channel where
  name : String
  weight : Rat
  items : List RankedItem
  weight_nonneg : 0 ≤ weight
```
A named retrieval channel with a validated non-negative exact `Rat` weight (`0 ≤ weight`) and its ranked item list, constructed via `Channel.make`.

### `CutoffConfig`
```lean
structure CutoffConfig where
  minScore : Rat
  topK : Option Nat
  valid_nonneg : 0 ≤ minScore
```
Validated score cutoff (`0 ≤ minScore`) and optional `topK` cap, constructed via `CutoffConfig.make`.

## Modules and properties

1. **Core Types (`VbmRank.Types`)**:
   - `RrfConfig.make` refuses `k = 0` with `.zeroRrfK` and accepts `k > 0`.
   - `Channel.make` refuses negative weights (`weight < 0`) with `.negativeWeight`.
   - `CutoffConfig.make` refuses negative `minScore` (`minScore < 0`) with `.negativeCutoff`.
   - `Limits.default` has exact positive bounds `(64, 10000, 10000)`.

2. **Reciprocal Rank Fusion (`VbmRank.Rrf`, `VbmRankProofs.Rrf`)**:
   - Exact RRF term `rrfTerm (cfg : RrfConfig) (rank : Nat) : Rat := 1 / ((cfg.k + rank : Nat) : Rat)`.
   - Positivity: for any `cfg : RrfConfig` and `rank : Nat`, `0 < rrfTerm cfg rank`.
   - Monotonicity: for `rank₁ ≤ rank₂`, `rrfTerm cfg rank₂ ≤ rrfTerm cfg rank₁` (and strictly decreasing for `rank₁ < rank₂`).
   - Deterministic sorting & tie-breaking: fused output is sorted in descending score order, with equal-score ties ordered by ascending `DocId`.

3. **Multi-Channel Weighted Ranking & Cutoffs (`VbmRank.MultiChannel`, `VbmRankProofs.MultiChannel`)**:
   - Multi-channel weighted sum across validated channels, refusing empty channel lists (`.emptyChannels`) or all-zero weights (`.allWeightsZero`).
   - Non-negativity: weighted scores of non-negative item scores with non-negative channel weights remain non-negative.
   - Cutoff filtering: every retained item satisfies `cutoff.minScore ≤ item.score`, and `topK` caps the output length (`result.length ≤ k`).
   - Deterministic tie-breaking: output ordering is total, deterministic, and independent of channel permutation.

4. **Budgeted batching (`VbmRank.Batch`)**: `splitBatches` greedily packs consecutive items by a caller-supplied natural cost and budget. Flattening returns the original ranked list, with no empty batch and no over-budget batch containing more than one item. This contract does not certify cost estimates or provider acceptance.

5. **Relative score cut (`VbmRank.Relative`)**: given a total preorder, zero and caller-defined scaling, every nonempty list has an attained maximum (last representation on ties). Keep the whole list for a nonpositive maximum or factor. Otherwise keep exactly the items at or above the scaled maximum, in order with duplicates. A non-increasing scale on positive maxima preserves a best item. No normalization or rounding rule is assumed.
