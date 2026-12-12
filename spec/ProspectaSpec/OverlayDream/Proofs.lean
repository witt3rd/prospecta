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

end ProspectaSpec.OverlayDream
