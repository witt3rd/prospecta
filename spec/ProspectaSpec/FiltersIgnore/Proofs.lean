module

public import ProspectaSpec.FiltersIgnore.Types

@[expose] public section

namespace ProspectaSpec.FiltersIgnore

open ProspectaSpec
open ProspectaSpec.Expand

/-! ## 1. `coerceDate` & `filterFields` Precedence Invariants -/

/-- `coerceDate` of a valid `SimpleDate` returns `some d`. -/
theorem coerceDate_date_valid {d : SimpleDate} (hd : d.isValid = true) :
    coerceDate (.scalar (.date d)) = some d := by
  simp [coerceDate, hd]

/-- `coerceDate` of an invalid `SimpleDate` returns `none`. -/
theorem coerceDate_date_invalid {d : SimpleDate} (hd : d.isValid = false) :
    coerceDate (.scalar (.date d)) = none := by
  simp [coerceDate, hd]

/-- `coerceDate` rejects booleans, integers, nulls, mappings, and lists. -/
theorem coerceDate_non_date_non_str :
    (coerceDate (.scalar .null) = none) ∧
    (∀ b, coerceDate (.scalar (.bool b)) = none) ∧
    (∀ n, coerceDate (.scalar (.int n)) = none) ∧
    (coerceDate (.scalar .mapping) = none) ∧
    (∀ xs, coerceDate (.list xs) = none) := by
  refine ⟨rfl, fun _ => rfl, fun _ => rfl, rfl, fun _ => rfl⟩

/-- Non-vacuity witness: `coerceDate` accepts valid `SimpleDate` and rejects invalid `SimpleDate`. -/
theorem coerceDate_date_witness :
    let dGood : SimpleDate := { year := 2026, month := 4, day := 1 }
    let dBad : SimpleDate := { year := 2026, month := 2, day := 30 }
    coerceDate (.scalar (.date dGood)) = some dGood ∧
    coerceDate (.scalar (.date dBad)) = none := by
  decide

/-- `filterFields []` returns all `none`. -/
theorem filterFields_nil :
    filterFields [] = { createdOn := none, person := none, sourceKind := none } := rfl

private theorem option_orElse_assoc {α : Type} (a b c : Option α) :
    (a.orElse (fun _ => b)).orElse (fun _ => c) = a.orElse (fun _ => b.orElse (fun _ => c)) := by
  cases a <;> rfl

private theorem option_orElse_none {α : Type} (a : Option α) :
    a.orElse (fun _ => none) = a := by
  cases a <;> rfl

/-- Helper: `mergeFilterFields` is associative. -/
theorem mergeFilterFields_assoc (a b c : FilterFields) :
    mergeFilterFields (mergeFilterFields a b) c = mergeFilterFields a (mergeFilterFields b c) := by
  cases a; cases b; cases c
  simp only [mergeFilterFields]
  congr 1 <;> exact option_orElse_assoc _ _ _

/-- Helper: `mergeFilterFields` with `{}` on the left is identity. -/
theorem mergeFilterFields_empty_left (a : FilterFields) :
    mergeFilterFields {} a = a := by
  cases a
  simp [mergeFilterFields, Option.orElse]

/-- Helper: `mergeFilterFields` with `{}` on the right is identity. -/
theorem mergeFilterFields_empty_right (a : FilterFields) :
    mergeFilterFields a {} = a := by
  cases a
  simp only [mergeFilterFields]
  congr 1 <;> exact option_orElse_none _

/-- General foldl shift lemma for `mergeFilterFields`. -/
private theorem foldl_mergeFilterFields_shift (acc : FilterFields) (srcs : List FilterSource) :
    srcs.foldl (fun a s => mergeFilterFields a (extractFromSource s)) acc =
      mergeFilterFields acc (filterFields srcs) := by
  induction srcs generalizing acc with
  | nil => simp [filterFields, mergeFilterFields_empty_right]
  | cons s rest ih =>
    unfold filterFields
    simp only [List.foldl_cons]
    rw [ih (mergeFilterFields acc (extractFromSource s))]
    rw [ih (mergeFilterFields {} (extractFromSource s))]
    rw [mergeFilterFields_assoc]
    simp [mergeFilterFields_empty_left]

/-- **First-source-wins precedence for `filterFields`**:
    when the first source `s1` already yields `createdOn = some d`, any tail `rest` is ignored
    for `createdOn` (and likewise for `person` and `sourceKind`). -/
theorem filterFields_first_wins_date {s1 : FilterSource} {rest : List FilterSource} {d : SimpleDate}
    (h : extractDate s1 = some d) :
    (filterFields (s1 :: rest)).createdOn = some d := by
  unfold filterFields
  simp only [List.foldl_cons]
  rw [foldl_mergeFilterFields_shift]
  simp [mergeFilterFields, extractFromSource, h, Option.orElse]

theorem filterFields_first_wins_person {s1 : FilterSource} {rest : List FilterSource} {p : String}
    (h : extractPerson s1 = some p) :
    (filterFields (s1 :: rest)).person = some p := by
  unfold filterFields
  simp only [List.foldl_cons]
  rw [foldl_mergeFilterFields_shift]
  simp [mergeFilterFields, extractFromSource, h, Option.orElse]

theorem filterFields_first_wins_kind {s1 : FilterSource} {rest : List FilterSource} {k : String}
    (h : extractKind s1 = some k) :
    (filterFields (s1 :: rest)).sourceKind = some k := by
  unfold filterFields
  simp only [List.foldl_cons]
  rw [foldl_mergeFilterFields_shift]
  simp [mergeFilterFields, extractFromSource, h, Option.orElse]

/-- **Fallback precedence for `filterFields`**:
    if `s1` lacks `createdOn` (`extractDate s1 = none`), `filterFields (s1 :: rest)` falls back
    to `filterFields rest` for `createdOn` (and likewise for `person` and `sourceKind`). -/
theorem filterFields_fallback_date {s1 : FilterSource} {rest : List FilterSource}
    (h : extractDate s1 = none) :
    (filterFields (s1 :: rest)).createdOn = (filterFields rest).createdOn := by
  unfold filterFields
  simp only [List.foldl_cons]
  rw [foldl_mergeFilterFields_shift]
  simp only [mergeFilterFields, extractFromSource, h, Option.orElse]
  rfl

theorem filterFields_fallback_person {s1 : FilterSource} {rest : List FilterSource}
    (h : extractPerson s1 = none) :
    (filterFields (s1 :: rest)).person = (filterFields rest).person := by
  unfold filterFields
  simp only [List.foldl_cons]
  rw [foldl_mergeFilterFields_shift]
  simp only [mergeFilterFields, extractFromSource, h, Option.orElse]
  rfl

theorem filterFields_fallback_kind {s1 : FilterSource} {rest : List FilterSource}
    (h : extractKind s1 = none) :
    (filterFields (s1 :: rest)).sourceKind = (filterFields rest).sourceKind := by
  unfold filterFields
  simp only [List.foldl_cons]
  rw [foldl_mergeFilterFields_shift]
  simp only [mergeFilterFields, extractFromSource, h, Option.orElse]
  rfl

/-- **Key precedence inside `extractDate`**: `"created_on"` beats `"created"`, which beats `"date"`. -/
theorem extractDate_createdOn_beats_others {src : FilterSource} {d : SimpleDate}
    (h : (lookupKey src "created_on").bind coerceDate = some d) :
    extractDate src = some d := by
  simp [extractDate, dateKeys, h]

/-- Non-vacuity witness for `filterFields` precedence:
    first source beats second source, fallback fills missing fields, and `"created_on"` beats `"created"`. -/
theorem filterFields_precedence_witness :
    let meta_ : FilterSource :=
      [("created", .scalar (.str "2025-01-01")), ("created_on", .scalar (.str "2026-04-01")),
       ("person", .scalar (.str "  Alice  "))]
    let fm : FilterSource :=
      [("created_on", .scalar (.str "2020-01-01")), ("person", .scalar (.str "Bob")),
       ("type", .scalar (.str "note"))]
    filterFields [meta_, fm] =
      { createdOn := some { year := 2026, month := 4, day := 1 }
        person := some "Alice"
        sourceKind := some "note" } := by
  decide

/-! ## 2. `docMetadata` & `bodyAndOffset` Invariants (`prospecta/_retain.py`) -/

/-- In `dictMerge base overlay`, any key present in `overlay` resolves to its `overlay` value
    (caller keys always win). -/
theorem dictMerge_overlay_wins {base overlay : FilterSource} {k : String} {v : FilterValue}
    (h : lookupKey overlay k = some v) :
    lookupKey (dictMerge base overlay) k = some v := by
  unfold dictMerge lookupKey at *
  rw [List.find?_append]
  cases hfind : overlay.find? (fun p => p.1 == k) with
  | none => simp [hfind] at h
  | some p =>
    simp only [hfind, Option.map_some] at h
    simp [h]

/-- **Caller-wins theorem for `docMetadata`**:
    any key present in caller `metadata` is preserved with its exact caller value in
    `docMetadata metadata frontmatter`, overriding any frontmatter-derived field. -/
theorem docMetadata_caller_wins {metadata frontmatter : FilterSource} {k : String} {v : FilterValue}
    (h : lookupKey metadata k = some v) :
    lookupKey (docMetadata metadata frontmatter) k = some v := by
  unfold docMetadata
  exact dictMerge_overlay_wins h

/-- When caller `metadata` omits `"created"` / `"created_on"` and `filterFields [metadata, frontmatter]`
    yields `createdOn = some d`, `docMetadata` populates both `"created"` and `"created_on"`
    with `d.toIso`. -/
theorem docMetadata_derives_created_when_omitted {metadata frontmatter : FilterSource} {d : SimpleDate}
    (hno1 : lookupKey metadata "created" = none)
    (hno2 : lookupKey metadata "created_on" = none)
    (hdate : (filterFields [metadata, frontmatter]).createdOn = some d) :
    lookupKey (docMetadata metadata frontmatter) "created" = some (.scalar (.str d.toIso)) ∧
    lookupKey (docMetadata metadata frontmatter) "created_on" = some (.scalar (.str d.toIso)) := by
  unfold docMetadata dictMerge lookupKey at *
  simp only [hdate]
  have hnone1 : metadata.find? (fun p => p.1 == "created") = none := by
    cases h : metadata.find? (fun p => p.1 == "created") <;> simp_all
  have hnone2 : metadata.find? (fun p => p.1 == "created_on") = none := by
    cases h : metadata.find? (fun p => p.1 == "created_on") <;> simp_all
  have hnotany1 : metadata.any (fun q => q.1 == "created") = false := by
    rw [Bool.eq_false_iff]; intro hmem
    rw [List.any_eq_true] at hmem
    rcases hmem with ⟨q, hqin, hqk⟩
    have := List.find?_eq_none.mp hnone1 q hqin
    simp [hqk] at this
  have hnotany2 : metadata.any (fun q => q.1 == "created_on") = false := by
    rw [Bool.eq_false_iff]; intro hmem
    rw [List.any_eq_true] at hmem
    rcases hmem with ⟨q, hqin, hqk⟩
    have := List.find?_eq_none.mp hnone2 q hqin
    simp [hqk] at this
  constructor
  · rw [List.find?_append, hnone1]
    simp [hnotany1]
  · rw [List.find?_append, hnone2]
    simp [hnotany2]

/-- If `findSubstrAux needle hay idx = some off`, then `isPrefixChars needle (hay.drop (off - idx)) = true`
    and `idx ≤ off`. -/
private theorem findSubstrAux_sound (needle hay : List Char) (idx off : Nat)
    (h : findSubstrAux needle hay idx = some off) :
    idx ≤ off ∧ off - idx ≤ hay.length ∧ isPrefixChars needle (hay.drop (off - idx)) = true := by
  induction hay generalizing idx with
  | nil =>
    unfold findSubstrAux at h
    split at h
    · cases h
      rename_i hemp
      simp only [List.isEmpty_iff] at hemp
      subst hemp
      simp [isPrefixChars]
    · cases h
  | cons c cs ih =>
    unfold findSubstrAux at h
    split at h
    · cases h
      rename_i hpref
      simp [hpref]
    · have ⟨hle, hlen, hpref⟩ := ih (idx + 1) h
      have hsub : off - idx = (off - (idx + 1)) + 1 := by omega
      refine ⟨by omega, by simp; omega, ?_⟩
      rw [hsub]
      simpa [List.drop_succ_cons] using hpref

/-- **Offset preservation for `bodyAndOffset`**:
    whenever `parsedBody` is non-blank and `findSubstr content parsedBody = some off`,
    `bodyAndOffset content parsedBody = (parsedBody, off)` and slicing `content` at
    `[off, off + parsedBody.length)` recovers `parsedBody` verbatim. -/
theorem bodyAndOffset_slice_recovers {content parsedBody : String} {off : Nat}
    (hnonblank : (stripWS parsedBody).isEmpty = false)
    (hfind : findSubstr content parsedBody = some off) :
    bodyAndOffset content parsedBody = (parsedBody, off) ∧
    sliceChars content off (off + parsedBody.length) = parsedBody := by
  have hba : bodyAndOffset content parsedBody = (parsedBody, off) := by
    simp [bodyAndOffset, hnonblank, hfind]
  refine ⟨hba, ?_⟩
  unfold findSubstr at hfind
  have ⟨_, _, hpref⟩ := findSubstrAux_sound parsedBody.toList content.toList 0 off hfind
  simp only [Nat.sub_zero] at hpref
  have htake : ∀ (n l : List Char), isPrefixChars n l = true → l.take n.length = n := by
    intro n
    induction n with
    | nil => intro l _; simp
    | cons x xs ih =>
      intro l hl
      cases l with
      | nil => simp [isPrefixChars] at hl
      | cons y ys =>
        simp only [isPrefixChars, Bool.and_eq_true, beq_iff_eq] at hl
        simp [hl.1, ih ys hl.2]
  unfold sliceChars
  simp only [Nat.add_sub_cancel_left, String.length]
  rw [htake parsedBody.toList (content.toList.drop off) hpref]
  exact String.ofList_toList

/-- Non-vacuity witnesses for `docMetadata` and `bodyAndOffset`. -/
theorem docMetadata_caller_wins_witness :
    let meta_ : FilterSource := [("created", .scalar (.str "custom-date"))]
    let fm : FilterSource := [("created", .scalar (.str "2026-04-01")), ("person", .scalar (.str "Alice"))]
    lookupKey (docMetadata meta_ fm) "created" = some (.scalar (.str "custom-date")) ∧
    lookupKey (docMetadata meta_ fm) "person" = some (.scalar (.str "Alice")) := by
  decide

theorem docMetadata_derives_created_witness :
    let d : SimpleDate := { year := 2026, month := 4, day := 1 }
    let meta_ : FilterSource := [("topic", .scalar (.str "notes"))]
    let fm : FilterSource := [("created_on", .scalar (.date d))]
    lookupKey (docMetadata meta_ fm) "created" = some (.scalar (.str d.toIso)) ∧
    lookupKey (docMetadata meta_ fm) "created_on" = some (.scalar (.str d.toIso)) :=
  ⟨rfl, rfl⟩

theorem bodyAndOffset_slice_recovers_witness :
    let content := "---
title: Hi
---

Hello body"
    let parsedBody := "Hello body"
    bodyAndOffset content parsedBody = (parsedBody, 19) ∧
    sliceChars content 19 (19 + parsedBody.length) = parsedBody := by
  decide

/-! ## 3. `shouldIgnore` Precedence Invariants (`prospecta/_ignore.py`) -/

/-- **`DEFAULT_IGNORE_DIRS` hard precedence**:
    any path containing a segment in `defaultIgnoreDirs` is ALWAYS ignored,
    regardless of `rootParts` or any negation patterns in `patterns`. -/
theorem shouldIgnore_defaultDir_always {pathParts rootParts patterns : List String} {part : String}
    (hmem : part ∈ pathParts) (hdef : defaultIgnoreDirs.contains part = true) :
    shouldIgnore pathParts rootParts patterns = true := by
  unfold shouldIgnore
  have hany : pathParts.any (fun p => defaultIgnoreDirs.contains p) = true :=
    List.any_eq_true.mpr ⟨part, hmem, hdef⟩
  rw [hany]
  rfl

/-- When no segment of `pathParts` is in `defaultIgnoreDirs` and `patterns = []`,
    `shouldIgnore` returns `false`. -/
theorem shouldIgnore_empty_patterns {pathParts rootParts : List String}
    (hnodef : pathParts.any (fun p => defaultIgnoreDirs.contains p) = false) :
    shouldIgnore pathParts rootParts [] = false := by
  unfold shouldIgnore
  rw [hnodef]
  rfl

/-- **Last-matching-pattern-wins (negation) theorem**:
    when no segment is in `defaultIgnoreDirs` and a negation pattern `"!" ++ pat` appears
    at the end of `patterns` and matches `relStr` or `basename`, `shouldIgnore` returns `false`
    even if earlier patterns matched. -/
theorem shouldIgnore_trailing_negation {pathParts rootParts prefixPats : List String} {pat : String}
    (hnodef : pathParts.any (fun p => defaultIgnoreDirs.contains p) = false)
    (hmatch :
      let relParts := relativeParts pathParts rootParts
      let relStr := String.intercalate "/" relParts
      let basename := pathParts.getLast?.getD ""
      globMatch pat relStr = true ∨ globMatch pat basename = true) :
    shouldIgnore pathParts rootParts (prefixPats ++ ["!" ++ pat]) = false := by
  unfold shouldIgnore
  rw [hnodef]
  simp only [Bool.false_eq_true, ↓reduceIte, List.foldl_append, List.foldl_cons, List.foldl_nil]
  unfold stepIgnorePattern
  dsimp only
  have hhead : ("!" ++ pat).toList.head? = some '!' := by
    simp [String.toList_append]
  have hdrop : ("!" ++ pat).toList.drop 1 = pat.toList := by
    simp [String.toList_append]
  rw [hhead, hdrop]
  simp only [beq_self_eq_true, ↓reduceIte]
  unfold globMatch at hmatch
  rcases hmatch with hm | hm
  · rw [hm]; rfl
  · rw [hm]; simp

/-- Non-vacuity witnesses for `shouldIgnore`. -/
theorem shouldIgnore_defaultDir_witness :
    shouldIgnore ["repo", ".git", "config"] ["repo"] ["!config"] = true := by
  decide

theorem shouldIgnore_empty_patterns_witness :
    shouldIgnore ["repo", "notes.md"] ["repo"] [] = false := by
  decide

theorem shouldIgnore_trailing_negation_witness :
    shouldIgnore ["repo", "keep.md"] ["repo"] ["*.md", "!keep.md"] = false := by
  simp [shouldIgnore, defaultIgnoreDirs, relativeParts, stepIgnorePattern, globMatch, globMatchChars]

theorem shouldIgnore_prefix_dir_witness :
    shouldIgnore ["repo", "private", "x.md"] ["repo"] ["private/"] = true := by
  simp [shouldIgnore, defaultIgnoreDirs, relativeParts, stepIgnorePattern, stripTrailingSlashes,
    isPrefixChars]

/-! ## 4. `resolveReindexMode` Validation Invariants (`prospecta/docs_reindex.py`) -/

/-- `ReindexMode.ofString? (ReindexMode.toString m) = some m`. -/
theorem ReindexMode.ofString?_toString (m : ReindexMode) :
    ReindexMode.ofString? (ReindexMode.toString m) = some m := by
  cases m <;> rfl

/-- When both `mode` and `envMode` are `none`, `resolveReindexMode` defaults to `.ok .sync`. -/
theorem resolveReindexMode_none_none :
    resolveReindexMode none none = .ok .sync := rfl

/-- Explicit `mode = some m` overrides `envMode` (when `m` is non-blank and valid/invalid). -/
theorem resolveReindexMode_explicit_overrides_env (m : String) (env1 env2 : Option String) :
    resolveReindexMode (some m) env1 = resolveReindexMode (some m) env2 := rfl

/-- Any valid mode returns `.ok m` where `m ∈ {.sync, .async, .none}`. -/
theorem resolveReindexMode_ok_valid {mode envMode : Option String} {m : ReindexMode}
    (_hok : resolveReindexMode mode envMode = .ok m) :
    m = .sync ∨ m = .async ∨ m = .none := by
  cases m <;> simp

/-- Case-insensitive and whitespace-trimmed canonical inputs resolve to their `ReindexMode`. -/
theorem resolveReindexMode_witness :
    resolveReindexMode (some "  ASYNC ") (some "none") = .ok .async ∧
    resolveReindexMode none (some "none") = .ok .none ∧
    resolveReindexMode (some "   ") (some "async") = .ok .sync ∧
    (resolveReindexMode (some "invalid") none).isOk = false :=
  ⟨rfl, rfl, rfl, rfl⟩

theorem indexAction_replace_iff (m : ReindexMode) (changed : Bool) :
    indexAction (.ok m) changed = .replace ↔ changed = true ∧ m ≠ .none := by
  cases m <;> cases changed <;> decide

example : indexAction (resolveReindexMode none none) true = .replace := rfl

theorem indexAction_disabled : indexAction (.ok .none) true = .clear := rfl

theorem indexAction_invalid (msg : String) (changed : Bool) :
    indexAction (.error msg) changed = .reject := rfl

end ProspectaSpec.FiltersIgnore

end
