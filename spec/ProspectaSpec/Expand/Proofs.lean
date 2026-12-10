module

public import ProspectaSpec.Expand.Types

@[expose] public section

namespace ProspectaSpec.Expand

open ProspectaSpec
open ProspectaSpec.Stages
open ProspectaSpec.DreamCluster

/-! ## 1. `clean_window` Bounds & Ordering Invariants -/

/-- When `cleanWindowDates lo? hi? limit` returns `(some lo, some hi)`,
    both bounds lie in `[SimpleDate.minDate, limit]` and `SimpleDate.le lo hi = true`. -/
theorem cleanWindowDates_both_some_valid {lo? hi? : Option SimpleDate} {limit lo hi : SimpleDate}
    (h : cleanWindowDates lo? hi? limit = (some lo, some hi)) :
    SimpleDate.le SimpleDate.minDate lo = true ∧
    SimpleDate.le lo limit = true ∧
    SimpleDate.le SimpleDate.minDate hi = true ∧
    SimpleDate.le hi limit = true ∧
    SimpleDate.le lo hi = true := by
  unfold cleanWindowDates at h
  dsimp at h
  cases lo? with
  | none =>
    cases hi? with
    | none => simp at h
    | some hi0 =>
      simp only [] at h
      split at h <;> cases h
  | some lo0 =>
    cases hi? with
    | none =>
      simp only [] at h
      split at h <;> cases h
    | some hi0 =>
      dsimp at h
      by_cases h1 : SimpleDate.minDate.le lo0 = true
      · by_cases h2 : lo0.le limit = true
        · by_cases h3 : SimpleDate.minDate.le hi0 = true
          · by_cases h4 : hi0.le limit = true
            · by_cases h5 : lo0.le hi0 = true
              · simp [h1, h2, h3, h4, h5] at h
                rcases h with ⟨rfl, rfl⟩
                exact ⟨h1, h2, h3, h4, h5⟩
              · simp [h1, h2, h3, h4, h5] at h
            · simp [h1, h2, h3, h4] at h
          · simp [h1, h2, h3] at h
        · simp [h1, h2] at h
      · simp [h1] at h

/-- When `cleanWindowDates` has `lo? = some lo` and `lo < SimpleDate.minDate`,
    it drops the entire window to `(none, none)`. -/
theorem cleanWindowDates_drops_before_minDate {lo : SimpleDate} {hi? : Option SimpleDate}
    {limit : SimpleDate} (hbad : SimpleDate.le SimpleDate.minDate lo = false) :
    cleanWindowDates (some lo) hi? limit = (none, none) := by
  unfold cleanWindowDates
  simp [hbad]

/-- When `cleanWindowDates` has `hi? = some hi` and `limit < hi`,
    it drops the entire window to `(none, none)`. -/
theorem cleanWindowDates_drops_after_limit {lo? : Option SimpleDate} {hi : SimpleDate}
    {limit : SimpleDate} (hbad : SimpleDate.le hi limit = false) :
    cleanWindowDates lo? (some hi) limit = (none, none) := by
  unfold cleanWindowDates
  simp [hbad]

/-- When `cleanWindowDates` has `lo? = some lo`, `hi? = some hi`, and `lo > hi` (`le lo hi = false`),
    it drops the entire window to `(none, none)`. -/
theorem cleanWindowDates_drops_inverted {lo hi : SimpleDate} {limit : SimpleDate}
    (hinv : SimpleDate.le lo hi = false) :
    cleanWindowDates (some lo) (some hi) limit = (none, none) := by
  unfold cleanWindowDates
  dsimp
  split
  · rfl
  · simp [hinv]

/-- Non-vacuity witnesses for `cleanWindow` and `cleanWindowDates`. -/
example :
    cleanWindowDates (some { year := 2024, month := 3, day := 1 })
      (some { year := 2024, month := 2, day := 29 })
      { year := 2026, month := 1, day := 1 } = (none, none) := by
  decide

example :
    cleanWindowDates (some { year := 2024, month := 3, day := 1 })
      (some { year := 2024, month := 4, day := 30 })
      { year := 2026, month := 1, day := 1 } =
      (some { year := 2024, month := 3, day := 1 }, some { year := 2024, month := 4, day := 30 }) := by
  decide

example :
    cleanWindowDates (some { year := 1989, month := 12, day := 31 })
      (some { year := 2024, month := 4, day := 1 })
      { year := 2026, month := 1, day := 1 } = (none, none) := by
  decide

/-! ## 2. Verbatim `guard_terms` Invariants -/

/-- `guardTerms [] verbatim` is `([], [])`. -/
theorem guardTerms_nil (verbatim : List String) :
    guardTerms [] verbatim = ([], []) := rfl

/-- `guardTerms` preserves the number of searches. -/
theorem guardTerms_preserves_length (searches : List SearchSpec) (verbatim : List String) :
    (guardTerms searches verbatim).1.length = searches.length := by
  cases searches with
  | nil => rfl
  | cons s0 rest =>
    unfold guardTerms
    dsimp
    split <;> simp

/-- `guardTerms` never modifies searches after the first. -/
theorem guardTerms_preserves_tail (s0 : SearchSpec) (rest : List SearchSpec) (verbatim : List String) :
    (guardTerms (s0 :: rest) verbatim).1.tail = rest := by
  unfold guardTerms
  dsimp
  split <;> rfl

/-- When `guardTerms (s0 :: rest) verbatim = (out, back)` and `t ∈ back`,
    `t` is appended to the first search's `terms`. -/
theorem guardTerms_putBack_in_first {s0 : SearchSpec} {rest : List SearchSpec}
    {verbatim : List String} {out : List SearchSpec} {back : List String}
    (h : guardTerms (s0 :: rest) verbatim = (out, back))
    {t : String} (ht : t ∈ back) :
    ∃ s0', out = s0' :: rest ∧ t ∈ s0'.terms := by
  unfold guardTerms at h
  dsimp at h
  split at h
  · cases h
    contradiction
  · cases h
    refine ⟨{ s0 with terms := s0.terms ++ verbatim.filter (fun t => !containsSubstr (haveTermsString (s0 :: rest)) (normTerm t)) }, rfl, ?_⟩
    exact List.mem_append_right s0.terms ht

/-- Every `t ∈ verbatim` is either already present in `haveTermsString searches`
    or returned in `putBack` (and thus placed in the first search). -/
theorem guardTerms_covers_all_verbatim (s0 : SearchSpec) (rest : List SearchSpec)
    (verbatim : List String) {t : String} (ht : t ∈ verbatim) :
    containsSubstr (haveTermsString (s0 :: rest)) (normTerm t) = true ∨
    t ∈ (guardTerms (s0 :: rest) verbatim).2 := by
  unfold guardTerms
  dsimp
  by_cases hsub : containsSubstr (haveTermsString (s0 :: rest)) (normTerm t) = true
  · exact .inl hsub
  · right
    have hmem : t ∈ verbatim.filter (fun x => !containsSubstr (haveTermsString (s0 :: rest)) (normTerm x)) := by
      simp [List.mem_filter, ht, hsub]
    split
    · rename_i hempty
      rw [List.isEmpty_iff] at hempty
      rw [hempty] at hmem
      contradiction
    · exact hmem

/-- `guardTerms` with empty `verbatim` is a no-op. -/
theorem guardTerms_empty_verbatim (searches : List SearchSpec) :
    guardTerms searches [] = (searches, []) := by
  cases searches with
  | nil => rfl
  | cons s0 rest =>
    simp [guardTerms]

/-- Non-vacuity witness for `guardTerms`: checks `normTerm` and `containsSubstr` behavior. -/
example :
    normTerm "  \"Dan  Maycock\" " = "dan maycock" := by
  decide

example :
    isInfixChars "harbour".toList "harbour | lamps".toList = true := by
  decide

/-! ## 3. `normalize_decision` Contract Theorems -/

/-- A `GateDecision` input is returned unchanged. -/
theorem normalizeDecision_decision_id (d : GateDecision) :
    normalizeDecision (.decision d) = .ok d := rfl

/-- A `Bool` input maps `true ↦ 1.0` and `false ↦ 0.0`. -/
theorem normalizeDecision_bool (b : Bool) :
    normalizeDecision (.boolVal b) =
      .ok { needsMemory := if b then ExactRat.one else ExactRat.zero } := rfl

/-- A finite numeric input in `[0, 1]` succeeds with `needsMemory = r`. -/
theorem normalizeDecision_num_ok {r : ExactRat} (hr : inUnitInterval r = true) :
    normalizeDecision (.numVal r true) = .ok { needsMemory := r } := by
  simp [normalizeDecision, hr]

/-- A numeric input outside `[0, 1]` or non-finite is rejected. -/
theorem normalizeDecision_num_bad {r : ExactRat} {isFinite : Bool}
    (hbad : isFinite = false ∨ inUnitInterval r = false) :
    ∃ err, normalizeDecision (.numVal r isFinite) = .error err := by
  unfold normalizeDecision
  rcases hbad with rfl | hrange
  · exact ⟨_, rfl⟩
  · simp [hrange]

/-- A mapping without a numeric `needs_memory` is rejected. -/
theorem normalizeDecision_mapping_missing_nm
    (skip : Bool) (reason model : Option String) (ti to_ : Option Int) (cost : Option ExactRat) :
    ∃ err, normalizeDecision (.mappingVal none true skip reason model ti to_ cost) = .error err :=
  ⟨_, rfl⟩

/-- Non-vacuity witnesses for `normalizeDecision`. -/
example :
    normalizeDecision (.boolVal true) = .ok { needsMemory := ExactRat.one } := rfl

example :
    (normalizeDecision (.numVal (ExactRat.ofNat 2) true)).isOk = false := by
  decide

/-! ## 4. `merge_records` & `deduplicateByMeaning` Invariants -/

/-- `mergeRecords []` is `[]`. -/
theorem mergeRecords_nil : mergeRecords [] = [] := rfl

/-- `insertSortedNat` preserves membership. -/
theorem mem_insertSortedNat (n x : Nat) (xs : List Nat) :
    x ∈ insertSortedNat n xs ↔ x = n ∨ x ∈ xs := by
  induction xs with
  | nil => simp [insertSortedNat]
  | cons y ys ih =>
    unfold insertSortedNat
    split
    · simp
    · split
      · rename_i hlt heq
        have : n = y := Nat.eq_of_beq_eq_true heq
        subst this
        simp only [List.mem_cons]
        constructor
        · intro h; rcases h with rfl | h <;> simp [*]
        · intro h; rcases h with rfl | rfl | h <;> simp [*]
      · simp only [List.mem_cons, ih]
        exact ⟨fun h => by rcases h with rfl | rfl | h <;> simp [*],
               fun h => by rcases h with rfl | rfl | h <;> simp [*]⟩

/-- `insertSortedNat` preserves sortedness (`List.Pairwise (· < ·)`). -/
theorem pairwise_insertSortedNat (n : Nat) (xs : List Nat)
    (hxs : xs.Pairwise (· < ·)) :
    (insertSortedNat n xs).Pairwise (· < ·) := by
  induction xs with
  | nil => simp [insertSortedNat]
  | cons y ys ih =>
    unfold insertSortedNat
    split
    · rename_i hlt
      refine List.pairwise_cons.mpr ⟨?_, hxs⟩
      intro z hz
      simp only [List.mem_cons] at hz
      rcases hz with rfl | hzys
      · exact hlt
      · exact Nat.lt_trans hlt (List.rel_of_pairwise_cons hxs hzys)
    · split
      · exact hxs
      · rename_i hnotlt hnoteq
        have hgt : y < n := by
          have hne : n ≠ y := fun h => hnoteq (by simp [h])
          omega
        rcases List.pairwise_cons.mp hxs with ⟨hy, hys⟩
        refine List.pairwise_cons.mpr ⟨?_, ih hys⟩
        intro z hz
        rw [mem_insertSortedNat] at hz
        rcases hz with rfl | hzys
        · exact hgt
        · exact hy z hzys

/-- `deduplicateByMeaning` partition invariant: when `order.Nodup`, `(surv, coll)`
    partitions `order`, keeps `surv` disjoint from `coll.map Prod.fst`,
    closes every collapsed pointer inside `surv`, and conserves `surv.length + coll.length = order.length`. -/
private theorem meaningDedupStep_partition_aux
    (vectors : List (Option (List Int))) (dim : Nat) (threshold : ExactRat)
    (rest surv : List Nat) (coll : List (Nat × Nat)) (kept seen : List Nat)
    (hnodup_seen : seen.Nodup)
    (hnodup_rest : rest.Nodup)
    (hdisj_sr : ∀ x ∈ seen, x ∉ rest)
    (hpart : ∀ x, x ∈ seen ↔ x ∈ surv ∨ x ∈ coll.map Prod.fst)
    (hdisj : ∀ x, x ∈ surv → x ∉ coll.map Prod.fst)
    (hclosed : ∀ p ∈ coll, p.2 ∈ surv)
    (hkept_sub : ∀ k ∈ kept, k ∈ surv)
    (hsum : surv.length + coll.length = seen.length) :
    let (surv', coll', _) := rest.foldl (meaningDedupStep vectors dim threshold) (surv, coll, kept)
    (∀ x, x ∈ seen ++ rest ↔ x ∈ surv' ∨ x ∈ coll'.map Prod.fst) ∧
    (∀ x, x ∈ surv' → x ∉ coll'.map Prod.fst) ∧
    (∀ p ∈ coll', p.2 ∈ surv') ∧
    surv'.length + coll'.length = (seen ++ rest).length := by
  induction rest generalizing surv coll kept seen with
  | nil =>
    simp only [List.foldl_nil, List.append_nil]
    exact ⟨hpart, hdisj, hclosed, hsum⟩
  | cons i is ih =>
    simp only [List.foldl_cons]
    have hi_not_seen : i ∉ seen := fun his => hdisj_sr i his (List.mem_cons_self ..)
    have hnodup_is : is.Nodup := (List.nodup_cons.mp hnodup_rest).2
    have hi_not_is : i ∉ is := (List.nodup_cons.mp hnodup_rest).1
    have hnodup_seen' : (seen ++ [i]).Nodup := by
      rw [List.nodup_append]
      exact ⟨hnodup_seen, List.nodup_cons.mpr ⟨by simp, List.nodup_nil⟩, fun a ha b hb => by
        simp only [List.mem_singleton] at hb
        subst hb
        intro heq; subst heq; exact hi_not_seen ha⟩
    have hdisj_sr' : ∀ x ∈ seen ++ [i], x ∉ is := by
      intro x hx hxis
      simp only [List.mem_append, List.mem_singleton] at hx
      rcases hx with hx1 | rfl
      · exact hdisj_sr x hx1 (List.mem_cons_of_mem i hxis)
      · exact hi_not_is hxis
    have hi_not_surv : i ∉ surv := fun h => hi_not_seen ((hpart i).mpr (.inl h))
    have hi_not_coll : i ∉ coll.map Prod.fst := fun h => hi_not_seen ((hpart i).mpr (.inr h))
    have hassoc : seen ++ (i :: is) = (seen ++ [i]) ++ is := by simp [List.append_assoc]
    rw [hassoc]
    unfold meaningDedupStep
    dsimp
    split
    · apply ih (surv ++ [i]) coll kept (seen ++ [i]) hnodup_seen' hnodup_is hdisj_sr'
      · intro x
        simp only [List.mem_append, List.mem_singleton, hpart x]
        exact ⟨fun h => by rcases h with (h1 | h2) | h3 <;> simp [*],
               fun h => by rcases h with (h1 | h2) | h3 <;> simp [*]⟩
      · intro x hx
        simp only [List.mem_append, List.mem_singleton] at hx
        rcases hx with hx1 | rfl
        · exact hdisj x hx1
        · exact hi_not_coll
      · intro p hp
        simp only [List.mem_append, List.mem_singleton]
        exact .inl (hclosed p hp)
      · intro k hk
        simp only [List.mem_append, List.mem_singleton]
        exact .inl (hkept_sub k hk)
      · simp only [List.length_append, List.length_singleton]
        omega
    · split
      · rename_i twin hfind
        have htwin_kept : twin ∈ kept := List.mem_of_find?_eq_some hfind
        have htwin_surv : twin ∈ surv := hkept_sub twin htwin_kept
        apply ih surv (coll ++ [(i, twin)]) kept (seen ++ [i]) hnodup_seen' hnodup_is hdisj_sr'
        · intro x
          simp only [List.mem_append, List.mem_singleton, List.map_append, List.map_cons,
            List.map_nil, hpart x]
          exact ⟨fun h => by rcases h with (h1 | h2) | h3 <;> simp [*],
                 fun h => by rcases h with h1 | h2 | h3 <;> simp [*]⟩
        · intro x hx
          simp only [List.map_append, List.map_cons, List.map_nil, List.mem_append,
            List.mem_singleton]
          intro h
          rcases h with h1 | rfl
          · exact hdisj x hx h1
          · exact hi_not_surv hx
        · intro p hp
          simp only [List.mem_append, List.mem_singleton] at hp
          rcases hp with hp1 | rfl
          · exact hclosed p hp1
          · exact htwin_surv
        · exact hkept_sub
        · simp only [List.length_append, List.length_singleton]
          omega
      · apply ih (surv ++ [i]) coll (kept ++ [i]) (seen ++ [i]) hnodup_seen' hnodup_is hdisj_sr'
        · intro x
          simp only [List.mem_append, List.mem_singleton, hpart x]
          exact ⟨fun h => by rcases h with (h1 | h2) | h3 <;> simp [*],
                 fun h => by rcases h with (h1 | h2) | h3 <;> simp [*]⟩
        · intro x hx
          simp only [List.mem_append, List.mem_singleton] at hx
          rcases hx with hx1 | rfl
          · exact hdisj x hx1
          · exact hi_not_coll
        · intro p hp
          simp only [List.mem_append, List.mem_singleton]
          exact .inl (hclosed p hp)
        · intro k hk
          simp only [List.mem_append, List.mem_singleton] at hk ⊢
          rcases hk with hk1 | rfl
          · exact .inl (hkept_sub k hk1)
          · exact .inr rfl
        · simp only [List.length_append, List.length_singleton]
          omega

/-- **Partition theorem for `deduplicateByMeaning`**. -/
theorem deduplicateByMeaning_partition (vectors : List (Option (List Int))) (order : List Nat)
    (threshold : ExactRat) (hnodup : order.Nodup) :
    let (surv, coll) := deduplicateByMeaning vectors order threshold
    (∀ x, x ∈ order ↔ x ∈ surv ∨ x ∈ coll.map Prod.fst) ∧
    (∀ x, x ∈ surv → x ∉ coll.map Prod.fst) ∧
    (∀ p ∈ coll, p.2 ∈ surv) ∧
    surv.length + coll.length = order.length := by
  unfold deduplicateByMeaning
  simpa using meaningDedupStep_partition_aux vectors (majorityVectorDim vectors order) threshold
    order [] [] [] [] List.nodup_nil hnodup (fun _ h => by contradiction)
    (fun x => by simp) (fun _ h => by contradiction) (fun _ h => by contradiction)
    (fun _ h => by contradiction) rfl

/-- Non-vacuity witness for `mergeRecords`:
    deduplicates same-document hits across searches and preserves `foundBy` in sorted order. -/
example :
    let aLow : MergeRecordInput :=
      { documentId := "a", itemId := some "ia", source := "a.md",
        originalChunk := "kappa lambda mu", score := { num := 4, den := 10, den_pos := by decide } }
    let aHigh : MergeRecordInput :=
      { documentId := "a", itemId := some "ia", source := "a.md",
        originalChunk := "alpha chunk two", score := { num := 7, den := 10, den_pos := by decide } }
    let b : MergeRecordInput :=
      { documentId := "b", itemId := some "ib", source := "b.md",
        originalChunk := "something else entirely different here today",
        score := { num := 5, den := 10, den_pos := by decide } }
    let out := mergeRecords [(1, [aLow, b]), (2, [aHigh])]
    out.map (fun r => (r.documentId, r.foundBy)) = [("a", [1, 2]), ("b", [1])] := by
  decide

end ProspectaSpec.Expand

end
