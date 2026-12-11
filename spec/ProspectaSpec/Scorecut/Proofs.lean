module

public import ProspectaSpec.Scorecut.Types

@[expose] public section

namespace ProspectaSpec.Scorecut

/-! ## ExactRat helper lemmas -/

theorem ExactRat.le_refl (a : ExactRat) : ExactRat.le a a = true := by
  simp [ExactRat.le]

theorem ExactRat.le_total (a b : ExactRat) :
    ExactRat.le a b = true ∨ ExactRat.le b a = true := by
  simp only [ExactRat.le, decide_eq_true_eq]
  omega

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

theorem ExactRat.mul_le_left {a b : ExactRat}
    (ha_pos : 0 < a.num) (hb_le_one : ExactRat.le b ExactRat.one = true) :
    ExactRat.le (ExactRat.mul b a) a = true := by
  have hb_le_int : b.num * Int.ofNat 1 ≤ Int.ofNat 1 * Int.ofNat b.den :=
    of_decide_eq_true hb_le_one
  have hb_le : b.num ≤ Int.ofNat b.den := by
    simpa using hb_le_int
  have had : (0 : Int) ≤ Int.ofNat a.den := Int.le_of_lt (Int.ofNat_lt.mpr a.den_pos)
  have h1 : b.num * a.num ≤ Int.ofNat b.den * a.num :=
    Int.mul_le_mul_of_nonneg_right hb_le (Int.le_of_lt ha_pos)
  have h2 : (b.num * a.num) * Int.ofNat a.den ≤ (Int.ofNat b.den * a.num) * Int.ofNat a.den :=
    Int.mul_le_mul_of_nonneg_right h1 had
  have h_eq : (Int.ofNat b.den * a.num) * Int.ofNat a.den = a.num * Int.ofNat (b.den * a.den) := by
    rw [Int.ofNat_eq_natCast, Int.ofNat_eq_natCast, Int.ofNat_eq_natCast, Int.natCast_mul]
    rw [Int.mul_comm (b.den : Int) a.num, Int.mul_assoc]
  rw [h_eq] at h2
  exact decide_eq_true h2

/-! ## Depth & pool_min_rel theorems -/

theorem poolMinRel_explicit_depth (d : RecallDepth) (cfgExplicit : Option ExactRat)
    (cfgDepth : Option RecallDepth) :
    poolMinRel (some d) cfgExplicit cfgDepth = depthMinRel d := rfl

theorem poolMinRel_default_standard :
    poolMinRel none none none = poolMinRelStandard := rfl

theorem poolMinRel_deep_lt_standard :
    ExactRat.lt poolMinRelDeep poolMinRelStandard = true := by
  decide

/-! ## maxRat and bestScore? theorems -/

theorem maxRat_ge_left (a b : ExactRat) : ExactRat.le a (maxRat a b) = true := by
  unfold maxRat
  split
  · assumption
  · exact ExactRat.le_refl a

theorem maxRat_ge_right (a b : ExactRat) : ExactRat.le b (maxRat a b) = true := by
  unfold maxRat
  split
  · exact ExactRat.le_refl b
  · next h =>
    rcases ExactRat.le_total a b with hab | hba
    · contradiction
    · exact hba

theorem maxRat_mem_or (a b : ExactRat) : maxRat a b = a ∨ maxRat a b = b := by
  unfold maxRat
  split
  · exact Or.inr rfl
  · exact Or.inl rfl

private theorem foldl_maxRat_ge_init {α : Type} (score : α → ExactRat) (init : ExactRat) (xs : List α) :
    ExactRat.le init (xs.foldl (fun acc y => maxRat acc (score y)) init) = true := by
  induction xs generalizing init with
  | nil => exact ExactRat.le_refl init
  | cons y ys ih =>
    simp only [List.foldl_cons]
    exact ExactRat.le_trans (maxRat_ge_left init (score y)) (ih (maxRat init (score y)))

private theorem foldl_maxRat_ge_mem {α : Type} (score : α → ExactRat) (init : ExactRat) (xs : List α) :
    ∀ x ∈ xs, ExactRat.le (score x) (xs.foldl (fun acc y => maxRat acc (score y)) init) = true := by
  induction xs generalizing init with
  | nil => intro x hx; contradiction
  | cons y ys ih =>
    intro x hx
    simp only [List.foldl_cons]
    simp only [List.mem_cons] at hx
    rcases hx with rfl | hx_ys
    · exact ExactRat.le_trans (maxRat_ge_right init (score x)) (foldl_maxRat_ge_init score (maxRat init (score x)) ys)
    · exact ih (maxRat init (score y)) x hx_ys

private theorem foldl_maxRat_witness {α : Type} (score : α → ExactRat) (x0 : α) (xs : List α) :
    ∃ w ∈ x0 :: xs, xs.foldl (fun acc y => maxRat acc (score y)) (score x0) = score w := by
  suffices h : ∀ (init : ExactRat) (w0 : α) (rest : List α),
      (init = score w0) →
      ∃ w, (w = w0 ∨ w ∈ rest) ∧ rest.foldl (fun acc y => maxRat acc (score y)) init = score w by
    rcases h (score x0) x0 xs rfl with ⟨w, hw, heq⟩
    refine ⟨w, ?_, heq⟩
    simpa [List.mem_cons] using hw
  intro init w0 rest hinit
  induction rest generalizing init w0 with
  | nil => exact ⟨w0, Or.inl rfl, hinit⟩
  | cons y ys ih =>
    simp only [List.foldl_cons]
    rcases maxRat_mem_or init (score y) with h_left | h_right
    · have h_next : maxRat init (score y) = score w0 := h_left.trans hinit
      rcases ih (maxRat init (score y)) w0 h_next with ⟨w, hw, heq⟩
      refine ⟨w, ?_, heq⟩
      rcases hw with rfl | h_ys
      · exact Or.inl rfl
      · exact Or.inr (List.mem_cons_of_mem y h_ys)
    · rcases ih (maxRat init (score y)) y h_right with ⟨w, hw, heq⟩
      refine ⟨w, ?_, heq⟩
      rcases hw with rfl | h_ys
      · exact Or.inr (List.mem_cons_self ..)
      · exact Or.inr (List.mem_cons_of_mem y h_ys)

theorem bestScore?_ge_all {α : Type} (score : α → ExactRat) (items : List α) (best : ExactRat)
    (hbest : bestScore? score items = some best) :
    ∀ x ∈ items, ExactRat.le (score x) best = true := by
  cases items with
  | nil => simp [bestScore?] at hbest
  | cons x0 xs =>
    simp only [bestScore?, Option.some.injEq] at hbest
    subst hbest
    intro x hx
    simp only [List.mem_cons] at hx
    rcases hx with rfl | hx_xs
    · exact foldl_maxRat_ge_init score (score x) xs
    · exact foldl_maxRat_ge_mem score (score x0) xs x hx_xs

theorem bestScore?_witness {α : Type} (score : α → ExactRat) (items : List α) (best : ExactRat)
    (hbest : bestScore? score items = some best) :
    ∃ w ∈ items, score w = best := by
  cases items with
  | nil => simp [bestScore?] at hbest
  | cons x0 xs =>
    simp only [bestScore?, Option.some.injEq] at hbest
    rcases foldl_maxRat_witness score x0 xs with ⟨w, hw, heq⟩
    exact ⟨w, hw, heq.symm.trans hbest⟩

/-! ## relCut theorems -/

theorem relCut_nil {α : Type} (score : α → ExactRat) (rel : ExactRat) :
    relCut score rel [] = [] := rfl

theorem relCut_sublist {α : Type} (score : α → ExactRat) (rel : ExactRat) (items : List α) :
    (relCut score rel items).Sublist items := by
  unfold relCut
  cases bestScore? score items with
  | none => exact List.nil_sublist items
  | some best =>
    dsimp
    split
    · exact List.Sublist.refl items
    · exact List.filter_sublist

theorem relCut_mem_imp {α : Type} (score : α → ExactRat) (rel : ExactRat) (items : List α)
    {x : α} (hx : x ∈ relCut score rel items) : x ∈ items :=
  (relCut_sublist score rel items).mem hx

theorem relCut_nonpositive_basis {α : Type} (score : α → ExactRat) (rel : ExactRat)
    (items : List α) (best : ExactRat) (hbest : bestScore? score items = some best)
    (hbasis : ExactRat.le best ExactRat.zero = true ∨ ExactRat.le rel ExactRat.zero = true) :
    relCut score rel items = items := by
  unfold relCut
  rw [hbest]
  dsimp
  rcases hbasis with hb | hr
  · simp [hb]
  · simp [hr]

theorem relCut_sound {α : Type} (score : α → ExactRat) (rel : ExactRat)
    (items : List α) (best : ExactRat) (hbest : bestScore? score items = some best)
    (hbest_pos : ExactRat.le best ExactRat.zero = false)
    (hrel_pos : ExactRat.le rel ExactRat.zero = false) :
    ∀ x ∈ relCut score rel items, ExactRat.le (ExactRat.mul rel best) (score x) = true := by
  unfold relCut
  rw [hbest]
  dsimp
  simp [hbest_pos, hrel_pos]

theorem relCut_complete {α : Type} (score : α → ExactRat) (rel : ExactRat)
    (items : List α) (best : ExactRat) (hbest : bestScore? score items = some best)
    {x : α} (hx : x ∈ items) (hscore : ExactRat.le (ExactRat.mul rel best) (score x) = true) :
    x ∈ relCut score rel items := by
  unfold relCut
  rw [hbest]
  dsimp
  split
  · exact hx
  · exact List.mem_filter.mpr ⟨hx, hscore⟩

theorem relCut_keeps_best {α : Type} (score : α → ExactRat) (rel : ExactRat)
    (items : List α) (hrel_le_one : ExactRat.le rel ExactRat.one = true)
    (hnonempty : items ≠ []) :
    ∃ w ∈ relCut score rel items, ∀ x ∈ items, ExactRat.le (score x) (score w) = true := by
  cases items with
  | nil => contradiction
  | cons x0 xs =>
    let best := xs.foldl (fun acc y => maxRat acc (score y)) (score x0)
    have hbest_eq : bestScore? score (x0 :: xs) = some best := rfl
    rcases bestScore?_witness score (x0 :: xs) best hbest_eq with ⟨w, hw_mem, hw_score⟩
    have hge : ∀ x ∈ x0 :: xs, ExactRat.le (score x) (score w) = true := by
      intro x hx
      rw [hw_score]
      exact bestScore?_ge_all score (x0 :: xs) best hbest_eq x hx
    refine ⟨w, ?_, hge⟩
    unfold relCut
    rw [hbest_eq]
    dsimp
    by_cases hcond : ExactRat.le best ExactRat.zero = true ∨ ExactRat.le rel ExactRat.zero = true
    · have hb_or : (ExactRat.le best ExactRat.zero || ExactRat.le rel ExactRat.zero) = true := by
        rcases hcond with h1 | h2
        · simp [h1]
        · simp [h2]
      simp [hb_or, hw_mem]
    · have hb_false : ExactRat.le best ExactRat.zero = false := by
        cases h : ExactRat.le best ExactRat.zero with
        | false => rfl
        | true => exact absurd (Or.inl h) hcond
      have hr_false : ExactRat.le rel ExactRat.zero = false := by
        cases h : ExactRat.le rel ExactRat.zero with
        | false => rfl
        | true => exact absurd (Or.inr h) hcond
      have hb_pos : 0 < best.num := by
        have hnot : ¬(best.num * Int.ofNat 1 ≤ Int.ofNat 0 * Int.ofNat best.den) :=
          of_decide_eq_false hb_false
        have hnot' : ¬(best.num ≤ 0) := by
          simpa using hnot
        exact Int.lt_of_not_ge hnot'
      have h_mul_le : ExactRat.le (ExactRat.mul rel best) (score w) = true := by
        rw [hw_score]
        exact ExactRat.mul_le_left hb_pos hrel_le_one
      simp [hb_false, hr_false, hw_mem, h_mul_le]

/-! ## Non-vacuity witness theorems -/

/-- Non-vacuity witness for `ExactRat.le_trans` and `ExactRat.mul_le_left`. -/
theorem exactRat_le_mul_witness :
    let a := ExactRat.ofNat 4
    let b : ExactRat := { num := 1, den := 2, den_pos := by decide }
    let c := ExactRat.ofNat 5
    (0 < a.num) ∧ ExactRat.le b ExactRat.one = true ∧ ExactRat.le (ExactRat.mul b a) a = true ∧
      ExactRat.le (ExactRat.mul b a) c = true := by
  decide

/-- Non-vacuity witness for `bestScore?_ge_all` and `bestScore?_witness`. -/
theorem bestScore?_witness_example :
    bestScore? ExactRat.ofNat [3, 10, 5] = some (ExactRat.ofNat 10) ∧
      (∀ x ∈ [3, 10, 5], ExactRat.le (ExactRat.ofNat x) (ExactRat.ofNat 10) = true) := by
  decide

theorem relCut_witness_standard :
    relCut (fun n => ExactRat.ofNat n) poolMinRelStandard [10, 9, 5, 4, 3, 2, 1] = [10, 9, 5, 4, 3, 2] := by
  decide

theorem relCut_witness_half :
    relCut (fun n => ExactRat.ofNat n) { num := 1, den := 2, den_pos := by decide } [10, 9, 5, 4, 3] = [10, 9, 5] := by
  decide

/-- Non-vacuity witness for `relCut_nonpositive_basis`: when `best ≤ 0` or `rel ≤ 0`, all items are kept. -/
theorem relCut_nonpositive_basis_witness :
    relCut ExactRat.ofInt poolMinRelStandard [-3, -1, 0] = [-3, -1, 0] ∧
      relCut ExactRat.ofNat ExactRat.zero [10, 5, 1] = [10, 5, 1] := by
  decide

/-- Non-vacuity witness for `relCut_sound`, `relCut_complete`, and `relCut_keeps_best`. -/
theorem relCut_keeps_best_witness :
    let rel : ExactRat := { num := 1, den := 2, den_pos := by decide }
    let items := [10, 5, 4]
    ExactRat.le rel ExactRat.one = true ∧
      relCut ExactRat.ofNat rel items = [10, 5] ∧
      10 ∈ relCut ExactRat.ofNat rel items := by
  decide

/-! ## Non-truncation batching theorems (splitBatches) -/

theorem estimateTokensFromLen_pos (n : Nat) : 0 < estimateTokensFromLen n := by
  unfold estimateTokensFromLen
  exact Nat.succ_pos _

theorem estimateTokens_pos (s : String) : 0 < estimateTokens s :=
  estimateTokensFromLen_pos s.length

private theorem batchTokens_append {α : Type} (tokensOf : α → Nat) (xs ys : List α) :
    batchTokens tokensOf (xs ++ ys) = batchTokens tokensOf xs + batchTokens tokensOf ys := by
  unfold batchTokens
  rw [List.foldl_append]
  suffices h : ∀ (init : Nat) (zs : List α),
      zs.foldl (fun acc x => acc + tokensOf x) init = init + zs.foldl (fun acc x => acc + tokensOf x) 0 by
    exact h (xs.foldl (fun acc x => acc + tokensOf x) 0) ys
  intro init zs
  induction zs generalizing init with
  | nil => simp
  | cons z zs ih =>
    simp only [List.foldl_cons, Nat.zero_add]
    rw [ih (init + tokensOf z), ih (tokensOf z)]
    omega

private theorem splitBatchesAux_flatten {α : Type} (tokensOf : α → Nat) (budget : Nat)
    (curRev : List α) (used : Nat) (accRev : List (List α)) (rest : List α) :
    (splitBatchesAux tokensOf budget curRev used accRev rest).flatten =
      accRev.reverse.flatten ++ curRev.reverse ++ rest := by
  induction rest generalizing curRev used accRev with
  | nil =>
    unfold splitBatchesAux
    cases curRev with
    | nil => simp
    | cons c cs => simp
  | cons it rest ih =>
    unfold splitBatchesAux
    dsimp
    split
    · rw [ih [it] (tokensOf it) (curRev.reverse :: accRev)]
      simp [List.reverse_cons, List.append_assoc]
    · rw [ih (it :: curRev) (used + tokensOf it) accRev]
      simp [List.reverse_cons, List.append_assoc]

/-- Non-truncation: flattening `splitBatches` recovers the exact input list in order. -/
theorem splitBatches_flatten {α : Type} (tokensOf : α → Nat) (budget : Nat) (items : List α) :
    (splitBatches tokensOf budget items).flatten = items := by
  unfold splitBatches
  rw [splitBatchesAux_flatten]
  simp

private theorem splitBatchesAux_all_nonempty {α : Type} (tokensOf : α → Nat) (budget : Nat)
    (curRev : List α) (used : Nat) (accRev : List (List α)) (rest : List α)
    (hacc : ∀ b ∈ accRev, b ≠ []) :
    ∀ b ∈ splitBatchesAux tokensOf budget curRev used accRev rest, b ≠ [] := by
  induction rest generalizing curRev used accRev with
  | nil =>
    unfold splitBatchesAux
    cases curRev with
    | nil =>
      simp only [List.isEmpty_nil, ↓reduceIte, List.mem_reverse]
      exact hacc
    | cons c cs =>
      simp only [List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte, List.mem_reverse, List.mem_cons]
      intro b hb
      rcases hb with rfl | hb_acc
      · simp
      · exact hacc b hb_acc
  | cons it rest ih =>
    unfold splitBatchesAux
    dsimp
    split
    · next hsplit =>
      apply ih
      intro b hb
      simp only [List.mem_cons] at hb
      rcases hb with rfl | hb_acc
      · cases curRev with
        | nil => simp at hsplit
        | cons c cs => simp
      · exact hacc b hb_acc
    · exact ih _ _ _ hacc

/-- Every batch produced by `splitBatches` is non-empty. -/
theorem splitBatches_all_nonempty {α : Type} (tokensOf : α → Nat) (budget : Nat) (items : List α) :
    ∀ b ∈ splitBatches tokensOf budget items, b ≠ [] := by
  unfold splitBatches
  exact splitBatchesAux_all_nonempty tokensOf budget [] 0 [] items (fun _ h => by contradiction)

private theorem splitBatchesAux_budget_invariant {α : Type} (tokensOf : α → Nat) (budget : Nat)
    (curRev : List α) (used : Nat) (accRev : List (List α)) (rest : List α)
    (hused : used = batchTokens tokensOf curRev.reverse)
    (hcur : curRev.reverse.length ≤ 1 ∨ batchTokens tokensOf curRev.reverse ≤ budget)
    (hacc : ∀ b ∈ accRev, b.length ≤ 1 ∨ batchTokens tokensOf b ≤ budget) :
    ∀ b ∈ splitBatchesAux tokensOf budget curRev used accRev rest,
      b.length ≤ 1 ∨ batchTokens tokensOf b ≤ budget := by
  induction rest generalizing curRev used accRev with
  | nil =>
    unfold splitBatchesAux
    cases curRev with
    | nil =>
      simp only [List.isEmpty_nil, ↓reduceIte, List.mem_reverse]
      exact hacc
    | cons c cs =>
      simp only [List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte, List.mem_reverse, List.mem_cons]
      intro b hb
      rcases hb with rfl | hb_acc
      · exact hcur
      · exact hacc b hb_acc
  | cons it rest ih =>
    unfold splitBatchesAux
    dsimp
    split
    · apply ih [it] (tokensOf it) (curRev.reverse :: accRev)
      · simp [batchTokens]
      · left; simp
      · intro b hb
        simp only [List.mem_cons] at hb
        rcases hb with rfl | hb_acc
        · exact hcur
        · exact hacc b hb_acc
    · next hnot =>
      apply ih (it :: curRev) (used + tokensOf it) accRev
      · rw [List.reverse_cons, batchTokens_append, ← hused]
        simp [batchTokens]
      · cases curRev with
        | nil =>
          left; simp
        | cons c cs =>
          right
          have hle : used + tokensOf it ≤ budget := by
            simp only [List.isEmpty_cons, Bool.not_false, Bool.true_and, decide_eq_true_eq] at hnot
            exact Nat.le_of_not_lt hnot
          rw [List.reverse_cons, batchTokens_append, ← hused]
          have hit : batchTokens tokensOf [it] = tokensOf it := by simp [batchTokens]
          rw [hit]
          exact hle
      · exact hacc

/-- Every batch either fits within `budget` tokens, or is a singleton lone item
    that exceeded `budget` on its own (never clipped). -/
theorem splitBatches_batch_bound {α : Type} (tokensOf : α → Nat) (budget : Nat) (items : List α) :
    ∀ b ∈ splitBatches tokensOf budget items,
      b.length ≤ 1 ∨ batchTokens tokensOf b ≤ budget := by
  unfold splitBatches
  apply splitBatchesAux_budget_invariant tokensOf budget [] 0 [] items
  · rfl
  · left; simp
  · intro _ h; contradiction

/-- Non-vacuity witness for `splitBatches` matching `tests/test_scorecut.py`. -/
theorem splitBatches_witness :
    splitBatches estimateTokensFromLen 250 [400, 400, 4000, 40] = [[400, 400], [4000], [40]] := by
  decide

end ProspectaSpec.Scorecut

end
