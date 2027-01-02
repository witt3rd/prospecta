module

public import ProspectaSpec.Scorecut.Types
import VbmRankProofs.Batch
import VbmRankProofs.Relative

@[expose] public section
namespace ProspectaSpec.Scorecut

theorem poolMinRel_explicit_depth (d : RecallDepth) (cfgExplicit : Option ExactRat)
    (cfgDepth : Option RecallDepth) :
    poolMinRel (some d) cfgExplicit cfgDepth = depthMinRel d := rfl

theorem poolMinRel_default_standard :
    poolMinRel none none none = poolMinRelStandard := rfl

theorem poolMinRel_deep_lt_standard :
    ExactRat.lt poolMinRelDeep poolMinRelStandard = true := by decide

section
variable {α : Type} (score : α → ExactRat) (rel : ExactRat) (items : List α) (best : ExactRat)

/-- vbm-rank docs/spec.md §5: the selected maximum is an actual score, not
    a synthetic bound. No normalization of equal fractions is assumed. -/
theorem maximum_spec (h : bestScore? score items = some best) :
    (∃ w ∈ items, score w = best) ∧ ∀ x ∈ items, ExactRat.le (score x) best = true := by
  cases items with
  | nil => contradiction
  | cons a rest =>
    obtain ⟨w, hw, eq, top⟩ := relative.best_spec score a rest
    have e := Option.some.inj (eq.symm.trans h)
    exact ⟨⟨w, hw, e⟩, e ▸ top⟩

theorem relCut_sublist : (relCut score rel items).Sublist items :=
  relative.cut_sublist score rel items

/-- docs/limits.md, Rerank pool: inclusive threshold, in input order.
    A nonpositive maximum or factor disables the cut. This is the pure
    selection used after score decoding, not a claim about provider scores. -/
theorem relCut_spec (h : bestScore? score items = some best) :
    relCut score rel items =
      if ExactRat.le best ExactRat.zero || ExactRat.le rel ExactRat.zero then items
      else items.filter (fun x => ExactRat.le (ExactRat.mul rel best) (score x)) :=
  relative.cut_spec score rel best items h

theorem relCut_keeps_best (hrel : ExactRat.le rel ExactRat.one = true) (hne : items ≠ []) :
    ∃ w ∈ relCut score rel items, ∀ x ∈ items, ExactRat.le (score x) (score w) = true := by
  apply relative.keeps_best score rel items hne
  intro b hb
  change ExactRat.le b ExactRat.zero = false at hb
  apply ExactRat.mul_le_left _ hrel
  have nonpos : ¬(b.num * Int.ofNat 1 ≤ Int.ofNat 0 * Int.ofNat b.den) := of_decide_eq_false hb
  exact Int.lt_of_not_ge (by simpa using nonpos)

end

/-- The best is not first, the exact boundary repeats, and deep retains a
    candidate standard drops. Both real thresholds satisfy the best-item bound. -/
theorem relCut_depth_witness :
    let xs := [15, 4, 100, 5, 15]
    bestScore? ExactRat.ofNat xs = some (ExactRat.ofNat 100) ∧
    ExactRat.le poolMinRelStandard ExactRat.one = true ∧ ExactRat.le poolMinRelDeep ExactRat.one = true ∧
    relCut ExactRat.ofNat poolMinRelStandard xs = [15, 100, 15] ∧
    relCut ExactRat.ofNat poolMinRelDeep xs = [15, 100, 5, 15] := by decide

theorem relCut_nonpositive_basis_witness :
    relCut ExactRat.ofInt poolMinRelStandard [-3, -1, 0] = [-3, -1, 0] ∧
      relCut ExactRat.ofNat ExactRat.zero [10, 5, 1] = [10, 5, 1] := by decide

theorem estimateTokensFromLen_pos (n : Nat) : 0 < estimateTokensFromLen n :=
  Nat.succ_pos _

theorem estimateTokens_pos (s : String) : 0 < estimateTokens s :=
  estimateTokensFromLen_pos s.length

/-- vbm-rank docs/spec.md §4, specialized to the estimated token cost used by
    Engine.Rerank.run. The estimate is not a provider's token count. -/
theorem rerank_batches (q : String) (texts : List String) :
    let budget := rerankBatchTokens - estimateTokens q
    let batches := splitBatches estimateTokens budget texts
    batches.flatten = texts ∧ ∀ b ∈ batches, b ≠ [] ∧
      (b.length ≤ 1 ∨ (b.map estimateTokens).sum ≤ budget) :=
  VbmRank.splitBatches_spec estimateTokens _ texts

/-- Oversized candidates survive between two ordinary batches. -/
theorem splitBatches_witness :
    splitBatches estimateTokensFromLen 250 [400, 400, 4000, 40] = [[400, 400], [4000], [40]] := by
  decide

end ProspectaSpec.Scorecut
end
