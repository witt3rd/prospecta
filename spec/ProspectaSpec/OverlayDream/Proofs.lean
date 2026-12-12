module

public import ProspectaSpec.OverlayDream.Types
import ProspectaSpec.AclPolicy.Proofs

@[expose] public section

namespace ProspectaSpec.OverlayDream

open ProspectaSpec.AclPolicy
open ProspectaSpec.Provenance

theorem promote_requires_all_four_gates (att : PromotionAttestation) :
    canPromoteOverlay att = true ↔
      att.sanitized = true ∧ att.floorPreserved = true ∧
      att.evalCertified = true ∧ att.grantRecorded = true := by
  cases att
  simp [canPromoteOverlay, Bool.and_eq_true, and_assoc]

theorem nextWatermark_ge_init (watermark : Nat) (items : List RollupItem) :
    watermark ≤ nextWatermark watermark items := by
  unfold nextWatermark
  induction items generalizing watermark with
  | nil => exact Nat.le_refl watermark
  | cons x xs ih =>
    simp only [List.foldl_cons]
    exact Nat.le_trans (Nat.le_max_left watermark x.seq) (ih (max watermark x.seq))

theorem nextWatermark_ge_mem (watermark : Nat) (items : List RollupItem) :
    ∀ x ∈ items, x.seq ≤ nextWatermark watermark items := by
  unfold nextWatermark
  induction items generalizing watermark with
  | nil => intro x hx; cases hx
  | cons y ys ih =>
    intro x hx
    simp only [List.foldl_cons, List.mem_cons] at hx ⊢
    rcases hx with rfl | hmem
    · exact Nat.le_trans (Nat.le_max_right watermark x.seq) (nextWatermark_ge_init (max watermark x.seq) ys)
    · exact ih (max watermark y.seq) x hmem

theorem watermark_idempotent (f : AclFilter) (retracted : List String)
    (watermark : Nat) (items : List RollupItem)
    (h : ∀ x ∈ items, x.seq ≤ watermark) :
    eligibleRollupItems f retracted watermark items = [] ∧
    nextWatermark watermark (eligibleRollupItems f retracted watermark items) = watermark := by
  have hempty : eligibleRollupItems f retracted watermark items = [] := by
    unfold eligibleRollupItems
    rw [List.filter_eq_nil_iff]
    intro x hx
    have hle := h x hx
    have hnot : ¬ (watermark < x.seq) := Nat.not_lt.mpr hle
    simp [hnot]
  exact ⟨hempty, by simp [hempty, nextWatermark]⟩

/-- True rollup idempotence: advancing `watermark` via `nextWatermark watermark items`
    makes a subsequent `eligibleRollupItems` pass over `items` return `[]` and preserve the watermark. -/
theorem rollup_idempotent (f : AclFilter) (retracted : List String)
    (watermark : Nat) (items : List RollupItem) :
    let w' := nextWatermark watermark items
    eligibleRollupItems f retracted w' items = [] ∧
    nextWatermark w' (eligibleRollupItems f retracted w' items) = w' :=
  watermark_idempotent f retracted (nextWatermark watermark items) items
    (nextWatermark_ge_mem watermark items)

theorem foldScope_no_widening (f : AclFilter) (hShared : f.allowShared = true) :
    ∀ (items : List RollupItem),
      canRead f (foldScope items) = true →
      ∀ x ∈ items, canRead f x.scope = true
  | [], _, _, hx => by cases hx
  | [y], h, x, hx => by
      simp only [List.mem_singleton] at hx
      subst hx
      simpa [foldScope] using h
  | y :: z :: rest, h, x, hx => by
      simp only [foldScope] at h
      have hleft := strictScopeMeet_monotone_left f y.scope (foldScope (z :: rest)) hShared h
      have hright := strictScopeMeet_monotone_right f y.scope (foldScope (z :: rest)) hShared h
      cases hx with
      | head => exact hleft
      | tail _ hmem => exact foldScope_no_widening f hShared (z :: rest) hright x hmem

theorem foldProvenance_no_fabrication (items : List RollupItem) (r : ProvenanceRef)
    (hr : r ∈ foldProvenance items) :
    ∃ x ∈ items, r ∈ x.provenance := by
  simpa [foldProvenance, List.mem_flatMap] using hr

/-- Non-vacuity witness: all four gates must pass to promote an overlay. -/
example :
    canPromoteOverlay { sanitized := true, floorPreserved := true, evalCertified := true, grantRecorded := true } = true ∧
    canPromoteOverlay { sanitized := true, floorPreserved := true, evalCertified := false, grantRecorded := true } = false := by
  decide

/-- Non-vacuity witness: `rollup_idempotent` and `foldScope_no_widening` on a non-empty rollup batch. -/
example :
    let f : AclFilter := { principal := "alice", authorizedScopes := ["s1"], allowShared := true }
    let i1 : RollupItem := { id := "a", seq := 5, scope := .shared, standing := .active, provenance := [{ sourceKey := "k1", contentHash := "h1" }] }
    let i2 : RollupItem := { id := "b", seq := 9, scope := .confined ["alice"], standing := .active, provenance := [{ sourceKey := "k2", contentHash := "h2" }] }
    let w' := nextWatermark 0 [i1, i2]
    w' = 9 ∧ eligibleRollupItems f [] w' [i1, i2] = [] ∧ foldScope [i1, i2] = .confined ["alice"] := by
  decide

end ProspectaSpec.OverlayDream

end
