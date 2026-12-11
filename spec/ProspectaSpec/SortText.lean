module

@[expose] public section

namespace ProspectaSpec.SortText

/-! ## 1. Kernel-Reducible Bottom-Up Merge Sort (`merge`, `mergeSortBy`, `sortBy`) -/

/-- Structural inner loop for `merge`: inserts `x` ahead of `y :: ys` when `rel x y = true`
    (stable: ties keep `x` from the left list first), otherwise emits `y` and continues. -/
def mergeAux {α : Type} (rel : α → α → Bool) (x : α) (mergeRest : List α → List α) :
    List α → List α
  | [] => x :: mergeRest []
  | y :: ys =>
    if rel x y then x :: mergeRest (y :: ys)
    else y :: mergeAux rel x mergeRest ys

/-- Structural merge of two lists by a Boolean comparator `rel` (stable, kernel-reducible). -/
def merge {α : Type} (rel : α → α → Bool) : List α → List α → List α
  | [], ys => ys
  | x :: xs, ys => mergeAux rel x (merge rel xs) ys

/-- One bottom-up pass merging adjacent pairs of sorted runs. -/
def mergePairs {α : Type} (rel : α → α → Bool) : List (List α) → List (List α)
  | [] => []
  | [xs] => [xs]
  | xs :: ys :: rest => merge rel xs ys :: mergePairs rel rest

/-- Repeatedly apply `mergePairs` with structural `fuel` (sufficient for `fuel ≥ xss.length`). -/
def mergeAllFuel {α : Type} (rel : α → α → Bool) : Nat → List (List α) → List α
  | _, [] => []
  | _, [xs] => xs
  | 0, xs :: _ => xs
  | fuel + 1, xs :: ys :: rest =>
    mergeAllFuel rel fuel (mergePairs rel (xs :: ys :: rest))

/-- O(n log n) bottom-up merge sort by a Boolean comparator `rel` (stable, kernel-reducible).
    Uses `xs.length` as structural fuel so `decide` / `rfl` witnesses reduce cleanly in the kernel. -/
def mergeSortBy {α : Type} (rel : α → α → Bool) (xs : List α) : List α :=
  mergeAllFuel rel xs.length (xs.map (fun x => [x]))

/-- Alias for `mergeSortBy` so all callers (`Fusion`, `Stages`, `Expand`, `DreamCluster`)
    use O(n log n) sorting transparently. -/
abbrev sortBy {α : Type} (rel : α → α → Bool) (xs : List α) : List α :=
  mergeSortBy rel xs

/-! ## 2. Sort Theorems (`Perm`, `mem`, `length`, `Pairwise`) -/

private theorem mergeAux_perm {α : Type} (rel : α → α → Bool) (x : α) (xs : List α)
    (f : List α → List α) (hf : ∀ zs, (f zs).Perm (xs ++ zs)) (ys : List α) :
    (mergeAux rel x f ys).Perm (x :: (xs ++ ys)) := by
  induction ys with
  | nil =>
    unfold mergeAux
    simpa using List.Perm.cons x (hf [])
  | cons y ys ih =>
    unfold mergeAux
    split
    · exact List.Perm.cons x (hf (y :: ys))
    · refine List.Perm.trans (List.Perm.cons y ih) ?_
      exact List.Perm.symm (List.perm_middle (l₁ := x :: xs) (a := y) (l₂ := ys))

theorem merge_perm {α : Type} (rel : α → α → Bool) (xs ys : List α) :
    (merge rel xs ys).Perm (xs ++ ys) := by
  induction xs generalizing ys with
  | nil => simp [merge]
  | cons x xs ih =>
    unfold merge
    exact mergeAux_perm rel x xs (merge rel xs) ih ys

private theorem mergeAux_pairwise {α : Type} (rel : α → α → Bool)
    (trans : ∀ a b c, rel a b = true → rel b c = true → rel a c = true)
    (total : ∀ a b, (rel a b || rel b a) = true)
    (x : α) (xs : List α) (f : List α → List α)
    (hf_perm : ∀ zs, (f zs).Perm (xs ++ zs))
    (hf_pw : ∀ zs, List.Pairwise (fun a b => rel a b = true) zs →
      List.Pairwise (fun a b => rel a b = true) (f zs))
    (hx : ∀ a ∈ xs, rel x a = true)
    (ys : List α) (hys : List.Pairwise (fun a b => rel a b = true) ys) :
    List.Pairwise (fun a b => rel a b = true) (mergeAux rel x f ys) := by
  induction ys with
  | nil =>
    unfold mergeAux
    rw [List.pairwise_cons]
    refine ⟨?_, hf_pw [] List.Pairwise.nil⟩
    intro z hz
    have hz' : z ∈ xs := by simpa using (hf_perm []).mem_iff.mp hz
    exact hx z hz'
  | cons y ys ih =>
    unfold mergeAux
    cases hxy : rel x y with
    | true =>
      simp only [↓reduceIte, List.pairwise_cons]
      have hpw_y := List.pairwise_cons.mp hys
      refine ⟨?_, hf_pw (y :: ys) hys⟩
      intro z hz
      have hz' : z ∈ xs ++ y :: ys := (hf_perm (y :: ys)).mem_iff.mp hz
      rcases List.mem_append.mp hz' with hzx | hzy
      · exact hx z hzx
      · rcases List.mem_cons.mp hzy with rfl | hzys
        · exact hxy
        · exact trans x y z hxy (hpw_y.1 z hzys)
    | false =>
      simp only [Bool.false_eq_true, ↓reduceIte, List.pairwise_cons]
      have hyx : rel y x = true := by
        have ht := total x y
        simp [hxy] at ht
        exact ht
      have hpw_y := List.pairwise_cons.mp hys
      refine ⟨?_, ih hpw_y.2⟩
      intro z hz
      have hz' : z ∈ x :: (xs ++ ys) := (mergeAux_perm rel x xs f hf_perm ys).mem_iff.mp hz
      rcases List.mem_cons.mp hz' with rfl | hrest
      · exact hyx
      · rcases List.mem_append.mp hrest with hzx | hzys
        · exact trans y x z hyx (hx z hzx)
        · exact hpw_y.1 z hzys

theorem merge_pairwise {α : Type} (rel : α → α → Bool)
    (trans : ∀ a b c, rel a b = true → rel b c = true → rel a c = true)
    (total : ∀ a b, (rel a b || rel b a) = true)
    (xs ys : List α)
    (hxs : List.Pairwise (fun a b => rel a b = true) xs)
    (hys : List.Pairwise (fun a b => rel a b = true) ys) :
    List.Pairwise (fun a b => rel a b = true) (merge rel xs ys) := by
  induction xs generalizing ys with
  | nil => simpa [merge] using hys
  | cons x xs ih =>
    unfold merge
    have hpw_x := List.pairwise_cons.mp hxs
    exact mergeAux_pairwise rel trans total x xs (merge rel xs)
      (merge_perm rel xs) (fun zs hzs => ih zs hpw_x.2 hzs) hpw_x.1 ys hys

private theorem mergePairs_length_le {α : Type} (rel : α → α → Bool) (xss : List (List α)) :
    2 * (mergePairs rel xss).length ≤ xss.length + 1 := by
  match xss with
  | [] => simp [mergePairs]
  | [xs] => simp [mergePairs]
  | xs :: ys :: rest =>
    simp only [mergePairs, List.length_cons]
    have ih := mergePairs_length_le rel rest
    omega

private theorem mergePairs_flatten_perm {α : Type} (rel : α → α → Bool) (xss : List (List α)) :
    (mergePairs rel xss).flatten.Perm xss.flatten := by
  match xss with
  | [] => simp [mergePairs]
  | [xs] => simp [mergePairs]
  | xs :: ys :: rest =>
    simp only [mergePairs, List.flatten_cons]
    have h1 := merge_perm rel xs ys
    have h2 := mergePairs_flatten_perm rel rest
    simpa [List.append_assoc] using h1.append h2

private theorem mergePairs_pairwise {α : Type} (rel : α → α → Bool)
    (trans : ∀ a b c, rel a b = true → rel b c = true → rel a c = true)
    (total : ∀ a b, (rel a b || rel b a) = true)
    (xss : List (List α))
    (hxss : ∀ xs ∈ xss, List.Pairwise (fun a b => rel a b = true) xs) :
    ∀ xs ∈ mergePairs rel xss, List.Pairwise (fun a b => rel a b = true) xs := by
  match xss with
  | [] => intro xs h; simp [mergePairs] at h
  | [xs] =>
    intro zs hz
    simp only [mergePairs, List.mem_singleton] at hz
    subst hz
    exact hxss _ (List.mem_singleton.mpr rfl)
  | xs :: ys :: rest =>
    intro zs hz
    simp only [mergePairs, List.mem_cons] at hz
    rcases hz with rfl | hrest
    · exact merge_pairwise rel trans total xs ys
        (hxss xs (List.mem_cons_self ..))
        (hxss ys (List.mem_cons_of_mem _ (List.mem_cons_self ..)))
    · exact mergePairs_pairwise rel trans total rest
        (fun a ha => hxss a (List.mem_cons_of_mem _ (List.mem_cons_of_mem _ ha))) zs hrest

private theorem mergeAllFuel_perm {α : Type} (rel : α → α → Bool) (fuel : Nat) (xss : List (List α))
    (hlen : xss.length ≤ fuel) :
    (mergeAllFuel rel fuel xss).Perm xss.flatten := by
  induction fuel generalizing xss with
  | zero =>
    cases xss with
    | nil => simp [mergeAllFuel]
    | cons xs rest =>
      simp only [List.length_cons] at hlen
      omega
  | succ fuel ih =>
    match xss with
    | [] => simp [mergeAllFuel]
    | [xs] => simp [mergeAllFuel]
    | xs :: ys :: rest =>
      unfold mergeAllFuel
      have hlen' : (mergePairs rel (xs :: ys :: rest)).length ≤ fuel := by
        have h2 := mergePairs_length_le rel (xs :: ys :: rest)
        simp only [List.length_cons] at hlen h2
        omega
      exact (ih _ hlen').trans (mergePairs_flatten_perm rel (xs :: ys :: rest))

private theorem mergeAllFuel_pairwise {α : Type} (rel : α → α → Bool)
    (trans : ∀ a b c, rel a b = true → rel b c = true → rel a c = true)
    (total : ∀ a b, (rel a b || rel b a) = true)
    (fuel : Nat) (xss : List (List α))
    (hxss : ∀ xs ∈ xss, List.Pairwise (fun a b => rel a b = true) xs) :
    List.Pairwise (fun a b => rel a b = true) (mergeAllFuel rel fuel xss) := by
  induction fuel generalizing xss with
  | zero =>
    cases xss with
    | nil => exact List.Pairwise.nil
    | cons xs rest =>
      cases rest with
      | nil => exact hxss xs (List.mem_cons_self ..)
      | cons _ _ => exact hxss xs (List.mem_cons_self ..)
  | succ fuel ih =>
    match xss with
    | [] => exact List.Pairwise.nil
    | [xs] => exact hxss xs (List.mem_cons_self ..)
    | xs :: ys :: rest =>
      unfold mergeAllFuel
      exact ih (mergePairs rel (xs :: ys :: rest))
        (mergePairs_pairwise rel trans total (xs :: ys :: rest) hxss)

@[simp] theorem mergeSortBy_nil {α : Type} (rel : α → α → Bool) :
    mergeSortBy rel [] = [] := rfl

@[simp] theorem sortBy_nil {α : Type} (rel : α → α → Bool) :
    sortBy rel [] = [] := rfl

theorem mergeSortBy_perm {α : Type} (rel : α → α → Bool) (xs : List α) :
    (mergeSortBy rel xs).Perm xs := by
  unfold mergeSortBy
  have h := mergeAllFuel_perm rel xs.length (xs.map (fun x => [x])) (by simp)
  have hflatten : (xs.map (fun x => [x])).flatten = xs := by
    clear h
    induction xs with
    | nil => rfl
    | cons x xs ih => simp [ih]
  rwa [hflatten] at h

theorem mergeSortBy_mem_iff {α : Type} (rel : α → α → Bool) (xs : List α) (x : α) :
    x ∈ mergeSortBy rel xs ↔ x ∈ xs :=
  (mergeSortBy_perm rel xs).mem_iff

theorem mergeSortBy_length {α : Type} (rel : α → α → Bool) (xs : List α) :
    (mergeSortBy rel xs).length = xs.length :=
  (mergeSortBy_perm rel xs).length_eq

theorem mergeSortBy_pairwise {α : Type} (rel : α → α → Bool)
    (trans : ∀ a b c, rel a b = true → rel b c = true → rel a c = true)
    (total : ∀ a b, (rel a b || rel b a) = true)
    (xs : List α) :
    List.Pairwise (fun a b => rel a b = true) (mergeSortBy rel xs) := by
  unfold mergeSortBy
  apply mergeAllFuel_pairwise rel trans total
  intro ys hys
  simp only [List.mem_map] at hys
  rcases hys with ⟨x, _, rfl⟩
  exact List.pairwise_singleton _ x

theorem sortBy_perm {α : Type} (rel : α → α → Bool) (xs : List α) :
    (sortBy rel xs).Perm xs :=
  mergeSortBy_perm rel xs

theorem sortBy_mem_iff {α : Type} (rel : α → α → Bool) (xs : List α) (x : α) :
    x ∈ sortBy rel xs ↔ x ∈ xs :=
  mergeSortBy_mem_iff rel xs x

theorem sortBy_length {α : Type} (rel : α → α → Bool) (xs : List α) :
    (sortBy rel xs).length = xs.length :=
  mergeSortBy_length rel xs

theorem sortBy_pairwise {α : Type} (rel : α → α → Bool)
    (trans : ∀ a b c, rel a b = true → rel b c = true → rel a c = true)
    (total : ∀ a b, (rel a b || rel b a) = true)
    (xs : List α) :
    List.Pairwise (fun a b => rel a b = true) (sortBy rel xs) :=
  mergeSortBy_pairwise rel trans total xs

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

/-- Non-vacuity witness for `mergeSortBy` and `sortBy` (empty, singleton, duplicates, reverse-sorted). -/
example : mergeSortBy (fun a b : Nat => a ≤ b) [] = [] := by decide
example : mergeSortBy (fun a b : Nat => a ≤ b) [42] = [42] := by decide
example : mergeSortBy (fun a b : Nat => a ≤ b) [3, 1, 2, 1] = [1, 1, 2, 3] := by decide
example : mergeSortBy (fun a b : Nat => a ≤ b) [5, 4, 3, 2, 1, 0, 9, 8, 7, 6] =
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 9] := by decide
example : sortBy (fun a b : Nat => a ≤ b) [3, 1, 2, 1] = [1, 1, 2, 3] := by decide

/-- Stability witness: `mergeSortBy` preserves input order on equal keys (`a.1 == b.1`). -/
example :
    mergeSortBy (fun a b : Nat × Nat => a.1 ≤ b.1) [(2, 1), (1, 1), (2, 2), (1, 2)] =
      [(1, 1), (1, 2), (2, 1), (2, 2)] := by decide

/-- Non-vacuity witness for `mergeSortBy_pairwise` and `sortBy_pairwise` (total + transitive comparator). -/
example : List.Pairwise (fun a b : Nat => (a ≤ b) = true)
    (mergeSortBy (fun a b : Nat => decide (a ≤ b)) [4, 2, 5, 1, 3]) := by decide
example : List.Pairwise (fun a b : Nat => (a ≤ b) = true)
    (sortBy (fun a b : Nat => decide (a ≤ b)) [4, 2, 5, 1, 3]) := by decide

/-- Non-vacuity witnesses for `isAsciiSpace`, `trimChars`, `trimString`, `toLowerAscii`. -/
example : isAsciiSpace ' ' = true ∧ isAsciiSpace '\n' = true ∧ isAsciiSpace 'a' = false := by decide
example : trimChars "  \thello\r\n ".toList = "hello".toList := by decide
example : trimString " \t world \x0b\x0c" = "world" := by decide
example : toLowerAscii 'A' = 'a' ∧ toLowerAscii 'Z' = 'z' ∧ toLowerAscii 'a' = 'a' ∧ toLowerAscii '!' = '!' := by decide

end ProspectaSpec.SortText

end
