module

public import VbmMemory.Scope
public import VbmMemory.Note
public import VbmMemory.Bank
public import VbmMemory.Attach
public import VbmMemory.Privacy
public import VbmMemory.Provenance
public import VbmMemory.Procedural
import VbmMemoryProofs.Note
import VbmMemoryProofs.Bank
import VbmMemoryProofs.Attach
import VbmMemoryProofs.Privacy
import VbmMemoryProofs.Provenance
import VbmMemoryProofs.Procedural

/-! # Non-vacuity witnesses for `VbmMemoryProofs`

Concrete examples showing the hypotheses of the conditional theorems in
`Bank`, `Attach`, `Privacy`, `Provenance`, and `Procedural` are satisfiable. -/

namespace VbmMemoryProofs

open VbmMemory

@[expose] public section

/-! ### Bank & Attach witnesses -/

/-- Witness: `retain_keeps`, `eligible_sound`, `eligible_complete`, and `retainDerived_cites` hypotheses hold. -/
example :
    n0 ∈ one.notes ∧
    n0 ∈ (one.retain n1).notes ∧
    n0 ∈ one.eligible [Scope.domain "d"] ∧
    (one.retainDerived ⟨2, .cls "x", "t", [0]⟩).isSome = true := by
  refine ⟨by decide, retain_keeps one _ n0 (by decide),
    eligible_complete one [Scope.domain "d"] n0 (by decide) (by decide), by decide⟩

/-- Witness: `worker_no_identity_scope`, `identity_scope_of_some`, `write_confined`, and `worker_cannot_write_identity` hypotheses hold. -/
example :
    let w : Attach := ⟨"x", none, ["d"]⟩
    let k : Attach := ⟨"x", some "i", []⟩
    let nDom : Note := ⟨0, .domain "d", "s", []⟩
    let nId : Note := ⟨1, .identity "i", "s", []⟩
    w.identity = none ∧
    Scope.identity "i" ∉ w.scopes ∧
    k.identity = some "i" ∧
    Scope.identity "i" ∈ k.scopes ∧
    w.retain empty nDom = some (empty.retain nDom) ∧
    w.retain empty nId = none := by
  refine ⟨rfl, worker_no_identity_scope ⟨"x", none, ["d"]⟩ rfl "i",
    rfl, identity_scope_of_some ⟨"x", some "i", []⟩ "i" rfl, rfl,
    worker_cannot_write_identity ⟨"x", none, ["d"]⟩ empty ⟨1, .identity "i", "s", []⟩ "i" rfl rfl⟩

/-! ### Privacy witnesses -/

/-- Witness: `lawMemoryNonInterference`, `lawConfinedNoLeak`, `lawPluginOnlyTenant`, and `lawRevokedOrUnrecordedInactive` hypotheses hold. -/
example :
    let ps : List Privacy.Principal := [.user 1]
    let p : Privacy.Principal := .plugin 7
    let items : List Privacy.MemoryItem :=
      [⟨1, .confined ps, 10⟩, ⟨2, .project 5, 20⟩, ⟨3, .tenant, 30⟩]
    ps.contains p = false ∧
    Privacy.channelView .recall (fun _ => false) (fun _ => []) [] p items = [⟨3, .tenant, 30⟩] ∧
    (Privacy.Grant.mk (.confined ps) .tenant p 1 true).isActive (fun _ => true) = false := by
  refine ⟨by decide, by decide, (Privacy.lawRevokedOrUnrecordedInactive _ _).1 rfl⟩

/-! ### Provenance witnesses -/

/-- Witness: `lawMemoryProvenance`, `lawRetractionPropagates`, `lawDisputedHiddenFromReadView`, and `lawAppendPreservesGrounded` hypotheses hold. -/
example :
    let a : Provenance.DerivedArtifact :=
      { id := 1, kind := .graphEdge, sources := [{ factKey := 42, contentHash := 99 }], standing := .active }
    let st : Provenance.ProvenanceState := { log := [42], artifacts := [a], retracted := [] }
    st.Valid ∧
    a ∈ Provenance.readView st.retracted st.artifacts ∧
    a ∉ Provenance.readView (st.retractFact 42).retracted (st.retractFact 42).artifacts ∧
    a.isGrounded (st.log.append 99) = true := by
  have hv : ({ log := [42], artifacts := [{ id := 1, kind := .graphEdge, sources := [{ factKey := 42, contentHash := 99 }], standing := .active }], retracted := [] } : Provenance.ProvenanceState).Valid := by
    intro x hx
    simp only [List.mem_cons, List.not_mem_nil, or_false] at hx
    subst hx
    decide
  refine ⟨hv, by decide, ?_, Provenance.lawAppendPreservesGrounded [42] 99 _ (by decide)⟩
  exact (Provenance.lawRetractionPropagates _ 42 hv).2.2.2 _ List.mem_cons_self ⟨⟨42, 99⟩, List.mem_cons_self, rfl⟩

/-! ### Procedural witnesses -/

/-- Witness: `lawSiblingIsolated` and `lawPromoteEnforcesFourGates` hypotheses hold. -/
example :
    let base : Procedural.BaseTemplate := { roleId := 1, kind := .skill, version := 1, contentHash := 10 }
    let st : Procedural.CoWState := { base := base, overlays := fun _ => [] }
    let delta : Procedural.ProceduralDelta :=
      { deltaId := 2, projectId := 5, kind := .skill, sourceScopes := [.project 5], contentHash := 20 }
    let ev : Procedural.PromotionEvidence := {
      delta := delta
      baseReserved := [1, 2]
      candidateReserved := [1, 2, 3]
      baseFloor := .medium
      candidateFloor := .serious
      hasBypass := false
      holdout := { metadataComplete := true, factRecorded := true, matchesStored := true,
                   hashMatches := true, passed := true, holdoutCount := 10, failedCases := 0 }
      grantDecision := { metadataComplete := true, factRecorded := true, authorizedDecider := true,
                         matchesStored := true, approved := true, revoked := false,
                         overlayMatches := true, hashMatches := true, targetScopeMatches := true }
    }
    (Procedural.learnLocal st 5 delta).base = st.base ∧
    (Procedural.promoteProcedure st ev).isSome = true := by
  refine ⟨(Procedural.lawSiblingIsolated _ 5 6 _).1, by decide⟩

end

end VbmMemoryProofs
