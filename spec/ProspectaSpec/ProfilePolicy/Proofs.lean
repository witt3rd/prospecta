module

public import ProspectaSpec.ProfilePolicy.Types

@[expose] public section

namespace ProspectaSpec.ProfilePolicy

/-! ## Defaults & Non-vacuity Witnesses -/

theorem default_taskDomain_recall :
    (defaultProfileConfig .taskDomain).recallAllowed = true := rfl

theorem default_taskDomain_autoRetire :
    (defaultProfileConfig .taskDomain).autoRetire = true := rfl

theorem default_livedExperience_recall :
    (defaultProfileConfig .livedExperience).recallAllowed = true := rfl

theorem default_livedExperience_autoRetire :
    (defaultProfileConfig .livedExperience).autoRetire = false := rfl

theorem default_staging_recall :
    (defaultProfileConfig .staging).recallAllowed = false := rfl

theorem default_staging_autoRetire :
    (defaultProfileConfig .staging).autoRetire = true := rfl

/-! ## Core Invariant: `livedExperience` ALWAYS has `autoRetire = false` -/

/-- Unconditional invariant: for ANY stored `ProfileConfig` (even if `stored.autoRetire = some true`),
    `effectiveProfileConfig .livedExperience stored` has `autoRetire = false`. -/
theorem effective_livedExperience_autoRetire_false (stored : ProfileConfig) :
    (effectiveProfileConfig .livedExperience stored).autoRetire = false := rfl

/-- Non-vacuity witness: even with `stored.autoRetire = some true`, effective `autoRetire` is `false`. -/
theorem effective_livedExperience_autoRetire_witness :
    (effectiveProfileConfig .livedExperience { autoRetire := some true }).autoRetire = false := rfl

/-- Characterization of `autoRetire` for any profile and stored config. -/
theorem effective_autoRetire_eq (profile : BankProfile) (stored : ProfileConfig) :
    (effectiveProfileConfig profile stored).autoRetire =
      match profile with
      | .livedExperience => false
      | _ => stored.autoRetire.getD (defaultProfileConfig profile).autoRetire := by
  cases profile <;> rfl

/-- Characterization of `recallAllowed` for any profile and stored config. -/
theorem effective_recallAllowed_eq (profile : BankProfile) (stored : ProfileConfig) :
    (effectiveProfileConfig profile stored).recallAllowed =
      stored.recallAllowed.getD (defaultProfileConfig profile).recallAllowed := by
  cases profile <;> rfl

/-- When `stored = {}`, `effectiveProfileConfig` equals `defaultProfileConfig`. -/
theorem effective_empty_eq_default (profile : BankProfile) :
    effectiveProfileConfig profile {} = defaultProfileConfig profile := by
  cases profile <;> rfl

/-- `effectiveProfileConfig` preserves `promoteTo`, `retentionDays`, and `window` verbatim. -/
theorem effective_preserves_optional_fields (profile : BankProfile) (stored : ProfileConfig) :
    (effectiveProfileConfig profile stored).promoteTo = stored.promoteTo ∧
    (effectiveProfileConfig profile stored).retentionDays = stored.retentionDays ∧
    (effectiveProfileConfig profile stored).window = stored.window := by
  cases profile <;> exact ⟨rfl, rfl, rfl⟩

/-! ## Retire Blocking Invariants -/

/-- `livedExperience` banks ALWAYS block auto-retire with `livedExperienceProtected`,
    regardless of `stored`. -/
theorem retireBlockReason_livedExperience (stored : ProfileConfig) :
    retireBlockReason .livedExperience stored = some .livedExperienceProtected := rfl

/-- Non-vacuity witness: `livedExperience` with `autoRetire := some true` still blocks with
    `livedExperienceProtected`. -/
theorem retireBlockReason_livedExperience_witness :
    retireBlockReason .livedExperience { autoRetire := some true } =
      some .livedExperienceProtected := rfl

/-- `retireBlockReason` returns `none` iff `(effectiveProfileConfig profile stored).autoRetire = true`. -/
theorem retireBlockReason_none_iff (profile : BankProfile) (stored : ProfileConfig) :
    retireBlockReason profile stored = none ↔
      (effectiveProfileConfig profile stored).autoRetire = true := by
  unfold retireBlockReason
  cases h : (effectiveProfileConfig profile stored).autoRetire
  · cases profile <;> simp [h]
  · simp [h]

/-- Non-vacuity witness: `taskDomain` with default config allows auto-retire (`none`). -/
theorem retireBlockReason_taskDomain_none_witness :
    retireBlockReason .taskDomain {} = none := rfl

/-- Non-vacuity witness: `staging` with `autoRetire := some false` blocks with `autoRetireDisabled`. -/
theorem retireBlockReason_staging_disabled_witness :
    retireBlockReason .staging { autoRetire := some false } = some .autoRetireDisabled := rfl

/-! ## Validation Invariants (`validateProfileConfig`) -/

/-- `validateProfileConfig` rejects `autoRetire = some true` for `livedExperience`. -/
theorem validate_rejects_livedExperience_autoRetire
    (cfg : ProfileConfig) (h : cfg.autoRetire = some true) :
    validateProfileConfig cfg (some .livedExperience) =
      Except.error .livedExperienceAutoRetire := by
  unfold validateProfileConfig
  simp [h, show (some BankProfile.livedExperience == some BankProfile.livedExperience) = true from rfl]

/-- Non-vacuity witness for `validate_rejects_livedExperience_autoRetire`. -/
theorem validate_rejects_livedExperience_autoRetire_witness :
    validateProfileConfig { autoRetire := some true } (some .livedExperience) =
      Except.error .livedExperienceAutoRetire := rfl

/-- If `validateProfileConfig cfg (some .livedExperience)` succeeds,
    then `cfg.autoRetire ≠ some true`. -/
theorem validate_ok_livedExperience_no_autoRetire
    {cfg out : ProfileConfig}
    (h : validateProfileConfig cfg (some .livedExperience) = Except.ok out) :
    cfg.autoRetire ≠ some true := by
  intro hTrue
  rw [validate_rejects_livedExperience_autoRetire cfg hTrue] at h
  cases h

/-- If `validateProfileConfig cfg profile? = Except.ok out`, then `out = cfg`
    (validation is a pure check, never mutating fields). -/
theorem validate_ok_eq_self
    {cfg out : ProfileConfig} {profile? : Option BankProfile}
    (h : validateProfileConfig cfg profile? = Except.ok out) :
    out = cfg := by
  unfold validateProfileConfig at h
  repeat (first | split at h | cases h)
  rfl

/-- If `validateProfileConfig cfg profile? = Except.ok out`, then any present `retentionDays` is `> 0`. -/
theorem validate_ok_retentionDays_pos
    {cfg out : ProfileConfig} {profile? : Option BankProfile} {r : Int}
    (h : validateProfileConfig cfg profile? = Except.ok out)
    (hr : cfg.retentionDays = some r) :
    0 < r := by
  unfold validateProfileConfig at h
  split at h
  · cases h
  · split at h
    · cases h
    · split at h
      · cases h
      · rename_i hPos
        simp [checkPosInt, hr] at hPos
        exact hPos

/-- If `validateProfileConfig cfg profile? = Except.ok out`, then any present `window` is `> 0`. -/
theorem validate_ok_window_pos
    {cfg out : ProfileConfig} {profile? : Option BankProfile} {w : Int}
    (h : validateProfileConfig cfg profile? = Except.ok out)
    (hw : cfg.window = some w) :
    0 < w := by
  unfold validateProfileConfig at h
  split at h
  · cases h
  · split at h
    · cases h
    · split at h
      · cases h
      · split at h
        · cases h
        · rename_i hPos
          simp [checkPosInt, hw] at hPos
          exact hPos

/-- If `validateProfileConfig cfg profile? = Except.ok out`, then any present `promoteTo` is non-blank. -/
theorem validate_ok_promoteTo_nonBlank
    {cfg out : ProfileConfig} {profile? : Option BankProfile} {p : String}
    (h : validateProfileConfig cfg profile? = Except.ok out)
    (hp : cfg.promoteTo = some p) :
    isNonBlank p = true := by
  unfold validateProfileConfig at h
  split at h
  · cases h
  · split at h
    · cases h
    · rename_i hOk
      simpa [checkPromoteTo, hp] using hOk

/-- Non-vacuity witness for `validate_ok_livedExperience_no_autoRetire`, `validate_ok_eq_self`,
    `validate_ok_retentionDays_pos`, `validate_ok_window_pos`, and `validate_ok_promoteTo_nonBlank`:
    a valid config with all fields set passes `validateProfileConfig` for `livedExperience`
    when `autoRetire = some false`. -/
theorem validate_ok_all_fields_witness :
    validateProfileConfig
      { recallAllowed := some true
        autoRetire := some false
        promoteTo := some "harbour-notes"
        retentionDays := some 30
        window := some 7 }
      (some .livedExperience) =
    Except.ok
      { recallAllowed := some true
        autoRetire := some false
        promoteTo := some "harbour-notes"
        retentionDays := some 30
        window := some 7 } := by
  simp [validateProfileConfig, checkPromoteTo, checkPosInt, isNonBlank]

/-- `validateProfileConfig` rejects empty/blank `promoteTo`. -/
theorem validate_rejects_blank_promoteTo
    (cfg : ProfileConfig)
    {profile? : Option BankProfile}
    (hNotLE : (profile? == some .livedExperience && cfg.autoRetire == some true) = false)
    (p : String) (hp : cfg.promoteTo = some p) (hBlank : isNonBlank p = false) :
    validateProfileConfig cfg profile? = Except.error .emptyPromoteTo := by
  unfold validateProfileConfig
  simp [hNotLE, checkPromoteTo, hp, hBlank]

/-- Non-vacuity witness: blank `promoteTo := some "   "` is rejected. -/
theorem validate_rejects_blank_promoteTo_witness :
    validateProfileConfig { promoteTo := some "   " } (some .taskDomain) =
      Except.error .emptyPromoteTo := by
  simp [validateProfileConfig, checkPromoteTo, isNonBlank]

/-- Non-vacuity witness: `retentionDays := some 0` is rejected. -/
theorem validate_rejects_nonpos_retentionDays_witness :
    validateProfileConfig { retentionDays := some 0 } (some .taskDomain) =
      Except.error (.nonPositiveInt "retention_days") := rfl

/-- Non-vacuity witness: `window := some (-3)` is rejected. -/
theorem validate_rejects_nonpos_window_witness :
    validateProfileConfig { window := some (-3) } (some .taskDomain) =
      Except.error (.nonPositiveInt "window") := rfl

/-- Non-vacuity witness: `parseRawProfileConfig` rejects unknown keys. -/
theorem parseRawProfileConfig_unknownKey_witness :
    parseRawProfileConfig [("unknown_flag", .boolVal true)] (some .taskDomain) =
      Except.error (.unknownKey "unknown_flag") := by
  simp [parseRawProfileConfig, throw, MonadExcept.throw, throwThe, MonadExceptOf.throw, bind, Except.bind]

end ProspectaSpec.ProfilePolicy

end
