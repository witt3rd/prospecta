module

public import ProspectaSpec.Basic
public import ProspectaSpec.Eval.Types

@[expose] public section

namespace ProspectaSpec.Eval

open ProspectaSpec

/-! ## 1. `sumRat` and `meanRat` bounds -/

theorem sumRat_nonneg (xs : List ExactRat)
    (h : ∀ x ∈ xs, ExactRat.le ExactRat.zero x = true) :
    ExactRat.le ExactRat.zero (sumRat xs) = true := by
  induction xs with
  | nil => exact ExactRat.le_refl ExactRat.zero
  | cons x xs ih =>
    simp only [sumRat]
    exact ExactRat.add_nonneg (h x (List.mem_cons_self ..)) (ih (fun y hy => h y (List.mem_cons_of_mem x hy)))

theorem sumRat_le_ofNat_length (xs : List ExactRat)
    (h : ∀ x ∈ xs, ExactRat.le x ExactRat.one = true) :
    ExactRat.le (sumRat xs) (ExactRat.ofNat xs.length) = true := by
  induction xs with
  | nil => exact ExactRat.le_refl ExactRat.zero
  | cons x xs ih =>
    have hx : ExactRat.le x ExactRat.one = true := h x (List.mem_cons_self ..)
    have hxs : ExactRat.le (sumRat xs) (ExactRat.ofNat xs.length) = true :=
      ih (fun y hy => h y (List.mem_cons_of_mem x hy))
    have hsum : ExactRat.le (ExactRat.add x (sumRat xs)) (ExactRat.add ExactRat.one (ExactRat.ofNat xs.length)) = true :=
      ExactRat.add_le_add hx hxs
    have hrhs : ExactRat.le (ExactRat.add ExactRat.one (ExactRat.ofNat xs.length)) (ExactRat.ofNat (xs.length + 1)) = true := by
      simp [ExactRat.le, ExactRat.add, ExactRat.one, ExactRat.ofNat]
      omega
    exact ExactRat.le_trans hsum hrhs

theorem meanRat_bounds (xs : List ExactRat)
    (hnn : ∀ x ∈ xs, ExactRat.le ExactRat.zero x = true)
    (hle : ∀ x ∈ xs, ExactRat.le x ExactRat.one = true) :
    ExactRat.le ExactRat.zero (meanRat xs) = true ∧
      ExactRat.le (meanRat xs) ExactRat.one = true := by
  cases xs with
  | nil =>
    simp [meanRat]
    exact ⟨ExactRat.le_refl ExactRat.zero, by decide⟩
  | cons x xs =>
    have hsum_nn := sumRat_nonneg (x :: xs) hnn
    have hsum_le := sumRat_le_ofNat_length (x :: xs) hle
    have hlen : (x :: xs).length > 0 := Nat.succ_pos _
    exact ⟨ExactRat.divNat_nonneg hsum_nn _, ExactRat.divNat_le_one hlen hsum_le⟩

/-! ## 2. Ground-truth ranking metrics: `firstRank?` and `scoreRanking` bounds -/

theorem firstRankAux_pos (idx : Nat) (hidx : idx > 0) (goldSet : List String) (seen : List String)
    {r : Nat} (h : firstRankAux idx goldSet seen = some r) : r ≥ idx ∧ r > 0 := by
  induction seen generalizing idx with
  | nil => simp [firstRankAux] at h
  | cons n rest ih =>
    unfold firstRankAux at h
    split at h
    · cases h
      exact ⟨Nat.le_refl _, hidx⟩
    · have ⟨hge, hpos⟩ := ih (idx + 1) (Nat.succ_pos idx) h
      exact ⟨Nat.le_trans (Nat.le_succ idx) hge, hpos⟩

theorem firstRank?_pos (seen goldSet : List String) {r : Nat}
    (h : firstRank? seen goldSet = some r) : r ≥ 1 :=
  (firstRankAux_pos 1 (Nat.zero_lt_succ 0) goldSet seen h).1

theorem scoreRanking_hit1_le_hit10 (ranked gold : List String) :
    ExactRat.le (scoreRanking ranked gold).hit1 (scoreRanking ranked gold).hit10 = true := by
  unfold scoreRanking
  dsimp
  cases h : firstRank? (dedupNorm ranked) (dedupNorm gold) with
  | none => simp [ExactRat.le, ExactRat.zero]
  | some r =>
    by_cases hr1 : r = 1
    · subst hr1
      have h10 : (1 : Nat) ≤ evalTop := by decide
      simp [h10, ExactRat.le]
    · have hfalse : (some r == some 1) = false := by simp [hr1]
      simp only [hfalse, Bool.false_eq_true, ↓reduceIte]
      split <;> decide

theorem scoreRanking_hit1_le_mrr (ranked gold : List String) :
    ExactRat.le (scoreRanking ranked gold).hit1 (scoreRanking ranked gold).mrr = true := by
  unfold scoreRanking
  dsimp
  cases h : firstRank? (dedupNorm ranked) (dedupNorm gold) with
  | none => simp [ExactRat.le, ExactRat.zero]
  | some r =>
    have hr : r > 0 := firstRank?_pos _ _ h
    by_cases hr1 : r = 1
    · subst hr1
      simp [hr, ExactRat.le, ExactRat.one, ExactRat.ofNat]
    · have hfalse : (some r == some 1) = false := by simp [hr1]
      simp [hfalse, hr, ExactRat.le, ExactRat.zero, ExactRat.ofNat]

theorem scoreRanking_mrr_bounds (ranked gold : List String) :
    ExactRat.le ExactRat.zero (scoreRanking ranked gold).mrr = true ∧
      ExactRat.le (scoreRanking ranked gold).mrr ExactRat.one = true := by
  unfold scoreRanking
  dsimp
  cases h : firstRank? (dedupNorm ranked) (dedupNorm gold) with
  | none =>
    simp [ExactRat.le, ExactRat.zero, ExactRat.one, ExactRat.ofNat]
  | some r =>
    have hr : r ≥ 1 := firstRank?_pos _ _ h
    have hr_pos : r > 0 := hr
    simp only [hr_pos, ↓reduceDIte, ExactRat.le, ExactRat.zero, ExactRat.one, ExactRat.ofNat, decide_eq_true_eq]
    constructor <;> simp <;> omega

theorem scoreRanking_hit1_iff_firstRank_one (ranked gold : List String) :
    (scoreRanking ranked gold).hit1 = ExactRat.one ↔
      (scoreRanking ranked gold).firstRank = some 1 := by
  unfold scoreRanking
  dsimp
  cases firstRank? (dedupNorm ranked) (dedupNorm gold) with
  | none => simp [ExactRat.one, ExactRat.zero, ExactRat.ofNat]
  | some r =>
    by_cases hr1 : r = 1
    · subst hr1; simp
    · have hfalse : (some r == some 1) = false := by simp [hr1]
      simp [hfalse, hr1, ExactRat.one, ExactRat.zero, ExactRat.ofNat]

theorem scoreRanking_hit10_iff_firstRank_le_top (ranked gold : List String) :
    (scoreRanking ranked gold).hit10 = ExactRat.one ↔
      ∃ r, (scoreRanking ranked gold).firstRank = some r ∧ r ≤ evalTop := by
  unfold scoreRanking
  dsimp
  cases h : firstRank? (dedupNorm ranked) (dedupNorm gold) with
  | none => simp [ExactRat.one, ExactRat.zero, ExactRat.ofNat]
  | some r =>
    by_cases htop : r ≤ evalTop
    · simp [htop]
    · simp [htop, ExactRat.one, ExactRat.zero, ExactRat.ofNat]

theorem scoreRanking_cover10_bounds (ranked gold : List String) :
    ExactRat.le ExactRat.zero (scoreRanking ranked gold).cover10 = true ∧
      ExactRat.le (scoreRanking ranked gold).cover10 ExactRat.one = true := by
  unfold scoreRanking
  dsimp
  split
  · next hg =>
    have hlen : (List.filter (fun x => (List.take evalTop (dedupNorm ranked)).contains x) (dedupNorm gold)).length ≤ (dedupNorm gold).length :=
      List.length_filter_le _ _
    simp only [ExactRat.le, ExactRat.zero, ExactRat.one, ExactRat.ofNat]
    constructor
    · exact decide_eq_true (by simp)
    · exact decide_eq_true (by
        simp only [Int.ofNat_eq_natCast]
        have hlen' : ((List.filter (fun x => (List.take evalTop (dedupNorm ranked)).contains x) (dedupNorm gold)).length : Int) ≤
            ((dedupNorm gold).length : Int) := Int.ofNat_le.mpr hlen
        simpa using hlen')
  · simp [ExactRat.le, ExactRat.zero, ExactRat.one, ExactRat.ofNat]

theorem scoreRanking_empty_ranked (gold : List String) :
    (scoreRanking [] gold).hit1 = ExactRat.zero ∧
      (scoreRanking [] gold).hit10 = ExactRat.zero ∧
      (scoreRanking [] gold).mrr = ExactRat.zero ∧
      ExactRat.eqv (scoreRanking [] gold).cover10 ExactRat.zero = true ∧
      (scoreRanking [] gold).firstRank = none := by
  have hdedup : dedupNorm [] = [] := rfl
  have hfirst : firstRank? [] (dedupNorm gold) = none := rfl
  unfold scoreRanking
  dsimp
  rw [hdedup, hfirst]
  refine ⟨rfl, rfl, rfl, ?_, rfl⟩
  split
  · simp [ExactRat.eqv, ExactRat.zero, ExactRat.ofNat]
  · rfl

/-! ## 3. Abstention count bounds (`abstentionCounts`) -/

private theorem filter_and_comm_len (rows : List AbstentionRow) :
    (List.filter (fun r => r.abstained && (r.hasGold == some true))
      (List.filter (fun r => r.hasGold.isSome) rows)).length ≤
      (List.filter (fun r => r.abstained) rows).length := by
  have hfilt : List.filter (fun r => r.abstained && (r.hasGold == some true))
      (List.filter (fun r => r.hasGold.isSome) rows) =
      List.filter (fun r => r.hasGold.isSome && (r.abstained && (r.hasGold == some true))) rows := by
    rw [List.filter_filter]
    congr 1
    funext r
    exact Bool.and_comm _ _
  rw [hfilt]
  clear hfilt
  induction rows with
  | nil => simp
  | cons r rs ih =>
    simp only [List.filter_cons]
    cases hg : r.hasGold.isSome <;> cases ha : r.abstained
    · simp only [Bool.false_and, Bool.false_eq_true, ↓reduceIte]; exact ih
    · simp only [Bool.false_and, Bool.false_eq_true, ↓reduceIte, ↓reduceIte]; exact Nat.le_succ_of_le ih
    · simp only [Bool.false_and, Bool.and_false, Bool.false_eq_true, ↓reduceIte]; exact ih
    · simp only [Bool.true_and, ↓reduceIte]
      cases hgt : (r.hasGold == some true)
      · simp only [Bool.false_eq_true, ↓reduceIte]; exact Nat.le_succ_of_le ih
      · simp only [↓reduceIte, List.length_cons]; exact Nat.succ_le_succ ih

theorem abstentionCounts_falseAbstain_le_abstained (rows : List AbstentionRow)
    {fa : Nat} (h : (abstentionCounts rows).falseAbstain = some fa) :
    fa ≤ (abstentionCounts rows).abstained := by
  unfold abstentionCounts at h ⊢
  dsimp at h ⊢
  split at h
  · contradiction
  · cases h
    exact filter_and_comm_len rows

theorem abstentionCounts_falseAbstain_le_groundTruth (rows : List AbstentionRow)
    {fa : Nat} (h : (abstentionCounts rows).falseAbstain = some fa) :
    fa ≤ (abstentionCounts rows).groundTruth := by
  unfold abstentionCounts at h ⊢
  dsimp at h ⊢
  split at h
  · contradiction
  · cases h
    exact List.length_filter_le _ _

theorem abstentionCounts_falseAbstain_none_iff (rows : List AbstentionRow) :
    (abstentionCounts rows).falseAbstain = none ↔
      (abstentionCounts rows).groundTruth = 0 := by
  unfold abstentionCounts
  dsimp
  cases h : (List.filter (fun r => r.hasGold.isSome) rows).isEmpty
  · have hne : List.filter (fun r => r.hasGold.isSome) rows ≠ [] := by
      intro heq
      rw [heq] at h
      simp at h
    have hpos : 0 < (List.filter (fun r => r.hasGold.isSome) rows).length := by
      cases hf : List.filter (fun r => r.hasGold.isSome) rows with
      | nil => contradiction
      | cons _ _ => simp
    simp [Nat.ne_of_gt hpos]
  · have heq : List.filter (fun r => r.hasGold.isSome) rows = [] :=
      List.isEmpty_iff.mp h
    simp [heq]

theorem abstentionCounts_abstained_le_total (rows : List AbstentionRow) :
    (abstentionCounts rows).abstained ≤ rows.length := by
  unfold abstentionCounts
  exact List.length_filter_le _ _

theorem abstentionCounts_groundTruth_le_total (rows : List AbstentionRow) :
    (abstentionCounts rows).groundTruth ≤ rows.length := by
  unfold abstentionCounts
  exact List.length_filter_le _ _

/-! ## 4. Ablation verdict proofs (`ablationVerdict`) -/

theorem ablationVerdict_earns_iff (margin : ExactRat) (full variant : EvalSummary) :
    (ablationVerdict margin full variant).earns = true ↔
      (ablationVerdict margin full variant).because ≠ [] := by
  unfold ablationVerdict
  dsimp
  cases (List.filterMap _ _) with
  | nil => simp
  | cons _ _ => simp

private theorem sub_self_nonneg_margin_false (margin v : ExactRat)
    (hpos : ExactRat.isPos margin = true) :
    ExactRat.le margin (ExactRat.sub ExactRat.zero (ExactRat.sub v v)) = false := by
  have hmargin : (0 : Int) < margin.num := of_decide_eq_true hpos
  simp only [ExactRat.le, ExactRat.sub, ExactRat.zero, ExactRat.ofNat]
  have hzero : v.num * Int.ofNat v.den - v.num * Int.ofNat v.den = 0 := Int.sub_self _
  have hden_pos : (0 : Int) < Int.ofNat (v.den * v.den) :=
    Int.ofNat_lt.mpr (Nat.mul_pos v.den_pos v.den_pos)
  have hmul : (0 : Int) < margin.num * Int.ofNat (1 * (v.den * v.den)) := by
    simpa [Nat.one_mul] using Int.mul_pos hmargin hden_pos
  have hrhs_zero : (Int.ofNat 0 * Int.ofNat (v.den * v.den) - (v.num * Int.ofNat v.den - v.num * Int.ofNat v.den) * Int.ofNat 1) * Int.ofNat margin.den = 0 := by
    rw [hzero]
    simp
  exact decide_eq_false (by omega)

theorem ablationVerdict_self_not_earns (margin : ExactRat) (hpos : ExactRat.isPos margin = true)
    (s : EvalSummary) :
    (ablationVerdict margin s s).earns = false := by
  unfold ablationVerdict
  dsimp
  cases h1 : (s.gold.n == 0) <;> cases h2 : (s.gold2.n == 0) <;> cases h3 : s.multinoteCover10 <;>
    simp [metricPairs, Option.getD, sub_self_nonneg_margin_false margin _ hpos]

/-! ## 5. Non-vacuity witnesses -/

theorem scoreRanking_witness :
    let s := scoreRanking ["x.md", "Notes/B.md", "a.md"] ["a", "b.md", "zzz.md"]
    s.firstRank = some 2 ∧
      s.hit1 = ExactRat.zero ∧
      s.hit10 = ExactRat.one ∧
      ExactRat.eqv s.mrr { num := 1, den := 2, den_pos := by decide } = true ∧
      ExactRat.eqv s.cover10 { num := 2, den := 3, den_pos := by decide } = true := by
  decide

theorem abstentionCounts_witness :
    let c := abstentionCounts [
      { abstained := true, hasGold := some true },
      { abstained := true, hasGold := some false },
      { abstained := false, hasGold := some true },
      { abstained := true, hasGold := none }
    ]
    c.abstained = 3 ∧ c.falseAbstain = some 1 ∧ c.groundTruth = 3 := by
  decide

theorem ablationVerdict_witness_earns :
    let full : EvalSummary := {
      gold := {
        hit1 := { num := 8, den := 10, den_pos := by decide }
        hit10 := { num := 9, den := 10, den_pos := by decide }
        mrr := { num := 85, den := 100, den_pos := by decide }
        cover10 := { num := 9, den := 10, den_pos := by decide }
        n := 10
      }
      gold2 := MetricSummary.empty
      multinoteCover10 := some { num := 6, den := 10, den_pos := by decide }
    }
    let drop : EvalSummary := {
      gold := {
        hit1 := { num := 7, den := 10, den_pos := by decide }
        hit10 := { num := 9, den := 10, den_pos := by decide }
        mrr := { num := 85, den := 100, den_pos := by decide }
        cover10 := { num := 9, den := 10, den_pos := by decide }
        n := 10
      }
      gold2 := MetricSummary.empty
      multinoteCover10 := some { num := 6, den := 10, den_pos := by decide }
    }
    let v := ablationVerdict ablationMargin full drop
    v.earns = true ∧ v.because = ["gold.hit1"] := by
  decide

theorem ablationVerdict_witness_gold_cover10_ignored :
    let full : EvalSummary := {
      gold := {
        hit1 := { num := 8, den := 10, den_pos := by decide }
        hit10 := { num := 9, den := 10, den_pos := by decide }
        mrr := { num := 85, den := 100, den_pos := by decide }
        cover10 := { num := 9, den := 10, den_pos := by decide }
        n := 10
      }
      gold2 := MetricSummary.empty
      multinoteCover10 := some { num := 6, den := 10, den_pos := by decide }
    }
    let gcov : EvalSummary := {
      gold := {
        hit1 := { num := 8, den := 10, den_pos := by decide }
        hit10 := { num := 9, den := 10, den_pos := by decide }
        mrr := { num := 85, den := 100, den_pos := by decide }
        cover10 := { num := 7, den := 10, den_pos := by decide }
        n := 10
      }
      gold2 := MetricSummary.empty
      multinoteCover10 := some { num := 6, den := 10, den_pos := by decide }
    }
    let v := ablationVerdict ablationMargin full gcov
    v.earns = false ∧ v.because = [] := by
  decide

end ProspectaSpec.Eval

end
