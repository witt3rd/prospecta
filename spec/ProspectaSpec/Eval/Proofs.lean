module

public import ProspectaSpec.Basic
public import ProspectaSpec.Eval.Types

@[expose] public section

namespace ProspectaSpec.Eval

open ProspectaSpec

/-! ## 1. ExactRat arithmetic lemmas -/

theorem ExactRat.le_refl (a : ExactRat) : ExactRat.le a a = true := by
  simp [ExactRat.le]

theorem ExactRat.le_trans {a b c : ExactRat}
    (hab : ExactRat.le a b = true) (hbc : ExactRat.le b c = true) :
    ExactRat.le a c = true := by
  simp only [ExactRat.le, decide_eq_true_eq] at hab hbc ⊢
  have hbd : (0 : Int) < Int.ofNat b.den := Int.ofNat_lt.mpr b.den_pos
  have had : (0 : Int) < Int.ofNat a.den := Int.ofNat_lt.mpr a.den_pos
  have hcd : (0 : Int) < Int.ofNat c.den := Int.ofNat_lt.mpr c.den_pos
  have h1 : a.num * Int.ofNat b.den * Int.ofNat c.den ≤ b.num * Int.ofNat a.den * Int.ofNat c.den :=
    Int.mul_le_mul_of_nonneg_right hab (Int.le_of_lt hcd)
  have h2 : b.num * Int.ofNat c.den * Int.ofNat a.den ≤ c.num * Int.ofNat b.den * Int.ofNat a.den :=
    Int.mul_le_mul_of_nonneg_right hbc (Int.le_of_lt had)
  have h12 : a.num * Int.ofNat c.den * Int.ofNat b.den ≤ c.num * Int.ofNat a.den * Int.ofNat b.den := by
    have eq1 : a.num * Int.ofNat c.den * Int.ofNat b.den = a.num * Int.ofNat b.den * Int.ofNat c.den := by
      rw [Int.mul_assoc, Int.mul_comm (Int.ofNat c.den) (Int.ofNat b.den), ← Int.mul_assoc]
    have eq2 : b.num * Int.ofNat a.den * Int.ofNat c.den = b.num * Int.ofNat c.den * Int.ofNat a.den := by
      rw [Int.mul_assoc, Int.mul_comm (Int.ofNat a.den) (Int.ofNat c.den), ← Int.mul_assoc]
    have eq3 : c.num * Int.ofNat b.den * Int.ofNat a.den = c.num * Int.ofNat a.den * Int.ofNat b.den := by
      rw [Int.mul_assoc, Int.mul_comm (Int.ofNat b.den) (Int.ofNat a.den), ← Int.mul_assoc]
    omega
  exact Int.le_of_mul_le_mul_right h12 hbd

theorem ratAdd_nonneg {a b : ExactRat}
    (ha : ExactRat.le ExactRat.zero a = true)
    (hb : ExactRat.le ExactRat.zero b = true) :
    ExactRat.le ExactRat.zero (ratAdd a b) = true := by
  simp only [ExactRat.le, ExactRat.zero, ExactRat.ofNat, ratAdd] at ha hb ⊢
  have ha' : 0 ≤ a.num := by simpa using ha
  have hb' : 0 ≤ b.num := by simpa using hb
  have had : (0 : Int) ≤ Int.ofNat a.den := Int.le_of_lt (Int.ofNat_lt.mpr a.den_pos)
  have hbd : (0 : Int) ≤ Int.ofNat b.den := Int.le_of_lt (Int.ofNat_lt.mpr b.den_pos)
  have h1 : 0 ≤ a.num * Int.ofNat b.den := Int.mul_nonneg ha' hbd
  have h2 : 0 ≤ b.num * Int.ofNat a.den := Int.mul_nonneg hb' had
  simpa using Int.add_nonneg h1 h2

theorem ratAdd_le_ratAdd {a₁ a₂ b₁ b₂ : ExactRat}
    (ha : ExactRat.le a₁ a₂ = true) (hb : ExactRat.le b₁ b₂ = true) :
    ExactRat.le (ratAdd a₁ b₁) (ratAdd a₂ b₂) = true := by
  simp only [ExactRat.le, ratAdd, decide_eq_true_eq] at ha hb ⊢
  have had1 : (0 : Int) < Int.ofNat a₁.den := Int.ofNat_lt.mpr a₁.den_pos
  have had2 : (0 : Int) < Int.ofNat a₂.den := Int.ofNat_lt.mpr a₂.den_pos
  have hbd1 : (0 : Int) < Int.ofNat b₁.den := Int.ofNat_lt.mpr b₁.den_pos
  have hbd2 : (0 : Int) < Int.ofNat b₂.den := Int.ofNat_lt.mpr b₂.den_pos
  have ha' : a₁.num * Int.ofNat a₂.den * (Int.ofNat b₁.den * Int.ofNat b₂.den) ≤
      a₂.num * Int.ofNat a₁.den * (Int.ofNat b₁.den * Int.ofNat b₂.den) :=
    Int.mul_le_mul_of_nonneg_right ha (Int.le_of_lt (Int.mul_pos hbd1 hbd2))
  have hb' : b₁.num * Int.ofNat b₂.den * (Int.ofNat a₁.den * Int.ofNat a₂.den) ≤
      b₂.num * Int.ofNat b₁.den * (Int.ofNat a₁.den * Int.ofNat a₂.den) :=
    Int.mul_le_mul_of_nonneg_right hb (Int.le_of_lt (Int.mul_pos had1 had2))
  have hsum := Int.add_le_add ha' hb'
  have h_lhs : (a₁.num * Int.ofNat b₁.den + b₁.num * Int.ofNat a₁.den) * Int.ofNat (a₂.den * b₂.den) =
      a₁.num * Int.ofNat a₂.den * (Int.ofNat b₁.den * Int.ofNat b₂.den) +
      b₁.num * Int.ofNat b₂.den * (Int.ofNat a₁.den * Int.ofNat a₂.den) := by
    simp only [Int.ofNat_eq_natCast, Int.natCast_mul]
    rw [Int.add_mul]
    ac_rfl
  have h_rhs : (a₂.num * Int.ofNat b₂.den + b₂.num * Int.ofNat a₂.den) * Int.ofNat (a₁.den * b₁.den) =
      a₂.num * Int.ofNat a₁.den * (Int.ofNat b₁.den * Int.ofNat b₂.den) +
      b₂.num * Int.ofNat b₁.den * (Int.ofNat a₁.den * Int.ofNat a₂.den) := by
    simp only [Int.ofNat_eq_natCast, Int.natCast_mul]
    rw [Int.add_mul]
    ac_rfl
  exact decide_eq_true (by rw [h_lhs, h_rhs]; exact hsum)

theorem sumRat_nonneg (xs : List ExactRat)
    (h : ∀ x ∈ xs, ExactRat.le ExactRat.zero x = true) :
    ExactRat.le ExactRat.zero (sumRat xs) = true := by
  induction xs with
  | nil => exact ExactRat.le_refl ExactRat.zero
  | cons x xs ih =>
    simp only [sumRat]
    exact ratAdd_nonneg (h x (List.mem_cons_self ..)) (ih (fun y hy => h y (List.mem_cons_of_mem x hy)))

theorem sumRat_le_ofNat_length (xs : List ExactRat)
    (h : ∀ x ∈ xs, ExactRat.le x ExactRat.one = true) :
    ExactRat.le (sumRat xs) (ExactRat.ofNat xs.length) = true := by
  induction xs with
  | nil => exact ExactRat.le_refl ExactRat.zero
  | cons x xs ih =>
    have hx : ExactRat.le x ExactRat.one = true := h x (List.mem_cons_self ..)
    have hxs : ExactRat.le (sumRat xs) (ExactRat.ofNat xs.length) = true :=
      ih (fun y hy => h y (List.mem_cons_of_mem x hy))
    have hsum : ExactRat.le (ratAdd x (sumRat xs)) (ratAdd ExactRat.one (ExactRat.ofNat xs.length)) = true :=
      ratAdd_le_ratAdd hx hxs
    have hrhs : ExactRat.le (ratAdd ExactRat.one (ExactRat.ofNat xs.length)) (ExactRat.ofNat (xs.length + 1)) = true := by
      simp [ExactRat.le, ratAdd, ExactRat.one, ExactRat.ofNat]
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
    constructor
    · simp only [meanRat, ratDivNat, hlen, ↓reduceDIte, ExactRat.le, ExactRat.zero, ExactRat.ofNat, decide_eq_true_eq] at hsum_nn ⊢
      simpa using hsum_nn
    · simp only [meanRat, ratDivNat, hlen, ↓reduceDIte, ExactRat.le, ExactRat.one, ExactRat.ofNat, decide_eq_true_eq] at hsum_le ⊢
      have hsum_le' : (sumRat (x :: xs)).num ≤ Int.ofNat (x :: xs).length * Int.ofNat (sumRat (x :: xs)).den := by
        simpa using hsum_le
      simpa [Int.ofNat_eq_natCast, Int.natCast_mul, Int.mul_comm] using hsum_le'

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
      ratEqv (scoreRanking [] gold).cover10 ExactRat.zero = true ∧
      (scoreRanking [] gold).firstRank = none := by
  have hdedup : dedupNorm [] = [] := rfl
  have hfirst : firstRank? [] (dedupNorm gold) = none := rfl
  unfold scoreRanking
  dsimp
  rw [hdedup, hfirst]
  refine ⟨rfl, rfl, rfl, ?_, rfl⟩
  split
  · simp [ratEqv, ExactRat.zero, ExactRat.ofNat]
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

private theorem ratSub_self_nonneg_margin_false (margin v : ExactRat)
    (hpos : ExactRat.isPos margin = true) :
    ExactRat.le margin (ratSub ExactRat.zero (ratSub v v)) = false := by
  have hmargin : (0 : Int) < margin.num := of_decide_eq_true hpos
  simp only [ExactRat.le, ratSub, ExactRat.zero, ExactRat.ofNat]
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
    simp [metricPairs, Option.getD, ratSub_self_nonneg_margin_false margin _ hpos]

/-! ## 5. Non-vacuity witnesses -/

theorem scoreRanking_witness :
    let s := scoreRanking ["x.md", "Notes/B.md", "a.md"] ["a", "b.md", "zzz.md"]
    s.firstRank = some 2 ∧
      s.hit1 = ExactRat.zero ∧
      s.hit10 = ExactRat.one ∧
      ratEqv s.mrr { num := 1, den := 2, den_pos := by decide } = true ∧
      ratEqv s.cover10 { num := 2, den := 3, den_pos := by decide } = true := by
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
