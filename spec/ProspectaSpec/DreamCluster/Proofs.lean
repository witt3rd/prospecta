module

public import ProspectaSpec.DreamCluster.Types

@[expose] public section

namespace ProspectaSpec.DreamCluster

open ProspectaSpec
open ProspectaSpec.Dream

/-! ## 1. `_filter_notes` Guardrails (`filterClusterNotes`) -/

/-- Membership characterization for `filterClusterNotes`: a note is retained iff it is in `notes`,
    not superseded unless `includeSuperseded`, and not harmful unless `includeHarmful`. -/
theorem filterClusterNotes_mem_iff
    (notes : List ClusterNoteView) (includeSuperseded includeHarmful : Bool)
    (n : ClusterNoteView) :
    n ∈ filterClusterNotes notes includeSuperseded includeHarmful ↔
      n ∈ notes ∧
        (!n.isSuperseded || includeSuperseded) = true ∧
        (!n.isHarmful || includeHarmful) = true := by
  simp [filterClusterNotes, List.mem_filter, Bool.and_eq_true]

/-- Default guardrail (`includeSuperseded = false`): NO superseded note survives `filterClusterNotes`. -/
theorem filterClusterNotes_excludes_superseded
    (notes : List ClusterNoteView) (includeHarmful : Bool) (n : ClusterNoteView)
    (hn : n ∈ filterClusterNotes notes false includeHarmful) :
    n.isSuperseded = false := by
  rw [filterClusterNotes_mem_iff] at hn
  have h : (!n.isSuperseded || false) = true := hn.2.1
  simpa using h

/-- Harmful guardrail (`includeHarmful = false`): NO harmful note survives `filterClusterNotes`. -/
theorem filterClusterNotes_excludes_harmful
    (notes : List ClusterNoteView) (includeSuperseded : Bool) (n : ClusterNoteView)
    (hn : n ∈ filterClusterNotes notes includeSuperseded false) :
    n.isHarmful = false := by
  rw [filterClusterNotes_mem_iff] at hn
  have h : (!n.isHarmful || false) = true := hn.2.2
  simpa using h

/-- `filterClusterNotes` never increases list length. -/
theorem filterClusterNotes_length_le
    (notes : List ClusterNoteView) (includeSuperseded includeHarmful : Bool) :
    (filterClusterNotes notes includeSuperseded includeHarmful).length ≤ notes.length := by
  unfold filterClusterNotes
  exact List.length_filter_le _ notes

/-- Idempotence of `filterClusterNotes`. -/
theorem filterClusterNotes_idempotent
    (notes : List ClusterNoteView) (includeSuperseded includeHarmful : Bool) :
    filterClusterNotes (filterClusterNotes notes includeSuperseded includeHarmful)
      includeSuperseded includeHarmful =
      filterClusterNotes notes includeSuperseded includeHarmful := by
  unfold filterClusterNotes
  rw [List.filter_eq_self]
  intro n hn
  rw [List.mem_filter] at hn
  exact hn.2

/-- Non-vacuity witness for `filterClusterNotes`: superseded note is excluded by default,
    harmful note is kept when `includeHarmful = true` and excluded when `includeHarmful = false`. -/
theorem filterClusterNotes_witness :
    let nClean : ClusterNoteView := { note := { documentId := "d1" } }
    let nSup : ClusterNoteView := { note := { documentId := "d2", verificationStatus := .superseded } }
    let nHarm : ClusterNoteView := { note := { documentId := "d3", harmful := 1 } }
    filterClusterNotes [nClean, nSup, nHarm] false true = [nClean, nHarm] ∧
      filterClusterNotes [nClean, nSup, nHarm] false false = [nClean] := by
  decide

/-! ## 2. Exact Cosine & Jaccard Symmetry and Boundary Invariants -/

/-- Commutativity of `intDot`. -/
theorem intDot_comm (a b : List Int) : intDot a b = intDot b a := by
  induction a generalizing b with
  | nil =>
    cases b <;> rfl
  | cons x xs ih =>
    cases b with
    | nil => rfl
    | cons y ys =>
      simp only [intDot, ih ys, Int.mul_comm x y]

/-- `cosineMeetsThreshold` is symmetric in `(a, b)`. -/
theorem cosineMeetsThreshold_symm (a b : List Int) (threshold : ExactRat) :
    cosineMeetsThreshold a b threshold = cosineMeetsThreshold b a threshold := by
  unfold cosineMeetsThreshold
  have hlen : (a.isEmpty || b.isEmpty || a.length != b.length) =
      (b.isEmpty || a.isEmpty || b.length != a.length) := by
    by_cases ha : a.isEmpty <;> by_cases hb : b.isEmpty <;>
      by_cases hl : a.length = b.length
    · simp [ha, hb, hl]
    · simp [ha, hb]
    · simp [ha, hb]
    · simp [ha, hb]
    · simp [ha, hb]
    · simp [ha, hb]
    · simp [ha, hb, hl]
    · have h1 : (a.length != b.length) = true := bne_iff_ne.mpr hl
      have h2 : (b.length != a.length) = true := bne_iff_ne.mpr (Ne.symm hl)
      simp [ha, hb, h1, h2]
  rw [hlen]
  split
  · rfl
  · simp only [intDot_comm a b]
    by_cases hna : intNormSq a ≤ 0 <;> by_cases hnb : intNormSq b ≤ 0 <;>
      simp [hna, hnb, Int.mul_comm, Int.mul_left_comm, Int.mul_assoc]

/-- Missing or mismatched embeddings never meet any cosine threshold. -/
theorem embeddingMeetsThreshold_none_left (b? : Option (List Int)) (t : ExactRat) :
    embeddingMeetsThreshold none b? t = false := rfl

theorem embeddingMeetsThreshold_none_right (a? : Option (List Int)) (t : ExactRat) :
    embeddingMeetsThreshold a? none t = false := by
  cases a? <;> rfl

theorem cosineMeetsThreshold_empty_left (b : List Int) (t : ExactRat) :
    cosineMeetsThreshold [] b t = false := by
  simp [cosineMeetsThreshold]

theorem cosineMeetsThreshold_len_mismatch (a b : List Int) (t : ExactRat) (h : a.length ≠ b.length) :
    cosineMeetsThreshold a b t = false := by
  simp [cosineMeetsThreshold, h]

/-- Zero vector never meets any cosine threshold. -/
theorem cosineMeetsThreshold_zero_left (a b : List Int) (t : ExactRat) (hz : intNormSq a ≤ 0) :
    cosineMeetsThreshold a b t = false := by
  unfold cosineMeetsThreshold
  split
  · rfl
  · simp [hz]

/-- Self-similarity: any non-empty vector with `intNormSq a > 0` meets any threshold `t ≤ 1`. -/
theorem cosineMeetsThreshold_self
    (a : List Int) (t : ExactRat)
    (hne : a.isEmpty = false) (hpos : 0 < intNormSq a) (ht : ExactRat.le t ExactRat.one = true) :
    cosineMeetsThreshold a a t = true := by
  unfold cosineMeetsThreshold
  simp only [hne, Bool.false_or, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte]
  have hnotle : ¬ (intNormSq a ≤ 0) := Int.not_le.mpr hpos
  simp only [hnotle, Bool.or_self]
  change (if t.num ≥ 0 then decide (0 ≤ intDot a a ∧ t.num * t.num * intNormSq a * intNormSq a ≤ intDot a a * intDot a a * Int.ofNat t.den * Int.ofNat t.den)
    else decide (0 ≤ intDot a a ∨ intDot a a * intDot a a * Int.ofNat t.den * Int.ofNat t.den ≤ t.num * t.num * intNormSq a * intNormSq a)) = true
  have hna : intNormSq a = intDot a a := rfl
  have hle : t.num ≤ Int.ofNat t.den := by
    unfold ExactRat.le ExactRat.one ExactRat.ofNat at ht
    simp only [decide_eq_true_eq] at ht
    change t.num * 1 ≤ 1 * Int.ofNat t.den at ht
    omega
  have hdpos : (0 : Int) < Int.ofNat t.den := Int.natCast_pos.mpr t.den_pos
  have hdnonneg : (0 : Int) ≤ Int.ofNat t.den := Int.le_of_lt hdpos
  split
  · next ht0 =>
    rw [decide_eq_true_eq]
    refine ⟨Int.le_of_lt hpos, ?_⟩
    have hsq : t.num * t.num ≤ Int.ofNat t.den * Int.ofNat t.den :=
      Int.mul_le_mul hle hle ht0 hdnonneg
    have hna2 : 0 ≤ intDot a a * intDot a a :=
      Int.mul_nonneg (Int.le_of_lt hpos) (Int.le_of_lt hpos)
    have hmul := Int.mul_le_mul_of_nonneg_right hsq hna2
    simpa [hna, Int.mul_assoc, Int.mul_left_comm, Int.mul_comm] using hmul
  · rw [decide_eq_true_eq]
    left
    exact Int.le_of_lt hpos

/-- Non-vacuity witness for cosine threshold (`cosineMeetsThreshold_self`, `cosineMeetsThreshold_zero_left`,
    `cosineMeetsThreshold_len_mismatch`): `[10, 0]` vs `[9, 1]` has `cos^2 = 81 / 82 ≥ 0.81 = 0.90^2`,
    so it meets `defaultCosineThreshold`, `[10, 0]` meets self-similarity, while `[10, 0]` vs `[0, 10]`,
    zero vector `[0, 0]`, and length-mismatched `[10]` do not. -/
theorem cosineMeetsThreshold_witness :
    cosineMeetsThreshold [10, 0] [9, 1] defaultCosineThreshold = true ∧
      cosineMeetsThreshold [10, 0] [10, 0] defaultCosineThreshold = true ∧
      cosineMeetsThreshold [10, 0] [0, 10] defaultCosineThreshold = false ∧
      cosineMeetsThreshold [0, 0] [10, 0] defaultCosineThreshold = false ∧
      cosineMeetsThreshold [10] [10, 0] defaultCosineThreshold = false := by
  decide

/-- Empty token sets yield `exactJaccard = 0` and fail any positive threshold. -/
theorem exactJaccard_empty_left (b : List String) :
    exactJaccard [] b = ExactRat.zero := by
  simp [exactJaccard, dedupTokens]

theorem exactJaccard_empty_right (a : List String) :
    exactJaccard a [] = ExactRat.zero := by
  simp [exactJaccard, dedupTokens]

theorem jaccardMeetsThreshold_empty_left (b : List String) (t : ExactRat) (ht : ExactRat.isPos t = true) :
    jaccardMeetsThreshold [] b t = false := by
  have hnotle : ExactRat.le t ExactRat.zero = false := by
    unfold ExactRat.isPos at ht
    unfold ExactRat.le ExactRat.zero ExactRat.ofNat
    simp only [decide_eq_true_eq] at ht
    rw [decide_eq_false_iff_not]
    change ¬ (t.num * 1 ≤ 0 * Int.ofNat t.den)
    omega
  simp [jaccardMeetsThreshold, dedupTokens, hnotle]

/-- Non-vacuity witness for Jaccard threshold:
    9 shared tokens out of 10 total (`9/10 = 0.90 ≥ 0.85`) meets `defaultJaccardThreshold`,
    while 4 shared out of 5 (`4/5 = 0.80 < 0.85`) and empty token lists do not. -/
theorem jaccardMeetsThreshold_witness :
    let t9 := ["t1", "t2", "t3", "t4", "t5", "t6", "t7", "t8", "t9"]
    let t10 := t9 ++ ["t10"]
    let t4 := ["a1", "a2", "a3", "a4"]
    let t5 := t4 ++ ["a5"]
    jaccardMeetsThreshold t9 t10 defaultJaccardThreshold = true ∧
      jaccardMeetsThreshold t4 t5 defaultJaccardThreshold = false ∧
      jaccardMeetsThreshold [] t10 defaultJaccardThreshold = false := by
  decide

/-! ## 3. Deterministic `_canonical_rank_key` Order & Canonical Selection -/

private theorem string_lt_asymm {a b : String} (h : a < b) : ¬ (b < a) := by
  intro hba
  exact Std.lt_irrefl (Std.lt_trans h hba)

private theorem string_trichotomous (a b : String) : a < b ∨ a = b ∨ b < a := by
  by_cases hlt : a < b
  · exact Or.inl hlt
  · by_cases hgt : b < a
    · exact Or.inr (Or.inr hgt)
    · exact Or.inr (Or.inl (Std.le_antisymm (Std.not_lt.mp hgt) (Std.not_lt.mp hlt)))

private theorem lex_nat_trans {a b c : Nat} {p1 p2 p3 : Bool}
    (h1 : (if a != b then decide (a < b) else p1) = true)
    (h2 : (if b != c then decide (b < c) else p2) = true)
    (hp : a = b → b = c → p1 = true → p2 = true → p3 = true) :
    (if a != c then decide (a < c) else p3) = true := by
  by_cases hab : a = b <;> by_cases hbc : b = c
  · subst hab hbc
    simp only [bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at h1 h2 ⊢
    exact hp rfl rfl h1 h2
  · subst hab
    simp only [bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at h1
    simp only [bne_iff_ne, ne_eq, hbc, not_false_eq_true, ↓reduceIte, decide_eq_true_eq] at h2 ⊢
    exact h2
  · subst hbc
    simp only [bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at h2
    simp only [bne_iff_ne, ne_eq, hab, not_false_eq_true, ↓reduceIte, decide_eq_true_eq] at h1 ⊢
    exact h1
  · simp only [bne_iff_ne, ne_eq, hab, hbc, not_false_eq_true, ↓reduceIte, decide_eq_true_eq] at h1 h2 ⊢
    have hac : a ≠ c := by omega
    simp [hac]; omega

private theorem lex_int_trans {a b c : Int} {p1 p2 p3 : Bool}
    (h1 : (if a != b then decide (a < b) else p1) = true)
    (h2 : (if b != c then decide (b < c) else p2) = true)
    (hp : a = b → b = c → p1 = true → p2 = true → p3 = true) :
    (if a != c then decide (a < c) else p3) = true := by
  by_cases hab : a = b <;> by_cases hbc : b = c
  · subst hab hbc
    simp only [bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at h1 h2 ⊢
    exact hp rfl rfl h1 h2
  · subst hab
    simp only [bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at h1
    simp only [bne_iff_ne, ne_eq, hbc, not_false_eq_true, ↓reduceIte, decide_eq_true_eq] at h2 ⊢
    exact h2
  · subst hbc
    simp only [bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at h2
    simp only [bne_iff_ne, ne_eq, hab, not_false_eq_true, ↓reduceIte, decide_eq_true_eq] at h1 ⊢
    exact h1
  · simp only [bne_iff_ne, ne_eq, hab, hbc, not_false_eq_true, ↓reduceIte, decide_eq_true_eq] at h1 h2 ⊢
    have hac : a ≠ c := by omega
    simp [hac]; omega

private theorem lex_str_trans {a b c : String} {p1 p2 p3 : Bool}
    (h1 : (if a != b then decide (a < b) else p1) = true)
    (h2 : (if b != c then decide (b < c) else p2) = true)
    (hp : a = b → b = c → p1 = true → p2 = true → p3 = true) :
    (if a != c then decide (a < c) else p3) = true := by
  by_cases hab : a = b <;> by_cases hbc : b = c
  · subst hab hbc
    simp only [bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at h1 h2 ⊢
    exact hp rfl rfl h1 h2
  · subst hab
    simp only [bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at h1
    simp only [bne_iff_ne, ne_eq, hbc, not_false_eq_true, ↓reduceIte, decide_eq_true_eq] at h2 ⊢
    exact h2
  · subst hbc
    simp only [bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at h2
    simp only [bne_iff_ne, ne_eq, hab, not_false_eq_true, ↓reduceIte, decide_eq_true_eq] at h1 ⊢
    exact h1
  · simp only [bne_iff_ne, ne_eq, hab, hbc, not_false_eq_true, ↓reduceIte, decide_eq_true_eq] at h1 h2 ⊢
    have hac : a ≠ c := by
      intro h; rw [h] at h1; exact string_lt_asymm h1 h2
    simp [hac, Std.lt_trans h1 h2]

/-- `CanonicalRankKey.lt` is irreflexive. -/
theorem CanonicalRankKey.lt_irrefl (a : CanonicalRankKey) :
    CanonicalRankKey.lt a a = false := by
  simp [CanonicalRankKey.lt, Std.lt_irrefl]

/-- `CanonicalRankKey.lt` is asymmetric: `a < b → ¬ (b < a)`. -/
theorem CanonicalRankKey.lt_asymm {a b : CanonicalRankKey}
    (hab : CanonicalRankKey.lt a b = true) : CanonicalRankKey.lt b a = false := by
  unfold CanonicalRankKey.lt at hab ⊢
  by_cases h1 : a.isSuperseded = b.isSuperseded
  · simp only [h1, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at hab ⊢
    by_cases h2 : a.isHarmful = b.isHarmful
    · simp only [h2, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at hab ⊢
      by_cases h3 : a.isVerified = b.isVerified
      · simp only [h3, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at hab ⊢
        by_cases h4 : a.negUsed = b.negUsed
        · simp only [h4, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at hab ⊢
          by_cases h5 : a.negRecalled = b.negRecalled
          · simp only [h5, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at hab ⊢
            by_cases h6 : a.harmful = b.harmful
            · simp only [h6, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at hab ⊢
              by_cases h7 : a.negConsidered = b.negConsidered
              · simp only [h7, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at hab ⊢
                by_cases h8 : a.source = b.source
                · simp only [h8, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at hab ⊢
                  simp only [decide_eq_true_eq, decide_eq_false_iff_not] at hab ⊢
                  exact string_lt_asymm hab
                · have h8' : b.source ≠ a.source := Ne.symm h8
                  simp only [bne_iff_ne, ne_eq, h8, not_false_eq_true, ↓reduceIte, h8',
                    decide_eq_true_eq, decide_eq_false_iff_not] at hab ⊢
                  exact string_lt_asymm hab
              · have h7' : b.negConsidered ≠ a.negConsidered := Ne.symm h7
                simp only [bne_iff_ne, ne_eq, h7, not_false_eq_true, ↓reduceIte, h7',
                  decide_eq_true_eq, decide_eq_false_iff_not] at hab ⊢
                omega
            · have h6' : b.harmful ≠ a.harmful := Ne.symm h6
              simp only [bne_iff_ne, ne_eq, h6, not_false_eq_true, ↓reduceIte, h6',
                decide_eq_true_eq, decide_eq_false_iff_not] at hab ⊢
              omega
          · have h5' : b.negRecalled ≠ a.negRecalled := Ne.symm h5
            simp only [bne_iff_ne, ne_eq, h5, not_false_eq_true, ↓reduceIte, h5',
              decide_eq_true_eq, decide_eq_false_iff_not] at hab ⊢
            omega
        · have h4' : b.negUsed ≠ a.negUsed := Ne.symm h4
          simp only [bne_iff_ne, ne_eq, h4, not_false_eq_true, ↓reduceIte, h4',
            decide_eq_true_eq, decide_eq_false_iff_not] at hab ⊢
          omega
      · have h3' : b.isVerified ≠ a.isVerified := Ne.symm h3
        simp only [bne_iff_ne, ne_eq, h3, not_false_eq_true, ↓reduceIte, h3',
          decide_eq_true_eq, decide_eq_false_iff_not] at hab ⊢
        omega
    · have h2' : b.isHarmful ≠ a.isHarmful := Ne.symm h2
      simp only [bne_iff_ne, ne_eq, h2, not_false_eq_true, ↓reduceIte, h2',
        decide_eq_true_eq, decide_eq_false_iff_not] at hab ⊢
      omega
  · have h1' : b.isSuperseded ≠ a.isSuperseded := Ne.symm h1
    simp only [bne_iff_ne, ne_eq, h1, not_false_eq_true, ↓reduceIte, h1',
      decide_eq_true_eq, decide_eq_false_iff_not] at hab ⊢
    omega

/-- `CanonicalRankKey.lt` is trichotomous: `a < b ∨ a = b ∨ b < a`. -/
theorem CanonicalRankKey.lt_trichotomous (a b : CanonicalRankKey) :
    CanonicalRankKey.lt a b = true ∨ a = b ∨ CanonicalRankKey.lt b a = true := by
  cases a with | mk a1 a2 a3 a4 a5 a6 a7 a8 a9 =>
  cases b with | mk b1 b2 b3 b4 b5 b6 b7 b8 b9 =>
  by_cases h1 : a1 = b1
  · subst h1
    by_cases h2 : a2 = b2
    · subst h2
      by_cases h3 : a3 = b3
      · subst h3
        by_cases h4 : a4 = b4
        · subst h4
          by_cases h5 : a5 = b5
          · subst h5
            by_cases h6 : a6 = b6
            · subst h6
              by_cases h7 : a7 = b7
              · subst h7
                by_cases h8 : a8 = b8
                · subst h8
                  rcases string_trichotomous a9 b9 with hlt | heq | hgt
                  · left; simp [CanonicalRankKey.lt, hlt]
                  · subst heq; right; left; rfl
                  · right; right; simp [CanonicalRankKey.lt, hgt]
                · rcases string_trichotomous a8 b8 with hlt | heq | hgt
                  · left; simp [CanonicalRankKey.lt, h8, hlt]
                  · contradiction
                  · right; right; simp [CanonicalRankKey.lt, Ne.symm h8, hgt]
              · rcases Int.lt_trichotomy a7 b7 with hlt | heq | hgt
                · left; simp [CanonicalRankKey.lt, h7, hlt]
                · contradiction
                · right; right; simp [CanonicalRankKey.lt, Ne.symm h7, hgt]
            · rcases Nat.lt_trichotomy a6 b6 with hlt | heq | hgt
              · left; simp [CanonicalRankKey.lt, h6, hlt]
              · contradiction
              · right; right; simp [CanonicalRankKey.lt, Ne.symm h6, hgt]
          · rcases Int.lt_trichotomy a5 b5 with hlt | heq | hgt
            · left; simp [CanonicalRankKey.lt, h5, hlt]
            · contradiction
            · right; right; simp [CanonicalRankKey.lt, Ne.symm h5, hgt]
        · rcases Int.lt_trichotomy a4 b4 with hlt | heq | hgt
          · left; simp [CanonicalRankKey.lt, h4, hlt]
          · contradiction
          · right; right; simp [CanonicalRankKey.lt, Ne.symm h4, hgt]
      · rcases Nat.lt_trichotomy a3 b3 with hlt | heq | hgt
        · left; simp [CanonicalRankKey.lt, h3, hlt]
        · contradiction
        · right; right; simp [CanonicalRankKey.lt, Ne.symm h3, hgt]
    · rcases Nat.lt_trichotomy a2 b2 with hlt | heq | hgt
      · left; simp [CanonicalRankKey.lt, h2, hlt]
      · contradiction
      · right; right; simp [CanonicalRankKey.lt, Ne.symm h2, hgt]
  · rcases Nat.lt_trichotomy a1 b1 with hlt | heq | hgt
    · left; simp [CanonicalRankKey.lt, h1, hlt]
    · contradiction
    · right; right; simp [CanonicalRankKey.lt, Ne.symm h1, hgt]

/-- `CanonicalRankKey.lt` is transitive: `a < b → b < c → a < c`. -/
theorem CanonicalRankKey.lt_trans {a b c : CanonicalRankKey}
    (hab : CanonicalRankKey.lt a b = true) (hbc : CanonicalRankKey.lt b c = true) :
    CanonicalRankKey.lt a c = true := by
  unfold CanonicalRankKey.lt at hab hbc ⊢
  refine lex_nat_trans hab hbc fun _ _ h1 h2 => ?_
  refine lex_nat_trans h1 h2 fun _ _ h1 h2 => ?_
  refine lex_nat_trans h1 h2 fun _ _ h1 h2 => ?_
  refine lex_int_trans h1 h2 fun _ _ h1 h2 => ?_
  refine lex_int_trans h1 h2 fun _ _ h1 h2 => ?_
  refine lex_nat_trans h1 h2 fun _ _ h1 h2 => ?_
  refine lex_int_trans h1 h2 fun _ _ h1 h2 => ?_
  refine lex_str_trans h1 h2 fun _ _ h1 h2 => ?_
  simp only [decide_eq_true_eq] at h1 h2 ⊢
  exact Std.lt_trans h1 h2

/-- `CanonicalRankKey.le` is reflexive. -/
theorem CanonicalRankKey.le_refl (a : CanonicalRankKey) :
    CanonicalRankKey.le a a = true := by
  simp [CanonicalRankKey.le, CanonicalRankKey.lt_irrefl]

/-- `CanonicalRankKey.le` is total: for all `a, b`, `a ≤ b ∨ b ≤ a`. -/
theorem CanonicalRankKey.le_total (a b : CanonicalRankKey) :
    CanonicalRankKey.le a b = true ∨ CanonicalRankKey.le b a = true := by
  unfold CanonicalRankKey.le
  cases hba : CanonicalRankKey.lt b a with
  | false => left; rfl
  | true =>
    right
    simp [CanonicalRankKey.lt_asymm hba]

/-- `CanonicalRankKey.le` is antisymmetric: `a ≤ b → b ≤ a → a = b`. -/
theorem CanonicalRankKey.le_antisymm {a b : CanonicalRankKey}
    (hab : CanonicalRankKey.le a b = true) (hba : CanonicalRankKey.le b a = true) :
    a = b := by
  unfold CanonicalRankKey.le at hab hba
  rcases CanonicalRankKey.lt_trichotomous a b with hlt | heq | hgt
  · simp [hlt] at hba
  · exact heq
  · simp [hgt] at hab

/-- `CanonicalRankKey.le` is transitive. -/
theorem CanonicalRankKey.le_trans {a b c : CanonicalRankKey}
    (hab : CanonicalRankKey.le a b = true) (hbc : CanonicalRankKey.le b c = true) :
    CanonicalRankKey.le a c = true := by
  unfold CanonicalRankKey.le at hab hbc ⊢
  simp only [Bool.not_eq_true'] at hab hbc ⊢
  rcases CanonicalRankKey.lt_trichotomous a b with h1 | rfl | h1
  · rcases CanonicalRankKey.lt_trichotomous b c with h2 | rfl | h2
    · exact CanonicalRankKey.lt_asymm (CanonicalRankKey.lt_trans h1 h2)
    · exact hab
    · simp [h2] at hbc
  · exact hbc
  · simp [h1] at hab

/-- Note-level rank comparison `canonicalRankLe` is total and transitive. -/
theorem canonicalRankLe_total (a b : ClusterNoteView) :
    (canonicalRankLe a b || canonicalRankLe b a) = true := by
  rcases CanonicalRankKey.le_total (canonicalRankKey a) (canonicalRankKey b) with h | h <;>
    simp [canonicalRankLe, h]

theorem canonicalRankLe_trans (a b c : ClusterNoteView)
    (hab : canonicalRankLe a b = true) (hbc : canonicalRankLe b c = true) :
    canonicalRankLe a c = true :=
  CanonicalRankKey.le_trans hab hbc

private theorem insertBy_perm {α : Type} (le : α → α → Bool) (x : α) (xs : List α) :
    (insertBy le x xs).Perm (x :: xs) := by
  induction xs with
  | nil => exact List.Perm.refl [x]
  | cons y ys ih =>
    unfold insertBy
    split
    · exact List.Perm.refl _
    · exact List.Perm.trans (List.Perm.cons y ih) (List.Perm.swap x y ys)

private theorem sortBy_perm {α : Type} (le : α → α → Bool) (xs : List α) :
    (sortBy le xs).Perm xs := by
  induction xs with
  | nil => exact List.Perm.refl []
  | cons x xs ih =>
    unfold sortBy
    exact List.Perm.trans (insertBy_perm le x (sortBy le xs)) (List.Perm.cons x ih)

private theorem insertBy_mem {α : Type} (le : α → α → Bool) (x z : α) (xs : List α) :
    z ∈ insertBy le x xs ↔ z = x ∨ z ∈ xs :=
  (insertBy_perm le x xs).mem_iff.trans List.mem_cons

private theorem insertBy_pairwise {α : Type} (le : α → α → Bool)
    (trans : ∀ a b c, le a b = true → le b c = true → le a c = true)
    (total : ∀ a b, (le a b || le b a) = true)
    (x : α) (xs : List α)
    (hxs : List.Pairwise (fun a b => le a b = true) xs) :
    List.Pairwise (fun a b => le a b = true) (insertBy le x xs) := by
  induction xs with
  | nil => exact List.pairwise_singleton _ x
  | cons y ys ih =>
    unfold insertBy
    cases hxy : le x y with
    | true =>
      simp only [↓reduceIte, List.pairwise_cons]
      refine ⟨?_, (List.pairwise_cons.mp hxs).1, (List.pairwise_cons.mp hxs).2⟩
      intro z hz
      rcases List.mem_cons.mp hz with rfl | hzs
      · exact hxy
      · exact trans x y z hxy ((List.pairwise_cons.mp hxs).1 z hzs)
    | false =>
      simp only [Bool.false_eq_true, ↓reduceIte, List.pairwise_cons]
      have hyx : le y x = true := by
        have ht := total x y
        simp [hxy] at ht
        exact ht
      have hpw := List.pairwise_cons.mp hxs
      refine ⟨?_, ih hpw.2⟩
      intro z hz
      rw [insertBy_mem] at hz
      rcases hz with rfl | hzs
      · exact hyx
      · exact hpw.1 z hzs

private theorem sortBy_pairwise {α : Type} (le : α → α → Bool)
    (trans : ∀ a b c, le a b = true → le b c = true → le a c = true)
    (total : ∀ a b, (le a b || le b a) = true)
    (xs : List α) :
    List.Pairwise (fun a b => le a b = true) (sortBy le xs) := by
  induction xs with
  | nil => exact List.Pairwise.nil
  | cons x xs ih =>
    unfold sortBy
    exact insertBy_pairwise le trans total x (sortBy le xs) ih

/-- `rankClusterNotes` is a permutation of its input (no notes lost or duplicated). -/
theorem rankClusterNotes_perm (notes : List ClusterNoteView) :
    (rankClusterNotes notes).Perm notes :=
  sortBy_perm canonicalRankLe notes

/-- `rankClusterNotes` produces a list sorted pairwise by `canonicalRankLe`. -/
theorem rankClusterNotes_pairwise (notes : List ClusterNoteView) :
    List.Pairwise (fun a b => canonicalRankLe a b = true) (rankClusterNotes notes) :=
  sortBy_pairwise canonicalRankLe canonicalRankLe_trans canonicalRankLe_total notes

/-- In any non-empty ranked list `c :: dups = rankClusterNotes notes`, the head `c` has
    `canonicalRankLe c n = true` for every `n ∈ notes`. -/
theorem rankClusterNotes_head_le_all
    (notes : List ClusterNoteView) (c : ClusterNoteView) (dups : List ClusterNoteView)
    (hEq : rankClusterNotes notes = c :: dups)
    (n : ClusterNoteView) (hn : n ∈ notes) :
    canonicalRankLe c n = true := by
  have hmem : n ∈ rankClusterNotes notes := (rankClusterNotes_perm notes).mem_iff.mpr hn
  rw [hEq] at hmem
  rcases List.mem_cons.mp hmem with rfl | hdup
  · exact CanonicalRankKey.le_refl _
  · have hpw := rankClusterNotes_pairwise notes
    rw [hEq, List.pairwise_cons] at hpw
    exact hpw.1 n hdup

/-- Non-superseded note ALWAYS outranks a superseded note under `canonicalRankKey`. -/
theorem canonicalRankKey_nonSuperseded_lt_superseded
    (a b : ClusterNoteView) (ha : a.isSuperseded = false) (hb : b.isSuperseded = true) :
    CanonicalRankKey.lt (canonicalRankKey a) (canonicalRankKey b) = true := by
  simp [CanonicalRankKey.lt, canonicalRankKey, ha, hb]

/-- Non-harmful, non-superseded note ALWAYS outranks a harmful note under `canonicalRankKey`. -/
theorem canonicalRankKey_nonHarmful_lt_harmful
    (a b : ClusterNoteView)
    (haS : a.isSuperseded = false) (haH : a.isHarmful = false)
    (hbS : b.isSuperseded = false) (hbH : b.isHarmful = true) :
    CanonicalRankKey.lt (canonicalRankKey a) (canonicalRankKey b) = true := by
  simp [CanonicalRankKey.lt, canonicalRankKey, haS, haH, hbS, hbH]

/-- Verified, non-superseded, non-harmful note outranks an unverified note under `canonicalRankKey`. -/
theorem canonicalRankKey_verified_lt_unverified
    (a b : ClusterNoteView)
    (haS : a.isSuperseded = false) (haH : a.isHarmful = false)
    (haV : a.verificationStatus = .verified)
    (hbS : b.isSuperseded = false) (hbH : b.isHarmful = false)
    (hbV : b.verificationStatus = .unverified) :
    CanonicalRankKey.lt (canonicalRankKey a) (canonicalRankKey b) = true := by
  have hvv : (VerificationStatus.verified == VerificationStatus.verified) = true := rfl
  have huv : (VerificationStatus.unverified == VerificationStatus.verified) = false := rfl
  unfold ClusterNoteView.verificationStatus at haV hbV
  simp [CanonicalRankKey.lt, canonicalRankKey, haS, haH, hbS, hbH,
    ClusterNoteView.verificationStatus, haV, hbV, hvv, huv]

/-- Non-vacuity witness for canonical rank selection:
    verified note outranks unverified even with fewer `used`, and higher `used` breaks ties. -/
theorem rankClusterNotes_witness :
    let nVer : ClusterNoteView :=
      { note := { documentId := "d1", source := "s2", verificationStatus := .verified, used := 0 } }
    let nUnvHigh : ClusterNoteView :=
      { note := { documentId := "d2", source := "s1", verificationStatus := .unverified, used := 10 } }
    let nUnvLow : ClusterNoteView :=
      { note := { documentId := "d3", source := "s0", verificationStatus := .unverified, used := 2 } }
    rankClusterNotes [nUnvLow, nUnvHigh, nVer] = [nVer, nUnvHigh, nUnvLow] := by
  decide

/-! ## 4. Cluster Non-Singleton & Provenance Guardrail Invariants -/

/-- Every cluster emitted by `clusterNearDuplicates` is non-singleton (`notes.length ≥ 2`),
    has `notes = canonical :: duplicates`, and has `duplicates.length ≥ 1`. -/
theorem clusterNearDuplicates_nonSingleton
    (notes : List ClusterNoteView)
    (cosineThreshold jaccardThreshold : ExactRat)
    (includeSuperseded includeHarmful : Bool)
    (c : DreamClusterSpec)
    (hc : c ∈ clusterNearDuplicates notes cosineThreshold jaccardThreshold includeSuperseded includeHarmful) :
    c.notes = c.canonical :: c.duplicates ∧ c.notes.length ≥ 2 ∧ c.duplicates.length ≥ 1 := by
  unfold clusterNearDuplicates at hc
  dsimp only at hc
  split at hc
  · cases hc
  · rw [List.mem_filterMap] at hc
    rcases hc with ⟨idxs, _, hEq⟩
    split at hEq
    · cases hEq
    · split at hEq
      · cases hEq
      · cases hEq
      · next canonical duplicates hne heq =>
        cases hEq
        cases duplicates with
        | nil => exact absurd rfl hne
        | cons d ds =>
          refine ⟨heq, ?_, ?_⟩
          · rw [heq]; simp
          · simp

/-- Every note in every cluster emitted by `clusterNearDuplicates` came from `filterClusterNotes`
    and therefore from `notes`. -/
theorem clusterNearDuplicates_notes_mem_filter
    (notes : List ClusterNoteView)
    (cosineThreshold jaccardThreshold : ExactRat)
    (includeSuperseded includeHarmful : Bool)
    (c : DreamClusterSpec)
    (hc : c ∈ clusterNearDuplicates notes cosineThreshold jaccardThreshold includeSuperseded includeHarmful)
    (n : ClusterNoteView)
    (hn : n ∈ c.notes) :
    n ∈ filterClusterNotes notes includeSuperseded includeHarmful := by
  unfold clusterNearDuplicates at hc
  dsimp only at hc
  split at hc
  · cases hc
  · rw [List.mem_filterMap] at hc
    rcases hc with ⟨idxs, _, hEq⟩
    split at hEq
    · cases hEq
    · split at hEq
      · cases hEq
      · cases hEq
      · next canonical duplicates _ _ =>
        cases hEq
        dsimp only at hn
        have hmem := (rankClusterNotes_perm _).mem_iff.mp hn
        rw [List.mem_filterMap] at hmem
        rcases hmem with ⟨i, _, hi⟩
        exact List.mem_of_getElem? hi

/-- Default guardrail on `clusterNearDuplicates`: when `includeSuperseded = false`,
    NO superseded note can appear anywhere in `c.notes` (including `c.canonical` and `c.duplicates`). -/
theorem clusterNearDuplicates_excludes_superseded
    (notes : List ClusterNoteView)
    (cosineThreshold jaccardThreshold : ExactRat)
    (includeHarmful : Bool)
    (c : DreamClusterSpec)
    (hc : c ∈ clusterNearDuplicates notes cosineThreshold jaccardThreshold false includeHarmful)
    (n : ClusterNoteView)
    (hn : n ∈ c.notes) :
    n.isSuperseded = false :=
  filterClusterNotes_excludes_superseded notes includeHarmful n
    (clusterNearDuplicates_notes_mem_filter notes cosineThreshold jaccardThreshold false includeHarmful c hc n hn)

/-- Harmful guardrail on `clusterNearDuplicates`: when `includeHarmful = false`,
    NO harmful note can appear anywhere in `c.notes`. -/
theorem clusterNearDuplicates_excludes_harmful
    (notes : List ClusterNoteView)
    (cosineThreshold jaccardThreshold : ExactRat)
    (includeSuperseded : Bool)
    (c : DreamClusterSpec)
    (hc : c ∈ clusterNearDuplicates notes cosineThreshold jaccardThreshold includeSuperseded false)
    (n : ClusterNoteView)
    (hn : n ∈ c.notes) :
    n.isHarmful = false :=
  filterClusterNotes_excludes_harmful notes includeSuperseded n
    (clusterNearDuplicates_notes_mem_filter notes cosineThreshold jaccardThreshold includeSuperseded false c hc n hn)

/-- Non-vacuity witness for `clusterNearDuplicates`:
    two near-duplicate notes (one verified, one unverified) plus a superseded near-duplicate
    and an unrelated singleton produce 1 cluster of size 2 with the verified note as `canonical`,
    excluding both the superseded note and the singleton. -/
theorem clusterNearDuplicates_witness :
    let n1 : ClusterNoteView :=
      { note := { documentId := "d1", source := "s1", verificationStatus := .verified }
        embedding? := some [10, 0]
        exactTokens := ["alpha", "beta", "gamma"] }
    let n2 : ClusterNoteView :=
      { note := { documentId := "d2", source := "s2", verificationStatus := .unverified }
        embedding? := some [9, 1]
        exactTokens := ["alpha", "beta", "delta"] }
    let nSup : ClusterNoteView :=
      { note := { documentId := "d3", source := "s0", verificationStatus := .superseded }
        embedding? := some [10, 0]
        exactTokens := ["alpha", "beta", "gamma"] }
    let nOther : ClusterNoteView :=
      { note := { documentId := "d4", source := "s3" }
        embedding? := some [0, 10]
        exactTokens := ["omega"] }
    let cs := clusterNearDuplicates [n1, n2, nSup, nOther]
    cs.length = 1 ∧
      cs.head!.canonical = n1 ∧
      cs.head!.duplicates = [n2] ∧
      cs.head!.matchSignals = [.pgvector] := by
  decide

end ProspectaSpec.DreamCluster

end
