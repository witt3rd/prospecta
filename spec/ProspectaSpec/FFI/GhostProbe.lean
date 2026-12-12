module

public import LeanJson.Compat
public import ProspectaSpec.ExactRat
public import ProspectaSpec.GhostProbe.Types
public import ProspectaSpec.FFI.Codec
public import ProspectaSpec.FFI.Extensions

@[expose] public section

namespace ProspectaSpec.FFI.GhostProbe

open LeanJson.Compat (Json)
open ProspectaSpec (ExactRat)
open ProspectaSpec.AclPolicy
open ProspectaSpec.Provenance
open ProspectaSpec.GhostProbe
open ProspectaSpec.FFI.Codec
open ProspectaSpec.FFI.Extensions

def decodeExactRat (j : Json) (k : String) (default : ExactRat) : Except String ExactRat := do
  match getOptField? j k with
  | none => .ok default
  | some v =>
    if v.isNull then .ok default
    else
      match v.getNat? with
      | .ok n => .ok (mkRat n 100)
      | .error _ =>
        match v.getObjVal? "num", v.getObjVal? "den" with
        | .ok jn, .ok jd =>
          let n ← jn.getInt?
          let d ← jd.getNat?
          if d == 0 then .error s!"invalid exact_rat field {k}: denominator must be positive"
          else .ok (mkRat n d)
        | _, _ => .error s!"invalid exact_rat field: {k}"

def decodeMcqQuestion (j : Json) : Except String McqQuestion := do
  let id ← (← getRequiredField j "id").getStr?
  let prompt ← (← getRequiredField j "prompt").getStr?
  let options ← decodeStrList (← getRequiredField j "options")
  .ok { id := id, prompt := prompt, options := options }

def encodeCompiledQuestion (cq : CompiledQuestion) : Json :=
  Json.mkObj [
    ("id", Json.str cq.id),
    ("prompt", Json.str cq.prompt),
    ("options", Json.arr (cq.options.map Json.str).toArray),
    ("has_unmentioned", Json.bool cq.hasUnmentioned),
    ("has_needs_analysis", Json.bool cq.hasNeedsAnalysis)
  ]

def decodeQuestionAnswer (j : Json) : Except String QuestionAnswer := do
  let qid ← (← getRequiredField j "question_id").getStr?
  let opt ← (← getRequiredField j "chosen_option").getStr?
  let conf ← decodeExactRat j "confidence_pct" (mkRat 0 100)
  let needsP ← decodeExactRat j "needs_analysis_pct" (mkRat 0 100)
  let ent ← decodeExactRat j "entropy_pct" (mkRat 0 100)
  .ok {
    questionId := qid
    chosenOption := opt
    confidence := conf
    needsAnalysisProb := needsP
    entropy := ent
  }

def decodeEpochAnswer (j : Json) : Except String EpochAnswer := do
  let key ← (← getRequiredField j "epoch_key").getStr?
  let ansArr ← (← getRequiredField j "answers").getArr?
  let answers ← ansArr.toList.mapM decodeQuestionAnswer
  let clueStr ← match getOptField? j "unlisted_clue" with
    | none => .ok "NONE"
    | some v => if v.isNull then .ok "NONE" else v.getStr?
  let clue ← match UnlistedClueFlag.ofString? clueStr with
    | some c => .ok c
    | none => .error s!"invalid unlisted_clue: {clueStr}"
  .ok { epochKey := key, answers := answers, unlistedClue := clue }

@[export prospecta_lean_ghost_probe_compile_json]
def ghostProbeCompileJson (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error e => Extensions.errJson s!"json parse error: {e}"
  | .ok j =>
    let res : Except String Json := do
      let qsArr ← match getOptField? j "questions" with
        | none => .ok #[]
        | some v => v.getArr?
      let qs ← qsArr.toList.mapM decodeMcqQuestion
      let cp := compileProbe { questions := qs }
      .ok (Json.mkObj [
        ("status", Json.str "ok"),
        ("has_unlisted_clue", Json.bool cp.hasUnlistedClue),
        ("questions", Json.arr (cp.questions.map encodeCompiledQuestion).toArray)
      ])
    match res with
    | .ok out => out.compress
    | .error e => Extensions.errJson e

@[export prospecta_lean_ghost_probe_escalate_json]
def ghostProbeEscalateJson (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error e => Extensions.errJson s!"json parse error: {e}"
  | .ok j =>
    let res : Except String Json := do
      let needsT ← decodeExactRat j "needs_analysis_threshold_pct" defaultNeedsAnalysisThreshold
      let entT ← decodeExactRat j "entropy_threshold_pct" defaultEntropyThreshold
      let epArr ← (← getRequiredField j "epoch_answers").getArr?
      let eps ← epArr.toList.mapM decodeEpochAnswer
      let escalated := evaluateEscalation needsT entT eps
      let enc := escalated.map fun (k, rs) =>
        Json.mkObj [
          ("epoch_key", Json.str k),
          ("reasons", Json.arr (rs.map (fun r => Json.str r.toString)).toArray)
        ]
      .ok (Json.mkObj [
        ("status", Json.str "ok"),
        ("escalated", Json.arr enc.toArray)
      ])
    match res with
    | .ok out => out.compress
    | .error e => Extensions.errJson e

@[export prospecta_lean_ghost_can_see_epoch_json]
def ghostCanSeeEpochJson (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error e => Extensions.errJson s!"json parse error: {e}"
  | .ok j =>
    let res : Except String Json := do
      let acl ← decodeAclFilter (← getRequiredField j "acl")
      let scope ← decodeScope (← getRequiredField j "scope")
      let standingStr ← (← getRequiredField j "standing").getStr?
      let standing ← match Standing.ofString? standingStr with
        | some s => .ok s
        | none => .error s!"invalid standing: {standingStr}"
      let provArr ← match getOptField? j "provenance" with
        | none => .ok #[]
        | some v => v.getArr?
      let prov ← provArr.toList.mapM fun pj => do
        let sk ← (← getRequiredField pj "source_key").getStr?
        let ch ← match getOptField? pj "content_hash" with
          | none => .ok ""
          | some v => if v.isNull then .ok "" else v.getStr?
        .ok { sourceKey := sk, contentHash := ch : ProvenanceRef }
      let retracted ← match getOptField? j "retracted_sources" with
        | none => .ok []
        | some v => decodeStrList v
      let epRec : EpochAccessRecord := {
        epochKey := "epoch"
        scope := scope
        item := { id := "epoch", standing := standing, provenance := prov }
      }
      .ok (Json.mkObj [
        ("status", Json.str "ok"),
        ("allowed", Json.bool (canGhostSeeEpoch acl retracted epRec))
      ])
    match res with
    | .ok out => out.compress
    | .error e => Extensions.errJson e

end ProspectaSpec.FFI.GhostProbe

end
