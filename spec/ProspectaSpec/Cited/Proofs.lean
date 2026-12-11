module

public import ProspectaSpec.Cited.Types

@[expose] public section

namespace ProspectaSpec.Cited

/-! ## 1. `MatchKind` string roundtrip & `matchKind` priority theorems -/

theorem MatchKind.ofString?_toString (k : MatchKind) :
    MatchKind.ofString? (MatchKind.toString k) = some k := by
  cases k <;> rfl

theorem MatchKind.toString_ofString? {s : String} {k : MatchKind}
    (h : MatchKind.ofString? s = some k) : MatchKind.toString k = s := by
  dsimp [MatchKind.ofString?] at h
  split at h <;> cases h <;> rfl

/-- Exact match always dominates `lexical` and `date`:
    it yields `.exactSemantic` when `semantic = true`, and `.exact` when `semantic = false`. -/
theorem matchKind_exact_dominates (lexical semantic date : Bool) :
    matchKind true lexical semantic date =
      some (if semantic then .exactSemantic else .exact) := by
  simp [matchKind]

/-- Non-vacuity witness: `MatchKind.ofString?` round-trips through `MatchKind.toString`. -/
theorem MatchKind.ofString?_witness :
    MatchKind.ofString? "exact+semantic" = some .exactSemantic ∧
    MatchKind.toString .exactSemantic = "exact+semantic" :=
  ⟨rfl, rfl⟩

/-- Non-vacuity witness: `exact` dominates `lexical` and `date`. -/
theorem matchKind_exact_dominates_witness :
    matchKind true true true true = some .exactSemantic ∧
    matchKind true true false true = some .exact :=
  ⟨rfl, rfl⟩

/-- When `exact = false` and `lexical = true`, `matchKind` always returns `some .lexical`,
    dominating `semantic` and `date`. -/
theorem matchKind_lexical_dominates (semantic date : Bool) :
    matchKind false true semantic date = some .lexical := by
  simp [matchKind]

/-- Non-vacuity witness: `lexical` dominates `semantic` and `date`. -/
theorem matchKind_lexical_dominates_witness :
    matchKind false true true true = some .lexical := rfl

/-- When `exact = false`, `lexical = false`, `semantic = true`, `matchKind` returns `some .semantic`,
    dominating `date`. -/
theorem matchKind_semantic_dominates_date (date : Bool) :
    matchKind false false true date = some .semantic := by
  simp [matchKind]

/-- Non-vacuity witness: `semantic` dominates `date`. -/
theorem matchKind_semantic_dominates_date_witness :
    matchKind false false true true = some .semantic := rfl

/-- `date` is the last-resort fallback: it is returned iff `exact = false ∧ lexical = false ∧ semantic = false ∧ date = true`. -/
theorem matchKind_eq_date_iff (exact lexical semantic date : Bool) :
    matchKind exact lexical semantic date = some .date ↔
      exact = false ∧ lexical = false ∧ semantic = false ∧ date = true := by
  cases exact <;> cases lexical <;> cases semantic <;> cases date <;> simp [matchKind]

/-- `matchKind` returns `none` iff all four flags are `false`. -/
theorem matchKind_eq_none_iff (exact lexical semantic date : Bool) :
    matchKind exact lexical semantic date = none ↔
      exact = false ∧ lexical = false ∧ semantic = false ∧ date = false := by
  cases exact <;> cases lexical <;> cases semantic <;> cases date <;> simp [matchKind]

/-- Non-vacuity witness: `date` fallback and `none` when all flags are `false`. -/
theorem matchKind_date_and_none_witness :
    matchKind false false false true = some .date ∧
    matchKind false false false false = none :=
  ⟨rfl, rfl⟩

/-! ## 2. `supportingSnippet` selection & tie-breaking theorems -/

/-- `maxFirstBy score best xs` returns an element from `best :: xs`. -/
theorem maxFirstBy_mem {α : Type} (score : α → Nat) (best : α) (xs : List α) :
    maxFirstBy score best xs ∈ best :: xs := by
  induction xs generalizing best with
  | nil => simp [maxFirstBy]
  | cons x xs ih =>
    unfold maxFirstBy
    split
    · exact List.mem_cons_of_mem best (ih x)
    · have hmem := ih best
      simp only [List.mem_cons] at hmem ⊢
      rcases hmem with hbest | hxs
      · exact Or.inl hbest
      · exact Or.inr (Or.inr hxs)

/-- `maxFirstBy score best xs` achieves a score `≥` every element in `best :: xs`. -/
theorem maxFirstBy_ge_all {α : Type} (score : α → Nat) (best : α) (xs : List α) :
    ∀ y ∈ best :: xs, score y ≤ score (maxFirstBy score best xs) := by
  induction xs generalizing best with
  | nil =>
    intro y hy
    simp only [List.mem_cons, List.not_mem_nil, or_false] at hy
    subst hy
    simp [maxFirstBy]
  | cons x xs ih =>
    intro y hy
    unfold maxFirstBy
    split
    · next hgt =>
      simp only [List.mem_cons] at hy
      rcases hy with rfl | hrest
      · exact Nat.le_trans (Nat.le_of_lt hgt) (ih x x (List.mem_cons_self ..))
      · rcases hrest with rfl | hxs
        · exact ih y y (List.mem_cons_self ..)
        · exact ih x y (List.mem_cons_of_mem x hxs)
    · next hle =>
      have hle' : score x ≤ score best := Nat.le_of_not_lt hle
      simp only [List.mem_cons] at hy
      rcases hy with rfl | rfl | hxs
      · exact ih y y (List.mem_cons_self ..)
      · exact Nat.le_trans hle' (ih best best (List.mem_cons_self ..))
      · exact ih best y (List.mem_cons_of_mem best hxs)

/-- Tie-breaking: if all elements of `xs` have `score ≤ score best`, `maxFirstBy` keeps `best`. -/
theorem maxFirstBy_keeps_first_on_tie {α : Type} (score : α → Nat) (best : α) (xs : List α)
    (h : ∀ x ∈ xs, score x ≤ score best) :
    maxFirstBy score best xs = best := by
  induction xs generalizing best with
  | nil => rfl
  | cons x xs ih =>
    unfold maxFirstBy
    have hx : score x ≤ score best := h x (List.mem_cons_self ..)
    have hnot : ¬(score x > score best) := Nat.not_lt_of_le hx
    simp only [hnot, ↓reduceIte]
    exact ih best (fun y hy => h y (List.mem_cons_of_mem x hy))

/-- When `splitSentences chunk = s0 :: rest`, `supportingSnippet chunk claim` returns
    one of the sentences in `s0 :: rest` (verbatim) and maximizes `wordOverlap`. -/
theorem supportingSnippet_mem_and_max (chunk claim s0 : String) (rest : List String)
    (hs : splitSentences chunk = s0 :: rest) :
    supportingSnippet chunk claim ∈ s0 :: rest ∧
      ∀ s ∈ s0 :: rest, wordOverlap (uniqueWords claim) s ≤
        wordOverlap (uniqueWords claim) (supportingSnippet chunk claim) := by
  unfold supportingSnippet
  rw [hs]
  exact ⟨maxFirstBy_mem _ s0 rest, maxFirstBy_ge_all _ s0 rest⟩

/-- When `claim` has no `\w{3,}` overlap with any sentence of `chunk`,
    `supportingSnippet` selects the first sentence `s0`. -/
theorem supportingSnippet_zero_overlap_first (chunk claim s0 : String) (rest : List String)
    (hs : splitSentences chunk = s0 :: rest)
    (hzero : ∀ s ∈ rest, wordOverlap (uniqueWords claim) s = 0) :
    supportingSnippet chunk claim = s0 := by
  unfold supportingSnippet
  rw [hs]
  apply maxFirstBy_keeps_first_on_tie
  intro s hs_mem
  rw [hzero s hs_mem]
  exact Nat.zero_le _

/-- Non-vacuity witness for `supportingSnippet`: picks higher-overlap sentence, and first on tie. -/
theorem supportingSnippet_witness :
    supportingSnippet "Alpha opened the gate. Beta watched the harbour lights! Gamma slept."
      "who watched the harbour" = "Beta watched the harbour lights!" ∧
    supportingSnippet "Alpha opened the gate. Beta watched the harbour lights! Gamma slept."
      "nothing in common" = "Alpha opened the gate." :=
  ⟨rfl, rfl⟩

/-! ## 3. 1-based bounds & `[n]` citation deduplication theorems -/

/-- `lookupItem? items n` is `some _` iff `1 ≤ n ∧ n ≤ items.length`. -/
theorem lookupItem?_isSome_iff (items : List RecalledItem) (n : Nat) :
    (lookupItem? items n).isSome = true ↔ 1 ≤ n ∧ n ≤ items.length := by
  unfold lookupItem?
  by_cases h : 1 ≤ n ∧ n ≤ items.length
  · simp only [h]
    have hlt : n - 1 < items.length := by omega
    simp [List.getElem?_eq_getElem hlt]
  · simp [h]

/-- `mkCitation` sets `known = true` iff `1 ≤ n ∧ n ≤ items.length`. -/
theorem mkCitation_known_iff (items : List RecalledItem) (claim : String) (n : Nat) :
    (mkCitation items claim n).known = true ↔ 1 ≤ n ∧ n ≤ items.length := by
  unfold mkCitation
  cases h : lookupItem? items n with
  | none =>
    have hnone : (lookupItem? items n).isSome = false := by simp [h]
    constructor
    · intro hk; simp at hk
    · intro hbounds
      have hsome := (lookupItem?_isSome_iff items n).mpr hbounds
      rw [hsome] at hnone
      contradiction
  | some it =>
    have hsome : (lookupItem? items n).isSome = true := by simp [h]
    have hbounds := (lookupItem?_isSome_iff items n).mp hsome
    simp [hbounds]

/-- When `n = 0` or `n > items.length`, `mkCitation` produces `{ n := n, known := false }`. -/
theorem mkCitation_oob (items : List RecalledItem) (claim : String) (n : Nat)
    (hoob : n = 0 ∨ items.length < n) :
    mkCitation items claim n = { n := n, known := false } := by
  unfold mkCitation lookupItem?
  have hnot : ¬(1 ≤ n ∧ n ≤ items.length) := by omega
  simp [hnot]

/-- When `1 ≤ n ≤ items.length`, `mkCitation` sets `known = true`, `source = some it.source`,
    and `snippet = some (supportingSnippet it.originalChunk claim)`. -/
theorem mkCitation_in_bounds (items : List RecalledItem) (claim : String) (n : Nat)
    (h1 : 1 ≤ n) (h2 : n ≤ items.length) :
    ∃ it, items[n - 1]? = some it ∧
      mkCitation items claim n =
        { n := n
          known := true
          source := some it.source
          createdOn := it.createdOn
          snippet := some (supportingSnippet it.originalChunk claim)
          exactSnippet := it.exactSnippet } := by
  have hlt : n - 1 < items.length := by omega
  refine ⟨items[n - 1], List.getElem?_eq_getElem hlt, ?_⟩
  unfold mkCitation lookupItem?
  simp [h1, h2, List.getElem?_eq_getElem hlt]

private theorem buildCitationsFromPairsAux_nodup_and_bounds
    (items : List RecalledItem) (seen : List Nat) (accRev : List Citation)
    (pairs : List (String × Nat))
    (hacc_nodup : (accRev.map (·.n)).Nodup)
    (hacc_sub : ∀ c ∈ accRev, c.n ∈ seen)
    (hacc_bounds : ∀ c ∈ accRev, c.known = true ↔ 1 ≤ c.n ∧ c.n ≤ items.length) :
    ((buildCitationsFromPairsAux items seen accRev pairs).map (·.n)).Nodup ∧
      (∀ c ∈ buildCitationsFromPairsAux items seen accRev pairs,
        c.known = true ↔ 1 ≤ c.n ∧ c.n ≤ items.length) := by
  induction pairs generalizing seen accRev with
  | nil =>
    unfold buildCitationsFromPairsAux
    constructor
    · rw [List.map_reverse]
      exact List.nodup_iff_pairwise_ne.mpr
        (List.pairwise_reverse.mpr ((List.nodup_iff_pairwise_ne.mp hacc_nodup).imp (fun h => h.symm)))
    · intro c hc
      rw [List.mem_reverse] at hc
      exact hacc_bounds c hc
  | cons p rest ih =>
    rcases p with ⟨claim, n⟩
    unfold buildCitationsFromPairsAux
    split
    · exact ih seen accRev hacc_nodup hacc_sub hacc_bounds
    · next hnot =>
      have hn_not_seen : n ∉ seen := by
        intro hmem
        exact hnot (List.elem_eq_true_of_mem hmem)
      have hn_not_acc : n ∉ accRev.map (·.n) := by
        intro hmem
        rcases List.mem_map.mp hmem with ⟨c, hc_mem, hc_eq⟩
        rw [← hc_eq] at hn_not_seen
        exact hn_not_seen (hacc_sub c hc_mem)
      have hmk_n : (mkCitation items claim n).n = n := by
        unfold mkCitation
        cases lookupItem? items n <;> rfl
      apply ih (n :: seen) (mkCitation items claim n :: accRev)
      · simp only [List.map_cons, List.nodup_cons, hmk_n]
        exact ⟨hn_not_acc, hacc_nodup⟩
      · intro c hc
        simp only [List.mem_cons] at hc
        rcases hc with rfl | hc_acc
        · rw [hmk_n]
          exact List.mem_cons_self ..
        · exact List.mem_cons_of_mem n (hacc_sub c hc_acc)
      · intro c hc
        simp only [List.mem_cons] at hc
        rcases hc with rfl | hc_acc
        · rw [hmk_n]
          exact mkCitation_known_iff items claim n
        · exact hacc_bounds c hc_acc

/-- First-seen `[n]` deduplication: `buildCitations answer items` never emits duplicate `n` values. -/
theorem buildCitations_nodup (answer : String) (items : List RecalledItem) :
    ((buildCitations answer items).map (·.n)).Nodup :=
  (buildCitationsFromPairsAux_nodup_and_bounds items [] [] (flattenMarkerSpans (scanMarkers answer))
    List.nodup_nil (fun _ h => by contradiction) (fun _ h => by contradiction)).1

/-- Bounds soundness: every citation in `buildCitations answer items` has `known = true`
    iff `1 ≤ c.n ∧ c.n ≤ items.length`. -/
theorem buildCitations_known_iff_in_bounds (answer : String) (items : List RecalledItem) :
    ∀ c ∈ buildCitations answer items, c.known = true ↔ 1 ≤ c.n ∧ c.n ≤ items.length :=
  (buildCitationsFromPairsAux_nodup_and_bounds items [] [] (flattenMarkerSpans (scanMarkers answer))
    List.nodup_nil (fun _ h => by contradiction) (fun _ h => by contradiction)).2

/-- Non-vacuity witness for `mkCitation` in-bounds and out-of-bounds cases. -/
theorem mkCitation_bounds_witness :
    let items : List RecalledItem :=
      [ { source := "a.md", createdOn := some "2024-01-01",
          originalChunk := "Alpha opened the gate." } ]
    (mkCitation items "Alpha" 1).known = true ∧
    (mkCitation items "Alpha" 0).known = false ∧
    (mkCitation items "Alpha" 2).known = false :=
  ⟨rfl, rfl, rfl⟩

/-- Non-vacuity witness for `buildCitations`: deduplicates `[1, 2]` after `[1][2]` and marks `[3]` unknown. -/
theorem buildCitations_witness :
    let items : List RecalledItem :=
      [ { source := "a.md", createdOn := some "2024-01-01",
          originalChunk := "Alpha opened the gate. Beta watched the harbour lights! Gamma slept." },
        { source := "b.md", createdOn := none, originalChunk := "Other text." } ]
    (buildCitations "Beta watched the lights [1][2]. Again [1, 2]. Missing [3]." items).map
      (fun c => (c.n, c.known)) = [(1, true), (2, true), (3, false)] := rfl

/-! ## 4. `renderAnswer` formatting theorems -/

/-- When `citations` has no `known = true` entries, `renderAnswer` returns `answer` verbatim. -/
theorem renderAnswer_no_known (answer : String) (citations : List Citation)
    (hnone : ∀ c ∈ citations, c.known = false) :
    renderAnswer answer citations = answer := by
  unfold renderAnswer
  have hfilter : citations.filter (fun c => c.known) = [] := by
    rw [List.filter_eq_nil_iff]
    intro c hc
    simp [hnone c hc]
  simp [hfilter]

/-- `renderAnswer answer [] = answer`. -/
theorem renderAnswer_nil (answer : String) :
    renderAnswer answer [] = answer := rfl

/-- When at least one citation is `known = true`, `renderAnswer` appends `\n\nSources:\n`
    followed by the formatted known citation lines (excluding all `known = false` citations). -/
theorem renderAnswer_has_known (answer : String) (citations : List Citation)
    (c0 : Citation) (hc0 : c0 ∈ citations) (hk0 : c0.known = true) :
    renderAnswer answer citations =
      answer ++ "\n\nSources:\n" ++
        String.intercalate "\n" ((citations.filter (fun c => c.known)).map formatCitationLine) := by
  unfold renderAnswer
  have hmem : c0 ∈ citations.filter (fun c => c.known) :=
    List.mem_filter.mpr ⟨hc0, hk0⟩
  have hne : (citations.filter (fun c => c.known)).isEmpty = false := by
    cases hf : citations.filter (fun c => c.known) with
    | nil => rw [hf] at hmem; contradiction
    | cons _ _ => rfl
  simp [hne]

/-- Non-vacuity witnesses for `renderAnswer` matching `tests/test_cited_evidence_modes.py`. -/
theorem renderAnswer_no_known_witness :
    renderAnswer "no markers" [] = "no markers" ∧
    renderAnswer "unknown [9]." [{ n := 9, known := false }] = "unknown [9]." :=
  ⟨rfl, rfl⟩

theorem renderAnswer_has_known_witness :
    let cites : List Citation :=
      [ { n := 1, known := true, source := some "a.md", createdOn := some "2024-01-01",
          snippet := some "Beta watched the harbour lights!" },
        { n := 2, known := true, source := some "b.md", createdOn := none,
          snippet := some "Other text." },
        { n := 3, known := false } ]
    renderAnswer "x [2]." cites =
      "x [2].\n\nSources:\n" ++
        String.intercalate "\n"
          ( [ { n := 1, known := true, source := some "a.md", createdOn := some "2024-01-01",
                snippet := some "Beta watched the harbour lights!" },
              { n := 2, known := true, source := some "b.md", createdOn := none,
                snippet := some "Other text." } ].map formatCitationLine ) := rfl

end ProspectaSpec.Cited

end
