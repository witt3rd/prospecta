module

public import ProspectaSpec.SourceContract.Types

@[expose] public section

namespace ProspectaSpec.SourceContract

open ProspectaSpec

/-! ## 1. Identifier, Concurrency & Metadata Invariants (`prospecta/source.py`) -/

/-- `clampConcurrency` always lies in `[1, maxIndexConcurrency]`. -/
theorem clampConcurrency_bounds (n : Int) :
    1 ≤ clampConcurrency n ∧ clampConcurrency n ≤ maxIndexConcurrency := by
  unfold clampConcurrency maxIndexConcurrency
  split
  · omega
  · split
    · omega
    · rename_i h1 h2
      have hgt : 1 < n := by omega
      have hlt : n < 32 := Int.not_le.mp h2
      omega

/-- Every valid SQL identifier is non-empty and at most 63 characters (`[A-Za-z_][A-Za-z0-9_]{0,62}`). -/
theorem isValidIdent_length_bounds {s : String} (h : isValidIdent s = true) :
    1 ≤ s.length ∧ s.length ≤ 63 := by
  unfold isValidIdent at h
  cases hlist : s.toList with
  | nil => simp [hlist] at h
  | cons c cs =>
    simp only [hlist, Bool.and_eq_true, decide_eq_true_eq] at h
    have hlen : s.length = cs.length + 1 := by
      rw [← String.length_toList, hlist, List.length_cons]
    omega

/-- Every valid SQL identifier is also a valid bank identifier (`isValidIdent s → isValidBankId s`). -/
theorem isValidIdent_implies_isValidBankId {s : String} (h : isValidIdent s = true) :
    isValidBankId s = true := by
  unfold isValidIdent at h
  unfold isValidBankId
  cases hlist : s.toList with
  | nil => simp [hlist] at h
  | cons c cs =>
    simp only [hlist, Bool.and_eq_true, decide_eq_true_eq, List.all_eq_true] at h
    rcases h with ⟨⟨hle, hc⟩, hcs⟩
    simp only [List.length_cons, Bool.and_eq_true, decide_eq_true_eq, List.all_cons, List.all_eq_true]
    refine ⟨⟨by omega, by omega⟩, ?_, ?_⟩
    · simp [isBankIdChar, isIdentCont, hc]
    · intro x hx
      simp [isBankIdChar, hcs x hx]

/-- `isValidIdent` rejects empty strings and strings longer than 63 chars. -/
theorem isValidIdent_empty : isValidIdent "" = false := rfl

theorem isValidIdent_too_long {s : String} (h : 63 < s.length) :
    isValidIdent s = false := by
  cases hval : isValidIdent s
  · rfl
  · have ⟨_, hle⟩ := isValidIdent_length_bounds hval
    omega

/-- `isValidBankId` rejects empty strings and strings longer than 63 chars. -/
theorem isValidBankId_empty : isValidBankId "" = false := rfl

theorem isValidBankId_length_bounds {s : String} (h : isValidBankId s = true) :
    1 ≤ s.length ∧ s.length ≤ 63 := by
  unfold isValidBankId at h
  simp only [Bool.and_eq_true, decide_eq_true_eq] at h
  rw [← String.length_toList]
  omega

/-- `validateSourceConfig` returns `.ok cfg` iff `isValidIdent cfg.schema` and all views are valid. -/
theorem validateSourceConfig_ok_iff (cfg : SourceConfig) :
    validateSourceConfig cfg = .ok cfg ↔
      isValidIdent cfg.schema = true ∧ ∀ v ∈ cfg.views, isValidIdent v = true := by
  unfold validateSourceConfig
  constructor
  · intro h
    split at h
    · cases h
    · rename_i hschema
      simp only [Bool.not_eq_true] at hschema
      split at h
      · cases h
      · rename_i hfind
        rw [List.find?_eq_none] at hfind
        refine ⟨by cases hs : isValidIdent cfg.schema <;> simp_all, fun v hv => ?_⟩
        have := hfind v hv
        simpa using this
  · rintro ⟨hschema, hviews⟩
    simp only [hschema, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
    have hnone : cfg.views.find? (fun v => !isValidIdent v) = none := by
      rw [List.find?_eq_none]
      intro v hv
      simp [hviews v hv]
    simp [hnone]

/-- `sourceConfigFromEnv` returns `none` when `schemaRaw = none` and `viewsRaw = []`. -/
theorem sourceConfigFromEnv_none_empty :
    sourceConfigFromEnv none [] = none := by
  decide

/-- When `sourceConfigFromEnv` returns `some (.ok cfg)`, `cfg.views` is non-empty. -/
private theorem validateSourceConfig_eq_ok {c cfg : SourceConfig}
    (h : validateSourceConfig c = .ok cfg) : c = cfg := by
  unfold validateSourceConfig at h
  by_cases hs : (!isValidIdent c.schema) = true
  · simp [hs] at h
  · simp only [hs, Bool.false_eq_true, ↓reduceIte] at h
    cases hf : c.views.find? (fun v => !isValidIdent v) with
    | some _ => simp [hf] at h
    | none =>
      simp only [hf] at h
      cases h
      rfl

theorem sourceConfigFromEnv_views_nonempty {schemaRaw : Option String} {viewsRaw : List String}
    {cfg : SourceConfig} (h : sourceConfigFromEnv schemaRaw viewsRaw = some (.ok cfg)) :
    cfg.views ≠ [] := by
  unfold sourceConfigFromEnv at h
  dsimp at h
  split at h
  · cases h
  · simp only [Option.some.injEq] at h
    have heq := validateSourceConfig_eq_ok h
    rw [← heq]
    dsimp
    split
    · simp [defaultViews]
    · rename_i hne
      intro hemp
      simp [hemp] at hne

/-- `documentRecordId` always starts with `"doc:["`. -/
theorem documentRecordId_prefix (project title : String) :
    ∃ rest : String, documentRecordId project title = "doc:[" ++ rest := by
  unfold documentRecordId
  dsimp
  refine ⟨"\"" ++ (String.ofList (project.toList.flatMap fun c =>
      if c == '\\' then ['\\', '\\']
      else if c == '"' then ['\\', '"']
      else [c])) ++ "\", \"" ++ (String.ofList (title.toList.flatMap fun c =>
      if c == '\\' then ['\\', '\\']
      else if c == '"' then ['\\', '"']
      else [c])) ++ "\"]", ?_⟩
  simp only [String.append_assoc]
  rfl

/-- `refMetadata` always includes `"kind"`, `"record_id"`, `"revision"` as its first 3 keys. -/
private def addOpt (acc : List (String × String)) (k : String) (v? : Option String) : List (String × String) :=
  match v? with
  | some v => if v.isEmpty then acc else acc ++ [(k, v)]
  | none => acc

private theorem addOpt_eq_append (acc : List (String × String)) (k : String) (v? : Option String) :
    ∃ extra, addOpt acc k v? = acc ++ extra := by
  unfold addOpt
  cases v? with
  | none => exact ⟨[], by simp⟩
  | some v =>
    by_cases hv : v.isEmpty = true
    · exact ⟨[], by simp [hv]⟩
    · exact ⟨[(k, v)], by simp [hv]⟩

theorem refMetadata_has_required_keys (kind recordId revision : String)
    (person project audienceKey createdDate : Option String) :
    ((refMetadata kind recordId revision person project audienceKey createdDate).take 3).map Prod.fst =
      ["kind", "record_id", "revision"] := by
  have href : refMetadata kind recordId revision person project audienceKey createdDate =
      addOpt (addOpt (addOpt (addOpt [("kind", kind), ("record_id", recordId), ("revision", revision)]
        "person" person) "project" project) "audience_key" audienceKey) "created_date" createdDate := rfl
  rw [href]
  rcases addOpt_eq_append [("kind", kind), ("record_id", recordId), ("revision", revision)] "person" person with ⟨e1, h1⟩
  rw [h1]
  rcases addOpt_eq_append _ "project" project with ⟨e2, h2⟩
  rw [h2]
  rcases addOpt_eq_append _ "audience_key" audienceKey with ⟨e3, h3⟩
  rw [h3]
  rcases addOpt_eq_append _ "created_date" createdDate with ⟨e4, h4⟩
  rw [h4]
  simp only [List.append_assoc]
  rfl

/-- Non-vacuity witnesses for `SourceConfig`, `isValidIdent`, `isValidBankId`, `sourceConfigFromEnv`, and `documentRecordId`. -/
theorem ident_and_sourceConfig_witness :
    isValidIdent "host_app" = true ∧
    isValidIdent "1bad" = false ∧
    isValidIdent (String.ofList (List.replicate 64 'a')) = false ∧
    isValidBankId "notes-v2" = true ∧
    (validateSourceConfig { schema := "public_host", views := ["records", "events"] }).isOk = true := by
  decide

theorem sourceConfigFromEnv_witness :
    sourceConfigFromEnv (some "public_host") [] =
      some (.ok { schema := "public_host", views := defaultViews }) := rfl

theorem documentRecordId_witness :
    documentRecordId "alpha" "Spec" = "doc:[\"alpha\", \"Spec\"]" := by
  unfold documentRecordId
  decide

/-! ## 2. Coverage Partition & Conservation Proofs (`prospecta/source.py:coverage`) -/

private theorem classifyHostRow_live_or_orphaned (row : HostRow) (haveRev? : Option String) :
    match classifyHostRow row haveRev? with
    | .indexed | .missing | .stale => row.deleted = false
    | .orphaned => row.deleted = true ∧ haveRev?.isSome = true
    | .ignored => row.deleted = true ∧ haveRev? = none := by
  unfold classifyHostRow
  cases hdel : row.deleted
  · cases hrev : haveRev? with
    | none => simp
    | some val =>
      dsimp
      by_cases heq : (val == row.revision) = true <;> simp [heq]
  · cases hrev : haveRev? <;> simp

/-- **Coverage partition & conservation theorem**:
    For every `(kind, project)` bucket, `tallyCoverage` satisfies:
    1. `live = indexed + missing.length + stale.length` (every live record is in exactly one of `{indexed, missing, stale}`),
    2. `live + orphaned.length ≤ hostEntries.length + unmatchedDerived.length`
       (with equality whenever no deleted host row lacks a derived ref). -/
private def hostStep (c : CoverageSummary) (entry : HostRow × Option String) : CoverageSummary :=
  match classifyHostRow entry.1 entry.2 with
  | .orphaned => { c with orphaned := c.orphaned ++ [entry.1.recordId] }
  | .ignored => c
  | .missing => { c with live := c.live + 1, missing := c.missing ++ [entry.1.recordId] }
  | .stale => { c with live := c.live + 1, stale := c.stale ++ [entry.1.recordId] }
  | .indexed => { c with live := c.live + 1, indexed := c.indexed + 1 }

private def unmatchedStep (c : CoverageSummary) (entry : String × String × Option String) : CoverageSummary :=
  match classifyUnmatchedDerived entry.2.2 entry.2.1 with
  | .orphaned => { c with orphaned := c.orphaned ++ [entry.1] }
  | .indexed => { c with live := c.live + 1, indexed := c.indexed + 1 }
  | .stale => { c with live := c.live + 1, stale := c.stale ++ [entry.1] }
  | .missing | .ignored => c

private theorem hostStep_inv (acc : CoverageSummary) (entry : HostRow × Option String)
    (hacc : acc.live = acc.indexed + acc.missing.length + acc.stale.length) :
    (hostStep acc entry).live =
      (hostStep acc entry).indexed + (hostStep acc entry).missing.length + (hostStep acc entry).stale.length ∧
    (hostStep acc entry).live + (hostStep acc entry).orphaned.length ≤
      acc.live + acc.orphaned.length + 1 := by
  unfold hostStep
  cases classifyHostRow entry.1 entry.2 <;> simp [hacc] <;> omega

private theorem unmatchedStep_inv (acc : CoverageSummary) (entry : String × String × Option String)
    (hacc : acc.live = acc.indexed + acc.missing.length + acc.stale.length) :
    (unmatchedStep acc entry).live =
      (unmatchedStep acc entry).indexed + (unmatchedStep acc entry).missing.length + (unmatchedStep acc entry).stale.length ∧
    (unmatchedStep acc entry).live + (unmatchedStep acc entry).orphaned.length ≤
      acc.live + acc.orphaned.length + 1 := by
  unfold unmatchedStep
  cases classifyUnmatchedDerived entry.2.2 entry.2.1 <;> simp [hacc] <;> omega

private theorem foldl_hostStep_inv (entries : List (HostRow × Option String)) (acc : CoverageSummary)
    (hacc : acc.live = acc.indexed + acc.missing.length + acc.stale.length) :
    (entries.foldl hostStep acc).live =
      (entries.foldl hostStep acc).indexed +
      (entries.foldl hostStep acc).missing.length +
      (entries.foldl hostStep acc).stale.length ∧
    (entries.foldl hostStep acc).live + (entries.foldl hostStep acc).orphaned.length ≤
      acc.live + acc.orphaned.length + entries.length := by
  induction entries generalizing acc with
  | nil => simp [hacc]
  | cons hd tl ih =>
    simp only [List.foldl_cons, List.length_cons]
    have hstep := hostStep_inv acc hd hacc
    have hrec := ih (hostStep acc hd) hstep.1
    omega

private theorem foldl_unmatchedStep_inv (entries : List (String × String × Option String)) (acc : CoverageSummary)
    (hacc : acc.live = acc.indexed + acc.missing.length + acc.stale.length) :
    (entries.foldl unmatchedStep acc).live =
      (entries.foldl unmatchedStep acc).indexed +
      (entries.foldl unmatchedStep acc).missing.length +
      (entries.foldl unmatchedStep acc).stale.length ∧
    (entries.foldl unmatchedStep acc).live + (entries.foldl unmatchedStep acc).orphaned.length ≤
      acc.live + acc.orphaned.length + entries.length := by
  induction entries generalizing acc with
  | nil => simp [hacc]
  | cons hd tl ih =>
    simp only [List.foldl_cons, List.length_cons]
    have hstep := unmatchedStep_inv acc hd hacc
    have hrec := ih (unmatchedStep acc hd) hstep.1
    omega

theorem tallyCoverage_partition (kind : String) (project : Option String)
    (hostEntries : List (HostRow × Option String))
    (unmatchedDerived : List (String × String × Option String)) :
    let cov := tallyCoverage kind project hostEntries unmatchedDerived
    cov.live = cov.indexed + cov.missing.length + cov.stale.length ∧
    cov.live + cov.orphaned.length ≤ hostEntries.length + unmatchedDerived.length := by
  have h1 := foldl_hostStep_inv hostEntries { kind := kind, project := project } (by simp)
  have h2 := foldl_unmatchedStep_inv unmatchedDerived (hostEntries.foldl hostStep { kind := kind, project := project }) h1.1
  have heq : tallyCoverage kind project hostEntries unmatchedDerived =
      unmatchedDerived.foldl unmatchedStep (hostEntries.foldl hostStep { kind := kind, project := project }) := rfl
  rw [heq]
  have hinit_live : ({ kind := kind, project := project } : CoverageSummary).live = 0 := rfl
  have hinit_orph : ({ kind := kind, project := project } : CoverageSummary).orphaned.length = 0 := rfl
  rw [hinit_live, hinit_orph] at h1
  exact ⟨h2.1, Nat.le_trans h2.2 (by omega)⟩

/-- Non-vacuity witness for `tallyCoverage`: 1 indexed, 1 missing, 1 stale, 1 orphaned, 1 ignored. -/
theorem tallyCoverage_partition_witness :
    let host : List (HostRow × Option String) := [
      ({ kind := "note", recordId := "r1", revision := "v1" }, some "v1"),
      ({ kind := "note", recordId := "r2", revision := "v1" }, none),
      ({ kind := "note", recordId := "r3", revision := "v2" }, some "v1"),
      ({ kind := "note", recordId := "r4", revision := "v1", deleted := true }, some "v1"),
      ({ kind := "note", recordId := "r5", revision := "v1", deleted := true }, none)
    ]
    let cov := tallyCoverage "note" none host []
    cov.live = 3 ∧ cov.indexed = 1 ∧ cov.missing = ["r2"] ∧
    cov.stale = ["r3"] ∧ cov.orphaned = ["r4"] := by
  decide

/-! ## 3. Embed-Migration Batching, Backoff & Resumability Proofs (`prospecta/_embed_migrate.py`) -/

/-- `defaultTargetBank s` always differs from `s`. -/
theorem defaultTargetBank_ne (s : String) : defaultTargetBank s ≠ s := by
  unfold defaultTargetBank
  intro h
  have h1 : (s ++ "-v2").length = s.length + ("-v2" : String).length := String.length_append s "-v2"
  have h2 : s!"{s}-v2".length = s.length := congrArg String.length h
  have h3 : (s!"{s}-v2").length = (s ++ "-v2").length := rfl
  have h4 : ("-v2" : String).length = 3 := by decide
  omega

/-- `retrySchedule baseDelay retries` has length `retries`. -/
theorem retrySchedule_length (baseDelay : ExactRat) (retries : Nat) :
    (retrySchedule baseDelay retries).length = retries := by
  simp [retrySchedule]

/-- Each step of `backoffDelay` doubles the previous delay:
    `backoffDelay baseDelay (k + 1)` has numerator `2 * (backoffDelay baseDelay k).num`
    and equal denominator. -/
theorem backoffDelay_succ_doubles (baseDelay : ExactRat) (k : Nat) :
    (backoffDelay baseDelay (k + 1)).num = 2 * (backoffDelay baseDelay k).num ∧
    (backoffDelay baseDelay (k + 1)).den = (backoffDelay baseDelay k).den := by
  unfold backoffDelay ExactRat.mul ExactRat.ofNat
  constructor
  · change baseDelay.num * Int.ofNat (2 ^ (k + 1)) = 2 * (baseDelay.num * Int.ofNat (2 ^ k))
    have hm : Int.ofNat (2 ^ (k + 1)) = 2 * Int.ofNat (2 ^ k) := by
      have hp : 2 ^ (k + 1) = 2 * 2 ^ k := by rw [Nat.pow_succ, Nat.mul_comm]
      rw [hp]
      rfl
    rw [hm]
    exact Int.mul_left_comm baseDelay.num 2 (Int.ofNat (2 ^ k))
  · rfl

/-- When `baseDelay` is non-negative (`0 ≤ baseDelay.num`), `backoffDelay` is non-decreasing. -/
theorem backoffDelay_monotone {baseDelay : ExactRat} (hnn : 0 ≤ baseDelay.num) (k : Nat) :
    ExactRat.le (backoffDelay baseDelay k) (backoffDelay baseDelay (k + 1)) = true := by
  unfold ExactRat.le
  simp only [decide_eq_true_eq]
  have hdbl := backoffDelay_succ_doubles baseDelay k
  rw [hdbl.1, hdbl.2]
  have hpow : (0 : Int) ≤ Int.ofNat (2 ^ k) := Int.natCast_nonneg _
  have hcur : 0 ≤ (backoffDelay baseDelay k).num := by
    unfold backoffDelay ExactRat.mul ExactRat.ofNat
    exact Int.mul_nonneg hnn hpow
  have hden : (0 : Int) ≤ Int.ofNat (backoffDelay baseDelay k).den := Int.natCast_nonneg _
  have hprod : 0 ≤ (backoffDelay baseDelay k).num * Int.ofNat (backoffDelay baseDelay k).den :=
    Int.mul_nonneg hcur hden
  have hassoc : 2 * (backoffDelay baseDelay k).num * Int.ofNat (backoffDelay baseDelay k).den =
      2 * ((backoffDelay baseDelay k).num * Int.ofNat (backoffDelay baseDelay k).den) := by
    exact Int.mul_assoc 2 _ _
  omega

/-- `embedBatches` with `batchSize > 0` flattens back to the original list `xs`. -/
theorem embedBatches_flatten {α : Type} (batchSize : Nat) (hpos : 0 < batchSize) (xs : List α) :
    (embedBatches batchSize xs).flatten = xs := by
  fun_induction embedBatches batchSize xs with
  | case1 => omega
  | case2 => rfl
  | case3 _ x xt _ _ ih =>
    simp only [List.flatten_cons, ih, List.take_append_drop]

/-- Every batch produced by `embedBatches` is non-empty and has length `≤ batchSize`. -/
theorem embedBatches_bounds {α : Type} (batchSize : Nat) (xs : List α) :
    ∀ b ∈ embedBatches batchSize xs, 1 ≤ b.length ∧ b.length ≤ batchSize := by
  fun_induction embedBatches batchSize xs with
  | case1 => intro b hb; simp at hb
  | case2 => intro b hb; simp at hb
  | case3 _ x xt hpos _ ih =>
    intro b hb
    simp only [List.mem_cons] at hb
    rcases hb with rfl | hb'
    · simp only [List.length_take, List.length_cons]
      constructor
      · omega
      · exact Nat.min_le_left _ _
    · exact ih b hb'

/-- `pendingDocs` is idempotent on `migratedIds`: any doc whose `docId ∈ migratedIds` is excluded. -/
theorem pendingDocs_excludes_migrated (sourceDocs : List MigrationDoc) (migratedIds : List String)
    {d : MigrationDoc} (hd : d ∈ pendingDocs sourceDocs migratedIds) :
    d.docId ∉ migratedIds := by
  unfold pendingDocs at hd
  simp only [List.mem_filter, Bool.not_eq_true'] at hd
  intro hmem
  have hcont : migratedIds.contains d.docId = true := List.contains_iff_mem.mpr hmem
  rw [hcont] at hd
  cases hd.2

/-- `pendingDocs` preserves all source documents not in `migratedIds`. -/
theorem pendingDocs_keeps_unmigrated (sourceDocs : List MigrationDoc) (migratedIds : List String)
    {d : MigrationDoc} (hsrc : d ∈ sourceDocs) (hnot : d.docId ∉ migratedIds) :
    d ∈ pendingDocs sourceDocs migratedIds := by
  unfold pendingDocs
  simp only [List.mem_filter, Bool.not_eq_true']
  refine ⟨hsrc, ?_⟩
  cases h : migratedIds.contains d.docId
  · rfl
  · exfalso; exact hnot (List.contains_iff_mem.mp h)

/-- `budgetedDocs` respects the `maxDocs?` cap. -/
theorem budgetedDocs_length_le (pending : List MigrationDoc) (b : Nat) :
    (budgetedDocs pending (some b)).length ≤ b := by
  simp only [budgetedDocs, List.length_take]
  exact Nat.min_le_left _ _

/-- `planMigrationGroups` flattens back to `docs` (every pending document is scheduled once). -/
private theorem takeGroupAux_flatten (batchSize : Nat) (acc : List MigrationDoc) (texts : Nat)
    (xs : List MigrationDoc) :
    (takeGroupAux batchSize acc texts xs).1 ++ (takeGroupAux batchSize acc texts xs).2 = acc ++ xs := by
  induction xs generalizing acc texts with
  | nil => simp [takeGroupAux]
  | cons y ys ih =>
    unfold takeGroupAux
    dsimp
    split
    · simp [List.append_assoc]
    · rw [ih, List.append_assoc]
      simp

theorem planMigrationGroups_flatten (batchSize : Nat) (docs : List MigrationDoc) :
    (planMigrationGroups batchSize docs).flatten = docs := by
  fun_induction planMigrationGroups batchSize docs with
  | case1 => rfl
  | case2 d ds res _ ih =>
    simp only [List.flatten_cons, ih]
    simpa [res] using takeGroupAux_flatten batchSize [] 0 (d :: ds)

/-- Non-vacuity witnesses for `embedBatches`, `retrySchedule`, `pendingDocs`, `budgetedDocs`, and `planMigrationGroups`. -/
theorem embedBatches_witness : embedBatches 2 [1, 2, 3, 4, 5] = [[1, 2], [3, 4], [5]] := by
  unfold embedBatches; simp only [Nat.reduceEqDiff, ↓reduceDIte, List.take_succ_cons,
    List.take_zero, List.drop_succ_cons, List.drop_zero]
  unfold embedBatches; simp only [Nat.reduceEqDiff, ↓reduceDIte, List.take_succ_cons,
    List.take_zero, List.drop_succ_cons, List.drop_zero]
  unfold embedBatches; simp only [Nat.reduceEqDiff, ↓reduceDIte, List.take_succ_cons,
    List.drop_succ_cons, List.drop_nil, List.take_nil]
  unfold embedBatches; rfl

theorem retrySchedule_witness :
    retrySchedule (ExactRat.ofNat 1) 4 =
      [ExactRat.ofNat 1, ExactRat.ofNat 2, ExactRat.ofNat 4, ExactRat.ofNat 8] := by
  decide

theorem pendingDocs_and_plan_witness :
    let d1 : MigrationDoc := { docId := "d1", contentHash := "h1", chunkCount := 5 }
    let d2 : MigrationDoc := { docId := "d2", contentHash := "h2", chunkCount := 8 }
    let d3 : MigrationDoc := { docId := "d3", contentHash := "h3", chunkCount := 4 }
    pendingDocs [d1, d2, d3] ["d2"] = [d1, d3] ∧
    (budgetedDocs [d1, d2, d3] (some 2)).length = 2 ∧
    (planMigrationGroups 12 [d1, d2, d3]).map (List.map (·.docId)) = [["d1", "d2"], ["d3"]] := by
  refine ⟨by decide, by decide, ?_⟩
  have h5 : ¬(0 + 5 ≥ 12) := by decide
  have h13 : 0 + 5 + 8 ≥ 12 := by decide
  have h4 : ¬(0 + 4 ≥ 12) := by decide
  rw [planMigrationGroups.eq_def]
  simp only [takeGroupAux, h5, h13, ↓reduceIte, List.nil_append, List.cons_append]
  rw [planMigrationGroups.eq_def]
  simp only [takeGroupAux, h4, ↓reduceIte, List.nil_append]
  rw [planMigrationGroups.eq_def]
  rfl

end ProspectaSpec.SourceContract

end
