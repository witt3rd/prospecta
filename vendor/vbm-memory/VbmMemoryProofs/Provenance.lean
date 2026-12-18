module

public import VbmMemory.Provenance

/-!
# `VbmMemoryProofs.Provenance`: Proofs of memory provenance & soft-retraction
-/

namespace VbmMemory.Provenance

@[expose] public section

theorem lawMemoryProvenance : LawMemoryProvenance := by
  intro st a hvalid hmem
  have hg := hvalid a hmem
  unfold DerivedArtifact.isGrounded at hg
  simp only [Bool.and_eq_true, Bool.not_eq_true', List.isEmpty_eq_false_iff,
    List.all_eq_true] at hg
  constructor
  · intro hemp
    exact hg.1 hemp
  · intro r hr
    exact hg.2 r hr

theorem lawRetractionPropagates : LawRetractionPropagates := by
  intro st k hvalid
  refine ⟨rfl, rfl, hvalid, ?_⟩
  intro a _ ⟨r, hr, hkey⟩ hview
  unfold readView isVisibleInReadView isSourceRetracted ProvenanceState.retractFact
    softRetract at hview
  rw [List.mem_filter] at hview
  have hnot : (a.sources.any (fun r => (k :: st.retracted).contains r.factKey)) = false := by
    simp only [Bool.and_eq_true, Bool.not_eq_true'] at hview
    exact hview.2.2
  have hany : (a.sources.any (fun r => (k :: st.retracted).contains r.factKey)) = true := by
    rw [List.any_eq_true]
    exact ⟨r, hr, by simp [hkey]⟩
  rw [hany] at hnot
  cases hnot

theorem lawDisputedHiddenFromReadView : LawDisputedHiddenFromReadView := by
  intro retracted artifacts a hmem
  unfold readView isVisibleInReadView at hmem
  rw [List.mem_filter] at hmem
  simp only [Bool.and_eq_true, beq_iff_eq] at hmem
  exact hmem.2.1

theorem lawAppendPreservesGrounded : LawAppendPreservesGrounded := by
  intro log k a hg
  unfold DerivedArtifact.isGrounded at hg ⊢
  simp only [Bool.and_eq_true, List.all_eq_true] at hg ⊢
  refine ⟨hg.1, ?_⟩
  intro r hr
  have hhas := hg.2 r hr
  unfold FactLog.has at hhas; unfold FactLog.has FactLog.append
  simp at hhas ⊢; exact Or.inr hhas

/-! ## Non-vacuity witness -/

example :
    let a : DerivedArtifact := {
      id := 1, kind := .graphEdge,
      sources := [{ factKey := 42, contentHash := 99 }],
      standing := .active
    }
    a.isGrounded [42] = true ∧
    isVisibleInReadView (softRetract [] 42) a = false := by
  decide

end

end VbmMemory.Provenance
