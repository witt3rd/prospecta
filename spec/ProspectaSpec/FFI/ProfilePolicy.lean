module

public import LeanJson.Compat
public import ProspectaSpec.ProfilePolicy.Types
public import ProspectaSpec.ProfilePolicy.Proofs

@[expose] public section

namespace ProspectaSpec.FFI.ProfilePolicy

open LeanJson.Compat (Json)
open ProspectaSpec
open ProspectaSpec.ProfilePolicy

def jsonToRawValue : Json → RawValue
  | .bool b => .boolVal b
  | .num n =>
    if n.exponent == 0 then .intVal n.mantissa else .otherVal
  | .str s => .strVal s
  | _ => .otherVal

def optStrJson : Option String → Json
  | none => Json.null
  | some s => Json.str s

def profileConfigJson (cfg : ProfileConfig) : Json :=
  let fields : List (String × Json) := []
  let fields := match cfg.recallAllowed with
    | some b => fields ++ [("recall_allowed", Json.bool b)]
    | none => fields
  let fields := match cfg.autoRetire with
    | some b => fields ++ [("auto_retire", Json.bool b)]
    | none => fields
  let fields := match cfg.promoteTo with
    | some p => fields ++ [("promote_to", Json.str p)]
    | none => fields
  let fields := match cfg.retentionDays with
    | some r => fields ++ [("retention_days", Json.num ⟨r, 0⟩)]
    | none => fields
  let fields := match cfg.window with
    | some w => fields ++ [("window", Json.num ⟨w, 0⟩)]
    | none => fields
  Json.mkObj fields

def effectiveProfileConfigJson (eff : EffectiveProfileConfig) : Json :=
  let fields : List (String × Json) := [
    ("recall_allowed", Json.bool eff.recallAllowed),
    ("auto_retire", Json.bool eff.autoRetire)
  ]
  let fields := match eff.promoteTo with
    | some p => fields ++ [("promote_to", Json.str p)]
    | none => fields
  let fields := match eff.retentionDays with
    | some r => fields ++ [("retention_days", Json.num ⟨r, 0⟩)]
    | none => fields
  let fields := match eff.window with
    | some w => fields ++ [("window", Json.num ⟨w, 0⟩)]
    | none => fields
  Json.mkObj fields

def retireBlockReasonToString : RetireBlockReason → String
  | .livedExperienceProtected => "lived_experience_protected"
  | .autoRetireDisabled => "auto_retire_disabled"

def decodeProfileOpt (profileJson : String) : Except ValidationError (Option BankProfile) := do
  let s := profileJson.trimAscii.toString
  if s.isEmpty || s == "null" then
    return none
  match Json.parse s with
  | .error _ => throw (.invalidProfile s)
  | .ok .null => return none
  | .ok (.str p) =>
    match BankProfile.ofString? p with
    | some bp => return some bp
    | none => throw (.invalidProfile p)
  | .ok other => throw (.invalidProfile other.compress)

def decodeProfileReq (profileStr : String) : Except ValidationError BankProfile := do
  match BankProfile.ofString? profileStr with
  | some bp => return bp
  | none =>
    match Json.parse profileStr with
    | .ok (.str p) =>
      match BankProfile.ofString? p with
      | some bp => return bp
      | none => throw (.invalidProfile p)
    | _ => throw (.invalidProfile profileStr)

def decodeStoredProfileConfig (storedJson : String) : Except ValidationError ProfileConfig := do
  let s := storedJson.trimAscii.toString
  if s.isEmpty || s == "null" then
    return {}
  match Json.parse s with
  | .error _ => throw .notAnObject
  | .ok .null => return {}
  | .ok (.obj m) =>
    let entries := m.toList.map fun (k, v) => (k, jsonToRawValue v)
    parseRawProfileConfig entries none
  | .ok _ => throw .notAnObject

/-- Pure Lean helper: validate a JSON-encoded `profile_config` against an optional JSON/string profile. -/
def validateProfileConfigJson (configJson : String) (profileJson : String) : String :=
  let resp : Json :=
    match decodeProfileOpt profileJson with
    | .error err =>
      Json.mkObj [
        ("ok", Json.bool false),
        ("error", Json.str err.toString)
      ]
    | .ok profile? =>
      match Json.parse configJson with
      | .error _ =>
        Json.mkObj [
          ("ok", Json.bool false),
          ("error", Json.str ValidationError.notAnObject.toString)
        ]
      | .ok (.obj m) =>
        let entries := m.toList.map fun (k, v) => (k, jsonToRawValue v)
        match parseRawProfileConfig entries profile? with
        | .ok cfg =>
          Json.mkObj [
            ("ok", Json.bool true),
            ("config", profileConfigJson cfg)
          ]
        | .error err =>
          Json.mkObj [
            ("ok", Json.bool false),
            ("error", Json.str err.toString)
          ]
      | .ok _ =>
        Json.mkObj [
          ("ok", Json.bool false),
          ("error", Json.str ValidationError.notAnObject.toString)
        ]
  resp.compress

/-- Pure Lean helper: return the canonical default `EffectiveProfileConfig` JSON for `profile`. -/
def defaultProfileConfigJson (profileStr : String) : String :=
  let resp : Json :=
    match decodeProfileReq profileStr with
    | .error err =>
      Json.mkObj [
        ("ok", Json.bool false),
        ("error", Json.str err.toString)
      ]
    | .ok profile =>
      Json.mkObj [
        ("ok", Json.bool true),
        ("config", effectiveProfileConfigJson (defaultProfileConfig profile))
      ]
  resp.compress

/-- Pure Lean helper: merge `defaultProfileConfig` with `stored` JSON, enforcing
    `lived_experience` auto-retire protection, and return JSON with `effective` and
    `retire_blocked_reason`. -/
def effectiveProfileConfigResultJson (profileStr : String) (storedJson : String) : String :=
  let resp : Json :=
    match decodeProfileReq profileStr with
    | .error err =>
      Json.mkObj [
        ("ok", Json.bool false),
        ("error", Json.str err.toString)
      ]
    | .ok profile =>
      match decodeStoredProfileConfig storedJson with
      | .error err =>
        Json.mkObj [
          ("ok", Json.bool false),
          ("error", Json.str err.toString)
        ]
      | .ok stored =>
        let eff := effectiveProfileConfig profile stored
        let blocked := (retireBlockReason profile stored).map retireBlockReasonToString
        Json.mkObj [
          ("ok", Json.bool true),
          ("effective", effectiveProfileConfigJson eff),
          ("retire_blocked_reason", optStrJson blocked)
        ]
  resp.compress

/-- Pure Lean helper: return `retireBlockReason` encoded as a small C-friendly status code:
    `0` = allowed (`none`), `1` = `lived_experience_protected`, `2` = `auto_retire_disabled`,
    `255` = invalid profile/stored JSON. -/
def retireBlockCode (profileStr : String) (storedJson : String) : UInt32 :=
  match decodeProfileReq profileStr with
  | .error _ => 255
  | .ok profile =>
    match decodeStoredProfileConfig storedJson with
    | .error _ => 255
    | .ok stored =>
      match retireBlockReason profile stored with
      | none => 0
      | some .livedExperienceProtected => 1
      | some .autoRetireDisabled => 2

/-- Pure Lean helper: validate a `BankProfile` string (`1` = valid, `0` = invalid). -/
def validateBankProfileBool (profileStr : String) : UInt32 :=
  match BankProfile.ofString? profileStr with
  | some _ => 1
  | none => 0

@[export prospecta_lean_validate_bank_profile]
def leanValidateBankProfile (profileStr : String) : UInt32 :=
  validateBankProfileBool profileStr

@[export prospecta_lean_default_profile_config]
def leanDefaultProfileConfig (profileStr : String) : String :=
  defaultProfileConfigJson profileStr

@[export prospecta_lean_validate_profile_config]
def leanValidateProfileConfig (configJson : String) (profileJson : String) : String :=
  validateProfileConfigJson configJson profileJson

@[export prospecta_lean_effective_profile_config]
def leanEffectiveProfileConfig (profileStr : String) (storedJson : String) : String :=
  effectiveProfileConfigResultJson profileStr storedJson

@[export prospecta_lean_retire_block_code]
def leanRetireBlockCode (profileStr : String) (storedJson : String) : UInt32 :=
  retireBlockCode profileStr storedJson

/-- Native recall consumes the resolved flag directly. Invalid configuration never grants recall. -/
@[export prospecta_lean_profile_recall_allowed]
def recallAllowed (profile stored : String) : Bool :=
  match decodeProfileReq profile, decodeStoredProfileConfig stored with
  | .ok p, .ok cfg => (effectiveProfileConfig p cfg).recallAllowed
  | _, _ => false

end ProspectaSpec.FFI.ProfilePolicy
