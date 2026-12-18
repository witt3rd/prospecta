module

public import VbmMemory.Scope

/-! # Core types for `vbm-docstore`

Pure data definitions for the reverse-delta versioned document store:
document identifiers, revision numbers, SHA-256 digests, reverse-delta
operations, versioned entries, the store container, named limits, and
typed refusals. -/

namespace VbmDocstore

@[expose] public section

/-- Opaque document identifier. -/
abbrev DocId := String

/-- Revision number (`0` = absent, `1` = initial committed revision). -/
abbrev Rev := Nat

/-- Raw document content bytes. -/
abbrev Content := ByteArray

instance : Repr ByteArray where
  reprPrec b _ := s!"ByteArray(size={b.size})"

/-- 32-byte SHA-256 content digest. -/
structure Digest where
  bytes : ByteArray
  deriving Repr

instance : BEq Digest where
  beq a b := a.bytes.data == b.bytes.data

instance : DecidableEq Digest := fun a b =>
  if h : a.bytes.data = b.bytes.data then
    isTrue (by
      cases a with | mk ba =>
      cases b with | mk bb =>
      cases ba; cases bb; simp_all)
  else
    isFalse (by
      intro hEq
      apply h
      cases hEq
      rfl)

/-- Maximum document payload size in bytes (16 MiB). -/
def maxDocBytes : Nat := 16 * 1024 * 1024

/-- Maximum number of operations in a single reverse delta. -/
def maxDeltaOps : Nat := 65536

/-- Maximum number of retained historical reverse-delta versions per document. -/
def maxHistoryDepth : Nat := 4096

/-- A single reverse-delta edit operation transforming newer content back to older content. -/
inductive DeltaOp where
  | copy (offset len : Nat)
  | insert (bytes : ByteArray)
  deriving Repr

instance : DecidableEq DeltaOp := fun a b =>
  match a, b with
  | .copy o1 l1, .copy o2 l2 =>
    if h : o1 = o2 ∧ l1 = l2 then isTrue (by simp [h.1, h.2])
    else isFalse (by intro hEq; cases hEq; exact h ⟨rfl, rfl⟩)
  | .insert b1, .insert b2 =>
    if h : b1.data = b2.data then
      isTrue (by cases b1; cases b2; simp_all)
    else isFalse (by intro hEq; cases hEq; exact h rfl)
  | .copy _ _, .insert _ => isFalse (by intro h; cases h)
  | .insert _, .copy _ _ => isFalse (by intro h; cases h)

/-- A reverse delta reconstructing an older revision from its immediate successor. -/
structure ReverseDelta where
  targetRev : Rev
  expectedLen : Nat
  targetDigest : Digest
  ops : List DeltaOp
  deriving DecidableEq, Repr

/-- A historical version record storing the reverse delta back to `rev`. -/
structure DocVersion where
  rev : Rev
  digest : Digest
  delta : ReverseDelta
  deriving DecidableEq, Repr

/-- Current state of a versioned document in a given `VbmMemory.Scope`. -/
structure DocEntry where
  id : DocId
  scope : VbmMemory.Scope
  headRev : Rev
  headContent : Content
  headDigest : Digest
  history : List DocVersion
  deriving Repr

/-- The document store: a finite list of scoped document entries. -/
structure Store where
  entries : List DocEntry
  deriving Repr

/-- Empty document store. -/
def Store.empty : Store := { entries := [] }

/-- Typed refusals for all `vbm-docstore` operations. -/
inductive Refusal where
  | revConflict (expected actual : Rev)
  | notFound (id : DocId)
  | digestMismatch (expected actual : Digest)
  | invalidDelta (reason : String)
  | limitExceeded (what : String)
  deriving DecidableEq, Repr

end

end VbmDocstore
