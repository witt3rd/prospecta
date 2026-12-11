module

@[expose] public section

namespace ProspectaSpec.SortText

/-! ## 1. Kernel-Reducible Insertion Sort (`insertSorted`, `sortBy`) -/

/-- Insert `x` into `xs` at the first position where `rel x y = true` (stable).
    Kernel-reducible for `decide` / `rfl` witnesses. -/
def insertSorted {α : Type} (rel : α → α → Bool) (x : α) : List α → List α
  | [] => [x]
  | y :: ys => if rel x y then x :: y :: ys else y :: insertSorted rel x ys

/-- Structural insertion sort by a Boolean comparator `rel` (stable, kernel-reducible). -/
def sortBy {α : Type} (rel : α → α → Bool) : List α → List α
  | [] => []
  | x :: xs => insertSorted rel x (sortBy rel xs)

/-! ## 2. Sort Theorems (`Perm`, `mem`, `length`, `Pairwise`) -/

theorem insertSorted_perm {α : Type} (rel : α → α → Bool) (x : α) (xs : List α) :
    (insertSorted rel x xs).Perm (x :: xs) := by
  induction xs with
  | nil => exact List.Perm.refl [x]
  | cons y ys ih =>
    unfold insertSorted
    split
    · exact List.Perm.refl _
    · exact List.Perm.trans (List.Perm.cons y ih) (List.Perm.swap x y ys)

theorem sortBy_perm {α : Type} (rel : α → α → Bool) (xs : List α) :
    (sortBy rel xs).Perm xs := by
  induction xs with
  | nil => exact List.Perm.refl []
  | cons x xs ih =>
    unfold sortBy
    exact List.Perm.trans (insertSorted_perm rel x (sortBy rel xs)) (List.Perm.cons x ih)

theorem insertSorted_mem {α : Type} (rel : α → α → Bool) (x z : α) (xs : List α) :
    z ∈ insertSorted rel x xs ↔ z = x ∨ z ∈ xs :=
  (insertSorted_perm rel x xs).mem_iff.trans List.mem_cons

theorem sortBy_mem_iff {α : Type} (rel : α → α → Bool) (xs : List α) (x : α) :
    x ∈ sortBy rel xs ↔ x ∈ xs :=
  (sortBy_perm rel xs).mem_iff

theorem sortBy_length {α : Type} (rel : α → α → Bool) (xs : List α) :
    (sortBy rel xs).length = xs.length :=
  (sortBy_perm rel xs).length_eq

theorem insertSorted_pairwise {α : Type} (rel : α → α → Bool)
    (trans : ∀ a b c, rel a b = true → rel b c = true → rel a c = true)
    (total : ∀ a b, (rel a b || rel b a) = true)
    (x : α) (xs : List α)
    (hxs : List.Pairwise (fun a b => rel a b = true) xs) :
    List.Pairwise (fun a b => rel a b = true) (insertSorted rel x xs) := by
  induction xs with
  | nil => exact List.pairwise_singleton _ x
  | cons y ys ih =>
    unfold insertSorted
    cases hxy : rel x y with
    | true =>
      simp only [↓reduceIte, List.pairwise_cons]
      refine ⟨?_, (List.pairwise_cons.mp hxs).1, (List.pairwise_cons.mp hxs).2⟩
      intro z hz
      rcases List.mem_cons.mp hz with rfl | hzs
      · exact hxy
      · exact trans x y z hxy ((List.pairwise_cons.mp hxs).1 z hzs)
    | false =>
      simp only [Bool.false_eq_true, ↓reduceIte, List.pairwise_cons]
      have hyx : rel y x = true := by
        have ht := total x y
        simp [hxy] at ht
        exact ht
      have hpw := List.pairwise_cons.mp hxs
      refine ⟨?_, ih hpw.2⟩
      intro z hz
      rw [insertSorted_mem] at hz
      rcases hz with rfl | hzs
      · exact hyx
      · exact hpw.1 z hzs

theorem sortBy_pairwise {α : Type} (rel : α → α → Bool)
    (trans : ∀ a b c, rel a b = true → rel b c = true → rel a c = true)
    (total : ∀ a b, (rel a b || rel b a) = true)
    (xs : List α) :
    List.Pairwise (fun a b => rel a b = true) (sortBy rel xs) := by
  induction xs with
  | nil => exact List.Pairwise.nil
  | cons x xs ih =>
    unfold sortBy
    exact insertSorted_pairwise rel trans total x (sortBy rel xs) ih

/-! ## 3. ASCII Text Helpers (`isAsciiSpace`, `trimChars`, `trimString`, `toLowerAscii`) -/

/-- ASCII whitespace predicate matching Python `str.strip()` on ASCII:
    space (`0x20`), `\t`, `\n`, `\r`, `\x0b`, `\x0c`. -/
def isAsciiSpace (c : Char) : Bool :=
  c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\x0b' || c == '\x0c'

/-- Trim leading and trailing ASCII whitespace characters from a `List Char`. -/
def trimChars (cs : List Char) : List Char :=
  let dropLeft := cs.dropWhile isAsciiSpace
  (dropLeft.reverse.dropWhile isAsciiSpace).reverse

/-- Trim leading and trailing ASCII whitespace from a `String`. -/
def trimString (s : String) : String :=
  String.ofList (trimChars s.toList)

/-- Lowercase ASCII letters (`'A'..'Z'` → `'a'..'z'`); leaves all other characters unchanged. -/
def toLowerAscii (c : Char) : Char :=
  if 'A' ≤ c && c ≤ 'Z' then Char.ofNat (c.toNat + 32) else c

/-! ## 4. Text Lemmas & Non-Vacuity Witnesses -/

theorem toLowerAscii_idempotent (c : Char) :
    toLowerAscii (toLowerAscii c) = toLowerAscii c := by
  unfold toLowerAscii
  split
  · next h =>
    have h1 : ('A'.toNat : Nat) ≤ c.toNat := by
      simp only [Bool.and_eq_true, decide_eq_true_eq] at h
      exact Char.le_def.mp h.1
    have h2 : c.toNat ≤ ('Z'.toNat : Nat) := by
      simp only [Bool.and_eq_true, decide_eq_true_eq] at h
      exact Char.le_def.mp h.2
    have hA : 'A'.toNat = 65 := rfl
    have hZ : 'Z'.toNat = 90 := rfl
    have hvalid : (c.toNat + 32).isValidChar := by
      unfold Nat.isValidChar
      omega
    have htoNat : (Char.ofNat (c.toNat + 32)).toNat = c.toNat + 32 := by
      unfold Char.ofNat Char.ofNatAux
      simp only [hvalid, ↓reduceDIte]
      rfl
    have hlt : ¬ ('A' ≤ Char.ofNat (c.toNat + 32) ∧ Char.ofNat (c.toNat + 32) ≤ 'Z') := by
      intro ⟨_, hleZ⟩
      rw [Char.le_def, UInt32.le_iff_toNat_le] at hleZ
      change (Char.ofNat (c.toNat + 32)).toNat ≤ 'Z'.toNat at hleZ
      omega
    simp [hlt]
  · next h =>
    simp

theorem trimChars_nil : trimChars [] = [] := rfl

theorem trimString_empty : trimString "" = "" := rfl

/-- Non-vacuity witness for `sortBy` and `insertSorted`. -/
example : sortBy (fun a b : Nat => a ≤ b) [3, 1, 2, 1] = [1, 1, 2, 3] := by decide

/-- Non-vacuity witness for `sortBy_pairwise` (total + transitive comparator). -/
example : List.Pairwise (fun a b : Nat => (a ≤ b) = true)
    (sortBy (fun a b : Nat => decide (a ≤ b)) [4, 2, 5, 1, 3]) := by decide

/-- Non-vacuity witnesses for `isAsciiSpace`, `trimChars`, `trimString`, `toLowerAscii`. -/
example : isAsciiSpace ' ' = true ∧ isAsciiSpace '\n' = true ∧ isAsciiSpace 'a' = false := by decide
example : trimChars "  \thello\r\n ".toList = "hello".toList := by decide
example : trimString " \t world \x0b\x0c" = "world" := by decide
example : toLowerAscii 'A' = 'a' ∧ toLowerAscii 'Z' = 'z' ∧ toLowerAscii 'a' = 'a' ∧ toLowerAscii '!' = '!' := by decide

end ProspectaSpec.SortText

end
