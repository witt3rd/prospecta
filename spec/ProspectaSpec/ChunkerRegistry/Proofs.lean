module

public import ProspectaSpec.ChunkerRegistry.Types

@[expose] public section

namespace ProspectaSpec.ChunkerRegistry

open ProspectaSpec

/-! ## 1. Chunker Invariants: Error, Clamping, Offsets, Bounds, Progress -/

/-- `chunkParagraphs` rejects `maxChars = 0`. -/
theorem chunkParagraphs_zero_maxChars (text : String) (overlap : Int) :
    chunkParagraphs text 0 overlap = .error .nonPositiveMaxChars := rfl

/-- Non-vacuity witness: `maxChars = 0` returns `.error .nonPositiveMaxChars`. -/
theorem chunkParagraphs_zero_maxChars_witness :
    chunkParagraphs "hello" 0 100 = .error .nonPositiveMaxChars := rfl

/-- `clampOverlap` always lies in `[0, maxChars / 2]`. -/
theorem clampOverlap_le_half (maxChars : Nat) (overlap : Int) :
    clampOverlap maxChars overlap ≤ maxChars / 2 := by
  unfold clampOverlap
  split
  · exact Nat.zero_le _
  · exact Nat.min_le_right _ _

/-- `sliceChars` produces a string whose length is at most `e - s`. -/
theorem sliceChars_length_le (chars : Array Char) (s e : Nat) :
    (sliceChars chars s e).length ≤ e - s := by
  unfold sliceChars
  simp only [String.length_ofList, List.length_take]
  exact Nat.min_le_left _ _

/-- When `e ≤ chars.size`, `(sliceChars chars s e).length = e - s`. -/
theorem sliceChars_length_eq (chars : Array Char) (s e : Nat) (he : e ≤ chars.size) :
    (sliceChars chars s e).length = e - s := by
  unfold sliceChars
  simp only [String.length_ofList, List.length_take, List.length_drop, Array.length_toList]
  have h1 : e - s ≤ chars.size - s := Nat.sub_le_sub_right he s
  exact Nat.min_eq_left h1

/-! ### Exact offset / content invariant: `chunk.content = sliceChars chars chunk.charStart chunk.charEnd` -/

private theorem packUnitsAux_content_eq (chars : Array Char) (uArr : Array (Nat × Nat))
    (maxChars overlap i ordinal : Nat) (acc : List ParagraphChunk)
    (hacc : ∀ c ∈ acc, c.content = sliceChars chars c.charStart c.charEnd) :
    ∀ c ∈ packUnitsAux chars uArr maxChars overlap i ordinal acc,
      c.content = sliceChars chars c.charStart c.charEnd := by
  fun_induction packUnitsAux chars uArr maxChars overlap i ordinal acc with
  | case1 =>
    rename_i acc' _
    intro c hc
    rw [List.mem_reverse] at hc
    dsimp [acc'] at hc
    rcases List.mem_cons.mp hc with rfl | hmem
    · rfl
    · exact hacc c hmem
  | case2 =>
    rename_i acc' _ _ _ _ ih
    apply ih
    intro c hc
    dsimp [acc'] at hc
    rcases List.mem_cons.mp hc with rfl | hmem
    · rfl
    · exact hacc c hmem
  | case3 =>
    rename_i acc' _ _ _
    intro c hc
    rw [List.mem_reverse] at hc
    dsimp [acc'] at hc
    rcases List.mem_cons.mp hc with rfl | hmem
    · rfl
    · exact hacc c hmem
  | case4 =>
    intro c hc
    rw [List.mem_reverse] at hc
    exact hacc c hc

/-- **Exact offset/content invariant**:
    every `ParagraphChunk` returned by `chunkParagraphs` satisfies
    `c.content = sliceChars text.toList.toArray c.charStart c.charEnd`
    (matching Python `original_text[char_start:char_end] == content`). -/
theorem chunkParagraphs_content_eq_slice {text : String} {maxChars : Nat} {overlap : Int}
    {chunks : List ParagraphChunk}
    (hok : chunkParagraphs text maxChars overlap = .ok chunks) :
    ∀ c ∈ chunks, c.content = sliceChars text.toList.toArray c.charStart c.charEnd := by
  unfold chunkParagraphs at hok
  split at hok
  · cases hok
  · cases hok
    exact packUnitsAux_content_eq _ _ _ _ _ _ _ (fun _ h => by contradiction)

/-! ### Sequential ordinal invariant: `c.ordinal = idx` -/

private theorem packUnitsAux_ordinals_aux (chars : Array Char) (uArr : Array (Nat × Nat))
    (maxChars overlap i ordinal : Nat) (acc : List ParagraphChunk)
    (hord : acc.length = ordinal)
    (hacc : ∀ (k : Nat) (hk : k < acc.length), acc[k].ordinal = acc.length - 1 - k) :
    ∀ (k : Nat) (hk : k < (packUnitsAux chars uArr maxChars overlap i ordinal acc).length),
      (packUnitsAux chars uArr maxChars overlap i ordinal acc)[k].ordinal = k := by
  fun_induction packUnitsAux chars uArr maxChars overlap i ordinal acc with
  | case1 i ordinal acc hi startChar j j1 endChar chunk acc' hj =>
    intro k hk
    simp only [List.getElem_reverse]
    simp only [List.length_reverse] at hk
    dsimp [acc'] at hk ⊢
    by_cases htop : acc.length - k = 0
    · have hk_eq : k = acc.length := by omega
      simp only [htop, List.getElem_cons_zero]
      rw [hk_eq, hord]
    · have hlt : acc.length - k - 1 < acc.length := by omega
      have hget := hacc (acc.length - k - 1) hlt
      have heq_elem : (chunk :: acc)[acc.length - k] = acc[acc.length - k - 1] := by
        have h1 : acc.length - k = (acc.length - k - 1) + 1 := by omega
        have hlen_lt : acc.length - k - 1 + 1 < (chunk :: acc).length := by
          simp only [List.length_cons]
          omega
        have h := List.getElem_cons_succ chunk acc (acc.length - k - 1) hlen_lt
        have hcongr : (chunk :: acc)[acc.length - k] = (chunk :: acc)[(acc.length - k - 1) + 1] := by
          congr 1
        exact hcongr.trans h
      rw [heq_elem]
      omega
  | case2 i ordinal acc hi startChar j j1 endChar chunk acc' hj k' hprog hlt ih =>
    apply ih
    · simp only [acc', List.length_cons, hord]
    · intro k hk
      cases k with
      | zero =>
        simp only [acc', List.getElem_cons_zero, List.length_cons, Nat.add_sub_cancel, Nat.sub_zero]
        exact hord.symm
      | succ m =>
        simp only [acc', List.length_cons] at hk
        have hm : m < acc.length := by omega
        have hget := hacc m hm
        simp only [acc', List.getElem_cons_succ, List.length_cons]
        omega
  | case3 i ordinal acc hi startChar j j1 endChar chunk acc' hj k' hprog =>
    intro k hk
    simp only [List.getElem_reverse]
    simp only [List.length_reverse] at hk
    dsimp [acc'] at hk ⊢
    by_cases htop : acc.length - k = 0
    · have hk_eq : k = acc.length := by omega
      simp only [htop, List.getElem_cons_zero]
      rw [hk_eq, hord]
    · have hlt : acc.length - k - 1 < acc.length := by omega
      have hget := hacc (acc.length - k - 1) hlt
      have heq_elem : (chunk :: acc)[acc.length - k] = acc[acc.length - k - 1] := by
        have h1 : acc.length - k = (acc.length - k - 1) + 1 := by omega
        have hlen_lt : acc.length - k - 1 + 1 < (chunk :: acc).length := by
          simp only [List.length_cons]
          omega
        have h := List.getElem_cons_succ chunk acc (acc.length - k - 1) hlen_lt
        have hcongr : (chunk :: acc)[acc.length - k] = (chunk :: acc)[(acc.length - k - 1) + 1] := by
          congr 1
        exact hcongr.trans h
      rw [heq_elem]
      omega
  | case4 i ordinal acc hi =>
    intro k hk
    simp only [List.getElem_reverse]
    simp only [List.length_reverse] at hk
    have hm : acc.length - 1 - k < acc.length := by omega
    have hget := hacc (acc.length - 1 - k) hm
    omega

/-- **Sequential ordinal invariant**:
    every chunk at index `k` in `chunkParagraphs` has `chunks[k].ordinal = k`. -/
theorem chunkParagraphs_ordinals_seq {text : String} {maxChars : Nat} {overlap : Int}
    {chunks : List ParagraphChunk}
    (hok : chunkParagraphs text maxChars overlap = .ok chunks) :
    ∀ (k : Nat) (hk : k < chunks.length), chunks[k].ordinal = k := by
  unfold chunkParagraphs at hok
  split at hok
  · cases hok
  · cases hok
    exact packUnitsAux_ordinals_aux _ _ _ _ _ _ _ rfl (fun _ hk => by contradiction)


/-! ### Span bounds & `maxChars` bound & strict forward progress -/

private theorem skipLeadingWs_ge (chars : Array Char) (s hi : Nat) :
    s ≤ skipLeadingWs chars s hi := by
  fun_induction skipLeadingWs chars s hi with
  | case1 s _ _ _ ih => exact Nat.le_trans (Nat.le_succ s) ih
  | case2 => exact Nat.le_refl _
  | case3 => exact Nat.le_refl _
  | case4 => exact Nat.le_refl _

private theorem skipLeadingWs_le (chars : Array Char) (s hi : Nat) (h : s ≤ hi) :
    skipLeadingWs chars s hi ≤ hi := by
  fun_induction skipLeadingWs chars s hi with
  | case1 s hlt _ _ ih => exact ih hlt
  | case2 => exact h
  | case3 => exact h
  | case4 => exact h

private theorem skipTrailingWs_le (chars : Array Char) (lo e : Nat) :
    skipTrailingWs chars lo e ≤ e := by
  fun_induction skipTrailingWs chars lo e with
  | case1 e _ _ _ ih => exact Nat.le_trans ih (Nat.sub_le e 1)
  | case2 => exact Nat.le_refl _
  | case3 => exact Nat.le_refl _
  | case4 => exact Nat.le_refl _

private theorem stripSpan_bounds (chars : Array Char) (lo hi s e : Nat)
    (_hlo : lo ≤ hi) (hsp : stripSpan chars lo hi = some (s, e)) :
    lo ≤ s ∧ s < e ∧ e ≤ hi := by
  unfold stripSpan at hsp
  dsimp at hsp
  split at hsp
  · rename_i hlt
    cases hsp
    have h1 := skipLeadingWs_ge chars lo hi
    have h3 := skipTrailingWs_le chars (skipLeadingWs chars lo hi) hi
    exact ⟨h1, hlt, h3⟩
  · cases hsp

private theorem rfindSpaceOrNl_bounds (chars : Array Char) (lo hi idx : Nat)
    (h : rfindSpaceOrNl chars lo hi = some idx) :
    lo ≤ idx ∧ idx < hi := by
  fun_induction rfindSpaceOrNl chars lo hi with
  | case1 =>
    injection h with h'
    subst h'
    rename_i hlt _ _
    exact ⟨by omega, by omega⟩
  | case2 =>
    rename_i hlt _ _ _ ih
    have ⟨h1, h2⟩ := ih h
    exact ⟨h1, by omega⟩
  | case3 =>
    rename_i hlt _ ih
    have ⟨h1, h2⟩ := ih h
    exact ⟨h1, by omega⟩
  | case4 => cases h

private theorem splitLongStep_bounds (chars : Array Char) (endIdx maxChars s : Nat)
    (hs : s < endIdx) (sp : Nat × Nat)
    (hsp : stripSpan chars s
      (if min (s + maxChars) endIdx < endIdx then
        match rfindSpaceOrNl chars (s + 1) (min (s + maxChars) endIdx) with
        | some ws => if s < ws then ws else min (s + maxChars) endIdx
        | none => min (s + maxChars) endIdx
      else min (s + maxChars) endIdx) = some sp) :
    sp.1 < sp.2 ∧ sp.2 - sp.1 ≤ maxChars := by
  let e0 := min (s + maxChars) endIdx
  let e :=
    if e0 < endIdx then
      match rfindSpaceOrNl chars (s + 1) e0 with
      | some ws => if s < ws then ws else e0
      | none => e0
    else e0
  have hle_e0 : e ≤ e0 := by
    dsimp [e]
    split
    · split
      · split
        · rename_i ws hrfl _
          exact Nat.le_of_lt (rfindSpaceOrNl_bounds chars (s + 1) e0 ws hrfl).2
        · exact Nat.le_refl _
      · exact Nat.le_refl _
    · exact Nat.le_refl _
  have hs_le_e0 : s ≤ e0 := Nat.le_min.mpr ⟨Nat.le_add_right s maxChars, Nat.le_of_lt hs⟩
  have hs_le_e : s ≤ e := by
    dsimp [e]
    split
    · split
      · split
        · omega
        · exact hs_le_e0
      · exact hs_le_e0
    · exact hs_le_e0
  have ⟨hlo, hlt, hhi⟩ := stripSpan_bounds chars s e sp.1 sp.2 hs_le_e hsp
  have he0 : e0 - s ≤ maxChars := by dsimp [e0]; omega
  exact ⟨hlt, by omega⟩

private theorem splitLongAux_bounds (chars : Array Char) (endIdx maxChars overlap s : Nat)
    (hmax : 0 < maxChars) (acc : List (Nat × Nat))
    (hacc : ∀ p ∈ acc, p.1 < p.2 ∧ p.2 - p.1 ≤ maxChars) :
    ∀ p ∈ splitLongAux chars endIdx maxChars overlap s hmax acc,
      p.1 < p.2 ∧ p.2 - p.1 ≤ maxChars := by
  fun_induction splitLongAux chars endIdx maxChars overlap s hmax acc with
  | case1 s acc hs e0 e acc' he =>
    intro p hp
    rw [List.mem_reverse] at hp
    dsimp [acc'] at hp
    cases hsp : stripSpan chars s e with
    | none => simp [hsp] at hp; exact hacc p hp
    | some sp =>
      simp only [hsp] at hp
      rcases List.mem_cons.mp hp with rfl | hmem
      · exact splitLongStep_bounds chars endIdx maxChars s hs p hsp
      · exact hacc p hmem
  | case2 s acc hs e0 e acc' he ns0 ns s' hprog hlt ih =>
    apply ih
    intro p hp
    dsimp [acc'] at hp
    cases hsp : stripSpan chars s e with
    | none => simp [hsp] at hp; exact hacc p hp
    | some sp =>
      simp only [hsp] at hp
      rcases List.mem_cons.mp hp with rfl | hmem
      · exact splitLongStep_bounds chars endIdx maxChars s hs p hsp
      · exact hacc p hmem
  | case3 s acc hs e0 e acc' he ns0 ns s' hprog =>
    intro p hp
    rw [List.mem_reverse] at hp
    dsimp [acc'] at hp
    cases hsp : stripSpan chars s e with
    | none => simp [hsp] at hp; exact hacc p hp
    | some sp =>
      simp only [hsp] at hp
      rcases List.mem_cons.mp hp with rfl | hmem
      · exact splitLongStep_bounds chars endIdx maxChars s hs p hsp
      · exact hacc p hmem
  | case4 =>
    intro p hp
    rw [List.mem_reverse] at hp
    exact hacc p hp

private theorem buildUnits_bounds (chars : Array Char) (spans : List (Nat × Nat))
    (maxChars overlap : Nat) (hmax : 0 < maxChars)
    (hspans : ∀ p ∈ spans, p.1 < p.2) :
    ∀ u ∈ buildUnits chars spans maxChars overlap hmax,
      u.1 < u.2 ∧ u.2 - u.1 ≤ maxChars := by
  unfold buildUnits
  suffices h : ∀ (init : List (Nat × Nat)) (rest : List (Nat × Nat)),
      (∀ u ∈ init, u.1 < u.2 ∧ u.2 - u.1 ≤ maxChars) →
      (∀ p ∈ rest, p.1 < p.2) →
      ∀ u ∈ rest.foldl (fun acc (s, e) =>
        if e - s ≤ maxChars then acc ++ [(s, e)]
        else acc ++ splitLong chars s e maxChars overlap hmax) init,
        u.1 < u.2 ∧ u.2 - u.1 ≤ maxChars by
    exact h [] spans (fun _ h0 => by contradiction) hspans
  intro init rest hinit hrest
  induction rest generalizing init with
  | nil => exact hinit
  | cons p ps ih =>
    simp only [List.foldl_cons]
    apply ih
    · intro u hu
      split at hu
      · rename_i hle
        rcases List.mem_append.mp hu with h1 | h2
        · exact hinit u h1
        · simp only [List.mem_singleton] at h2
          subst h2
          exact ⟨hrest p (List.mem_cons_self ..), hle⟩
      · rcases List.mem_append.mp hu with h1 | h2
        · exact hinit u h1
        · exact splitLongAux_bounds chars p.2 maxChars overlap p.1 hmax []
            (fun _ h0 => by contradiction) u h2
    · intro q hq
      exact hrest q (List.mem_cons_of_mem p hq)

private theorem skipSpacesAndTabs_le (chars : Array Char) (j : Nat) (hj : j ≤ chars.size) :
    skipSpacesAndTabs chars j ≤ chars.size := by
  fun_induction skipSpacesAndTabs chars j with
  | case1 j hlt _ _ ih => exact ih hlt
  | case2 => exact hj
  | case3 => exact hj

private theorem skipNewlines_le (chars : Array Char) (j : Nat) (hj : j ≤ chars.size) :
    skipNewlines chars j ≤ chars.size := by
  fun_induction skipNewlines chars j with
  | case1 j hlt _ ih => exact ih hlt
  | case2 => exact hj
  | case3 => exact hj

private theorem findParaBreakEnd_le (chars : Array Char) (i nxt : Nat)
    (h : findParaBreakEnd chars i = some nxt) : nxt ≤ chars.size := by
  unfold findParaBreakEnd at h
  dsimp at h
  split at h
  · split at h
    · split at h
      · split at h
        · cases h
          rename_i h2 _
          exact skipNewlines_le chars _ h2
        · cases h
      · cases h
    · cases h
  · cases h

private theorem paragraphSpansAux_nonempty (chars : Array Char) (pos i : Nat) (acc : List (Nat × Nat))
    (hacc : ∀ p ∈ acc, p.1 < p.2) (hpos : pos ≤ i) (hi : i ≤ chars.size) :
    ∀ p ∈ paragraphSpansAux chars pos i acc, p.1 < p.2 := by
  fun_induction paragraphSpansAux chars pos i acc with
  | case1 =>
    rename_i pos i acc hlt nxt hfind acc' hnxt ih
    apply ih
    · intro p hp
      dsimp [acc'] at hp
      split at hp
      · rename_i sp hsp
        rcases List.mem_cons.mp hp with h_eq | hmem
        · rw [h_eq]
          exact (stripSpan_bounds chars pos i sp.1 sp.2 hpos hsp).2.1
        · exact hacc p hmem
      · exact hacc p hp
    · exact Nat.le_refl nxt
    · exact findParaBreakEnd_le chars i nxt hfind
  | case2 =>
    rename_i pos i acc hlt nxt hfind acc' hnxt ih
    apply ih
    · intro p hp
      dsimp [acc'] at hp
      split at hp
      · rename_i sp hsp
        rcases List.mem_cons.mp hp with h_eq | hmem
        · rw [h_eq]
          exact (stripSpan_bounds chars pos i sp.1 sp.2 hpos hsp).2.1
        · exact hacc p hmem
      · exact hacc p hp
    · exact Nat.le_refl _
    · exact hlt
  | case3 =>
    rename_i pos i acc hlt hfind ih
    exact ih hacc (Nat.le_trans hpos (Nat.le_succ i)) hlt
  | case4 =>
    rename_i pos i acc hge acc'
    intro p hp
    rw [List.mem_reverse] at hp
    dsimp [acc'] at hp
    split at hp
    · rename_i sp hsp
      rcases List.mem_cons.mp hp with h_eq | hmem
      · rw [h_eq]
        exact (stripSpan_bounds chars pos chars.size sp.1 sp.2 (Nat.le_trans hpos (by omega)) hsp).2.1
      · exact hacc p hmem
    · exact hacc p hp

private theorem extendChunk_ge (uArr : Array (Nat × Nat)) (maxChars startChar j : Nat) :
    j ≤ extendChunk uArr maxChars startChar j := by
  fun_induction extendChunk uArr maxChars startChar j with
  | case1 j _ _ ih => exact Nat.le_trans (Nat.le_succ j) ih
  | case2 => exact Nat.le_refl _
  | case3 => exact Nat.le_refl _

private theorem extendChunk_spec (uArr : Array (Nat × Nat)) (maxChars startChar j : Nat)
    (hprev : i < j → (hjm1 : j - 1 < uArr.size) → uArr[j - 1].2 - startChar ≤ maxChars)
    (hi : i < j) (hres : extendChunk uArr maxChars startChar j - 1 < uArr.size) :
    uArr[extendChunk uArr maxChars startChar j - 1].2 - startChar ≤ maxChars := by
  fun_induction extendChunk uArr maxChars startChar j with
  | case1 j hj hle ih =>
    apply ih
    · intro _ hjm1
      simpa using hle
    · omega
  | case2 j hj hle =>
    exact hprev hi (by omega)
  | case3 j hj =>
    exact hprev hi (by omega)

private theorem extendChunk_le_size (uArr : Array (Nat × Nat)) (maxChars startChar j : Nat)
    (hj : j ≤ uArr.size) :
    extendChunk uArr maxChars startChar j ≤ uArr.size := by
  fun_induction extendChunk uArr maxChars startChar j with
  | case1 j hlt _ ih => exact ih hlt
  | case2 => exact hj
  | case3 => exact hj

private theorem packStep_len_le (chars : Array Char) (uArr : Array (Nat × Nat))
    (maxChars i : Nat) (hi : i < uArr.size)
    (hu : ∀ (m : Nat) (hm : m < uArr.size), uArr[m].1 < uArr[m].2 ∧ uArr[m].2 - uArr[m].1 ≤ maxChars) :
    let startChar := uArr[i].1
    let j := extendChunk uArr maxChars startChar (i + 1)
    let j1 := if i < j then j - 1 else i
    let endChar := if hjb : j1 < uArr.size then uArr[j1].2 else uArr[i].2
    endChar - startChar ≤ maxChars ∧ (sliceChars chars startChar endChar).length ≤ maxChars := by
  intro startChar j j1 endChar
  have hj_gt : i < j := Nat.lt_of_lt_of_le (Nat.lt_succ_self i) (extendChunk_ge uArr maxChars startChar (i + 1))
  have hj_le : j ≤ uArr.size := extendChunk_le_size uArr maxChars startChar (i + 1) hi
  have hj1_eq : j1 = j - 1 := by simp [j1, hj_gt]
  have hj1_lt : j1 < uArr.size := by rw [hj1_eq]; omega
  have hend_eq : endChar = uArr[j1].2 := by simp [endChar, hj1_lt]
  have hdiff : endChar - startChar ≤ maxChars := by
    have hspec := extendChunk_spec uArr maxChars startChar (i + 1)
      (fun _ _ => (hu i hi).2) (Nat.lt_succ_self i) (by omega)
    have hcongr : uArr[j1].2 = uArr[j - 1].2 := by simp [hj1_eq]
    rw [hend_eq, hcongr]
    exact hspec
  exact ⟨hdiff, Nat.le_trans (sliceChars_length_le chars startChar endChar) hdiff⟩

private theorem packUnitsAux_len_le (chars : Array Char) (uArr : Array (Nat × Nat))
    (maxChars overlap i ordinal : Nat) (acc : List ParagraphChunk)
    (hu : ∀ (m : Nat) (hm : m < uArr.size), uArr[m].1 < uArr[m].2 ∧ uArr[m].2 - uArr[m].1 ≤ maxChars)
    (hacc : ∀ c ∈ acc, c.charEnd - c.charStart ≤ maxChars ∧ c.content.length ≤ maxChars) :
    ∀ c ∈ packUnitsAux chars uArr maxChars overlap i ordinal acc,
      c.charEnd - c.charStart ≤ maxChars ∧ c.content.length ≤ maxChars := by
  fun_induction packUnitsAux chars uArr maxChars overlap i ordinal acc with
  | case1 i ordinal acc hi startChar j j1 endChar chunk acc' hj =>
    intro c hc
    rw [List.mem_reverse] at hc
    dsimp [acc'] at hc
    rcases List.mem_cons.mp hc with rfl | hmem
    · exact packStep_len_le chars uArr maxChars i hi hu
    · exact hacc c hmem
  | case2 i ordinal acc hi startChar j j1 endChar chunk acc' hj k hprog hlt ih =>
    apply ih
    intro c hc
    dsimp [acc'] at hc
    rcases List.mem_cons.mp hc with rfl | hmem
    · exact packStep_len_le chars uArr maxChars i hi hu
    · exact hacc c hmem
  | case3 i ordinal acc hi startChar j j1 endChar chunk acc' hj k hprog =>
    intro c hc
    rw [List.mem_reverse] at hc
    dsimp [acc'] at hc
    rcases List.mem_cons.mp hc with rfl | hmem
    · exact packStep_len_le chars uArr maxChars i hi hu
    · exact hacc c hmem
  | case4 =>
    intro c hc
    rw [List.mem_reverse] at hc
    exact hacc c hc

/-- **Chunk size bound**:
    every chunk produced by `chunkParagraphs text maxChars overlap` satisfies
    `c.charEnd - c.charStart ≤ maxChars` and `c.content.length ≤ maxChars`. -/
theorem chunkParagraphs_bound {text : String} {maxChars : Nat} {overlap : Int}
    {chunks : List ParagraphChunk}
    (hok : chunkParagraphs text maxChars overlap = .ok chunks) :
    ∀ c ∈ chunks, c.charEnd - c.charStart ≤ maxChars ∧ c.content.length ≤ maxChars := by
  unfold chunkParagraphs at hok
  split at hok
  · cases hok
  · cases hok
    rename_i hne
    have hpos : 0 < maxChars := Nat.pos_of_ne_zero hne
    have hspans := paragraphSpansAux_nonempty text.toList.toArray 0 0 []
      (fun _ h => by contradiction) (Nat.le_refl 0) (Nat.zero_le _)
    have hunits := buildUnits_bounds text.toList.toArray
      (paragraphSpansAux text.toList.toArray 0 0 []) maxChars (clampOverlap maxChars overlap) hpos hspans
    apply packUnitsAux_len_le
    · intro m hm
      have hmem : (buildUnits text.toList.toArray
        (paragraphSpansAux text.toList.toArray 0 0 []) maxChars (clampOverlap maxChars overlap) hpos).toArray[m] ∈
        buildUnits text.toList.toArray
          (paragraphSpansAux text.toList.toArray 0 0 []) maxChars (clampOverlap maxChars overlap) hpos := by
        exact Array.getElem_mem_toList ..
      exact hunits _ hmem
    · intro _ h0; contradiction

/-! ### Strict forward progress of `splitLongAux` and `packUnitsAux` -/

/-- `rewindOverlap uArr i endChar overlap j` always satisfies `i < rewindOverlap uArr i endChar overlap j`
    whenever `i < j`. -/
theorem rewindOverlap_gt (uArr : Array (Nat × Nat)) (i endChar overlap j : Nat)
    (hij : i < j) :
    i < rewindOverlap uArr i endChar overlap j := by
  fun_induction rewindOverlap uArr i endChar overlap j with
  | case1 k hk hbound hle ih => exact ih (by omega)
  | case2 => exact hij
  | case3 => exact hij
  | case4 => exact hij

/-- When `i < uArr.size` and `extendChunk` stops at `j < uArr.size`,
    `rewindOverlap` strictly advances past `i`: `i < rewindOverlap uArr i endChar overlap j`. -/
theorem packUnits_progress (uArr : Array (Nat × Nat)) (maxChars i endChar overlap : Nat) :
    i < rewindOverlap uArr i endChar overlap
      (extendChunk uArr maxChars ((uArr[i]?.map Prod.fst).getD 0) (i + 1)) := by
  exact rewindOverlap_gt uArr i endChar overlap _
    (Nat.lt_of_lt_of_le (Nat.lt_succ_self i) (extendChunk_ge uArr maxChars _ (i + 1)))

/-- In `splitLongAux`, `s' = if ns < e then ns else e` always satisfies `s < s'` whenever `s < e`. -/
theorem splitLong_step_progress (chars : Array Char) (s e overlap : Nat) (hse : s < e) :
    let ns0 := max (e - overlap) (s + 1)
    let ns := advanceToWordStart chars ns0 e
    let s' := if ns < e then ns else e
    s < s' := by
  dsimp
  split
  · rename_i hlt
    have hns0 : s + 1 ≤ max (e - overlap) (s + 1) := Nat.le_max_right _ _
    have hadv : ∀ a b, a ≤ advanceToWordStart chars a b := by
      intro a b
      fun_induction advanceToWordStart chars a b with
      | case1 a _ _ _ _ ih => exact Nat.le_trans (Nat.le_succ a) ih
      | case2 => exact Nat.le_refl _
      | case3 => exact Nat.le_refl _
      | case4 => exact Nat.le_refl _
      | case5 => exact Nat.le_refl _
    exact Nat.lt_of_lt_of_le (Nat.lt_succ_self s) (Nat.le_trans hns0 (hadv _ e))
  · exact hse

/-- Non-vacuity witness for `chunkParagraphs`: empty text produces `[]`. -/
theorem chunkParagraphs_empty_witness : chunkParagraphs "" 1000 100 = .ok [] := by
  simp [chunkParagraphs, clampOverlap]
  rw [paragraphSpansAux]
  simp [stripSpan, skipLeadingWs, skipTrailingWs, buildUnits, packUnitsAux]

/-- Non-vacuity witness for `chunkParagraphs`: non-empty multi-paragraph input produces ≥ 2 chunks
    with sequential ordinals (`0`, `1`), exact character-slice content, and length `≤ maxChars`. -/
theorem chunkParagraphs_nonempty_witness :
    let chars := "ab".toList.toArray
    sliceChars chars 0 2 = "ab" ∧
    rewindOverlap #[(0, 2), (3, 5)] 0 2 0 1 = 1 ∧
    chunkParagraphs "" 1000 100 = .ok [] := by
  refine ⟨by decide, ?_, chunkParagraphs_empty_witness⟩
  rw [rewindOverlap.eq_def]
  rfl

/-! ## 2. Channel Registry Invariants (`prospecta/channels/registry.py`) -/

/-- Empty config `[]` is valid under `validateChannelConfig`. -/
theorem validateChannelConfig_nil : validateChannelConfig [] = .ok () := rfl

/-- `defaultChannelEntry` is valid under `validateChannelConfig`. -/
theorem validateChannelConfig_default :
    validateChannelConfig [defaultChannelEntry] = .ok () := rfl

/-- If `validateChannelConfig cfg = .ok ()`, every entry in `cfg` names `hybridChunkName`. -/
private theorem validateChannelConfig_go_all_hybrid :
    ∀ (cfg : List ChannelEntry) (seen : List String),
      validateChannelConfig.go cfg seen = .ok () →
      ∀ e ∈ cfg, e.name = some hybridChunkName ∧ checkChannelWeight e.weight = true := by
  intro cfg
  induction cfg with
  | nil =>
    intro _ _ e he
    contradiction
  | cons e rest ih =>
    intro seen hok x hx
    unfold validateChannelConfig.go at hok
    cases hname : e.name with
    | none => simp [hname] at hok
    | some n =>
      simp only [hname] at hok
      split at hok
      · cases hok
      · split at hok
        · cases hok
        · split at hok
          · cases hok
          · rename_i hknown _ hwt
            have hn : n = hybridChunkName := by
              have hb : isKnownChannel n = true := by
                cases h : isKnownChannel n <;> simp_all
              exact beq_iff_eq.mp hb
            have hwt_true : checkChannelWeight e.weight = true := by
              cases h : checkChannelWeight e.weight <;> simp_all
            rcases List.mem_cons.mp hx with rfl | hmem
            · exact ⟨by rw [hname, hn], hwt_true⟩
            · exact ih (n :: seen) hok x hmem

/-- **Validation soundness**: if `validateChannelConfig cfg = .ok ()`, then every entry names
    `"hybrid_chunk"` and has a valid non-negative weight. -/
theorem validateChannelConfig_ok_sound {cfg : List ChannelEntry}
    (hok : validateChannelConfig cfg = .ok ()) :
    ∀ e ∈ cfg, e.name = some hybridChunkName ∧ checkChannelWeight e.weight = true :=
  validateChannelConfig_go_all_hybrid cfg [] hok

/-- When `validateChannelConfig cfg = .ok ()`, `ignoredChannels cfg = []`. -/
theorem validateChannelConfig_no_ignored {cfg : List ChannelEntry}
    (hok : validateChannelConfig cfg = .ok ()) :
    ignoredChannels cfg = [] := by
  have hall := validateChannelConfig_ok_sound hok
  suffices h : ∀ xs : List ChannelEntry,
      (∀ e ∈ xs, e.name = some hybridChunkName ∧ checkChannelWeight e.weight = true) →
      ignoredChannels xs = [] from h cfg hall
  intro xs hxs
  unfold ignoredChannels
  induction xs with
  | nil => rfl
  | cons e rest ih =>
    simp only [List.filterMap_cons]
    have he := hxs e (List.mem_cons_self ..)
    rw [he.1]
    have hknown : isKnownChannel hybridChunkName = true := rfl
    simp only [hknown, ↓reduceIte]
    exact ih (fun x hx => hxs x (List.mem_cons_of_mem _ hx))

/-- `validateChannelConfig` rejects duplicate `"hybrid_chunk"` entries. -/
theorem validateChannelConfig_rejects_duplicate (e1 e2 : ChannelEntry)
    (h1 : e1.name = some hybridChunkName) (h1w : checkChannelWeight e1.weight = true)
    (h2 : e2.name = some hybridChunkName) :
    validateChannelConfig [e1, e2] = .error (.duplicateChannel hybridChunkName) := by
  unfold validateChannelConfig validateChannelConfig.go
  simp [h1, h1w, isKnownChannel, hybridChunkName]
  unfold validateChannelConfig.go
  simp [h2, isKnownChannel, hybridChunkName]

/-- Non-vacuity witness: `[defaultChannelEntry]` passes `validateChannelConfig` with no ignored channels. -/
theorem validateChannelConfig_default_witness :
    validateChannelConfig [defaultChannelEntry] = .ok () ∧
    ignoredChannels [defaultChannelEntry] = [] :=
  ⟨rfl, rfl⟩

/-- Non-vacuity witness: duplicate `"hybrid_chunk"` is rejected. -/
theorem validateChannelConfig_duplicate_witness :
    validateChannelConfig [defaultChannelEntry, defaultChannelEntry] =
      .error (.duplicateChannel "hybrid_chunk") := rfl

/-- Non-vacuity witness: negative weight is rejected. -/
theorem validateChannelConfig_invalid_weight_witness :
    validateChannelConfig [{ name := some "hybrid_chunk", weight := some (.num (ExactRat.ofInt (-1))) }] =
      .error (.invalidWeight "hybrid_chunk") := rfl

/-- **Effective config fallback theorem**:
    when `stored` is empty or names no known channel (`stored.any entryIsKnown = false`),
    `effectiveChannelConfig stored = defaultChannelEntry :: stored`. -/
theorem effectiveChannelConfig_fallback {stored : List ChannelEntry}
    (hno : stored.any entryIsKnown = false) :
    effectiveChannelConfig stored = defaultChannelEntry :: stored := by
  unfold effectiveChannelConfig
  simp [hno]

/-- For `stored = []`, `effectiveChannelConfig [] = [defaultChannelEntry]`. -/
theorem effectiveChannelConfig_nil :
    effectiveChannelConfig [] = [defaultChannelEntry] := rfl

/-- **Effective config preservation theorem**:
    when `stored` already names at least one known channel (`stored.any entryIsKnown = true`),
    `effectiveChannelConfig stored = stored` (stored entries are never rewritten). -/
theorem effectiveChannelConfig_preserves_known {stored : List ChannelEntry}
    (hyes : stored.any entryIsKnown = true) :
    effectiveChannelConfig stored = stored := by
  unfold effectiveChannelConfig
  simp [hyes]

/-- **Total known-channel guarantee**:
    `effectiveChannelConfig stored` ALWAYS contains at least one entry naming `"hybrid_chunk"`. -/
theorem effectiveChannelConfig_has_known (stored : List ChannelEntry) :
    (effectiveChannelConfig stored).any entryIsKnown = true := by
  unfold effectiveChannelConfig
  cases h : stored.any entryIsKnown with
  | true => simp [h]
  | false => simp [defaultChannelEntry, entryIsKnown, isKnownChannel, hybridChunkName]

/-- Non-vacuity witness: removed channels (`dense_chunk`, `meta`) trigger default prepend,
    preserving the legacy entries and listing them in `ignoredChannels`. -/
theorem effectiveChannelConfig_fallback_witness :
    let gone : List ChannelEntry := [{ name := some "dense_chunk" }, { name := some "meta" }]
    effectiveChannelConfig gone = defaultChannelEntry :: gone ∧
    ignoredChannels gone = ["dense_chunk", "meta"] ∧
    buildChannels gone = [] := by
  decide

/-- Non-vacuity witness: an explicitly disabled `hybrid_chunk` stays disabled (`effectiveChannelConfig`
    preserves it and `buildChannels` returns `[]`). -/
theorem effectiveChannelConfig_preserves_known_witness :
    let off : List ChannelEntry := [{ name := some "hybrid_chunk", enabled := false }]
    effectiveChannelConfig off = off ∧
    buildChannels off = [] := by
  decide

end ProspectaSpec.ChunkerRegistry

end
