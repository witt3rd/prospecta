module

public import LeanJson.Compat
public import ProspectaSpec.ExactRat
public import ProspectaSpec.GhostProbe.Types
public import ProspectaSpec.FFI.Codec

@[expose] public section

namespace ProspectaSpec.FFI.GhostProbe

open LeanJson.Compat (Json)
open ProspectaSpec (ExactRat)
open ProspectaSpec.GhostProbe
open ProspectaSpec.FFI.Codec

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

end ProspectaSpec.FFI.GhostProbe

end
