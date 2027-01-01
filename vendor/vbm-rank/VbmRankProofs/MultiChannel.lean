module

public import VbmRank.MultiChannel
public import VbmRankProofs.Rrf

/-! # Proofs for VbmRank.MultiChannel

Proves non-negativity of `totalWeight` and weighted score accumulation,
cutoff filtering and `topK` length bounds, deterministic `itemLe` sortedness
of `weightedCombine`, `applyCutoff`, and `rankMultiChannel`, refusal behavior
for empty or all-zero-weight channels, and non-vacuity witnesses.
-/

namespace VbmRank

@[expose] public section

private theorem rat_add_nonneg {a b : Rat} (ha : 0 ≤ a) (hb : 0 ≤ b) : 0 ≤ a + b := by
  have h1 : 0 + 0 ≤ a + 0 := Rat.add_le_add_right.mpr ha
  have h2 : a + 0 ≤ a + b := Rat.add_le_add_left.mpr hb
  simpa [Rat.add_zero] using Rat.le_trans h1 h2

/-- `totalWeight` of validated channels is always non-negative. -/
theorem totalWeight_nonneg (channels : List Channel) : 0 ≤ totalWeight channels := by
  induction channels with
  | nil => exact Rat.le_refl
  | cons ch rest ih =>
    unfold totalWeight
    exact rat_add_nonneg ch.weight_nonneg ih

/-- `addScore` preserves non-negativity of all item scores when `delta ≥ 0`. -/
theorem addScore_nonneg {acc : List RankedItem} {docId : DocId} {delta : Rat}
    (hacc : ∀ item ∈ acc, 0 ≤ item.score) (hdelta : 0 ≤ delta) :
    ∀ item ∈ addScore acc docId delta, 0 ≤ item.score := by
  induction acc with
  | nil =>
    intro item hmem
    simp [addScore] at hmem
    subst hmem
    exact hdelta
  | cons head rest ih =>
    intro item hmem
    unfold addScore at hmem
    split at hmem
    · simp at hmem
      rcases hmem with rfl | hrest
      · exact rat_add_nonneg (hacc head (by simp)) hdelta
      · exact hacc item (by simp [hrest])
    · simp at hmem
      rcases hmem with rfl | hrest
      · exact hacc item (by simp)
      · exact ih (fun x hx => hacc x (by simp [hx])) item hrest

/-- `accumulateChannel` preserves non-negativity when weight ≥ 0 and all input items have score ≥ 0. -/
theorem accumulateChannel_nonneg {weight : Rat} {items acc : List RankedItem}
    (hw : 0 ≤ weight)
    (hitems : ∀ item ∈ items, 0 ≤ item.score)
    (hacc : ∀ item ∈ acc, 0 ≤ item.score) :
    ∀ item ∈ accumulateChannel weight items acc, 0 ≤ item.score := by
  induction items generalizing acc with
  | nil =>
    simpa [accumulateChannel] using hacc
  | cons head rest ih =>
    unfold accumulateChannel
    apply ih (fun x hx => hitems x (by simp [hx]))
    apply addScore_nonneg hacc
    exact Rat.mul_nonneg hw (hitems head (by simp))

/-- `accumulateChannels` preserves non-negativity when all channel items have score ≥ 0. -/
theorem accumulateChannels_nonneg {channels : List Channel} {acc : List RankedItem}
    (hch : ∀ ch ∈ channels, ∀ item ∈ ch.items, 0 ≤ item.score)
    (hacc : ∀ item ∈ acc, 0 ≤ item.score) :
    ∀ item ∈ accumulateChannels channels acc, 0 ≤ item.score := by
  induction channels generalizing acc with
  | nil =>
    simpa [accumulateChannels] using hacc
  | cons ch rest ih =>
    unfold accumulateChannels
    apply ih (fun c hc => hch c (by simp [hc]))
    exact accumulateChannel_nonneg ch.weight_nonneg (hch ch (by simp)) hacc

/-- Every item in `weightedCombine channels` has non-negative score when channel items are non-negative. -/
theorem weightedCombine_nonneg {channels : List Channel}
    (hch : ∀ ch ∈ channels, ∀ item ∈ ch.items, 0 ≤ item.score) :
    ∀ item ∈ weightedCombine channels, 0 ≤ item.score := by
  intro item hmem
  unfold weightedCombine sortRankedItems at hmem
  have hmem' := (List.mem_mergeSort).mp hmem
  exact accumulateChannels_nonneg hch (fun _ h => by cases h) item hmem'

/-- `weightedCombine` produces a list pairwise ordered by `itemLe`. -/
theorem weightedCombine_pairwise (channels : List Channel) :
    List.Pairwise itemLe (weightedCombine channels) := by
  unfold weightedCombine
  exact sortRankedItems_pairwise _

/-- Every item retained by `applyCutoff` satisfies `cutoff.minScore ≤ item.score`. -/
theorem applyCutoff_minScore (cutoff : CutoffConfig) (items : List RankedItem) :
    ∀ item ∈ applyCutoff cutoff items, cutoff.minScore ≤ item.score := by
  intro item hmem
  unfold applyCutoff at hmem
  have hfilt : item ∈ items.filter (fun i => decide (cutoff.minScore ≤ i.score)) := by
    cases htop : cutoff.topK with
    | none => simpa [htop] using hmem
    | some k =>
      simp only [htop] at hmem
      exact List.mem_of_mem_take hmem
  have hp := (List.mem_filter.mp hfilt).2
  exact of_decide_eq_true hp

/-- When `cutoff.topK = some k`, `applyCutoff` returns at most `k` items. -/
theorem applyCutoff_topK_le {cutoff : CutoffConfig} {k : Nat}
    (htop : cutoff.topK = some k) (items : List RankedItem) :
    (applyCutoff cutoff items).length ≤ k := by
  unfold applyCutoff
  simp [htop]
  exact Nat.min_le_left _ _

/-- `applyCutoff` preserves `List.Pairwise itemLe`. -/
theorem applyCutoff_pairwise (cutoff : CutoffConfig) {items : List RankedItem}
    (hp : List.Pairwise itemLe items) :
    List.Pairwise itemLe (applyCutoff cutoff items) := by
  unfold applyCutoff
  have hfilt : List.Pairwise itemLe (items.filter (fun i => decide (cutoff.minScore ≤ i.score))) :=
    hp.filter _
  cases htop : cutoff.topK with
  | none => simpa [htop] using hfilt
  | some k => simpa [htop] using hfilt.take

/-- `rankMultiChannel` returns `.error .emptyChannels` on empty channel lists. -/
theorem rankMultiChannel_empty (limits : Limits) (cutoff : CutoffConfig) :
    rankMultiChannel limits cutoff [] = .error .emptyChannels := by
  rfl

/-- `rankMultiChannel` returns `.error .allWeightsZero` when channels are non-empty, within limits, and `totalWeight = 0`. -/
theorem rankMultiChannel_zero_weights {limits : Limits} {cutoff : CutoffConfig}
    {channels : List Channel}
    (hne : channels ≠ [])
    (hlen : channels.length ≤ limits.maxChannels)
    (hzero : totalWeight channels == 0) :
    rankMultiChannel limits cutoff channels = .error .allWeightsZero := by
  unfold rankMultiChannel
  have h1 : channels.isEmpty = false := by
    cases channels with
    | nil => exact absurd rfl hne
    | cons _ _ => rfl
  have h2 : ¬ (channels.length > limits.maxChannels) := Nat.not_lt.mpr hlen
  simp [h1, h2, hzero]

/-- Full specification of `rankMultiChannel` success: sorted by `itemLe`, bounded by `maxOutputItems`,
    every item satisfies `cutoff.minScore ≤ item.score`, and `topK` bound holds if set. -/
theorem rankMultiChannel_ok_spec {limits : Limits} {cutoff : CutoffConfig}
    {channels : List Channel} {out : List RankedItem}
    (h : rankMultiChannel limits cutoff channels = .ok out) :
    List.Pairwise itemLe out ∧
    out.length ≤ limits.maxOutputItems ∧
    (∀ item ∈ out, cutoff.minScore ≤ item.score) ∧
    (∀ k, cutoff.topK = some k → out.length ≤ k) := by
  unfold rankMultiChannel at h
  split at h
  · cases h
  · split at h
    · cases h
    · split at h
      · cases h
      · split at h
        · cases h
        · injection h with h_eq
          subst h_eq
          refine ⟨?_, List.length_take_le _ _, ?_, ?_⟩
          · exact (applyCutoff_pairwise cutoff (weightedCombine_pairwise channels)).take
          · intro item hmem
            exact applyCutoff_minScore cutoff _ item (List.mem_of_mem_take hmem)
          · intro k hk
            exact Nat.le_trans (List.length_take_le' _ _) (applyCutoff_topK_le hk _)

/-- Non-vacuity witness for `rankMultiChannel` with two channels, cutoff filtering, and deterministic tie-breaking. -/
theorem rankMultiChannel_witness :
    ∃ ch1 ch2 : Channel, ∃ cutoff : CutoffConfig, ∃ out : List RankedItem,
      Channel.make "bm25" 1 [{ id := "docB", score := 2 }] = .ok ch1 ∧
      Channel.make "vec" 2 [{ id := "docA", score := 1 }] = .ok ch2 ∧
      CutoffConfig.make 1 (some 2) = .ok cutoff ∧
      rankMultiChannel Limits.default cutoff [ch1, ch2] = .ok out ∧
      out = [{ id := "docA", score := 2 }, { id := "docB", score := 2 }] := by
  refine ⟨⟨"bm25", 1, [{ id := "docB", score := 2 }], by decide⟩,
    ⟨"vec", 2, [{ id := "docA", score := 1 }], by decide⟩,
    ⟨1, some 2, by decide⟩,
    [{ id := "docA", score := 2 }, { id := "docB", score := 2 }],
    rfl, rfl, rfl, ?_, rfl⟩
  have htw : ((1 : Rat) + (2 + 0) == 0) = false := by
    have hpos : (0 : Rat) < 1 + (2 + 0) := by
      have h1 : (0 : Rat) < 1 := by decide
      have h2 : (0 : Rat) ≤ 2 + 0 := rat_add_nonneg (by decide) Rat.le_refl
      have h3 : (1 : Rat) + 0 ≤ 1 + (2 + 0) := Rat.add_le_add_left.mpr h2
      rw [Rat.add_zero] at h3
      exact Rat.lt_iff_le_and_ne.mpr ⟨Rat.le_trans (Rat.lt_iff_le_and_ne.mp h1).1 h3, by
        intro heq
        rw [← heq] at h3
        exact (Rat.lt_iff_le_and_ne.mp h1).2 (Rat.le_antisymm (Rat.lt_iff_le_and_ne.mp h1).1 h3)⟩
    cases hb : ((1 : Rat) + (2 + 0) == 0)
    · rfl
    · exfalso
      have heq : (1 : Rat) + (2 + 0) = 0 := beq_iff_eq.mp hb
      rw [heq] at hpos
      exact Rat.lt_irrefl hpos
  have hle2 : (1 : Rat) ≤ 2 := by decide
  have h2lt2 : ¬ ((2 : Rat) < 2) := Rat.lt_irrefl
  have hlt_id : ¬ (("docB" : DocId) ≤ "docA") := by
    first
    | decide
    | (intro h
       have h1 : ("docA" : String) < "docB" := by
         change ("docA" : String).toByteArray.data.toList < ("docB" : String).toByteArray.data.toList
         decide
       exact h h1)
  simp [rankMultiChannel, totalWeight, checkMultiChannelSizes, applyCutoff,
    weightedCombine, accumulateChannels, accumulateChannel, addScore,
    sortRankedItems, itemLeBool, Limits.default, htw, hle2, h2lt2, hlt_id]

end

end VbmRank
