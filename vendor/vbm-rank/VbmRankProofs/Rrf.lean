module

public import VbmRank.Rrf

/-! # Proofs for VbmRank.Rrf

Proves positivity and monotonicity of `rrfTerm`, total preorder properties of
`itemLe` / `itemLeBool`, deterministic sortedness of `sortRankedItems`,
`rrfFuseLists`, and `fuseRrf`, plus non-vacuity witnesses.
-/

namespace VbmRank

@[expose] public section

private theorem natCast_pos_of_pos {n : Nat} (hn : 0 < n) : (0 : Rat) < (n : Rat) := by
  simpa using (Rat.natCast_lt_natCast (a := 0) (b := n)).mpr hn

private theorem rat_lt_trans {a b c : Rat} (hab : a < b) (hbc : b < c) : a < c := by
  have h1 : a ≤ b ∧ a ≠ b := Rat.lt_iff_le_and_ne.mp hab
  have h2 : b ≤ c ∧ b ≠ c := Rat.lt_iff_le_and_ne.mp hbc
  have hac : a ≤ c := Rat.le_trans h1.1 h2.1
  have hne : a ≠ c := by
    intro heq
    subst heq
    exact h1.2 (Rat.le_antisymm h1.1 h2.1)
  exact Rat.lt_iff_le_and_ne.mpr ⟨hac, hne⟩

/-- `rrfTerm cfg rank` is strictly positive for any valid `cfg : RrfConfig` and `rank : Nat`. -/
theorem rrfTerm_pos (cfg : RrfConfig) (rank : Nat) : 0 < rrfTerm cfg rank := by
  unfold rrfTerm
  rw [Rat.div_def]
  have hden : 0 < ((cfg.k + rank : Nat) : Rat) :=
    natCast_pos_of_pos (Nat.lt_of_lt_of_le cfg.valid_pos (Nat.le_add_right cfg.k rank))
  have hinv : 0 < ((cfg.k + rank : Nat) : Rat)⁻¹ := Rat.inv_pos.mpr hden
  simpa [Rat.one_mul] using hinv

/-- Monotonicity (antitonicity in rank): `rank₁ ≤ rank₂` implies `rrfTerm cfg rank₂ ≤ rrfTerm cfg rank₁`. -/
theorem rrfTerm_antitone (cfg : RrfConfig) {rank₁ rank₂ : Nat} (h : rank₁ ≤ rank₂) :
    rrfTerm cfg rank₂ ≤ rrfTerm cfg rank₁ := by
  unfold rrfTerm
  rw [Rat.div_def, Rat.div_def, Rat.one_mul, Rat.one_mul]
  have hd1 : 0 < ((cfg.k + rank₁ : Nat) : Rat) :=
    natCast_pos_of_pos (Nat.lt_of_lt_of_le cfg.valid_pos (Nat.le_add_right cfg.k rank₁))
  have hd2 : 0 < ((cfg.k + rank₂ : Nat) : Rat) :=
    natCast_pos_of_pos (Nat.lt_of_lt_of_le cfg.valid_pos (Nat.le_add_right cfg.k rank₂))
  have hinv1 : 0 < ((cfg.k + rank₁ : Nat) : Rat)⁻¹ := Rat.inv_pos.mpr hd1
  have hinv2 : 0 < ((cfg.k + rank₂ : Nat) : Rat)⁻¹ := Rat.inv_pos.mpr hd2
  have hle_nat : cfg.k + rank₁ ≤ cfg.k + rank₂ := Nat.add_le_add_left h cfg.k
  have hle_rat : ((cfg.k + rank₁ : Nat) : Rat) ≤ ((cfg.k + rank₂ : Nat) : Rat) :=
    (Rat.natCast_le_natCast).mpr hle_nat
  have h1 : ((cfg.k + rank₁ : Nat) : Rat) * ((cfg.k + rank₂ : Nat) : Rat)⁻¹ ≤
      ((cfg.k + rank₂ : Nat) : Rat) * ((cfg.k + rank₂ : Nat) : Rat)⁻¹ :=
    Rat.mul_le_mul_of_nonneg_right hle_rat (Rat.lt_iff_le_and_ne.mp hinv2).1
  rw [Rat.mul_inv_cancel _ (Rat.lt_iff_le_and_ne.mp hd2).2.symm] at h1
  have h2 : ((cfg.k + rank₁ : Nat) : Rat)⁻¹ *
      (((cfg.k + rank₁ : Nat) : Rat) * ((cfg.k + rank₂ : Nat) : Rat)⁻¹) ≤
      ((cfg.k + rank₁ : Nat) : Rat)⁻¹ * 1 :=
    Rat.mul_le_mul_of_nonneg_left h1 (Rat.lt_iff_le_and_ne.mp hinv1).1
  rw [← Rat.mul_assoc, Rat.inv_mul_cancel _ (Rat.lt_iff_le_and_ne.mp hd1).2.symm,
      Rat.one_mul, Rat.mul_one] at h2
  exact h2

/-- Strict monotonicity: `rank₁ < rank₂` implies `rrfTerm cfg rank₂ < rrfTerm cfg rank₁`. -/
theorem rrfTerm_strict_antitone (cfg : RrfConfig) {rank₁ rank₂ : Nat} (h : rank₁ < rank₂) :
    rrfTerm cfg rank₂ < rrfTerm cfg rank₁ := by
  unfold rrfTerm
  rw [Rat.div_def, Rat.div_def, Rat.one_mul, Rat.one_mul]
  have hd1 : 0 < ((cfg.k + rank₁ : Nat) : Rat) :=
    natCast_pos_of_pos (Nat.lt_of_lt_of_le cfg.valid_pos (Nat.le_add_right cfg.k rank₁))
  have hd2 : 0 < ((cfg.k + rank₂ : Nat) : Rat) :=
    natCast_pos_of_pos (Nat.lt_of_lt_of_le cfg.valid_pos (Nat.le_add_right cfg.k rank₂))
  have hinv1 : 0 < ((cfg.k + rank₁ : Nat) : Rat)⁻¹ := Rat.inv_pos.mpr hd1
  have hinv2 : 0 < ((cfg.k + rank₂ : Nat) : Rat)⁻¹ := Rat.inv_pos.mpr hd2
  have hlt_nat : cfg.k + rank₁ < cfg.k + rank₂ := Nat.add_lt_add_left h cfg.k
  have hlt_rat : ((cfg.k + rank₁ : Nat) : Rat) < ((cfg.k + rank₂ : Nat) : Rat) :=
    (Rat.natCast_lt_natCast).mpr hlt_nat
  have h1 : ((cfg.k + rank₁ : Nat) : Rat) * ((cfg.k + rank₂ : Nat) : Rat)⁻¹ <
      ((cfg.k + rank₂ : Nat) : Rat) * ((cfg.k + rank₂ : Nat) : Rat)⁻¹ :=
    Rat.mul_lt_mul_of_pos_right hlt_rat hinv2
  rw [Rat.mul_inv_cancel _ (Rat.lt_iff_le_and_ne.mp hd2).2.symm] at h1
  have h2 : ((cfg.k + rank₁ : Nat) : Rat)⁻¹ *
      (((cfg.k + rank₁ : Nat) : Rat) * ((cfg.k + rank₂ : Nat) : Rat)⁻¹) <
      ((cfg.k + rank₁ : Nat) : Rat)⁻¹ * 1 :=
    Rat.mul_lt_mul_of_pos_left h1 hinv1
  rw [← Rat.mul_assoc, Rat.inv_mul_cancel _ (Rat.lt_iff_le_and_ne.mp hd1).2.symm,
      Rat.one_mul, Rat.mul_one] at h2
  exact h2

theorem itemLeBool_iff (a b : RankedItem) : itemLeBool a b = true ↔ itemLe a b := by
  unfold itemLeBool itemLe
  simp only [Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq]

theorem itemLeBool_trans (a b c : RankedItem)
    (hab : itemLeBool a b = true) (hbc : itemLeBool b c = true) :
    itemLeBool a c = true := by
  rw [itemLeBool_iff] at hab hbc ⊢
  rcases hab with hab_lt | ⟨hab_eq, hab_id⟩ <;> rcases hbc with hbc_lt | ⟨hbc_eq, hbc_id⟩
  · exact Or.inl (rat_lt_trans hbc_lt hab_lt)
  · exact Or.inl (by rw [← hbc_eq]; exact hab_lt)
  · exact Or.inl (by rw [hab_eq]; exact hbc_lt)
  · exact Or.inr ⟨hab_eq.trans hbc_eq, Std.le_trans hab_id hbc_id⟩

theorem itemLeBool_total (a b : RankedItem) :
    (itemLeBool a b || itemLeBool b a) = true := by
  rw [Bool.or_eq_true, itemLeBool_iff, itemLeBool_iff]
  by_cases h_lt1 : b.score < a.score
  · exact Or.inl (Or.inl h_lt1)
  · by_cases h_lt2 : a.score < b.score
    · exact Or.inr (Or.inl h_lt2)
    · have h_eq : a.score = b.score :=
        Rat.le_antisymm (Rat.not_lt.mp h_lt1) (Rat.not_lt.mp h_lt2)
      rcases Std.le_total (a := a.id) (b := b.id) with h_id | h_id
      · exact Or.inl (Or.inr ⟨h_eq, h_id⟩)
      · exact Or.inr (Or.inr ⟨h_eq.symm, h_id⟩)

/-- `sortRankedItems` produces a list pairwise ordered by `itemLe`. -/
theorem sortRankedItems_pairwise (items : List RankedItem) :
    List.Pairwise itemLe (sortRankedItems items) := by
  have hp := List.pairwise_mergeSort itemLeBool_trans itemLeBool_total items
  exact hp.imp (fun {a b} h => (itemLeBool_iff a b).mp h)

/-- `rrfFuseLists` produces a list pairwise ordered by `itemLe`. -/
theorem rrfFuseLists_pairwise (cfg : RrfConfig) (lists : List (List DocId)) :
    List.Pairwise itemLe (rrfFuseLists cfg lists) := by
  unfold rrfFuseLists
  exact sortRankedItems_pairwise _

/-- `fuseRrf` returns a list pairwise ordered by `itemLe` and bounded by `limits.maxOutputItems`. -/
theorem fuseRrf_ok_spec {cfg : RrfConfig} {limits : Limits} {lists : List (List DocId)}
    {out : List RankedItem} (h : fuseRrf cfg limits lists = .ok out) :
    List.Pairwise itemLe out ∧ out.length ≤ limits.maxOutputItems := by
  unfold fuseRrf at h
  split at h
  · cases h
  · split at h
    · cases h
    · split at h
      · cases h
      · injection h with h_eq
        subst h_eq
        exact ⟨(rrfFuseLists_pairwise cfg lists).take, List.length_take_le _ _⟩

/-- Deterministic tie-breaking: adjacent equal-score items in sorted output are ordered by `DocId`. -/
theorem itemLe_tie_break {a b : RankedItem} (h : itemLe a b) (heq : a.score = b.score) :
    a.id ≤ b.id := by
  rcases h with hlt | ⟨_, hid⟩
  · rw [heq] at hlt
    exact absurd hlt Rat.lt_irrefl
  · exact hid

/-- Non-vacuity witness for `rrfTerm_pos` and `rrfTerm_strict_antitone`. -/
theorem rrfTerm_witness :
    0 < rrfTerm RrfConfig.default 1 ∧ rrfTerm RrfConfig.default 2 < rrfTerm RrfConfig.default 1 := by
  exact ⟨rrfTerm_pos RrfConfig.default 1, rrfTerm_strict_antitone RrfConfig.default (by decide)⟩

/-- Non-vacuity witness for `fuseRrf` and deterministic tie-breaking. -/
theorem fuseRrf_tie_witness :
    ∃ out : List RankedItem,
      fuseRrf RrfConfig.default Limits.default [["docB"], ["docA"]] = .ok out ∧
      out = [{ id := "docA", score := 1 / 61 }, { id := "docB", score := 1 / 61 }] := by
  refine ⟨[{ id := "docA", score := 1 / 61 }, { id := "docB", score := 1 / 61 }], ?_, rfl⟩
  have hlt_id : ¬ (("docB" : DocId) ≤ "docA") := by
    first
    | decide
    | (intro h
       have h1 : ("docA" : String) < "docB" := by
         change ("docA" : String).toByteArray.data.toList < ("docB" : String).toByteArray.data.toList
         decide
       exact h h1)
  simp [fuseRrf, checkChannelSizes, rrfFuseLists, accumulateList, addScore, rrfTerm,
    sortRankedItems, itemLeBool, RrfConfig.default, Limits.default, hlt_id]

end

end VbmRank
