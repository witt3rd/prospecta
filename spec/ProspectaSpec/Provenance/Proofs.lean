module

public import ProspectaSpec.Provenance.Types

@[expose] public section

namespace ProspectaSpec.Provenance

theorem non_active_hidden (retracted : List String) (item : DerivedItem)
    (h : item.standing ≠ .active) :
    isVisible retracted item = false := by
  cases hs : item.standing <;> simp [isVisible, hs] at h ⊢

theorem retracted_source_hides_item (retracted : List String) (item : DerivedItem)
    (r : ProvenanceRef) (hmem : r ∈ item.provenance) :
    isVisible (softRetract retracted r.sourceKey) item = false := by
  have hany : isSourceRetracted (softRetract retracted r.sourceKey) item = true := by
    unfold isSourceRetracted softRetract
    exact List.any_eq_true.mpr ⟨r, hmem, by simp⟩
  simp [isVisible, hany]

theorem soft_retract_monotone (retracted : List String) (k : String) (item : DerivedItem)
    (h : isVisible retracted item = false) :
    isVisible (softRetract retracted k) item = false := by
  cases hs : item.standing
  · simp [isVisible, hs] at h ⊢
    unfold isSourceRetracted at h ⊢
    unfold softRetract
    rcases List.any_eq_true.mp h with ⟨r, hr, hcont⟩
    refine List.any_eq_true.mpr ⟨r, hr, ?_⟩
    simp only [List.contains_eq_mem, decide_eq_true_eq, List.mem_cons] at hcont ⊢
    exact Or.inr hcont
  · simp [isVisible, hs]
  · simp [isVisible, hs]

/-- Non-vacuity witness: soft-retracting a source key hides the dependent item. -/
example :
    let item : DerivedItem :=
      { id := "note-1", standing := .active, provenance := [{ sourceKey := "src-1", contentHash := "h1" }] }
    isVisible [] item = true ∧ isVisible (softRetract [] "src-1") item = false := by
  decide

end ProspectaSpec.Provenance
