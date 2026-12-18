module

/-!
# `VbmMemory.Provenance`: Memory Provenance & Soft-Retraction

Every derived memory artifact — semantic note, Knowledge Graph edge, or
Copy-on-Write procedural delta — carries a non-empty provenance chain of
`(factKey, contentHash)` references anchored in an append-only fact log.

When a source fact is soft-retracted, dependent artifacts are immediately
hidden from active read views without hard-deleting facts or audit records.
-/

namespace VbmMemory.Provenance

@[expose] public section

/-- Identifier of an immutable fact in an append-only fact log. -/
abbrev FactKey := Nat

/-- Append-only log of recorded fact keys. -/
abbrev FactLog := List FactKey

/-- Whether `k` is recorded in `log`. -/
def FactLog.has (log : FactLog) (k : FactKey) : Bool :=
  log.contains k

/-- Append a new fact key to `log`. -/
def FactLog.append (log : FactLog) (k : FactKey) : FactLog :=
  k :: log

/-- The three kinds of derived memory artifacts grounded in a fact log. -/
inductive ArtifactKind where
  | note
  | graphEdge
  | proceduralDelta
  deriving DecidableEq, Repr

/-- One provenance link pointing to an immutable fact. -/
structure ProvenanceRef where
  factKey : FactKey
  contentHash : Nat
  deriving DecidableEq, Repr

/-- Standing of a derived artifact in the read view. -/
inductive Standing where
  | active
  | disputed
  | retracted
  deriving DecidableEq, Repr

/-- A derived memory artifact with its provenance chain and standing. -/
structure DerivedArtifact where
  id : Nat
  kind : ArtifactKind
  sources : List ProvenanceRef
  standing : Standing
  deriving DecidableEq, Repr

/-- An artifact is grounded in `log` iff its provenance chain is non-empty and
every referenced `factKey` exists in `log`. -/
def DerivedArtifact.isGrounded (log : FactLog) (a : DerivedArtifact) : Bool :=
  !a.sources.isEmpty && a.sources.all (fun r => log.has r.factKey)

/-- Keys of source facts that have been soft-retracted or marked disputed. -/
abbrev RetractionSet := List FactKey

/-- Whether any source fact of `a` is in `retracted`. -/
def isSourceRetracted (retracted : RetractionSet) (a : DerivedArtifact) : Bool :=
  a.sources.any (fun r => retracted.contains r.factKey)

/-- Whether `a` is visible in the active read view. -/
def isVisibleInReadView (retracted : RetractionSet) (a : DerivedArtifact) : Bool :=
  (a.standing == .active) && !isSourceRetracted retracted a

/-- The active read view over derived artifacts. -/
def readView (retracted : RetractionSet) (artifacts : List DerivedArtifact) :
    List DerivedArtifact :=
  artifacts.filter (isVisibleInReadView retracted)

/-- Record a soft-retraction for source fact key `k`. -/
def softRetract (retracted : RetractionSet) (k : FactKey) : RetractionSet :=
  k :: retracted

/-- Combined provenance state: append-only `log`, derived `artifacts`, and
`retracted` set. -/
structure ProvenanceState where
  log : FactLog
  artifacts : List DerivedArtifact
  retracted : RetractionSet
  deriving DecidableEq, Repr

/-- A `ProvenanceState` is valid iff every derived artifact is grounded in `log`. -/
def ProvenanceState.Valid (st : ProvenanceState) : Prop :=
  ∀ a, a ∈ st.artifacts → a.isGrounded st.log = true

/-- Soft-retracting a source fact updates only `retracted`, never mutating
`log` or hard-deleting from `artifacts`. -/
def ProvenanceState.retractFact (st : ProvenanceState) (k : FactKey) : ProvenanceState :=
  { st with retracted := softRetract st.retracted k }

/-- Appending a new fact to `log` leaves `artifacts` and `retracted` intact. -/
def ProvenanceState.appendFact (st : ProvenanceState) (k : FactKey) : ProvenanceState :=
  { st with log := st.log.append k }

/-! ## Laws (proofs live in `VbmMemoryProofs.Provenance`) -/

/-- **Memory Provenance:**
In every valid `ProvenanceState`, every derived artifact has a non-empty
provenance chain and every referenced `factKey` is present in `st.log`. -/
def LawMemoryProvenance : Prop :=
  ∀ (st : ProvenanceState) (a : DerivedArtifact),
    st.Valid → a ∈ st.artifacts →
    a.sources ≠ [] ∧ ∀ r, r ∈ a.sources → st.log.has r.factKey = true

/-- **Soft-Retraction Propagates Without Hard-Deleting:**
Soft-retracting a source fact key `k`:
1. Preserves `st.log` and `st.artifacts` verbatim (zero hard-deletion).
2. Preserves `ProvenanceState.Valid`.
3. Immediately removes every artifact citing `k` from `readView`. -/
def LawRetractionPropagates : Prop :=
  ∀ (st : ProvenanceState) (k : FactKey),
    st.Valid →
    let st' := st.retractFact k
    st'.log = st.log ∧
    st'.artifacts = st.artifacts ∧
    st'.Valid ∧
    ∀ a, a ∈ st'.artifacts → (∃ r, r ∈ a.sources ∧ r.factKey = k) →
      a ∉ readView st'.retracted st'.artifacts

/-- **Disputed & Retracted Artifacts Hidden:**
No artifact with standing `.disputed` or `.retracted` ever appears in `readView`. -/
def LawDisputedHiddenFromReadView : Prop :=
  ∀ (retracted : RetractionSet) (artifacts : List DerivedArtifact) (a : DerivedArtifact),
    a ∈ readView retracted artifacts → a.standing = .active

/-- **Append-Only Preserves Grounding:**
Appending a new fact to `FactLog` preserves `DerivedArtifact.isGrounded` for
every existing artifact. -/
def LawAppendPreservesGrounded : Prop :=
  ∀ (log : FactLog) (k : FactKey) (a : DerivedArtifact),
    a.isGrounded log = true →
    a.isGrounded (log.append k) = true

end

end VbmMemory.Provenance
