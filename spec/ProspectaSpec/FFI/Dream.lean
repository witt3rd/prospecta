module

public import Lean.Data.Json
public import ProspectaSpec.Basic
public import ProspectaSpec.ProfilePolicy.Types
public import ProspectaSpec.Dream.Types
public import ProspectaSpec.DreamCluster.Types

section

namespace ProspectaSpec.FFI.Dream

open Lean (Json)
open ProspectaSpec
open ProspectaSpec.ProfilePolicy
open ProspectaSpec.Dream
open ProspectaSpec.DreamCluster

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
  match j with
  | .obj _ =>
    let num ← (← getRequiredField j "num").getInt?
    let den ← (← getRequiredField j "den").getNat?
    if h : den > 0 then
      .ok { num := num, den := den, den_pos := h }
    else
      .error s!"ExactRat denominator must be > 0, got {den}"
  | .num n =>
    if n.exponent == 0 then
      .ok (ExactRat.ofInt n.mantissa)
    else
      .ok {
        num := n.mantissa
        den := 10 ^ n.exponent
        den_pos := Nat.pow_pos (by decide)
      }
  | _ => .error "expected ExactRat object or JSON number"

private def decodeOptExactRat (j : Json) (k : String) : Except String (Option ExactRat) :=
  match getOptField? j k with
  | none => .ok none
  | some v => (decodeExactRat v).map some

private def decodeIntList (j : Json) : Except String (List Int) := do
  let arr ← j.getArr?
  let mut out : List Int := []
  for v in arr do
    out := out ++ [← v.getInt?]
  .ok out

private def decodeStrList (j : Json) : Except String (List String) := do
  let arr ← j.getArr?
  let mut out : List String := []
  for v in arr do
    out := out ++ [← v.getStr?]
  .ok out

private def decodeBankProfile (s : String) : Except String BankProfile :=
  match BankProfile.ofString? s with
  | some p => .ok p
  | none => .error s!"invalid BankProfile: {s}"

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

private def decodeClusterNoteView (j : Json) : Except String ClusterNoteView := do
  let note ← decodeNoteView j
  let embedding? ← match getOptField? j "embedding" with
    | none => .ok none
    | some v => (decodeIntList v).map some
  let exactTokens ← match getOptField? j "exact_tokens" with
    | none => .ok []
    | some v => decodeStrList v
  .ok {
    note := note
    embedding? := embedding?
    exactTokens := exactTokens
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

private def dreamClusterJson (c : DreamClusterSpec) : Json :=
  Json.mkObj [
    ("note_ids", Json.arr (c.notes.map (fun n => Json.str n.documentId)).toArray),
    ("canonical_id", Json.str c.canonical.documentId),
    ("duplicate_ids", Json.arr (c.duplicates.map (fun n => Json.str n.documentId)).toArray),
    ("match_signals", Json.arr (c.matchSignals.map (fun s => Json.str s.toString)).toArray)
  ]

private def errJson (msg : String) : String :=
  (Json.mkObj [("status", Json.str "error"), ("error", Json.str msg)]).compress

/-! ## Pure JSON entry points and C23 ABI exports -/

/-- Pure JSON entry point for `planNoteProposals` + windowing.
    Request: `{"bank_id": str, "profile": str, "stored": obj?, "target_bank_id": str?, "dry_run": bool?, "promote_used_min": nat?, "as_of": int?, "notes": [...]}`.
    Response: `{"status": "ok", "effective_window": int|null, "windowed_doc_ids": [...], "proposals": [...]}` or `{"status": "error", "error": str}`. -/
public def planNoteProposalsJson (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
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
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Pure JSON entry point for `applyProposals` + `appliedCount`.
    Request: `{"dry_run": bool, "profile": str, "stored": obj?, "proposals": [...]}`.
    Response: `{"status": "ok", "applied_count": nat, "proposals": [...]}` or `{"status": "error", "error": str}`. -/
public def applyProposalsJson (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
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
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Pure JSON entry point for `DreamCluster.clusterNearDuplicates`.
    Request: `{"cosine_threshold": rat|num?, "jaccard_threshold": rat|num?, "include_superseded": bool?, "include_harmful": bool?, "notes": [...]}`.
    Response: `{"status": "ok", "clusters": [...]}` or `{"status": "error", "error": str}`. -/
public def clusterNearDuplicatesJson (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let cosineThreshold := (← decodeOptExactRat req "cosine_threshold").getD defaultCosineThreshold
      let jaccardThreshold := (← decodeOptExactRat req "jaccard_threshold").getD defaultJaccardThreshold
      let includeSuperseded := (← decodeOptBool req "include_superseded").getD false
      let includeHarmful := (← decodeOptBool req "include_harmful").getD true
      let notesArr ← (← getRequiredField req "notes").getArr?
      let mut notes : List ClusterNoteView := []
      for nj in notesArr do
        notes := notes ++ [← decodeClusterNoteView nj]
      let clusters := clusterNearDuplicates notes cosineThreshold jaccardThreshold includeSuperseded includeHarmful
      .ok (Json.mkObj [
        ("status", Json.str "ok"),
        ("clusters", Json.arr (clusters.map dreamClusterJson).toArray)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

@[export prospecta_lean_dream_plan_note_proposals_json]
public def leanDreamPlanNoteProposalsJson (reqJson : String) : String :=
  planNoteProposalsJson reqJson

@[export prospecta_lean_dream_apply_proposals_json]
public def leanDreamApplyProposalsJson (reqJson : String) : String :=
  applyProposalsJson reqJson

@[export prospecta_lean_dream_cluster_near_duplicates_json]
public def leanDreamClusterNearDuplicatesJson (reqJson : String) : String :=
  clusterNearDuplicatesJson reqJson

@[export prospecta_lean_dream_review_harmful_min]
public def leanDreamReviewHarmfulMin (_ : Unit) : UInt32 :=
  UInt32.ofNat reviewHarmfulMin

@[export prospecta_lean_dream_review_recalled_without_use_min]
public def leanDreamReviewRecalledWithoutUseMin (_ : Unit) : UInt32 :=
  UInt32.ofNat reviewRecalledWithoutUseMin

@[export prospecta_lean_dream_default_promote_used_min]
public def leanDreamDefaultPromoteUsedMin (_ : Unit) : UInt32 :=
  UInt32.ofNat defaultPromoteUsedMin

end ProspectaSpec.FFI.Dream
