# Changelog

## 0.3.0

- Add `Relative.cut` for caller-supplied score representations. Prove maximum attainment and dominance, stable filtering, and best-item retention under a non-increasing scale.

## 0.2.0

- Add opt-in lossless batching of ordered candidates with caller-defined costs. Prove exact reconstruction, nonempty batches and the singleton exception to the budget bound.

## 0.1.0

- Initial release of `vbm-rank` in `lib/vbm-rank`:
  - Core types (`VbmRank.Types`): `DocId`, `Refusal`, `Limits`, `RrfConfig`, `RankedItem`, `Channel`, `CutoffConfig` with total validated constructors.
  - Exact `Rat`/`Nat` Reciprocal Rank Fusion (`VbmRank.Rrf`, `VbmRankProofs.Rrf`): `rrfTerm`, `rrfFuseLists`, `fuseRrf`, positivity, strict antitonicity, and deterministic tie-breaking proofs.
  - Multi-channel weighted ranking and cutoffs (`VbmRank.MultiChannel`, `VbmRankProofs.MultiChannel`): `weightedCombine`, `applyCutoff`, `rankMultiChannel`, non-negativity, `minScore`/`topK` bounds, refusal, and sortedness proofs.
  - Obligation ledger (`VbmRankProofs.Ledger` / `docs/proof-ledger.md`) with 10/10 proved claims and Tier 1 gate (`scripts/tier1.sh`).
