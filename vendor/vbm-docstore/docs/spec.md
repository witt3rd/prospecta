# `vbm-docstore` Specification

`vbm-docstore` is a pure Lean 4 specification and reference algebra for a reverse-delta versioned document store with Compare-And-Swap (`expected_rev`) conflict safety and SHA-256 content-digest integrity.

Scope: pure data and total functions over `Init` and `VbmMemory` (`Scope`). No filesystem I/O, no network, no allocator across an ABI, no floating-point math.

## Actor boundary

The actor-facing store uses `VbmAuthority` over the exact `(Scope, DocId)` and operation (`read` or `write`). The caller supplies a trusted policy and an authenticated principal separately from the claimed author. Denial returns no revision, contents or conflict details and leaves the store unchanged. Authorized operations use the existing CAS and historical-read algebra. A successful write reads back exactly the submitted bytes under unchanged read authority. Writing does not confer read authority. Attribution on a successful write distinguishes the actor from the claimed author; it does not modify policy. The raw store algebra below is not an authenticated service.

## 1. Domain & Types

- **`DocId`**: opaque document identifier (`String`).
- **`Rev`**: revision number (`Nat`). Revision `0` denotes an absent document; the first created revision is `1`, incrementing by `1` on each committed write.
- **`Digest`**: 32-byte SHA-256 content digest (`ByteArray` of length `32`, or hex-encoded representation at boundaries), paired with a total verification predicate.
- **`Content`**: raw document bytes (`ByteArray`).
- **`DeltaOp`**: a reverse-delta edit operation transforming a newer `Content` back to its immediate predecessor:
  - `copy (offset len : Nat)`: copy `len` bytes starting at `offset` from the newer content.
  - `insert (bytes : ByteArray)`: emit literal `bytes` from the reverse patch.
- **`ReverseDelta`**: a sequence of `DeltaOp`s together with the expected pre-image length, target `Rev`, and pre-image `Digest`.
- **`DocVersion`**: a stored historical version record containing `rev : Rev`, `digest : Digest`, and `delta : ReverseDelta` (or full snapshot at `rev = 1` / head).
- **`DocEntry`**: current state of a single document scoped by `VbmMemory.Scope`:
  - `id : DocId`
  - `scope : VbmMemory.Scope`
  - `headRev : Rev`
  - `headContent : Content`
  - `headDigest : Digest`
  - `history : List DocVersion` (reverse deltas from `headRev - 1` down to `1`)
- **`Store`**: finite map/list of `DocEntry` records keyed by `(VbmMemory.Scope, DocId)`.
- **`Refusal`**: typed error sum covering:
  - `revConflict (expected actual : Rev)`: CAS `expected_rev` did not match `headRev`.
  - `notFound (id : DocId)`: requested document or revision does not exist.
  - `digestMismatch (expected actual : Digest)`: content failed SHA-256 verification.
  - `invalidDelta (reason : String)`: reverse-delta application exceeded bounds or failed length/digest check.
  - `limitExceeded (what : String)`: named limit exceeded.

## 2. Named Limits

- `maxDocBytes : Nat := 16 * 1024 * 1024` (16 MiB maximum document payload size).
- `maxDeltaOps : Nat := 65536` (maximum operations in a single `ReverseDelta`).
- `maxHistoryDepth : Nat := 4096` (maximum retained reverse-delta chain length per document).

## 3. Core Operations

1. **Reverse-delta algebra (`Delta`)**:
   - `diffReverse (old new : Content) : Except Refusal ReverseDelta`
   - `applyReverse (new : Content) (d : ReverseDelta) : Except Refusal Content`
2. **CAS versioned store transitions (`Store`)**:
   - `get (s : Store) (scope : VbmMemory.Scope) (id : DocId) : Except Refusal DocEntry`
   - `getRev (s : Store) (scope : VbmMemory.Scope) (id : DocId) (rev : Rev) : Except Refusal Content`
   - `put (s : Store) (scope : VbmMemory.Scope) (id : DocId) (expectedRev : Rev) (content : Content) : Except Refusal (Store × Rev)`

## 4. Proof Obligations

1. **Reverse-delta invertibility**: For any `old` and `new` within limits, `applyReverse new (diffReverse old new) = ok old` (exact round-trip reconstruction).
2. **Digest integrity**: `applyReverse` succeeds only when the reconstructed content's digest matches the recorded pre-image `Digest`.
3. **CAS conflict safety**: `put s scope id expectedRev content` succeeds if and only if the current revision of `(scope, id)` equals `expectedRev` (with `0` for absent documents), and on success advances `headRev` to `expectedRev + 1`.
4. **History monotonicity & non-interference**: `put` on `(scope, id)` preserves all other `(scope', id') ≠ (scope, id)` entries and appends to the reverse-delta history without dropping prior revisions.
5. **Non-vacuity**: Every theorem with preconditions carries a concrete witness demonstrating that the preconditions are satisfiable.
