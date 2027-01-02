# vbm-rank

Reciprocal rank fusion (RRF), multi-channel weighted ranking, deterministic tie-breaking, and score cutoffs in exact `Rat`/`Nat` arithmetic, **proved in Lean 4** with an `Init`-only core.

> **Status: incubating (`0.3.0`).** Unscored in the public registry yet; what is proved and what is trusted is recorded in [`docs/proof-ledger.md`](docs/proof-ledger.md) and [`docs/trust-ledger.md`](docs/trust-ledger.md).

## Why it exists

Retrieval and search pipelines combine ranked lists from multiple channels (BM25, vector similarity, metadata signals), apply channel weights, filter by score cutoffs, and cap output to `topK`. Floating-point accumulation and non-deterministic tie-breaking cause subtle ranking drift across platforms and channel orderings.

`vbm-rank` implements RRF and multi-channel weighted ranking in exact rational arithmetic (`Rat`) with total, limit-checked entry points and deterministic descending-score / ascending-`DocId` tie-breaking.

## Modules

- `VbmRank.Relative`: `cut` filters against a scaled maximum without changing input order. Supply zero, comparison, scaling, totality and transitivity. No conversion to floating point is required.
- `VbmRank.Batch`: `splitBatches` preserves every ranked item in order, keeping an oversized item alone. Supply the cost function and budget in the same units.
- `VbmRank.Types`: `DocId`, `Refusal`, `Limits`, `RrfConfig`, `RankedItem`, `Channel`, `CutoffConfig` with validated smart constructors (`RrfConfig.make`, `Channel.make`, `CutoffConfig.make`).
- `VbmRank.Rrf`: exact `rrfTerm`, `addScore`, `accumulateList`, `rrfFuseLists`, `sortRankedItems`, and limit-checked `fuseRrf`.
- `VbmRank.MultiChannel`: `totalWeight`, `weightedCombine`, `applyCutoff` (`minScore` + `topK`), and limit-checked `rankMultiChannel`.
- `VbmRankProofs.*`: machine-checked proofs of RRF positivity and monotonicity, non-negativity of weighted accumulation, cutoff `minScore` and `topK` bounds, deterministic `itemLe` sortedness, refusal behavior, and non-vacuity witnesses.

## Build and check

```sh
cd lib/vbm-rank
lake build VbmRank VbmRankProofs
scripts/tier1.sh
```

`scripts/tier1.sh` enforces forbidden-construct checks (`sorry`, `admit`, `axiom`, `unsafe`, `implemented_by`, `csimp`), `Init`-only imports for `VbmRank`, zero-warning builds (`warningAsError := true`), the axiom gate, trust ledger, proof replay (`land-lean recheck`), and the obligation ledger (`land-lean ledger`).

## License

Apache-2.0. See [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE).
