module

public import Lean.Data.Json
public import ProspectaSpec

open Lean (Json)
open ProspectaSpec
open ProspectaSpec.Scorecut
open ProspectaSpec.ProfilePolicy
open ProspectaSpec.Dream

namespace ProspectaSpec.CheckMain

/-! ## JSON decoding helpers -/

private def getRequiredField (j : Json) (k : String) : Except String Json :=
  j.getObjVal? k

private def getOptField? (j : Json) (k : String) : Option Json :=
  match j.getObjVal? k with
  | .ok v => if v.isNull then none else some v
  | .error _ => none

private def decodeOptStr (j : Json) (k : String) : Except String (Option String) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getStr?.map some

private def decodeOptBool (j : Json) (k : String) : Except String (Option Bool) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getBool?.map some

private def decodeOptInt (j : Json) (k : String) : Except String (Option Int) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getInt?.map some

private def decodeOptNat (j : Json) (k : String) : Except String (Option Nat) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getNat?.map some

private def decodeExactRat (j : Json) : Except String ExactRat := do
  let num ← (← getRequiredField j "num").getInt?
  let den ← (← getRequiredField j "den").getNat?
  if h : den > 0 then
    .ok { num := num, den := den, den_pos := h }
  else
    .error s!"ExactRat denominator must be > 0, got {den}"

private def decodeOptExactRat (j : Json) (k : String) : Except String (Option ExactRat) :=
  match getOptField? j k with
  | none => .ok none
  | some v => (decodeExactRat v).map some

private def decodeRecallDepth (s : String) : Except String RecallDepth :=
  match RecallDepth.ofString? s with
  | some d => .ok d
  | none => .error s!"invalid RecallDepth: {s}"

private def decodeOptRecallDepth (j : Json) (k : String) : Except String (Option RecallDepth) :=
  match getOptField? j k with
  | none => .ok none
  | some v => do
    let s ← v.getStr?
    (decodeRecallDepth s).map some

private def decodeBankProfile (s : String) : Except String BankProfile :=
  match BankProfile.ofString? s with
  | some p => .ok p
  | none => .error s!"invalid BankProfile: {s}"

private def decodeOptBankProfile (j : Json) (k : String) : Except String (Option BankProfile) :=
  match getOptField? j k with
  | none => .ok none
  | some v => do
    let s ← v.getStr?
    (decodeBankProfile s).map some

private def decodeVerificationStatus : String → Except String VerificationStatus
  | "unverified" => .ok .unverified
  | "verified" => .ok .verified
  | "harmful" => .ok .harmful
  | "superseded" => .ok .superseded
  | other => .error s!"invalid verification_status: {other}"

private def decodeProposalKind (s : String) : Except String ProposalKind :=
  match ProposalKind.ofString? s with
  | some k => .ok k
  | none => .error s!"invalid ProposalKind: {s}"

private def decodeRetireReason : String → Except String RetireReason
  | "harmful_feedback" => .ok .harmfulFeedback
  | "recalled_without_use" => .ok .recalledWithoutUse
  | "retention_expired" => .ok .retentionExpired
  | other => .error s!"invalid RetireReason: {other}"

private def decodePromoteReason : String → Except String PromoteReason
  | "verified_in_staging" => .ok .verifiedInStaging
  | "used_in_staging" => .ok .usedInStaging
  | other => .error s!"invalid PromoteReason: {other}"

private def decodeDreamBlockReason : String → Except String DreamBlockReason
  | "lived_experience_protected" => .ok .livedExperienceProtected
  | "auto_retire_disabled" => .ok .autoRetireDisabled
  | "missing_target_bank" => .ok .missingTargetBank
  | other => .error s!"invalid DreamBlockReason: {other}"

private def jsonToRawValue : Json → RawValue
  | .bool b => .boolVal b
  | .num n =>
    if n.exponent == 0 then .intVal n.mantissa else .otherVal
  | .str s => .strVal s
  | _ => .otherVal

private def decodeRawEntries (j : Json) : Except String (List (String × RawValue)) := do
  let obj ← j.getObj?
  .ok (obj.toList.map fun (k, v) => (k, jsonToRawValue v))

private def decodeProfileConfig (j : Json) : Except String ProfileConfig := do
  let recallAllowed ← decodeOptBool j "recall_allowed"
  let autoRetire ← decodeOptBool j "auto_retire"
  let promoteTo ← decodeOptStr j "promote_to"
  let retentionDays ← decodeOptInt j "retention_days"
  let window ← decodeOptInt j "window"
  .ok {
    recallAllowed := recallAllowed
    autoRetire := autoRetire
    promoteTo := promoteTo
    retentionDays := retentionDays
    window := window
  }

private def decodeNoteView (j : Json) : Except String NoteView := do
  let documentId ← (← getRequiredField j "document_id").getStr?
  let source := (← decodeOptStr j "source").getD ""
  let considered := (← decodeOptNat j "considered").getD 0
  let recalled := (← decodeOptNat j "recalled").getD 0
  let used := (← decodeOptNat j "used").getD 0
  let harmful := (← decodeOptNat j "harmful").getD 0
  let vsStr := (← decodeOptStr j "verification_status").getD "unverified"
  let vs ← decodeVerificationStatus vsStr
  let createdOnDays? ← decodeOptInt j "created_on_days"
  .ok {
    documentId := documentId
    source := source
    considered := considered
    recalled := recalled
    used := used
    harmful := harmful
    verificationStatus := vs
    createdOnDays? := createdOnDays?
  }

private def decodeDreamProposal (j : Json) : Except String DreamProposal := do
  let kind ← decodeProposalKind (← (← getRequiredField j "kind").getStr?)
  let bankId ← (← getRequiredField j "bank_id").getStr?
  let targetBankId? ← decodeOptStr j "target_bank_id"
  let dryRun := (← decodeOptBool j "dry_run").getD true
  let applied := (← decodeOptBool j "applied").getD false
  let autoApplyAllowed := (← decodeOptBool j "auto_apply_allowed").getD false
  let blockedReason? ← match ← decodeOptStr j "blocked_reason" with
    | none => .ok none
    | some s => (decodeDreamBlockReason s).map some
  let retireReason? ← match ← decodeOptStr j "retire_reason" with
    | none => .ok none
    | some s => (decodeRetireReason s).map some
  let promoteReason? ← match ← decodeOptStr j "promote_reason" with
    | none => .ok none
    | some s => (decodePromoteReason s).map some
  .ok {
    kind := kind
    bankId := bankId
    targetBankId? := targetBankId?
    dryRun := dryRun
    applied := applied
    autoApplyAllowed := autoApplyAllowed
    blockedReason? := blockedReason?
    retireReason? := retireReason?
    promoteReason? := promoteReason?
  }

/-! ## JSON encoding helpers -/

private def optStrJson : Option String → Json
  | none => Json.null
  | some s => Json.str s

private def optIntJson : Option Int → Json
  | none => Json.null
  | some n => Json.num ⟨n, 0⟩

private def exactRatJson (r : ExactRat) : Json :=
  Json.mkObj [
    ("num", Json.num ⟨r.num, 0⟩),
    ("den", Json.num ⟨Int.ofNat r.den, 0⟩)
  ]

private def profileConfigJson (cfg : ProfileConfig) : Json :=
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

private def effectiveProfileConfigJson (eff : EffectiveProfileConfig) : Json :=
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

private def retireReasonToString : RetireReason → String
  | .harmfulFeedback => "harmful_feedback"
  | .recalledWithoutUse => "recalled_without_use"
  | .retentionExpired => "retention_expired"

private def promoteReasonToString : PromoteReason → String
  | .verifiedInStaging => "verified_in_staging"
  | .usedInStaging => "used_in_staging"

private def dreamProposalJson (p : DreamProposal) : Json :=
  Json.mkObj [
    ("kind", Json.str p.kind.toString),
    ("bank_id", Json.str p.bankId),
    ("target_bank_id", optStrJson p.targetBankId?),
    ("dry_run", Json.bool p.dryRun),
    ("applied", Json.bool p.applied),
    ("auto_apply_allowed", Json.bool p.autoApplyAllowed),
    ("blocked_reason", optStrJson (p.blockedReason?.map DreamBlockReason.toString)),
    ("retire_reason", optStrJson (p.retireReason?.map retireReasonToString)),
    ("promote_reason", optStrJson (p.promoteReason?.map promoteReasonToString))
  ]

/-! ## Command dispatch -/

private def runRelCut (req : Json) : Except String Json := do
  let rel ← decodeExactRat (← getRequiredField req "rel")
  let itemsArr ← (← getRequiredField req "items").getArr?
  let mut items : List (String × ExactRat) := []
  for item in itemsArr do
    let id ← (← getRequiredField item "id").getStr?
    let score ← decodeExactRat (← getRequiredField item "score")
    items := items ++ [(id, score)]
  let kept := relCut Prod.snd rel items
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("kept_ids", Json.arr (kept.map (fun (id, _) => Json.str id)).toArray)
  ])

private def runSplitBatches (req : Json) : Except String Json := do
  let budget ← (← getRequiredField req "budget_tokens").getNat?
  let itemsArr ← (← getRequiredField req "items").getArr?
  let mut items : List (String × Nat) := []
  for item in itemsArr do
    let id ← (← getRequiredField item "id").getStr?
    let charLen ← (← getRequiredField item "char_len").getNat?
    items := items ++ [(id, charLen)]
  let batches := splitBatches (fun (_, len) => estimateTokensFromLen len) budget items
  let batchesJson := batches.map fun batch =>
    Json.arr (batch.map (fun (id, _) => Json.str id)).toArray
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("batches", Json.arr batchesJson.toArray)
  ])

private def runPoolMinRel (req : Json) : Except String Json := do
  let depth? ← decodeOptRecallDepth req "depth"
  let cfgExplicit? ← decodeOptExactRat req "cfg_explicit"
  let cfgDepth? ← decodeOptRecallDepth req "cfg_depth"
  let res := poolMinRel depth? cfgExplicit? cfgDepth?
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("pool_min_rel", exactRatJson res)
  ])

private def runValidateProfileConfig (req : Json) : Except String Json := do
  let profile? ← decodeOptBankProfile req "profile"
  let rawConfig ← getRequiredField req "config"
  match rawConfig with
  | .obj _ =>
    let entries ← decodeRawEntries rawConfig
    match parseRawProfileConfig entries profile? with
    | .ok cfg =>
      .ok (Json.mkObj [
        ("status", Json.str "ok"),
        ("valid", Json.bool true),
        ("config", profileConfigJson cfg)
      ])
    | .error err =>
      .ok (Json.mkObj [
        ("status", Json.str "ok"),
        ("valid", Json.bool false),
        ("error", Json.str err.toString)
      ])
  | _ =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("valid", Json.bool false),
      ("error", Json.str ValidationError.notAnObject.toString)
    ])

private def runEffectiveProfileConfig (req : Json) : Except String Json := do
  let profile ← decodeBankProfile (← (← getRequiredField req "profile").getStr?)
  let stored ← match getOptField? req "stored" with
    | none => .ok ({} : ProfileConfig)
    | some j => decodeProfileConfig j
  let eff := effectiveProfileConfig profile stored
  let blocked := (retireBlockReason profile stored).map (fun r => (DreamBlockReason.ofRetireBlockReason r).toString)
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("effective", effectiveProfileConfigJson eff),
    ("retire_blocked_reason", optStrJson blocked)
  ])

private def runPlanNoteProposals (req : Json) : Except String Json := do
  let bankId ← (← getRequiredField req "bank_id").getStr?
  let profile ← decodeBankProfile (← (← getRequiredField req "profile").getStr?)
  let stored ← match getOptField? req "stored" with
    | none => .ok ({} : ProfileConfig)
    | some j => decodeProfileConfig j
  let targetBankId? ← decodeOptStr req "target_bank_id"
  let dryRun := (← decodeOptBool req "dry_run").getD true
  let promoteUsedMin := (← decodeOptNat req "promote_used_min").getD defaultPromoteUsedMin
  let asOf := (← decodeOptInt req "as_of").getD 0
  let notesArr ← (← getRequiredField req "notes").getArr?
  let mut notes : List NoteView := []
  for nj in notesArr do
    notes := notes ++ [← decodeNoteView nj]
  let eff := effectiveProfileConfig profile stored
  let win? := effectiveWindow eff
  let windowed := filterByWindow win? asOf notes
  let proposals := planNoteProposals bankId profile stored targetBankId? dryRun promoteUsedMin asOf notes
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("effective_window", optIntJson win?),
    ("windowed_doc_ids", Json.arr (windowed.map (fun n => Json.str n.documentId)).toArray),
    ("proposals", Json.arr (proposals.map dreamProposalJson).toArray)
  ])

private def runApplyProposals (req : Json) : Except String Json := do
  let dryRun ← (← getRequiredField req "dry_run").getBool?
  let profile ← decodeBankProfile (← (← getRequiredField req "profile").getStr?)
  let stored ← match getOptField? req "stored" with
    | none => .ok ({} : ProfileConfig)
    | some j => decodeProfileConfig j
  let propsArr ← (← getRequiredField req "proposals").getArr?
  let mut props : List DreamProposal := []
  for pj in propsArr do
    props := props ++ [← decodeDreamProposal pj]
  let out := applyProposals dryRun profile stored props
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("applied_count", Json.num ⟨Int.ofNat (appliedCount out), 0⟩),
    ("proposals", Json.arr (out.map dreamProposalJson).toArray)
  ])

private def dispatch (req : Json) : Except String Json := do
  let op ← (← getRequiredField req "op").getStr?
  match op with
  | "rel_cut" => runRelCut req
  | "split_batches" => runSplitBatches req
  | "pool_min_rel" => runPoolMinRel req
  | "validate_profile_config" => runValidateProfileConfig req
  | "effective_profile_config" => runEffectiveProfileConfig req
  | "plan_note_proposals" => runPlanNoteProposals req
  | "apply_proposals" => runApplyProposals req
  | other => .error s!"unknown op: {other}"

end ProspectaSpec.CheckMain

public def main : IO UInt32 := do
  let stdin ← IO.getStdin
  let raw ← stdin.readToEnd
  match Json.parse raw with
  | .error err =>
    IO.println (Json.mkObj [("status", Json.str "error"), ("error", Json.str s!"json parse error: {err}")]).compress
    return 1
  | .ok req =>
    match ProspectaSpec.CheckMain.dispatch req with
    | .error err =>
      IO.println (Json.mkObj [("status", Json.str "error"), ("error", Json.str err)]).compress
      return 1
    | .ok resp =>
      IO.println resp.compress
      return 0
