module

public import ProspectaSpec.Stages.Types

@[expose] public section

namespace ProspectaSpec.Stages

open ProspectaSpec
open ProspectaSpec.Cited

/-! ## 1. `validateRecallConfig` Schema & Range Invariants -/

/-- The empty `RecallConfig` (`{}`) is always valid. -/
theorem validateRecallConfig_empty_ok :
    validateRecallConfig {} = .ok {} := rfl

private theorem checkOptUnitInterval_ok {field : String} {v : Option ExactRat}
    (h : checkOptUnitInterval field v = .ok ()) {r : ExactRat} (hr : v = some r) :
    inUnitInterval r = true := by
  simp only [checkOptUnitInterval, hr] at h
  split at h
  · assumption
  · cases h

private theorem bind_unit_ok {α : Type} {x : Except RecallConfigError Unit}
    {f : Unit → Except RecallConfigError α} {out : α}
    (h : (x >>= f) = .ok out) :
    x = .ok () ∧ f () = .ok out := by
  cases x with
  | error e => cases h
  | ok u =>
    cases u
    exact ⟨rfl, h⟩

/-- Helper: extract key validation facts from `validateRecallConfig cfg = .ok out`. -/
private theorem validateRecallConfig_parts_ok {cfg out : RecallConfig}
    (h : validateRecallConfig cfg = .ok out) :
    out = cfg ∧
    checkOptDepth cfg.depth = .ok () ∧
    checkRerankStage cfg.rerank = .ok () ∧
    checkOptUnitInterval "min_rel_score" cfg.rerank.minRelScore = .ok () ∧
    checkOptUnitInterval "min_score" cfg.rerank.minScore = .ok () := by
  unfold validateRecallConfig at h
  rcases bind_unit_ok h with ⟨hdepth, h1⟩
  rcases bind_unit_ok h1 with ⟨_, h2⟩
  rcases bind_unit_ok h2 with ⟨_, h3⟩
  rcases bind_unit_ok h3 with ⟨_, h4⟩
  rcases bind_unit_ok h4 with ⟨_, h5⟩
  rcases bind_unit_ok h5 with ⟨_, h6⟩
  rcases bind_unit_ok h6 with ⟨_, h7⟩
  rcases bind_unit_ok h7 with ⟨_, h8⟩
  rcases bind_unit_ok h8 with ⟨_, h9⟩
  rcases bind_unit_ok h9 with ⟨_, h10⟩
  rcases bind_unit_ok h10 with ⟨_, h11⟩
  rcases bind_unit_ok h11 with ⟨_, h12⟩
  rcases bind_unit_ok h12 with ⟨_, h13⟩
  rcases bind_unit_ok h13 with ⟨_, h14⟩
  rcases bind_unit_ok h14 with ⟨_, h15⟩
  rcases bind_unit_ok h15 with ⟨hstage, h16⟩
  rcases bind_unit_ok h16 with ⟨hrel, h17⟩
  rcases bind_unit_ok h17 with ⟨hmin, hret⟩
  cases hret
  exact ⟨rfl, hdepth, hstage, hrel, hmin⟩

/-- When `validateRecallConfig cfg = .ok out`, `out = cfg` (pure check, no mutation). -/
theorem validateRecallConfig_ok_eq_self {cfg out : RecallConfig}
    (h : validateRecallConfig cfg = .ok out) : out = cfg :=
  (validateRecallConfig_parts_ok h).1

/-- `validateRecallConfig` rejects `rerank.enabled = true` when `rerank.stage = none`. -/
theorem validateRecallConfig_enabled_requires_stage
    {cfg out : RecallConfig}
    (h : validateRecallConfig cfg = .ok out)
    (hen : cfg.rerank.enabled = true) :
    ∃ st, cfg.rerank.stage = some st ∧ supportedStages.contains st = true := by
  have hstage := (validateRecallConfig_parts_ok h).2.2.1
  unfold checkRerankStage at hstage
  cases hst : cfg.rerank.stage with
  | none =>
    simp [hst, hen] at hstage
  | some st =>
    refine ⟨st, rfl, ?_⟩
    simp only [hst] at hstage
    split at hstage
    · assumption
    · cases hstage

/-- Non-vacuity witness: `{ rerank := { enabled := true, stage := none } }` is rejected. -/
theorem validateRecallConfig_missing_stage_witness :
    validateRecallConfig { rerank := { enabled := true, stage := none } } =
      .error .missingStageWhenEnabled := rfl

/-- Non-vacuity witness: valid `RecallConfig` with `depth`, `stage`, `minScore`, and `minRelScore` set. -/
theorem validateRecallConfig_valid_witness :
    let cfg : RecallConfig := {
      depth := some "deep"
      rerank := {
        enabled := true
        stage := some "cross_encoder"
        minScore := some { num := 15, den := 100, den_pos := by decide }
        minRelScore := some { num := 5, den := 10, den_pos := by decide }
      }
    }
    validateRecallConfig cfg = .ok cfg := rfl

/-- Any valid `RecallConfig` with `rerank.stage = some st` has `st ∈ supportedStages`. -/
theorem validateRecallConfig_ok_stage_supported {cfg out : RecallConfig} {st : String}
    (h : validateRecallConfig cfg = .ok out) (hst : cfg.rerank.stage = some st) :
    st ∈ supportedStages := by
  have hstage := (validateRecallConfig_parts_ok h).2.2.1
  unfold checkRerankStage at hstage
  simp only [hst] at hstage
  split at hstage
  · rename_i hcont
    exact List.contains_iff_mem.mp hcont
  · cases hstage

/-- Non-vacuity witness: unsupported `rerank.stage = some "sonnet"` is rejected. -/
theorem validateRecallConfig_invalid_stage_witness :
    validateRecallConfig { rerank := { enabled := true, stage := some "sonnet" } } =
      .error (.invalidStage "sonnet") := rfl

/-- Any valid `RecallConfig` with `depth = some d` has `(RecallDepth.ofString? d).isSome = true`. -/
theorem validateRecallConfig_ok_depth_valid {cfg out : RecallConfig} {d : String}
    (h : validateRecallConfig cfg = .ok out) (hd : cfg.depth = some d) :
    (RecallDepth.ofString? d).isSome = true := by
  have hdepth := (validateRecallConfig_parts_ok h).2.1
  simp only [checkOptDepth, hd] at hdepth
  split at hdepth
  · assumption
  · cases hdepth

/-- Non-vacuity witness: invalid `depth = some "shallow"` is rejected. -/
theorem validateRecallConfig_invalid_depth_witness :
    validateRecallConfig { depth := some "shallow" } = .error (.invalidDepth "shallow") := rfl

/-- Any valid `RecallConfig` has `minScore ∈ [0, 1]` whenever `minScore = some r`. -/
theorem validateRecallConfig_ok_minScore_unit {cfg out : RecallConfig} {r : ExactRat}
    (h : validateRecallConfig cfg = .ok out) (hr : cfg.rerank.minScore = some r) :
    inUnitInterval r = true :=
  checkOptUnitInterval_ok (validateRecallConfig_parts_ok h).2.2.2.2 hr

/-- Any valid `RecallConfig` has `minRelScore ∈ [0, 1]` whenever `minRelScore = some r`. -/
theorem validateRecallConfig_ok_minRelScore_unit {cfg out : RecallConfig} {r : ExactRat}
    (h : validateRecallConfig cfg = .ok out) (hr : cfg.rerank.minRelScore = some r) :
    inUnitInterval r = true :=
  checkOptUnitInterval_ok (validateRecallConfig_parts_ok h).2.2.2.1 hr

/-- Non-vacuity witness: `min_score = 2` is rejected. -/
theorem validateRecallConfig_invalid_minScore_witness :
    validateRecallConfig { rerank := { minScore := some (ExactRat.ofNat 2) } } =
      .error (.invalidUnitInterval "min_score") := rfl

/-! ## 2. Near-Copy Deduplication Partition Invariants (`deduplicateNearCopies`) -/

private theorem dedupStep_partition_aux (texts : List String) (threshold : ExactRat)
    (rest : List Nat) (surv : List Nat) (coll : List (Nat × Nat)) (seen : List Nat)
    (hnodup_seen : seen.Nodup)
    (hnodup_rest : rest.Nodup)
    (hdisj_sr : ∀ x ∈ seen, x ∉ rest)
    (hpart : ∀ x, x ∈ seen ↔ x ∈ surv ∨ x ∈ coll.map Prod.fst)
    (hdisj : ∀ x, x ∈ surv → x ∉ coll.map Prod.fst)
    (hclosed : ∀ p ∈ coll, p.2 ∈ surv)
    (hsum : surv.length + coll.length = seen.length) :
    let (surv', coll') := rest.foldl (dedupStep texts threshold) (surv, coll)
    (∀ x, x ∈ seen ++ rest ↔ x ∈ surv' ∨ x ∈ coll'.map Prod.fst) ∧
    (∀ x, x ∈ surv' → x ∉ coll'.map Prod.fst) ∧
    (∀ p ∈ coll', p.2 ∈ surv') ∧
    surv'.length + coll'.length = (seen ++ rest).length := by
  induction rest generalizing surv coll seen with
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
    unfold dedupStep
    dsimp
    split
    · apply ih (surv ++ [i]) coll (seen ++ [i]) hnodup_seen' hnodup_is hdisj_sr'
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
      · simp only [List.length_append, List.length_singleton]
        omega
    · split
      · rename_i twin hfind
        have htwin_surv : twin ∈ surv := List.mem_of_find?_eq_some hfind
        apply ih surv (coll ++ [(i, twin)]) (seen ++ [i]) hnodup_seen' hnodup_is hdisj_sr'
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
        · simp only [List.length_append, List.length_singleton]
          omega
      · apply ih (surv ++ [i]) coll (seen ++ [i]) hnodup_seen' hnodup_is hdisj_sr'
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
        · simp only [List.length_append, List.length_singleton]
          omega

/-- **Partition theorem for `deduplicateNearCopies`**:
    When `order` has no duplicates (`order.Nodup`), `(survivors, collapsed) = deduplicateNearCopies texts order threshold`
    satisfies:
    1. Cover: every `x ∈ order` is either in `survivors` or in `collapsed.map Prod.fst`.
    2. Disjointness: no index is both a survivor and collapsed.
    3. Closure: every collapsed item points to an index in `survivors`.
    4. Exact cardinality conservation: `survivors.length + collapsed.length = order.length`. -/
theorem deduplicateNearCopies_partition (texts : List String) (order : List Nat)
    (threshold : ExactRat) (hnodup : order.Nodup) :
    let (surv, coll) := deduplicateNearCopies texts order threshold
    (∀ x, x ∈ order ↔ x ∈ surv ∨ x ∈ coll.map Prod.fst) ∧
    (∀ x, x ∈ surv → x ∉ coll.map Prod.fst) ∧
    (∀ p ∈ coll, p.2 ∈ surv) ∧
    surv.length + coll.length = order.length := by
  unfold deduplicateNearCopies
  simpa using dedupStep_partition_aux texts threshold order [] [] []
    List.nodup_nil hnodup (fun _ h => by contradiction)
    (fun x => by simp) (fun _ h => by contradiction) (fun _ h => by contradiction) rfl

/-- Non-vacuity witness for `deduplicateNearCopies`:
    identical non-empty texts collapse the second into the first, conserving `1 + 1 = 2`. -/
theorem deduplicateNearCopies_partition_witness :
    let (surv, coll) := deduplicateNearCopies ["alpha beta gamma", "alpha beta gamma"] [0, 1] defaultNearCopyJaccard
    surv = [0] ∧ coll = [(1, 0)] ∧ surv.length + coll.length = 2 := by
  decide

/-- Empty-token texts (`""`, punctuation-only) are never collapsed into anything (`deduplicate_near_copies` rule:
    `if not toks: survivors.append(i)`). -/
theorem dedupStep_empty_tokens_survives (texts : List String) (threshold : ExactRat)
    (surv : List Nat) (coll : List (Nat × Nat)) (i : Nat)
    (hempty : wordSet (getTextAt texts i) = []) :
    dedupStep texts threshold (surv, coll) i = (surv ++ [i], coll) := by
  unfold dedupStep
  simp [hempty]

/-- Non-vacuity witness: two empty-word texts both survive without collapsing. -/
theorem dedupStep_empty_tokens_witness :
    deduplicateNearCopies ["...", "---"] [0, 1] defaultNearCopyJaccard = ([0, 1], []) := by
  decide

/-! ## 3. Stage 2 Rerank Cuts (`rerankCut`) -/

private theorem dedup_count (texts : List String) (threshold : ExactRat) (order : List Nat)
    (s : List Nat × List (Nat × Nat)) :
    let out := order.foldl (dedupStep texts threshold) s
    out.1.length + out.2.length = s.1.length + s.2.length + order.length := by
  induction order generalizing s with
  | nil => simp
  | cons i rest ih =>
    rw [List.foldl_cons]
    dsimp only
    rw [ih]
    obtain ⟨survivors, collapsed⟩ := s
    simp only [dedupStep]
    split <;> try split
    all_goals simp <;> omega

/-- `tests/test_prospecta_spec_differential.py` at 4fee9aa:620–655 counted
    `n_below_min_score`, collapsed pairs, `n_over_top_n` and returned indices.
    Account for every score occurrence, even with repeated indices. This proves
    cardinality, not correct provider indices or the identity of the survivors. -/
theorem rerankCut_accounts_for_scores (items : List StageItem) (scores : List (Nat × ExactRat))
    (minScore : ExactRat) (topN : Nat) (dedup : Bool) (jaccard : ExactRat) :
    let out := rerankCut items scores minScore topN dedup jaccard
    out.nBelowMinScore + out.collapsed.length + out.nOverTopN + out.order.length = scores.length := by
  let ranked := SortText.sortBy scoredIdxLt scores
  let kept := ranked.filter (fun p => ExactRat.le minScore p.2)
  let ids := kept.map Prod.fst
  let pair := if dedup then deduplicateNearCopies (items.map StageItem.evidence) ids jaccard else (ids, [])
  have count : pair.1.length + pair.2.length = kept.length := by
    dsimp only [pair]
    split
    · simpa [deduplicateNearCopies, ids] using dedup_count (items.map StageItem.evidence) jaccard ids ([], [])
    · simp [ids]
  have sorted : ranked.length = scores.length := SortText.sortBy_length _ _
  have filtered : kept.length ≤ ranked.length := List.length_filter_le _ _
  change ranked.length - kept.length + pair.2.length +
    (pair.1.length - (pair.1.take topN).length) + (pair.1.take topN).length = scores.length
  rw [List.length_take]
  omega

/-- `(rerankCut items scores minScore topN dedup jaccard).order` has length at most `topN`. -/
theorem rerankCut_order_length_le_topN (items : List StageItem) (scores : List (Nat × ExactRat))
    (minScore : ExactRat) (topN : Nat) (dedup : Bool) (jaccard : ExactRat) :
    (rerankCut items scores minScore topN dedup jaccard).order.length ≤ topN := by
  unfold rerankCut
  dsimp
  exact List.length_take_le topN _

/-- `nOverTopN` is zero whenever the post-dedup list has length `≤ topN`. -/
theorem rerankCut_nOverTopN_eq_zero_of_le (items : List StageItem) (scores : List (Nat × ExactRat))
    (minScore : ExactRat) (topN : Nat) (dedup : Bool) (jaccard : ExactRat)
    (hle : (if dedup then
        (deduplicateNearCopies (items.map StageItem.evidence)
          (((SortText.sortBy scoredIdxLt scores).filter (fun p => ExactRat.le minScore p.2)).map Prod.fst)
          jaccard).1
      else
        (((SortText.sortBy scoredIdxLt scores).filter (fun p => ExactRat.le minScore p.2)).map Prod.fst)).length ≤ topN) :
    (rerankCut items scores minScore topN dedup jaccard).nOverTopN = 0 := by
  unfold rerankCut
  dsimp
  cases dedup <;> simp only [↓reduceIte, Bool.false_eq_true, List.length_take] at hle ⊢ <;>
    exact Nat.sub_eq_zero_of_le (Nat.le_min.mpr ⟨hle, Nat.le_refl _⟩)

/-- Non-vacuity witness for `rerankCut`:
    score below `minScore` (0.15) is cut, near-copy collapses, and `top_n = 1` truncates. -/
theorem rerankCut_witness :
    let items : List StageItem := [
      { documentId := "d0", evidence := "cat sat on the warm mat" },
      { documentId := "d1", evidence := "cat sat on the warm mat" },
      { documentId := "d2", evidence := "dog barked at the moon" }
    ]
    let scores : List (Nat × ExactRat) := [
      (0, { num := 9, den := 10, den_pos := by decide }),
      (1, { num := 8, den := 10, den_pos := by decide }),
      (2, { num := 5, den := 100, den_pos := by decide })
    ]
    let out := rerankCut items scores defaultRerankMinScore 1 true defaultNearCopyJaccard
    out.order = [0] ∧ out.nBelowMinScore = 1 ∧ out.collapsed = [(1, 0)] ∧ out.nOverTopN = 0 := by
  decide

/-! ## 4. Date-Only Skip & Reranker Fallback Safety (`isDateOnly`, `runReranker`) -/

/-- Empty candidate list is never `isDateOnly`. -/
theorem isDateOnly_nil : isDateOnly [] = false := rfl

/-- If every item has only `date = true` (`exact = false, lexical = false, semantic = false`)
    and `items ≠ []`, then `isDateOnly items = true`. -/
theorem isDateOnly_of_all_date_only {items : List StageItem} (hne : items ≠ [])
    (hall : ∀ it ∈ items, it.flags = { exact := false, lexical := false, semantic := false, date := true }) :
    isDateOnly items = true := by
  unfold isDateOnly
  have hne_b : (!items.isEmpty) = true := by
    cases items with
    | nil => exact absurd rfl hne
    | cons _ _ => rfl
  have hall_b : items.all (fun it =>
      matchKind it.flags.exact it.flags.lexical it.flags.semantic it.flags.date == some .date) = true := by
    rw [List.all_eq_true]
    intro it hit
    rw [hall it hit]
    rfl
  simp [hne_b, hall_b]

/-- If any item in `items` has `exact = true`, `lexical = true`, or `semantic = true`,
    `isDateOnly items = false` (non-date signal prevents date-only skip). -/
theorem isDateOnly_false_of_non_date_signal {items : List StageItem} {it : StageItem}
    (hmem : it ∈ items)
    (hsig : it.flags.exact = true ∨ it.flags.lexical = true ∨ it.flags.semantic = true) :
    isDateOnly items = false := by
  unfold isDateOnly
  rw [Bool.and_eq_false_iff]
  right
  rw [Bool.eq_false_iff]
  intro hall
  rw [List.all_eq_true] at hall
  have hit := hall it hmem
  rcases hsig with he | hl | hs
  · cases hsem : it.flags.semantic <;> simp [matchKind, he, hsem] at hit <;> cases hit
  · cases he : it.flags.exact <;> cases hsem : it.flags.semantic <;>
      simp [matchKind, he, hl, hsem] at hit <;> cases hit
  · cases he : it.flags.exact <;> cases hl : it.flags.lexical <;>
      simp [matchKind, he, hl, hs] at hit <;> cases hit

/-- **Date-only skip theorem**:
    When `isDateOnly items = true`, `runReranker` NEVER calls/applies the reranker,
    preserves `items` verbatim (`ordered = items`), sets `skipped = true`, `applied = false`,
    and records `fallbackReason = some dateOnlyReason` — regardless of `callResult`. -/
theorem runReranker_dateOnly_skips (items : List StageItem) (callResult : RerankCallResult)
    (hdate : isDateOnly items = true) :
    let res := runReranker items callResult
    res.ordered = items ∧
    res.applied = false ∧
    res.skipped = true ∧
    res.fallbackReason = some dateOnlyReason := by
  unfold runReranker
  simp [hdate]

/-- **Fallback safety theorem**:
    When `callResult = .failed err` (provider error, timeout, malformed reply),
    `runReranker` NEVER fails and ALWAYS preserves `items` verbatim (`ordered = items`),
    with `applied = false` and `fallbackReason ≠ none`. -/
theorem runReranker_failed_keeps_fused_order (items : List StageItem) (err : String) :
    let res := runReranker items (.failed err)
    res.ordered = items ∧
    res.applied = false ∧
    res.fallbackReason =
      some (if isDateOnly items then dateOnlyReason else "fused order stands: " ++ err) := by
  unfold runReranker
  cases hdate : isDateOnly items <;> simp

/-- Non-vacuity witness: date-only listing skips even when `callResult` is `.failed`. -/
theorem runReranker_dateOnly_skips_witness :
    let items : List StageItem := [
      { documentId := "d1", flags := { date := true } },
      { documentId := "d2", flags := { date := true } }
    ]
    let res := runReranker items (.failed "TimeoutError: timed out")
    isDateOnly items = true ∧ res.ordered = items ∧ res.skipped = true ∧
    res.fallbackReason = some dateOnlyReason := by
  decide

/-- Non-vacuity witness: non-date listing on `.failed` keeps fused order with `"fused order stands: ..."`. -/
theorem runReranker_failed_keeps_fused_order_witness :
    let items : List StageItem := [
      { documentId := "d1", flags := { lexical := true } },
      { documentId := "d2", flags := { semantic := true } }
    ]
    let res := runReranker items (.failed "TimeoutError: timed out")
    isDateOnly items = false ∧ res.ordered = items ∧ res.skipped = false ∧
    res.fallbackReason = some "fused order stands: TimeoutError: timed out" := by
  decide

end ProspectaSpec.Stages

end
