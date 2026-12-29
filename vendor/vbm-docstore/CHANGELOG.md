# Changelog

## 0.2.0

- Add actor-mediated revision reads and CAS writes using the generic `VbmAuthority` policy in the `vbm-memory` dependency. The caller authenticates the actor separately from claimed authorship.
- Prove exact readback at the returned revision, denial without mutation, and attribution independence. The raw store remains a pure algebra, not an authentication boundary.
- Update the Lean toolchain to 4.37.0.

## 0.1.0

- Initial incubating release of `vbm-docstore`: reverse-delta versioned document store specification (`docs/spec.md`), Lean 4 `module` implementation (`VbmDocstore.Types`, `VbmDocstore.Delta`, `VbmDocstore.Store`) over `Init` and `VbmMemory.Scope`.
- Pure FIPS 180-4 SHA-256 digest verification, reverse-delta `diffReverse`/`applyReverse`, and CAS `expected_rev` store transitions (`get`, `getRev`, `put`).
- Machine-checked proofs (`VbmDocstoreProofs`): reverse-delta invertibility, SHA-256 digest integrity, CAS conflict safety, and history monotonicity/non-interference with non-vacuity witnesses (4/4 ledger claims proved).
