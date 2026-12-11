module

public import ProspectaSpec.Dream.Types
import ProspectaSpec.ProfilePolicy.Proofs

@[expose] public section

namespace ProspectaSpec.Dream

open ProspectaSpec.ProfilePolicy

/-! ## 1. `auto_retire` Gating & `livedExperience` Protection -/

/-- For ANY `livedExperience` bank and ANY `stored` `ProfileConfig` (even `autoRetire := some true`),
    `mkRetireProposal` produces `autoApplyAllowed = false` and
    `blockedReason? = some .livedExperienceProtected`. -/
theorem mkRetireProposal_livedExperience_blocked
    (bankId : String) (stored : ProfileConfig) (reason : RetireReason) (dryRun : Bool) :
    (mkRetireProposal bankId .livedExperience stored reason dryRun).autoApplyAllowed = false ∧
    (mkRetireProposal bankId .livedExperience stored reason dryRun).blockedReason? =
      some .livedExperienceProtected := by
  simp [mkRetireProposal, effective_livedExperience_autoRetire_false,
    retireBlockReason_livedExperience, DreamBlockReason.ofRetireBlockReason]

/-- Non-vacuity witness: `livedExperience` with `stored.autoRetire := some true` and `dryRun := false`
    still produces a blocked retire proposal with `autoApplyAllowed = false`. -/
theorem mkRetireProposal_livedExperience_witness :
    let p := mkRetireProposal "b1" .livedExperience { autoRetire := some true } .harmfulFeedback false
    p.autoApplyAllowed = false ∧ p.blockedReason? = some .livedExperienceProtected ∧ p.applied = false := by
  decide

/-- General `mkRetireProposal` gating: `autoApplyAllowed = true` iff
    `(effectiveProfileConfig profile stored).autoRetire = true`. -/
theorem mkRetireProposal_autoApplyAllowed_iff
    (bankId : String) (profile : BankProfile) (stored : ProfileConfig)
    (reason : RetireReason) (dryRun : Bool) :
    (mkRetireProposal bankId profile stored reason dryRun).autoApplyAllowed = true ↔
      (effectiveProfileConfig profile stored).autoRetire = true := by
  simp [mkRetireProposal]

/-- `mkRetireProposal` has `blockedReason? = none` iff
    `(effectiveProfileConfig profile stored).autoRetire = true`. -/
theorem mkRetireProposal_blockedReason_none_iff
    (bankId : String) (profile : BankProfile) (stored : ProfileConfig)
    (reason : RetireReason) (dryRun : Bool) :
    (mkRetireProposal bankId profile stored reason dryRun).blockedReason? = none ↔
      (effectiveProfileConfig profile stored).autoRetire = true := by
  unfold mkRetireProposal
  simp only [Option.map_eq_none_iff]
  exact retireBlockReason_none_iff profile stored

/-- Belt-and-suspenders guard in `applyProposal`: for ANY unapplied `DreamProposal` (`p.applied = false`)
    with `p.kind = .retire`, `applyProposal` NEVER sets `applied = true` on a `livedExperience` bank,
    regardless of `dryRun`, `stored`, or even a forged `p.autoApplyAllowed = true`. -/
theorem applyProposal_livedExperience_retire_never_applied
    (dryRun : Bool) (stored : ProfileConfig) (p : DreamProposal)
    (hk : p.kind = .retire) (hUnapplied : p.applied = false) :
    (applyProposal dryRun .livedExperience stored p).applied = false := by
  unfold applyProposal
  split
  · rfl
  · split
    · exact hUnapplied
    · simp [hk, effective_livedExperience_autoRetire_false]

/-- Non-vacuity witness: even with a forged `autoApplyAllowed := true` on a `livedExperience` retire
    proposal and `dryRun = false`, `applyProposal` blocks it and keeps `applied = false`. -/
theorem applyProposal_livedExperience_forged_witness :
    let forged : DreamProposal :=
      { kind := .retire
        bankId := "b1"
        dryRun := false
        applied := false
        autoApplyAllowed := true
        retireReason? := some .harmfulFeedback }
    let out := applyProposal false .livedExperience { autoRetire := some true } forged
    out.applied = false ∧ out.autoApplyAllowed = false ∧
      out.blockedReason? = some .livedExperienceProtected := by
  decide

/-- Generalized `applyProposal` auto-retire gating: for any bank where
    `(effectiveProfileConfig profile stored).autoRetire = false`, an unapplied `retire` proposal
    is never applied by `applyProposal`. -/
theorem applyProposal_autoRetire_false_never_applied
    (dryRun : Bool) (profile : BankProfile) (stored : ProfileConfig) (p : DreamProposal)
    (hk : p.kind = .retire) (hUnapplied : p.applied = false)
    (hNoRetire : (effectiveProfileConfig profile stored).autoRetire = false) :
    (applyProposal dryRun profile stored p).applied = false := by
  unfold applyProposal
  split
  · rfl
  · split
    · exact hUnapplied
    · simp [hk, hNoRetire]

/-- `retireReason?` NEVER emits `.retentionExpired` for `livedExperience` banks, even when
    `retentionDays?` is positive and `age ≥ r`. -/
theorem retireReason_livedExperience_no_retentionExpired
    (retentionDays? : Option Int) (asOf : Int) (n : NoteView) :
    retireReason? .livedExperience retentionDays? asOf n ≠ some .retentionExpired := by
  unfold retireReason?
  split
  · intro h; cases h
  · split
    · intro h; cases h
    · simp

/-- Non-vacuity witness for `applyProposal_autoRetire_false_never_applied` on a `staging` bank
    with `autoRetire := some false`. -/
theorem applyProposal_autoRetire_false_staging_witness :
    let p : DreamProposal :=
      { kind := .retire
        bankId := "b-stage"
        dryRun := false
        applied := false
        autoApplyAllowed := true
        retireReason? := some .harmfulFeedback }
    let out := applyProposal false .staging { autoRetire := some false } p
    out.applied = false ∧ out.autoApplyAllowed = false ∧
      out.blockedReason? = some .autoRetireDisabled := by
  decide

/-- Non-vacuity witness: an old unverified, unharmful, unrecalled note in a `livedExperience` bank
    with `retentionDays := some 1` and `age = 100` produces `retireReason? = none`. -/
theorem retireReason_livedExperience_no_retentionExpired_witness :
    retireReason? .livedExperience (some 1) 100
      { documentId := "d1", createdOnDays? := some 0 } = none := by
  decide

/-! ## 2. `dry_run` Safety -/

/-- Constructing proposals (`mkMergeProposal`, `mkRetireProposal`, `mkPromoteProposal`)
    always initializes `applied = false`, regardless of `dryRun`. -/
theorem mkMergeProposal_unapplied (bankId : String) (dryRun : Bool) :
    (mkMergeProposal bankId dryRun).applied = false := rfl

theorem mkRetireProposal_unapplied
    (bankId : String) (profile : BankProfile) (stored : ProfileConfig)
    (reason : RetireReason) (dryRun : Bool) :
    (mkRetireProposal bankId profile stored reason dryRun).applied = false := rfl

theorem mkPromoteProposal_unapplied
    (bankId : String) (targetBankId? : Option String) (reason : PromoteReason) (dryRun : Bool) :
    (mkPromoteProposal bankId targetBankId? reason dryRun).applied = false := rfl

/-- Every proposal emitted by `planNoteProposals` has `applied = false`. -/
theorem planNoteProposals_all_unapplied
    (bankId : String) (profile : BankProfile) (stored : ProfileConfig)
    (targetBankId? : Option String) (dryRun : Bool) (promoteUsedMin : Nat)
    (asOf : Int) (notes : List NoteView)
    (p : DreamProposal)
    (hp : p ∈ planNoteProposals bankId profile stored targetBankId? dryRun promoteUsedMin asOf notes) :
    p.applied = false := by
  unfold planNoteProposals at hp
  rw [List.mem_filterMap] at hp
  rcases hp with ⟨n, _, hEq⟩
  split at hEq
  · cases hEq; rfl
  · split at hEq
    · cases hEq; rfl
    · cases hEq

/-- `applyProposal true ...` ALWAYS returns `applied = false` and `dryRun = true`. -/
theorem applyProposal_dryRun_safe
    (profile : BankProfile) (stored : ProfileConfig) (p : DreamProposal) :
    (applyProposal true profile stored p).applied = false ∧
    (applyProposal true profile stored p).dryRun = true := by
  simp [applyProposal]

/-- When `dryRun = true`, `applyProposals` leaves the proposal list untouched, so if all
    planned proposals start with `applied = false`, `appliedCount` is `0`. -/
theorem applyProposals_dryRun_eq_self
    (profile : BankProfile) (stored : ProfileConfig) (proposals : List DreamProposal) :
    applyProposals true profile stored proposals = proposals := rfl

theorem applyProposals_dryRun_zero_applied
    (profile : BankProfile) (stored : ProfileConfig) (proposals : List DreamProposal)
    (hAll : ∀ p ∈ proposals, p.applied = false) :
    appliedCount (applyProposals true profile stored proposals) = 0 := by
  unfold appliedCount applyProposals
  simp only [↓reduceIte]
  rw [List.length_eq_zero_iff, List.filter_eq_nil_iff]
  intro p hp
  simp [hAll p hp]

/-- End-to-end `dry_run` safety: planning with `planNoteProposals` and applying with `dryRun = true`
    yields `appliedCount = 0`. -/
theorem plan_then_apply_dryRun_zero
    (bankId : String) (profile : BankProfile) (stored : ProfileConfig)
    (targetBankId? : Option String) (promoteUsedMin : Nat)
    (asOf : Int) (notes : List NoteView) :
    appliedCount
      (applyProposals true profile stored
        (planNoteProposals bankId profile stored targetBankId? true promoteUsedMin asOf notes)) = 0 := by
  apply applyProposals_dryRun_zero_applied
  intro p hp
  exact planNoteProposals_all_unapplied bankId profile stored targetBankId? true promoteUsedMin asOf notes p hp

/-- Non-vacuity witness: a `taskDomain` bank with a harmful note plans a `retire` proposal,
    and `applyProposals true ...` keeps `appliedCount = 0`, whereas `applyProposals false ...` applies it. -/
theorem plan_then_apply_dryRun_witness :
    let notes : List NoteView := [{ documentId := "d1", harmful := 1 }]
    let planned := planNoteProposals "b1" .taskDomain {} none true 1 10 notes
    planned.length = 1 ∧
      appliedCount (applyProposals true .taskDomain {} planned) = 0 ∧
      appliedCount (applyProposals false .taskDomain {} planned) = 1 := by
  decide

/-! ## 3. Trailing Window Proofs (`inTrailingWindow` / `filterByWindow`) -/

/-- When `windowDays? = none`, `filterByWindow` is the identity on `notes`. -/
theorem filterByWindow_none (asOf : Int) (notes : List NoteView) :
    filterByWindow none asOf notes = notes := rfl

/-- Characterization of `inTrailingWindow (some w) asOf n = true`:
    the note must have a date `d` with `0 ≤ asOf - d` and `asOf - d ≤ w`. -/
theorem inTrailingWindow_some_iff (w asOf : Int) (n : NoteView) :
    inTrailingWindow (some w) asOf n = true ↔
      ∃ d : Int, n.createdOnDays? = some d ∧ 0 ≤ asOf - d ∧ asOf - d ≤ w := by
  unfold inTrailingWindow noteAgeDays
  cases hd : n.createdOnDays? with
  | none =>
    simp
  | some d =>
    simp

/-- Undated notes (`createdOnDays? = none`) are ALWAYS excluded by any `some w` trailing window. -/
theorem inTrailingWindow_undated_false (w asOf : Int) (n : NoteView) (hNone : n.createdOnDays? = none) :
    inTrailingWindow (some w) asOf n = false := by
  simp [inTrailingWindow, noteAgeDays, hNone]

/-- Future-dated notes (`asOf < d`, i.e., `asOf - d < 0`) are excluded by any `some w` trailing window. -/
theorem inTrailingWindow_future_false
    (w asOf d : Int) (n : NoteView) (hd : n.createdOnDays? = some d) (hFuture : asOf < d) :
    inTrailingWindow (some w) asOf n = false := by
  simp only [inTrailingWindow, noteAgeDays, hd, Option.map_some, decide_eq_false_iff_not, not_and]
  intro hNonNeg
  omega

/-- Stale notes (`asOf - d > w`) are excluded by `inTrailingWindow (some w) asOf`. -/
theorem inTrailingWindow_stale_false
    (w asOf d : Int) (n : NoteView) (hd : n.createdOnDays? = some d) (hStale : w < asOf - d) :
    inTrailingWindow (some w) asOf n = false := by
  simp only [inTrailingWindow, noteAgeDays, hd, Option.map_some, decide_eq_false_iff_not, not_and]
  intro _
  omega

/-- Monotonicity of `inTrailingWindow`: widening `w₁ ≤ w₂` preserves window membership. -/
theorem inTrailingWindow_mono
    {w₁ w₂ asOf : Int} (hle : w₁ ≤ w₂) (n : NoteView)
    (h1 : inTrailingWindow (some w₁) asOf n = true) :
    inTrailingWindow (some w₂) asOf n = true := by
  rw [inTrailingWindow_some_iff] at h1 ⊢
  rcases h1 with ⟨d, hd, h0, hw1⟩
  exact ⟨d, hd, h0, Int.le_trans hw1 hle⟩

/-- Subset preservation: every note in `filterByWindow windowDays? asOf notes` came from `notes`
    and satisfies `inTrailingWindow windowDays? asOf`. -/
theorem filterByWindow_mem_iff (windowDays? : Option Int) (asOf : Int) (notes : List NoteView) (n : NoteView) :
    n ∈ filterByWindow windowDays? asOf notes ↔
      n ∈ notes ∧ inTrailingWindow windowDays? asOf n = true := by
  cases windowDays? with
  | none =>
    simp [filterByWindow, inTrailingWindow]
  | some w =>
    simp [filterByWindow, List.mem_filter]

/-- `filterByWindow` never increases the number of notes. -/
theorem filterByWindow_length_le (windowDays? : Option Int) (asOf : Int) (notes : List NoteView) :
    (filterByWindow windowDays? asOf notes).length ≤ notes.length := by
  cases windowDays? with
  | none =>
    simp [filterByWindow]
  | some w =>
    simpa [filterByWindow] using List.length_filter_le (inTrailingWindow (some w) asOf) notes

/-- Idempotence of `filterByWindow`: filtering twice with the same `(windowDays?, asOf)`
    yields the same list. -/
theorem filterByWindow_idempotent (windowDays? : Option Int) (asOf : Int) (notes : List NoteView) :
    filterByWindow windowDays? asOf (filterByWindow windowDays? asOf notes) =
      filterByWindow windowDays? asOf notes := by
  cases windowDays? with
  | none => rfl
  | some w =>
    simp only [filterByWindow]
    rw [List.filter_eq_self]
    intro n hn
    rw [List.mem_filter] at hn
    exact hn.2

/-- Non-vacuity witness for trailing window filtering (`inTrailingWindow_undated_false`,
    `inTrailingWindow_future_false`, `inTrailingWindow_stale_false`, `inTrailingWindow_mono`):
    with `asOf = 100` and `window = 7`, notes at day 93 and 100 are kept,
    while day 92 (stale), day 101 (future), and undated (`none`) are excluded;
    widening `window` to `14` preserves `nInOld` and admits `nStale`. -/
theorem filterByWindow_witness :
    let nInOld : NoteView := { documentId := "d93", createdOnDays? := some 93 }
    let nInToday : NoteView := { documentId := "d100", createdOnDays? := some 100 }
    let nStale : NoteView := { documentId := "d92", createdOnDays? := some 92 }
    let nFuture : NoteView := { documentId := "d101", createdOnDays? := some 101 }
    let nUndated : NoteView := { documentId := "dNone", createdOnDays? := none }
    filterByWindow (some 7) 100 [nInOld, nInToday, nStale, nFuture, nUndated] = [nInOld, nInToday] ∧
      inTrailingWindow (some 14) 100 nInOld = true ∧
      inTrailingWindow (some 14) 100 nStale = true := by
  decide

/-- Non-positive `window` values in `ProfileConfig` are ignored by `effectiveWindow`,
    causing `planNoteProposals` to scan all notes (matching `_positive_int_policy`). -/
theorem effectiveWindow_nonpos_none (profile : BankProfile) (w : Int) (hw : w ≤ 0) :
    effectiveWindow (effectiveProfileConfig profile { window := some w }) = none := by
  have hnot : ¬ (0 < w) := Int.not_lt.mpr hw
  cases profile <;> simp [effectiveWindow, effectiveProfileConfig, positiveIntPolicy, hnot]

/-- Non-vacuity witness: `window := some 0` resolves to `effectiveWindow = none`. -/
theorem effectiveWindow_nonpos_none_witness :
    effectiveWindow (effectiveProfileConfig .taskDomain { window := some 0 }) = none := rfl

end ProspectaSpec.Dream

end
