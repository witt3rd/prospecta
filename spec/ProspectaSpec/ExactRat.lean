module

public import ProspectaSpec.Basic

@[expose] public section

namespace ProspectaSpec.ExactRat

/-! ## Arithmetic operations (`add`, `sub`, `neg`, `eqv`, `divNat`) -/

/-- Exact addition `a + b = (a.num * b.den + b.num * a.den) / (a.den * b.den)`. -/
def add (a b : ExactRat) : ExactRat :=
  { num := a.num * Int.ofNat b.den + b.num * Int.ofNat a.den
    den := a.den * b.den
    den_pos := Nat.mul_pos a.den_pos b.den_pos }

/-- Exact subtraction `a - b = (a.num * b.den - b.num * a.den) / (a.den * b.den)`. -/
def sub (a b : ExactRat) : ExactRat :=
  { num := a.num * Int.ofNat b.den - b.num * Int.ofNat a.den
    den := a.den * b.den
    den_pos := Nat.mul_pos a.den_pos b.den_pos }

/-- Exact negation `-a`. -/
def neg (a : ExactRat) : ExactRat :=
  { num := -a.num
    den := a.den
    den_pos := a.den_pos }

/-- Exact rational equivalence `a.num * b.den = b.num * a.den`. -/
def eqv (a b : ExactRat) : Bool :=
  decide (a.num * Int.ofNat b.den = b.num * Int.ofNat a.den)

/-- Exact rational division by a positive natural number `a / n` (`0` when `n = 0`). -/
def divNat (a : ExactRat) (n : Nat) : ExactRat :=
  if h : n > 0 then
    { num := a.num
      den := a.den * n
      den_pos := Nat.mul_pos a.den_pos h }
  else
    ExactRat.zero

/-! ## Equivalence & zero-numerator lemmas -/

theorem eqv_refl (a : ExactRat) : eqv a a = true := by
  simp [eqv]

theorem eqv_symm {a b : ExactRat} (h : eqv a b = true) : eqv b a = true := by
  simp only [eqv, decide_eq_true_eq] at h ⊢
  exact h.symm

theorem eqv_trans {a b c : ExactRat}
    (hab : eqv a b = true) (hbc : eqv b c = true) : eqv a c = true := by
  simp only [eqv, decide_eq_true_eq] at hab hbc ⊢
  have hbd : (0 : Int) < Int.ofNat b.den := Int.ofNat_lt.mpr b.den_pos
  have h1 : a.num * Int.ofNat b.den * Int.ofNat c.den = b.num * Int.ofNat a.den * Int.ofNat c.den :=
    congrArg (· * Int.ofNat c.den) hab
  have h2 : b.num * Int.ofNat c.den * Int.ofNat a.den = c.num * Int.ofNat b.den * Int.ofNat a.den :=
    congrArg (· * Int.ofNat a.den) hbc
  have h12 : a.num * Int.ofNat c.den * Int.ofNat b.den = c.num * Int.ofNat a.den * Int.ofNat b.den := by
    have eq1 : a.num * Int.ofNat c.den * Int.ofNat b.den = a.num * Int.ofNat b.den * Int.ofNat c.den := by
      rw [Int.mul_assoc, Int.mul_comm (Int.ofNat c.den) (Int.ofNat b.den), ← Int.mul_assoc]
    have eq2 : b.num * Int.ofNat a.den * Int.ofNat c.den = b.num * Int.ofNat c.den * Int.ofNat a.den := by
      rw [Int.mul_assoc, Int.mul_comm (Int.ofNat a.den) (Int.ofNat c.den), ← Int.mul_assoc]
    have eq3 : c.num * Int.ofNat b.den * Int.ofNat a.den = c.num * Int.ofNat a.den * Int.ofNat b.den := by
      rw [Int.mul_assoc, Int.mul_comm (Int.ofNat b.den) (Int.ofNat a.den), ← Int.mul_assoc]
    rw [eq1, h1, eq2, h2, eq3]
  exact Int.eq_of_mul_eq_mul_right (Int.ne_of_gt hbd) h12

theorem add_zero_num {a b : ExactRat} (ha : a.num = 0) (hb : b.num = 0) :
    (add a b).num = 0 := by
  simp [add, ha, hb]

theorem sub_zero_num {a b : ExactRat} (ha : a.num = 0) (hb : b.num = 0) :
    (sub a b).num = 0 := by
  simp [sub, ha, hb]

theorem sub_self_num (a : ExactRat) : (sub a a).num = 0 := by
  simp [sub]

theorem neg_neg (a : ExactRat) : neg (neg a) = a := by
  cases a
  simp [neg, Int.neg_neg]

/-! ## Ordering lemmas (`le`, `lt`, `eqv`) -/

theorem le_refl (a : ExactRat) : le a a = true := by
  simp [le]

theorem le_total (a b : ExactRat) : le a b = true ∨ le b a = true := by
  simp only [le, decide_eq_true_eq]
  omega

theorem le_trans {a b c : ExactRat}
    (hab : le a b = true) (hbc : le b c = true) : le a c = true := by
  simp only [le, decide_eq_true_eq] at hab hbc ⊢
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

theorem le_of_lt {a b : ExactRat} (h : lt a b = true) : le a b = true := by
  simp only [lt, le, decide_eq_true_eq] at h ⊢
  exact Int.le_of_lt h

theorem lt_irrefl (a : ExactRat) : lt a a = false := by
  simp [lt]

theorem not_lt_of_eqv {a b : ExactRat} (h : eqv a b = true) : lt b a = false := by
  simp only [eqv, decide_eq_true_eq] at h
  simp only [lt, decide_eq_false_iff_not]
  omega

theorem lt_trans {a b c : ExactRat}
    (hab : lt a b = true) (hbc : lt b c = true) : lt a c = true := by
  simp only [lt, decide_eq_true_eq] at hab hbc ⊢
  have hbd : (0 : Int) < Int.ofNat b.den := Int.ofNat_lt.mpr b.den_pos
  have had : (0 : Int) < Int.ofNat a.den := Int.ofNat_lt.mpr a.den_pos
  have hcd : (0 : Int) < Int.ofNat c.den := Int.ofNat_lt.mpr c.den_pos
  have h1 : a.num * Int.ofNat b.den * Int.ofNat c.den < b.num * Int.ofNat a.den * Int.ofNat c.den :=
    Int.mul_lt_mul_of_pos_right hab hcd
  have h2 : b.num * Int.ofNat c.den * Int.ofNat a.den < c.num * Int.ofNat b.den * Int.ofNat a.den :=
    Int.mul_lt_mul_of_pos_right hbc had
  have h12 : a.num * Int.ofNat c.den * Int.ofNat b.den < c.num * Int.ofNat a.den * Int.ofNat b.den := by
    have eq1 : a.num * Int.ofNat c.den * Int.ofNat b.den = a.num * Int.ofNat b.den * Int.ofNat c.den := by
      rw [Int.mul_assoc, Int.mul_comm (Int.ofNat c.den) (Int.ofNat b.den), ← Int.mul_assoc]
    have eq2 : b.num * Int.ofNat a.den * Int.ofNat c.den = b.num * Int.ofNat c.den * Int.ofNat a.den := by
      rw [Int.mul_assoc, Int.mul_comm (Int.ofNat a.den) (Int.ofNat c.den), ← Int.mul_assoc]
    have eq3 : c.num * Int.ofNat b.den * Int.ofNat a.den = c.num * Int.ofNat a.den * Int.ofNat b.den := by
      rw [Int.mul_assoc, Int.mul_comm (Int.ofNat b.den) (Int.ofNat a.den), ← Int.mul_assoc]
    omega
  exact Int.lt_of_mul_lt_mul_right h12 (Int.le_of_lt hbd)

/-! ## Monotonicity & sign-preservation lemmas -/

theorem add_nonneg {a b : ExactRat}
    (ha : le zero a = true) (hb : le zero b = true) :
    le zero (add a b) = true := by
  simp only [le, zero, ofNat, add] at ha hb ⊢
  have ha' : 0 ≤ a.num := by simpa using ha
  have hb' : 0 ≤ b.num := by simpa using hb
  have had : (0 : Int) ≤ Int.ofNat a.den := Int.le_of_lt (Int.ofNat_lt.mpr a.den_pos)
  have hbd : (0 : Int) ≤ Int.ofNat b.den := Int.le_of_lt (Int.ofNat_lt.mpr b.den_pos)
  simpa using Int.add_nonneg (Int.mul_nonneg ha' hbd) (Int.mul_nonneg hb' had)

theorem add_le_add {a₁ a₂ b₁ b₂ : ExactRat}
    (ha : le a₁ a₂ = true) (hb : le b₁ b₂ = true) :
    le (add a₁ b₁) (add a₂ b₂) = true := by
  simp only [le, add, decide_eq_true_eq] at ha hb ⊢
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

theorem mul_nonneg {a b : ExactRat}
    (ha : le zero a = true) (hb : le zero b = true) :
    le zero (mul a b) = true := by
  simp only [le, zero, ofNat, mul] at ha hb ⊢
  have ha' : 0 ≤ a.num := by simpa using ha
  have hb' : 0 ≤ b.num := by simpa using hb
  simpa using Int.mul_nonneg ha' hb'

theorem mul_le_left {a b : ExactRat}
    (ha_pos : 0 < a.num) (hb_le_one : le b one = true) :
    le (mul b a) a = true := by
  have hb_le_int : b.num * Int.ofNat 1 ≤ Int.ofNat 1 * Int.ofNat b.den :=
    of_decide_eq_true hb_le_one
  have hb_le : b.num ≤ Int.ofNat b.den := by simpa using hb_le_int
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

theorem divNat_nonneg {a : ExactRat} (ha : le zero a = true) (n : Nat) :
    le zero (divNat a n) = true := by
  unfold divNat
  split
  · simp only [le, zero, ofNat] at ha ⊢
    simpa using ha
  · exact le_refl zero

theorem divNat_le_one {a : ExactRat} {n : Nat}
    (hn : n > 0) (ha : le a (ofNat n) = true) :
    le (divNat a n) one = true := by
  simp only [divNat, hn, ↓reduceDIte, le, one, ofNat, decide_eq_true_eq] at ha ⊢
  have ha' : a.num ≤ Int.ofNat n * Int.ofNat a.den := by simpa using ha
  simpa [Int.ofNat_eq_natCast, Int.natCast_mul, Int.mul_comm] using ha'

theorem divNat_le_divNat {a b : ExactRat} {n : Nat}
    (hab : le a b = true) :
    le (divNat a n) (divNat b n) = true := by
  unfold divNat
  split
  · simp only [le, decide_eq_true_eq] at hab ⊢
    have hn : (0 : Int) ≤ Int.ofNat n := Int.zero_le_ofNat n
    have hmul := Int.mul_le_mul_of_nonneg_right hab hn
    have h_lhs : a.num * Int.ofNat (b.den * n) = a.num * Int.ofNat b.den * Int.ofNat n := by
      simp only [Int.ofNat_eq_natCast, Int.natCast_mul]
      rw [Int.mul_assoc]
    have h_rhs : b.num * Int.ofNat (a.den * n) = b.num * Int.ofNat a.den * Int.ofNat n := by
      simp only [Int.ofNat_eq_natCast, Int.natCast_mul]
      rw [Int.mul_assoc]
    rw [h_lhs, h_rhs]
    exact hmul
  · exact le_refl zero

theorem divNat_anti {a : ExactRat} {m n : Nat}
    (ha : isNonNeg a = true) (hm : m > 0) (hle : m ≤ n) :
    le (divNat a n) (divNat a m) = true := by
  have hn : n > 0 := Nat.lt_of_lt_of_le hm hle
  simp only [divNat, hm, hn, ↓reduceDIte, le, decide_eq_true_eq]
  have ha_nn : (0 : Int) ≤ a.num := of_decide_eq_true ha
  have had_pos : (0 : Int) < Int.ofNat a.den := Int.ofNat_lt.mpr a.den_pos
  have hle_int : Int.ofNat m ≤ Int.ofNat n := Int.ofNat_le.mpr hle
  have hden_le : Int.ofNat (a.den * m) ≤ Int.ofNat (a.den * n) := by
    rw [Int.ofNat_eq_natCast, Int.ofNat_eq_natCast, Int.natCast_mul, Int.natCast_mul]
    exact Int.mul_le_mul_of_nonneg_left hle_int (Int.le_of_lt had_pos)
  exact Int.mul_le_mul_of_nonneg_left hden_le ha_nn

/-! ## Normalization (`normalize` via `Nat.gcd`) & congruence lemmas -/

/-- Reduce an `ExactRat` to lowest terms using `Nat.gcd a.num.natAbs a.den`. -/
def normalize (a : ExactRat) : ExactRat :=
  let g := Nat.gcd a.num.natAbs a.den
  have hg_pos : g > 0 := Nat.gcd_pos_of_pos_right a.num.natAbs a.den_pos
  have hg_dvd_den : g ∣ a.den := Nat.gcd_dvd_right a.num.natAbs a.den
  { num := a.num / Int.ofNat g
    den := a.den / g
    den_pos := Nat.div_pos (Nat.le_of_dvd a.den_pos hg_dvd_den) hg_pos }

/-- Normalized addition `normalize (add a b)`. -/
def addNorm (a b : ExactRat) : ExactRat :=
  normalize (add a b)

/-- Normalized subtraction `normalize (sub a b)`. -/
def subNorm (a b : ExactRat) : ExactRat :=
  normalize (sub a b)

/-- Normalized multiplication `normalize (mul a b)`. -/
def mulNorm (a b : ExactRat) : ExactRat :=
  normalize (mul a b)

/-- Normalized division by a natural number `normalize (divNat a n)`. -/
def divNatNorm (a : ExactRat) (n : Nat) : ExactRat :=
  normalize (divNat a n)

theorem normalize_eqv (a : ExactRat) : eqv (normalize a) a = true := by
  simp only [eqv, normalize]
  apply decide_eq_true
  let g := Nat.gcd a.num.natAbs a.den
  have hg_pos : g > 0 := Nat.gcd_pos_of_pos_right a.num.natAbs a.den_pos
  have hg_dvd_num : Int.ofNat g ∣ a.num :=
    Int.ofNat_dvd_left.mpr (Nat.gcd_dvd_left a.num.natAbs a.den)
  have hg_dvd_den : g ∣ a.den := Nat.gcd_dvd_right a.num.natAbs a.den
  have h1 : (a.num / Int.ofNat g) * Int.ofNat g = a.num := Int.ediv_mul_cancel hg_dvd_num
  have h2 : g * (a.den / g) = a.den := Nat.mul_div_cancel' hg_dvd_den
  have h2z : Int.ofNat g * Int.ofNat (a.den / g) = Int.ofNat a.den := by
    rw [Int.ofNat_eq_natCast, Int.ofNat_eq_natCast, Int.ofNat_eq_natCast, ← Int.natCast_mul, h2]
  have h_mul : (a.num / Int.ofNat g) * Int.ofNat a.den * Int.ofNat g =
      a.num * Int.ofNat (a.den / g) * Int.ofNat g := by
    calc (a.num / Int.ofNat g) * Int.ofNat a.den * Int.ofNat g
        = (a.num / Int.ofNat g) * Int.ofNat g * Int.ofNat a.den := by ac_rfl
      _ = a.num * Int.ofNat a.den := by rw [h1]
      _ = a.num * (Int.ofNat g * Int.ofNat (a.den / g)) := by rw [h2z]
      _ = a.num * Int.ofNat (a.den / g) * Int.ofNat g := by ac_rfl
  have hg_ne : Int.ofNat g ≠ 0 := Int.ne_of_gt (Int.ofNat_lt.mpr hg_pos)
  exact Int.eq_of_mul_eq_mul_right hg_ne h_mul

theorem normalize_coprime (a : ExactRat) :
    Nat.Coprime (normalize a).num.natAbs (normalize a).den := by
  simp only [normalize]
  let g := Nat.gcd a.num.natAbs a.den
  have hg_pos : g > 0 := Nat.gcd_pos_of_pos_right a.num.natAbs a.den_pos
  have hg_dvd_num : Int.ofNat g ∣ a.num :=
    Int.ofNat_dvd_left.mpr (Nat.gcd_dvd_left a.num.natAbs a.den)
  have h_natAbs : (a.num / Int.ofNat g).natAbs = a.num.natAbs / g := by
    rw [Int.natAbs_ediv]
    have hg_cast : (Int.ofNat g : Int) ∣ a.num := hg_dvd_num
    rw [Int.ofNat_eq_natCast] at hg_cast
    simp [hg_cast]
  rw [h_natAbs]
  exact Nat.coprime_div_gcd_div_gcd hg_pos

theorem normalize_idem (a : ExactRat) : normalize (normalize a) = normalize a := by
  have hcop : Nat.Coprime (normalize a).num.natAbs (normalize a).den := normalize_coprime a
  have hgcd : Nat.gcd (normalize a).num.natAbs (normalize a).den = 1 := hcop.gcd_eq_one
  cases h : normalize a with
  | mk num den den_pos =>
    simp only [h] at hgcd
    simp [normalize, hgcd]

theorem eqv_of_eqv_left {a a' b : ExactRat} (ha : eqv a a' = true) :
    eqv a b = eqv a' b := by
  apply Bool.eq_iff_iff.mpr
  constructor
  · intro hab; exact eqv_trans (eqv_symm ha) hab
  · intro ha'b; exact eqv_trans ha ha'b

theorem eqv_of_eqv_right {a b b' : ExactRat} (hb : eqv b b' = true) :
    eqv a b = eqv a b' := by
  apply Bool.eq_iff_iff.mpr
  constructor
  · intro hab; exact eqv_trans hab hb
  · intro hab'; exact eqv_trans hab' (eqv_symm hb)

theorem le_of_eqv_left {a a' b : ExactRat} (ha : eqv a a' = true) :
    le a b = le a' b := by
  apply Bool.eq_iff_iff.mpr
  simp only [eqv, decide_eq_true_eq] at ha
  simp only [le, decide_eq_true_eq]
  have had : (0 : Int) < Int.ofNat a.den := Int.ofNat_lt.mpr a.den_pos
  have ha'd : (0 : Int) < Int.ofNat a'.den := Int.ofNat_lt.mpr a'.den_pos
  constructor
  · intro hab
    have h1 : a.num * Int.ofNat b.den * Int.ofNat a'.den ≤ b.num * Int.ofNat a.den * Int.ofNat a'.den :=
      Int.mul_le_mul_of_nonneg_right hab (Int.le_of_lt ha'd)
    have h_lhs : a.num * Int.ofNat b.den * Int.ofNat a'.den = a'.num * Int.ofNat b.den * Int.ofNat a.den := by
      calc a.num * Int.ofNat b.den * Int.ofNat a'.den
          = (a.num * Int.ofNat a'.den) * Int.ofNat b.den := by ac_rfl
        _ = (a'.num * Int.ofNat a.den) * Int.ofNat b.den := by rw [ha]
        _ = a'.num * Int.ofNat b.den * Int.ofNat a.den := by ac_rfl
    have h_rhs : b.num * Int.ofNat a.den * Int.ofNat a'.den = b.num * Int.ofNat a'.den * Int.ofNat a.den := by
      ac_rfl
    rw [h_lhs, h_rhs] at h1
    exact Int.le_of_mul_le_mul_right h1 had
  · intro ha'b
    have h1 : a'.num * Int.ofNat b.den * Int.ofNat a.den ≤ b.num * Int.ofNat a'.den * Int.ofNat a.den :=
      Int.mul_le_mul_of_nonneg_right ha'b (Int.le_of_lt had)
    have h_lhs : a'.num * Int.ofNat b.den * Int.ofNat a.den = a.num * Int.ofNat b.den * Int.ofNat a'.den := by
      calc a'.num * Int.ofNat b.den * Int.ofNat a.den
          = (a'.num * Int.ofNat a.den) * Int.ofNat b.den := by ac_rfl
        _ = (a.num * Int.ofNat a'.den) * Int.ofNat b.den := by rw [ha]
        _ = a.num * Int.ofNat b.den * Int.ofNat a'.den := by ac_rfl
    have h_rhs : b.num * Int.ofNat a'.den * Int.ofNat a.den = b.num * Int.ofNat a.den * Int.ofNat a'.den := by
      ac_rfl
    rw [h_lhs, h_rhs] at h1
    exact Int.le_of_mul_le_mul_right h1 ha'd

theorem le_of_eqv_right {a b b' : ExactRat} (hb : eqv b b' = true) :
    le a b = le a b' := by
  apply Bool.eq_iff_iff.mpr
  simp only [eqv, decide_eq_true_eq] at hb
  simp only [le, decide_eq_true_eq]
  have hbd : (0 : Int) < Int.ofNat b.den := Int.ofNat_lt.mpr b.den_pos
  have hb'd : (0 : Int) < Int.ofNat b'.den := Int.ofNat_lt.mpr b'.den_pos
  constructor
  · intro hab
    have h1 : a.num * Int.ofNat b.den * Int.ofNat b'.den ≤ b.num * Int.ofNat a.den * Int.ofNat b'.den :=
      Int.mul_le_mul_of_nonneg_right hab (Int.le_of_lt hb'd)
    have h_lhs : a.num * Int.ofNat b.den * Int.ofNat b'.den = a.num * Int.ofNat b'.den * Int.ofNat b.den := by
      ac_rfl
    have h_rhs : b.num * Int.ofNat a.den * Int.ofNat b'.den = b'.num * Int.ofNat a.den * Int.ofNat b.den := by
      calc b.num * Int.ofNat a.den * Int.ofNat b'.den
          = (b.num * Int.ofNat b'.den) * Int.ofNat a.den := by ac_rfl
        _ = (b'.num * Int.ofNat b.den) * Int.ofNat a.den := by rw [hb]
        _ = b'.num * Int.ofNat a.den * Int.ofNat b.den := by ac_rfl
    rw [h_lhs, h_rhs] at h1
    exact Int.le_of_mul_le_mul_right h1 hbd
  · intro hab'
    have h1 : a.num * Int.ofNat b'.den * Int.ofNat b.den ≤ b'.num * Int.ofNat a.den * Int.ofNat b.den :=
      Int.mul_le_mul_of_nonneg_right hab' (Int.le_of_lt hbd)
    have h_lhs : a.num * Int.ofNat b'.den * Int.ofNat b.den = a.num * Int.ofNat b.den * Int.ofNat b'.den := by
      ac_rfl
    have h_rhs : b'.num * Int.ofNat a.den * Int.ofNat b.den = b.num * Int.ofNat a.den * Int.ofNat b'.den := by
      calc b'.num * Int.ofNat a.den * Int.ofNat b.den
          = (b'.num * Int.ofNat b.den) * Int.ofNat a.den := by ac_rfl
        _ = (b.num * Int.ofNat b'.den) * Int.ofNat a.den := by rw [hb]
        _ = b.num * Int.ofNat a.den * Int.ofNat b'.den := by ac_rfl
    rw [h_lhs, h_rhs] at h1
    exact Int.le_of_mul_le_mul_right h1 hb'd

theorem lt_of_eqv_left {a a' b : ExactRat} (ha : eqv a a' = true) :
    lt a b = lt a' b := by
  apply Bool.eq_iff_iff.mpr
  simp only [eqv, decide_eq_true_eq] at ha
  simp only [lt, decide_eq_true_eq]
  have had : (0 : Int) < Int.ofNat a.den := Int.ofNat_lt.mpr a.den_pos
  have ha'd : (0 : Int) < Int.ofNat a'.den := Int.ofNat_lt.mpr a'.den_pos
  constructor
  · intro hab
    have h1 : a.num * Int.ofNat b.den * Int.ofNat a'.den < b.num * Int.ofNat a.den * Int.ofNat a'.den :=
      Int.mul_lt_mul_of_pos_right hab ha'd
    have h_lhs : a.num * Int.ofNat b.den * Int.ofNat a'.den = a'.num * Int.ofNat b.den * Int.ofNat a.den := by
      calc a.num * Int.ofNat b.den * Int.ofNat a'.den
          = (a.num * Int.ofNat a'.den) * Int.ofNat b.den := by ac_rfl
        _ = (a'.num * Int.ofNat a.den) * Int.ofNat b.den := by rw [ha]
        _ = a'.num * Int.ofNat b.den * Int.ofNat a.den := by ac_rfl
    have h_rhs : b.num * Int.ofNat a.den * Int.ofNat a'.den = b.num * Int.ofNat a'.den * Int.ofNat a.den := by
      ac_rfl
    rw [h_lhs, h_rhs] at h1
    exact Int.lt_of_mul_lt_mul_right h1 (Int.le_of_lt had)
  · intro ha'b
    have h1 : a'.num * Int.ofNat b.den * Int.ofNat a.den < b.num * Int.ofNat a'.den * Int.ofNat a.den :=
      Int.mul_lt_mul_of_pos_right ha'b had
    have h_lhs : a'.num * Int.ofNat b.den * Int.ofNat a.den = a.num * Int.ofNat b.den * Int.ofNat a'.den := by
      calc a'.num * Int.ofNat b.den * Int.ofNat a.den
          = (a'.num * Int.ofNat a.den) * Int.ofNat b.den := by ac_rfl
        _ = (a.num * Int.ofNat a'.den) * Int.ofNat b.den := by rw [ha]
        _ = a.num * Int.ofNat b.den * Int.ofNat a'.den := by ac_rfl
    have h_rhs : b.num * Int.ofNat a'.den * Int.ofNat a.den = b.num * Int.ofNat a.den * Int.ofNat a'.den := by
      ac_rfl
    rw [h_lhs, h_rhs] at h1
    exact Int.lt_of_mul_lt_mul_right h1 (Int.le_of_lt ha'd)

theorem lt_of_eqv_right {a b b' : ExactRat} (hb : eqv b b' = true) :
    lt a b = lt a b' := by
  apply Bool.eq_iff_iff.mpr
  simp only [eqv, decide_eq_true_eq] at hb
  simp only [lt, decide_eq_true_eq]
  have hbd : (0 : Int) < Int.ofNat b.den := Int.ofNat_lt.mpr b.den_pos
  have hb'd : (0 : Int) < Int.ofNat b'.den := Int.ofNat_lt.mpr b'.den_pos
  constructor
  · intro hab
    have h1 : a.num * Int.ofNat b.den * Int.ofNat b'.den < b.num * Int.ofNat a.den * Int.ofNat b'.den :=
      Int.mul_lt_mul_of_pos_right hab hb'd
    have h_lhs : a.num * Int.ofNat b.den * Int.ofNat b'.den = a.num * Int.ofNat b'.den * Int.ofNat b.den := by
      ac_rfl
    have h_rhs : b.num * Int.ofNat a.den * Int.ofNat b'.den = b'.num * Int.ofNat a.den * Int.ofNat b.den := by
      calc b.num * Int.ofNat a.den * Int.ofNat b'.den
          = (b.num * Int.ofNat b'.den) * Int.ofNat a.den := by ac_rfl
        _ = (b'.num * Int.ofNat b.den) * Int.ofNat a.den := by rw [hb]
        _ = b'.num * Int.ofNat a.den * Int.ofNat b.den := by ac_rfl
    rw [h_lhs, h_rhs] at h1
    exact Int.lt_of_mul_lt_mul_right h1 (Int.le_of_lt hbd)
  · intro hab'
    have h1 : a.num * Int.ofNat b'.den * Int.ofNat b.den < b'.num * Int.ofNat a.den * Int.ofNat b.den :=
      Int.mul_lt_mul_of_pos_right hab' hbd
    have h_lhs : a.num * Int.ofNat b'.den * Int.ofNat b.den = a.num * Int.ofNat b.den * Int.ofNat b'.den := by
      ac_rfl
    have h_rhs : b'.num * Int.ofNat a.den * Int.ofNat b.den = b.num * Int.ofNat a.den * Int.ofNat b'.den := by
      calc b'.num * Int.ofNat a.den * Int.ofNat b.den
          = (b'.num * Int.ofNat b.den) * Int.ofNat a.den := by ac_rfl
        _ = (b.num * Int.ofNat b'.den) * Int.ofNat a.den := by rw [hb]
        _ = b.num * Int.ofNat a.den * Int.ofNat b'.den := by ac_rfl
    rw [h_lhs, h_rhs] at h1
    exact Int.lt_of_mul_lt_mul_right h1 (Int.le_of_lt hb'd)

theorem eqv_normalize_left (a b : ExactRat) : eqv (normalize a) b = eqv a b :=
  eqv_of_eqv_left (normalize_eqv a)

theorem eqv_normalize_right (a b : ExactRat) : eqv a (normalize b) = eqv a b :=
  eqv_of_eqv_right (normalize_eqv b)

theorem le_normalize_left (a b : ExactRat) : le (normalize a) b = le a b :=
  le_of_eqv_left (normalize_eqv a)

theorem le_normalize_right (a b : ExactRat) : le a (normalize b) = le a b :=
  le_of_eqv_right (normalize_eqv b)

theorem lt_normalize_left (a b : ExactRat) : lt (normalize a) b = lt a b :=
  lt_of_eqv_left (normalize_eqv a)

theorem lt_normalize_right (a b : ExactRat) : lt a (normalize b) = lt a b :=
  lt_of_eqv_right (normalize_eqv b)

theorem addNorm_eqv (a b : ExactRat) : eqv (addNorm a b) (add a b) = true :=
  normalize_eqv (add a b)

theorem subNorm_eqv (a b : ExactRat) : eqv (subNorm a b) (sub a b) = true :=
  normalize_eqv (sub a b)

theorem mulNorm_eqv (a b : ExactRat) : eqv (mulNorm a b) (mul a b) = true :=
  normalize_eqv (mul a b)

theorem divNatNorm_eqv (a : ExactRat) (n : Nat) : eqv (divNatNorm a n) (divNat a n) = true :=
  normalize_eqv (divNat a n)

/-! ## Non-vacuity witnesses -/

example : eqv (add { num := 1, den := 2, den_pos := by decide }
                   { num := 1, den := 3, den_pos := by decide })
              { num := 5, den := 6, den_pos := by decide } = true := by decide

example : eqv (sub { num := 1, den := 2, den_pos := by decide }
                   { num := 1, den := 3, den_pos := by decide })
              { num := 1, den := 6, den_pos := by decide } = true := by decide

example : eqv (neg { num := 3, den := 4, den_pos := by decide })
              { num := -3, den := 4, den_pos := by decide } = true := by decide

example : eqv (divNat { num := 3, den := 2, den_pos := by decide } 3)
              { num := 1, den := 2, den_pos := by decide } = true := by decide

example : lt { num := 1, den := 3, den_pos := by decide }
             { num := 1, den := 2, den_pos := by decide } = true := by decide

example : normalize { num := 6, den := 8, den_pos := by decide } =
    { num := 3, den := 4, den_pos := by decide } := by decide

example : normalize { num := -4, den := 6, den_pos := by decide } =
    { num := -2, den := 3, den_pos := by decide } := by decide

example : normalize { num := 0, den := 5, den_pos := by decide } =
    { num := 0, den := 1, den_pos := by decide } := by decide

example : addNorm { num := 1, den := 6, den_pos := by decide }
                  { num := 1, den := 3, den_pos := by decide } =
    { num := 1, den := 2, den_pos := by decide } := by decide

example : subNorm { num := 5, den := 6, den_pos := by decide }
                  { num := 1, den := 6, den_pos := by decide } =
    { num := 2, den := 3, den_pos := by decide } := by decide

example : mulNorm { num := 2, den := 3, den_pos := by decide }
                  { num := 3, den := 4, den_pos := by decide } =
    { num := 1, den := 2, den_pos := by decide } := by decide

example : divNatNorm { num := 3, den := 2, den_pos := by decide } 3 =
    { num := 1, den := 2, den_pos := by decide } := by decide

end ProspectaSpec.ExactRat

end
