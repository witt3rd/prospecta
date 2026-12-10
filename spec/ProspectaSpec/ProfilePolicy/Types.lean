module

public import ProspectaSpec.Basic

@[expose] public section

namespace ProspectaSpec.ProfilePolicy

/-- Error kinds raised by `validateProfileConfig`. -/
inductive ValidationError where
  | invalidProfile (raw : String)
  | notAnObject
  | unknownKey (key : String)
  | invalidBool (key : String)
  | livedExperienceAutoRetire
  | emptyPromoteTo
  | nonPositiveInt (key : String)
  deriving Repr, DecidableEq, BEq, Inhabited

namespace ValidationError

def toString : ValidationError → String
  | .invalidProfile raw => s!"invalid profile: {raw}"
  | .notAnObject => "profile_config must be a dict"
  | .unknownKey k => s!"unknown profile_config key: {k}"
  | .invalidBool k => s!"profile_config.{k} must be a bool"
  | .livedExperienceAutoRetire => "lived_experience banks cannot enable auto_retire"
  | .emptyPromoteTo => "profile_config.promote_to must be a non-empty string"
  | .nonPositiveInt k => s!"profile_config.{k} must be a positive int"

end ValidationError

/-- Typed representation of a stored/input `profile_config` (`prospecta/bank_defaults.py`).
    Each field is optional, mirroring the partial JSONB dict stored on `banks.profile_config`. -/
structure ProfileConfig where
  recallAllowed : Option Bool := none
  autoRetire : Option Bool := none
  promoteTo : Option String := none
  retentionDays : Option Int := none
  window : Option Int := none
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Resolved effective policy for a bank (`effective_profile_config`).
    `recallAllowed` and `autoRetire` are always total `Bool`s after merging defaults. -/
structure EffectiveProfileConfig where
  recallAllowed : Bool
  autoRetire : Bool
  promoteTo : Option String := none
  retentionDays : Option Int := none
  window : Option Int := none
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Canonical default policy for each `BankProfile` (`PROFILE_POLICY_DEFAULTS`). -/
def defaultProfileConfig : BankProfile → EffectiveProfileConfig
  | .taskDomain =>
      { recallAllowed := true, autoRetire := true }
  | .livedExperience =>
      { recallAllowed := true, autoRetire := false }
  | .staging =>
      { recallAllowed := false, autoRetire := true }

/-- Predicate: string has at least one non-whitespace character (`val.strip()` in Python). -/
def isNonBlank (s : String) : Bool :=
  s.toList.any (fun c => !c.isWhitespace)

/-- Check `promote_to` field if present. -/
def checkPromoteTo : Option String → Bool
  | none => true
  | some p => isNonBlank p

/-- Check `retention_days` / `window` field if present. -/
def checkPosInt : Option Int → Bool
  | none => true
  | some n => decide (0 < n)

/-- Validate a typed `ProfileConfig` against an optional `BankProfile`.
    Mirrors `validate_profile_config` in `prospecta/bank_defaults.py` for typed configs. -/
def validateProfileConfig
    (cfg : ProfileConfig)
    (profile? : Option BankProfile := none) :
    Except ValidationError ProfileConfig :=
  if profile? == some .livedExperience && cfg.autoRetire == some true then
    .error .livedExperienceAutoRetire
  else if !checkPromoteTo cfg.promoteTo then
    .error .emptyPromoteTo
  else if !checkPosInt cfg.retentionDays then
    .error (.nonPositiveInt "retention_days")
  else if !checkPosInt cfg.window then
    .error (.nonPositiveInt "window")
  else
    .ok cfg

/-- Validate a raw key-value representation of `profile_config` (used by differential checks
    and key-level reasoning). -/
inductive RawValue where
  | boolVal (b : Bool)
  | intVal (n : Int)
  | strVal (s : String)
  | otherVal
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Canonical list of allowed `profile_config` keys (`PROFILE_CONFIG_KEYS`). -/
def allowedKeys : List String :=
  ["recall_allowed", "auto_retire", "promote_to", "retention_days", "window"]

/-- Check whether a key is in `allowedKeys`. -/
def isAllowedKey (k : String) : Bool :=
  k == "recall_allowed" || k == "auto_retire" || k == "promote_to" ||
  k == "retention_days" || k == "window"

/-- Parse and validate a list of raw `(key, RawValue)` entries into a `ProfileConfig`.
    Last entry wins on duplicate keys, matching Python `dict` semantics. -/
def parseRawProfileConfig
    (entries : List (String × RawValue))
    (profile? : Option BankProfile := none) :
    Except ValidationError ProfileConfig := do
  let mut cfg : ProfileConfig := {}
  for (k, v) in entries do
    match k with
    | "recall_allowed" =>
      match v with
      | .boolVal b => cfg := { cfg with recallAllowed := some b }
      | _ => throw (.invalidBool "recall_allowed")
    | "auto_retire" =>
      match v with
      | .boolVal b => cfg := { cfg with autoRetire := some b }
      | _ => throw (.invalidBool "auto_retire")
    | "promote_to" =>
      match v with
      | .strVal s =>
        if !isNonBlank s then throw .emptyPromoteTo
        cfg := { cfg with promoteTo := some s }
      | _ => throw .emptyPromoteTo
    | "retention_days" =>
      match v with
      | .intVal n =>
        if n ≤ 0 then throw (.nonPositiveInt "retention_days")
        cfg := { cfg with retentionDays := some n }
      | _ => throw (.nonPositiveInt "retention_days")
    | "window" =>
      match v with
      | .intVal n =>
        if n ≤ 0 then throw (.nonPositiveInt "window")
        cfg := { cfg with window := some n }
      | _ => throw (.nonPositiveInt "window")
    | other =>
      throw (.unknownKey other)
  validateProfileConfig cfg profile?

/-- Merge `defaultProfileConfig profile` with a stored `ProfileConfig`.
    Mirrors `effective_profile_config` in `prospecta/bank_defaults.py`:
    stored values override defaults, EXCEPT `livedExperience` ALWAYS keeps `autoRetire = false`. -/
def effectiveProfileConfig
    (profile : BankProfile)
    (stored : ProfileConfig := {}) : EffectiveProfileConfig :=
  let base := defaultProfileConfig profile
  let merged : EffectiveProfileConfig :=
    { recallAllowed := stored.recallAllowed.getD base.recallAllowed
      autoRetire := stored.autoRetire.getD base.autoRetire
      promoteTo := stored.promoteTo
      retentionDays := stored.retentionDays
      window := stored.window }
  match profile with
  | .livedExperience => { merged with autoRetire := false }
  | _ => merged

/-- Reason why an auto-retire proposal is blocked (or `none` if allowed). -/
inductive RetireBlockReason where
  | livedExperienceProtected
  | autoRetireDisabled
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Compute whether auto-retire is allowed and the blocked reason if not,
    matching `prospecta/dream.py` (`retire_blocked_reason`). -/
def retireBlockReason (profile : BankProfile) (stored : ProfileConfig := {}) :
    Option RetireBlockReason :=
  let eff := effectiveProfileConfig profile stored
  if !eff.autoRetire then
    match profile with
    | .livedExperience => some .livedExperienceProtected
    | _ => some .autoRetireDisabled
  else
    none

end ProspectaSpec.ProfilePolicy

end
