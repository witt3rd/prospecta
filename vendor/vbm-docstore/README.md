# vbm-docstore

A pure Lean 4 specification and reference algebra for a reverse-delta versioned document store with Compare-And-Swap (`expected_rev`) conflict safety and FIPS 180-4 SHA-256 content-digest integrity.

> **Status: incubating (v0.2.0).** Built from source inside the `vbm` family hub (`lib/vbm-docstore`).

## Modules

- `VbmDocstore.Types`: `DocId`, `Rev`, `Content`, `Digest`, `DeltaOp`, `ReverseDelta`, `DocVersion`, `DocEntry`, `Store`, named limits (`maxDocBytes`, `maxDeltaOps`, `maxHistoryDepth`), and typed `Refusal` errors (`revConflict`, `notFound`, `digestMismatch`, `invalidDelta`, `limitExceeded`).
- `VbmDocstore.Delta`: pure FIPS 180-4 `sha256`, `verifyDigest`, `diffReverse`, and `applyReverse`.
- `VbmDocstore.Store`: scoped lookup (`findEntry`, `currentRev`, `get`), historical reconstruction (`getRev`, `walkHistory`), and CAS `expected_rev` transitions (`put`).

- `VbmDocstore.Access`: check a trusted policy for the authenticated actor before reading a revision or submitting a write. Author attribution is separate. Direct low-level store calls do not enforce policy.

## What is proved

Only claims marked `proved` in [`docs/proof-ledger.md`](docs/proof-ledger.md) are verified by Lean's kernel (6 proved, 0 open, 0 limit):

- **Reverse-delta invertibility** (`VbmDocstoreProofs.Delta`): `diffReverse_applyReverse_exact`.
- **Digest integrity** (`VbmDocstoreProofs.Delta`): `applyReverse_digest_integrity`, `verifyDigest_ok_iff`.
- **CAS conflict safety** (`VbmDocstoreProofs.Store`): `put_cas_conflict_refused`, `put_cas_succeeds_advances`.
- **Read after write** (`VbmDocstoreProofs.Store`): `put_getRev_roundtrip`.
- **Actor authority** (`VbmDocstoreProofs.Access`): `denied_read`, `denied_write`, `author_independent`, `write_authority`, `actor_roundtrip`.
- **History monotonicity & non-interference** (`VbmDocstoreProofs.Store`): `put_history_monotonic`, `put_non_interference`.

## Documentation

- **Specification:** [`docs/spec.md`](docs/spec.md)
- **Proof ledger:** [`docs/proof-ledger.md`](docs/proof-ledger.md)
- **Trust ledger:** [`docs/trust-ledger.md`](docs/trust-ledger.md)

## Build and test

```sh
mise exec -- scripts/tier1.sh
```

`scripts/tier1.sh` runs the forbidden-construct scan, import-isolation scan, pipefail lint, zero-warning build, axiom audit, trust ledger, proof recheck, and obligation ledger.

## Licence

Apache-2.0: [`LICENSE`](LICENSE), [`NOTICE`](NOTICE).
