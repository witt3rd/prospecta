module

public import Lean.Data.Json
public import ProspectaSpec.Fusion.Types

section

namespace ProspectaSpec.FFI.Fusion

open Lean (Json)
open ProspectaSpec
open ProspectaSpec.Fusion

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

private def decodeCandidate (j : Json) : Except String Candidate := do
  let documentId ← (← getRequiredField j "document_id").getStr?
  let itemId? ← decodeOptStr j "item_id"
  let source ← (← getRequiredField j "source").getStr?
  let channel ← (← getRequiredField j "channel").getStr?
  let rank ← (← getRequiredField j "rank").getNat?
  let score := (← decodeOptExactRat j "score").getD ExactRat.zero
  let evidence? ← decodeOptStr j "evidence"
  .ok {
    documentId := documentId
    itemId := itemId?
    source := source
    channel := channel
    rank := rank
    score := score
    evidence := evidence?
  }

private def decodeChannelLists (j : Json) : Except String (List (String × List Candidate)) := do
  let obj ← j.getObj?
  let mut out : List (String × List Candidate) := []
  for (channel, arrJ) in obj.toList do
    let arr ← arrJ.getArr?
    let mut cands : List Candidate := []
    for cj in arr do
      cands := cands ++ [← decodeCandidate cj]
    out := out ++ [(channel, cands)]
  .ok out

private def decodeWeights (j : Json) : Except String (List (String × ExactRat)) := do
  let obj ← j.getObj?
  let mut out : List (String × ExactRat) := []
  for (channel, wJ) in obj.toList do
    out := out ++ [(channel, ← decodeExactRat wJ)]
  .ok out

/-! ## JSON encoding helpers -/

private def optStrJson : Option String → Json
  | none => Json.null
  | some s => Json.str s

private def exactRatJson (r : ExactRat) : Json :=
  Json.mkObj [
    ("num", Json.num ⟨r.num, 0⟩),
    ("den", Json.num ⟨Int.ofNat r.den, 0⟩)
  ]

private def candidateJson (c : Candidate) : Json :=
  Json.mkObj [
    ("document_id", Json.str c.documentId),
    ("item_id", optStrJson c.itemId),
    ("source", Json.str c.source),
    ("channel", Json.str c.channel),
    ("rank", Json.num ⟨Int.ofNat c.rank, 0⟩),
    ("score", exactRatJson c.score),
    ("evidence", optStrJson c.evidence)
  ]

private def fusedDocJson (f : FusedDoc) : Json :=
  Json.mkObj [
    ("document_id", Json.str f.documentId),
    ("source", Json.str f.source),
    ("score", exactRatJson f.score),
    ("best", candidateJson f.best),
    ("ranks", Json.mkObj (f.ranks.map fun (ch, r) => (ch, Json.num ⟨Int.ofNat r, 0⟩))),
    ("scores", Json.mkObj (f.scores.map fun (ch, s) => (ch, exactRatJson s)))
  ]

/-! ## Pure JSON entry point and C23 ABI exports -/

public def fuseJson (reqJson : String) : String :=
  let resp : Json :=
    match Json.parse reqJson with
    | .error err =>
      Json.mkObj [("status", Json.str "error"), ("error", Json.str s!"json parse error: {err}")]
    | .ok req =>
      let res : Except String Json := do
        let lists ← decodeChannelLists (← getRequiredField req "lists")
        let weights ← decodeWeights (← getRequiredField req "weights")
        let k := (← decodeOptNat req "k").getD defaultRrfK
        let pool? ← decodeOptNat req "pool"
        let fused := fuse lists weights k pool?
        .ok (Json.mkObj [
          ("status", Json.str "ok"),
          ("fused", Json.arr (fused.map fusedDocJson).toArray)
        ])
      match res with
      | .ok j => j
      | .error err =>
        Json.mkObj [("status", Json.str "error"), ("error", Json.str err)]
  resp.compress

@[export prospecta_lean_fusion_fuse_json]
public def leanFusionFuseJson (reqJson : String) : String :=
  fuseJson reqJson

@[export prospecta_lean_fusion_default_rrf_k]
public def leanFusionDefaultRrfK (_ : Unit) : UInt32 :=
  UInt32.ofNat defaultRrfK

end ProspectaSpec.FFI.Fusion
