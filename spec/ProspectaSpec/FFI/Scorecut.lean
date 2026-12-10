module

public import Lean.Data.Json
public import ProspectaSpec.Basic
public import ProspectaSpec.Scorecut.Types

@[expose] public section

namespace ProspectaSpec.FFI.Scorecut

open Lean (Json)
open ProspectaSpec
open ProspectaSpec.Scorecut

def parseDepthOpt (depth : Int64) : Except String (Option RecallDepth) :=
  match depth.toInt with
  | -1 => .ok none
  | 0 => .ok (some .standard)
  | 1 => .ok (some .deep)
  | other => .error s!"invalid depth code: {other}"

def depthToInt32 : RecallDepth → Int32
  | .standard => 0
  | .deep => 1

def parseExactRatJson (j : Json) : Except String ExactRat := do
  let num ← (← j.getObjVal? "num").getInt?
  let den ← (← j.getObjVal? "den").getNat?
  if h : den > 0 then
    .ok { num := num, den := den, den_pos := h }
  else
    .error s!"ExactRat denominator must be > 0, got {den}"

def exactRatJson (r : ExactRat) : Json :=
  Json.mkObj [
    ("num", Json.num ⟨r.num, 0⟩),
    ("den", Json.num ⟨Int.ofNat r.den, 0⟩)
  ]

def decodeDepthOptField (j : Json) (k : String) : Except String (Option RecallDepth) :=
  match j.getObjVal? k with
  | .error _ => .ok none
  | .ok v =>
    if v.isNull then .ok none
    else do
      let s ← v.getStr?
      match RecallDepth.ofString? s with
      | some d => .ok (some d)
      | none => .error s!"invalid RecallDepth: {s}"

def decodeExactRatOptField (j : Json) (k : String) : Except String (Option ExactRat) :=
  match j.getObjVal? k with
  | .error _ => .ok none
  | .ok v =>
    if v.isNull then .ok none
    else (parseExactRatJson v).map some

/-- Scalar token estimate for a character length (`prospecta/_scorecut.py:estimate_tokens`). -/
@[export prospecta_lean_scorecut_estimate_tokens_len]
def leanEstimateTokensLen (charLen : UInt64) : UInt64 :=
  UInt64.ofNat (estimateTokensFromLen charLen.toNat)

/-- Resolve recall depth: returns 0 (`standard`), 1 (`deep`), or `-1` on invalid code.
    Inputs use `-1` for `none`, `0` for `standard`, `1` for `deep`. -/
@[export prospecta_lean_scorecut_resolve_depth]
def leanResolveDepth (depth cfgDepth : Int32) : Int32 :=
  match parseDepthOpt (Int64.ofInt depth.toInt), parseDepthOpt (Int64.ofInt cfgDepth.toInt) with
  | .ok d?, .ok cd? => depthToInt32 (resolveDepth d? cd?)
  | _, _ => -1

/-- JSON-in/JSON-out `pool_min_rel`.
    Request: `{"depth": "standard"|"deep"|null, "cfg_explicit": {"num": int, "den": nat}|null, "cfg_depth": "standard"|"deep"|null}`
    Response: `{"status": "ok", "pool_min_rel": {"num": int, "den": nat}}` or `{"status": "error", "error": str}`. -/
@[export prospecta_lean_scorecut_pool_min_rel_json]
def leanPoolMinRelJson (reqStr : String) : String :=
  let res : Except String Json := do
    let req ← Json.parse reqStr
    let depth? ← decodeDepthOptField req "depth"
    let cfgExplicit? ← decodeExactRatOptField req "cfg_explicit"
    let cfgDepth? ← decodeDepthOptField req "cfg_depth"
    let r := poolMinRel depth? cfgExplicit? cfgDepth?
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("pool_min_rel", exactRatJson r)
    ])
  match res with
  | .ok j => j.compress
  | .error e => (Json.mkObj [("status", Json.str "error"), ("error", Json.str e)]).compress

/-- JSON-in/JSON-out `rel_cut`.
    Request: `{"rel": {"num": int, "den": nat}, "items": [{"id": str, "score": {"num": int, "den": nat}}, ...]}`
    Response: `{"status": "ok", "kept_ids": [str, ...]}` or `{"status": "error", "error": str}`. -/
@[export prospecta_lean_scorecut_rel_cut_json]
def leanRelCutJson (reqStr : String) : String :=
  let res : Except String Json := do
    let req ← Json.parse reqStr
    let rel ← parseExactRatJson (← req.getObjVal? "rel")
    let itemsArr ← (← req.getObjVal? "items").getArr?
    let mut items : List (String × ExactRat) := []
    for item in itemsArr do
      let id ← (← item.getObjVal? "id").getStr?
      let score ← parseExactRatJson (← item.getObjVal? "score")
      items := items ++ [(id, score)]
    let kept := relCut Prod.snd rel items
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("kept_ids", Json.arr (kept.map (fun (id, _) => Json.str id)).toArray)
    ])
  match res with
  | .ok j => j.compress
  | .error e => (Json.mkObj [("status", Json.str "error"), ("error", Json.str e)]).compress

/-- JSON-in/JSON-out `split_batches`.
    Request: `{"budget_tokens": nat, "items": [{"id": str, "char_len": nat}, ...]}`
    Response: `{"status": "ok", "batches": [[str, ...], ...]}` or `{"status": "error", "error": str}`. -/
@[export prospecta_lean_scorecut_split_batches_json]
def leanSplitBatchesJson (reqStr : String) : String :=
  let res : Except String Json := do
    let req ← Json.parse reqStr
    let budget ← (← req.getObjVal? "budget_tokens").getNat?
    let itemsArr ← (← req.getObjVal? "items").getArr?
    let mut items : List (String × Nat) := []
    for item in itemsArr do
      let id ← (← item.getObjVal? "id").getStr?
      let charLen ← (← item.getObjVal? "char_len").getNat?
      items := items ++ [(id, charLen)]
    let batches := splitBatches (fun (_, len) => estimateTokensFromLen len) budget items
    let batchesJson := batches.map fun batch =>
      Json.arr (batch.map (fun (id, _) => Json.str id)).toArray
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("batches", Json.arr batchesJson.toArray)
    ])
  match res with
  | .ok j => j.compress
  | .error e => (Json.mkObj [("status", Json.str "error"), ("error", Json.str e)]).compress

end ProspectaSpec.FFI.Scorecut

end
