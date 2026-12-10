module

public import Lean.Data.Json
public import Std.Data.HashMap
public import Std.Data.HashSet
public import ProspectaSpec.Basic
public import ProspectaSpec.Stages.Types

namespace ProspectaSpec.FFI.Stages

open Lean (Json)
open ProspectaSpec
open ProspectaSpec.Cited
open ProspectaSpec.Stages

/-! ## JSON helpers -/

private def getRequiredField (j : Json) (k : String) : Except String Json :=
  j.getObjVal? k

private def getOptField? (j : Json) (k : String) : Option Json :=
  match j.getObjVal? k with
  | .ok v => if v.isNull then none else some v
  | .error _ => none

private def decodeStrList (j : Json) : Except String (List String) := do
  let arr ← j.getArr?
  let mut out : List String := []
  for v in arr do
    out := out ++ [← v.getStr?]
  .ok out

private def decodeNatList (j : Json) : Except String (List Nat) := do
  let arr ← j.getArr?
  let mut out : List Nat := []
  for v in arr do
    out := out ++ [← v.getNat?]
  .ok out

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

private def errJson (msg : String) : String :=
  (Json.mkObj [("ok", Json.bool false), ("error", Json.str msg)]).compress

/-! ## `recall_config` JSON parser & validator -/

private def checkAllowedKeys (sectionName : String) (allowed : List String) (obj : List (String × Json)) :
    Except RecallConfigError Unit := do
  for (k, _) in obj do
    if !allowed.contains k then
      if sectionName == "" then
        throw (.unknownKey k)
      else
        throw (.invalidSection sectionName)

private def jsonToBoolWithDefault (field : String) (defaultVal : Bool) (j : Json) :
    Except RecallConfigError Bool :=
  match j with
  | .null => .ok defaultVal
  | .bool b => .ok b
  | _ => .error (.invalidBool field)

private def jsonToOptInt (field : String) (floor : Int) (j : Json) :
    Except RecallConfigError (Option Int) :=
  match j with
  | .null => .ok none
  | .num n =>
    if n.exponent == 0 then .ok (some n.mantissa)
    else .error (.invalidIntFloor field floor)
  | _ => .error (.invalidIntFloor field floor)

private def jsonToOptRat (err : RecallConfigError) (j : Json) :
    Except RecallConfigError (Option ExactRat) :=
  match j with
  | .null => .ok none
  | .num n =>
    if n.exponent == 0 then .ok (some (ExactRat.ofInt n.mantissa))
    else .ok (some { num := n.mantissa, den := 10 ^ n.exponent, den_pos := Nat.pow_pos (by decide) })
  | .obj _ =>
    match decodeExactRat j with
    | .ok r => .ok (some r)
    | .error _ => .error err
  | _ => .error err

private def jsonToOptStr (field : String) (j : Json) :
    Except RecallConfigError (Option String) :=
  match j with
  | .null => .ok none
  | .str s => .ok (some s)
  | _ => .error (.emptyModelString field)

private def parseModelsSection (j : Json) : Except RecallConfigError ModelsConfig := do
  match j with
  | .null => .ok {}
  | .obj m =>
    let entries := m.toList
    checkAllowedKeys "models" ["decision_model", "query_writer_model"] entries
    let dm ← match entries.find? (·.1 == "decision_model") with
      | none => .ok none
      | some (_, v) => jsonToOptStr "decision_model" v
    let qwm ← match entries.find? (·.1 == "query_writer_model") with
      | none => .ok none
      | some (_, v) => jsonToOptStr "query_writer_model" v
    .ok { decisionModel := dm, queryWriterModel := qwm }
  | _ => .error (.invalidSection "models")

private def parseStage3Section (j : Json) : Except RecallConfigError Stage3Config := do
  match j with
  | .null => .ok {}
  | .obj m =>
    let entries := m.toList
    checkAllowedKeys "stage3_sufficiency" ["enabled", "threshold"] entries
    let en ← match entries.find? (·.1 == "enabled") with
      | none => .ok false
      | some (_, v) => jsonToBoolWithDefault "stage3_sufficiency.enabled" false v
    let thr ← match entries.find? (·.1 == "threshold") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidUnitInterval "stage3_sufficiency.threshold") v
    .ok { enabled := en, threshold := thr }
  | _ => .error (.invalidSection "stage3_sufficiency")

private def parseStage0Section (j : Json) : Except RecallConfigError Stage0Config := do
  match j with
  | .null => .ok {}
  | .obj m =>
    let entries := m.toList
    checkAllowedKeys "stage0_gate" ["enabled", "needs_memory_threshold"] entries
    let en ← match entries.find? (·.1 == "enabled") with
      | none => .ok true
      | some (_, v) => jsonToBoolWithDefault "stage0_gate.enabled" true v
    let thr ← match entries.find? (·.1 == "needs_memory_threshold") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidUnitInterval "stage0_gate.needs_memory_threshold") v
    .ok { enabled := en, needsMemoryThreshold := thr }
  | _ => .error (.invalidSection "stage0_gate")

private def parseExpansionSection (j : Json) : Except RecallConfigError ExpansionConfig := do
  match j with
  | .null => .ok {}
  | .obj m =>
    let entries := m.toList
    checkAllowedKeys "expansion"
      ["max_searches", "max_concurrency", "deadline_s", "max_tokens", "fallback_min_rel", "near_copy_cosine"]
      entries
    let ms ← match entries.find? (·.1 == "max_searches") with
      | none => .ok none
      | some (_, v) => jsonToOptInt "expansion.max_searches" 1 v
    let mc ← match entries.find? (·.1 == "max_concurrency") with
      | none => .ok none
      | some (_, v) => jsonToOptInt "expansion.max_concurrency" 1 v
    let dl ← match entries.find? (·.1 == "deadline_s") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidPositiveNum "expansion.deadline_s") v
    let mt ← match entries.find? (·.1 == "max_tokens") with
      | none => .ok none
      | some (_, v) => jsonToOptInt "expansion.max_tokens" 0 v
    let fmr ← match entries.find? (·.1 == "fallback_min_rel") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidUnitInterval "expansion.fallback_min_rel") v
    let ncc ← match entries.find? (·.1 == "near_copy_cosine") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidHalfOpenUnitInterval "expansion.near_copy_cosine") v
    .ok {
      maxSearches := ms
      maxConcurrency := mc
      deadlineS := dl
      maxTokens := mt
      fallbackMinRel := fmr
      nearCopyCosine := ncc
    }
  | _ => .error (.invalidSection "expansion")

private def parseRerankSection (j : Json) : Except RecallConfigError RerankConfig := do
  match j with
  | .null => .ok {}
  | .obj m =>
    let entries := m.toList
    checkAllowedKeys "rerank" rerankKeys entries
    let en ← match entries.find? (·.1 == "enabled") with
      | none => .ok false
      | some (_, v) => jsonToBoolWithDefault "rerank.enabled" false v
    let st ← match entries.find? (·.1 == "stage") with
      | none => .ok none
      | some (_, .null) => .ok none
      | some (_, .str s) => .ok (some s)
      | some (_, _) => .error (.invalidStage "<non-string>")
    let mdl ← match entries.find? (·.1 == "model") with
      | none => .ok none
      | some (_, v) => jsonToOptStr "model" v
    let topN ← match entries.find? (·.1 == "top_n") with
      | none => .ok none
      | some (_, v) => jsonToOptInt "rerank.top_n" 1 v
    let timeoutS ← match entries.find? (·.1 == "timeout_s") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidPositiveNum "rerank.timeout_s") v
    let retries ← match entries.find? (·.1 == "retries") with
      | none => .ok none
      | some (_, v) => jsonToOptInt "rerank.retries" 0 v
    let dedup ← match entries.find? (·.1 == "deduplicate_near_copies") with
      | none => .ok true
      | some (_, v) => jsonToBoolWithDefault "rerank.deduplicate_near_copies" true v
    let minScore ← match entries.find? (·.1 == "min_score") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidUnitInterval "min_score") v
    let minRelScore ← match entries.find? (·.1 == "min_rel_score") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidUnitInterval "min_rel_score") v
    .ok {
      enabled := en
      stage := st
      model := mdl
      topN := topN
      timeoutS := timeoutS
      retries := retries
      deduplicateNearCopies := dedup
      minScore := minScore
      minRelScore := minRelScore
    }
  | _ => .error (.invalidSection "rerank")

private def parseRawRecallConfig (j : Json) : Except RecallConfigError RecallConfig := do
  match j with
  | .obj m =>
    let entries := m.toList
    checkAllowedKeys "" recallConfigKeys entries
    let depth ← match entries.find? (·.1 == "depth") with
      | none => .ok none
      | some (_, .null) => .ok none
      | some (_, .str d) => .ok (some d)
      | some (_, _) => .error (.invalidDepth "<non-string>")
    let models ← match entries.find? (·.1 == "models") with
      | none => .ok {}
      | some (_, v) => parseModelsSection v
    let s3 ← match entries.find? (·.1 == "stage3_sufficiency") with
      | none => .ok {}
      | some (_, v) => parseStage3Section v
    let g0 ← match entries.find? (·.1 == "stage0_gate") with
      | none => .ok {}
      | some (_, v) => parseStage0Section v
    let exp ← match entries.find? (·.1 == "expansion") with
      | none => .ok {}
      | some (_, v) => parseExpansionSection v
    let rr ← match entries.find? (·.1 == "rerank") with
      | none => .ok {}
      | some (_, v) => parseRerankSection v
    validateRecallConfig {
      depth := depth
      models := models
      stage3Sufficiency := s3
      stage0Gate := g0
      expansion := exp
      rerank := rr
    }
  | _ => .error .notAnObject

/-! ## Exported C23 ABI entry points -/

/-- Validate a `recall_config` JSON payload (`prospecta/stages.py:validate_recall_config`).
    Request: `{"config": <json>}`
    Response: `{"ok": true, "valid": true}` or `{"ok": true, "valid": false, "error": "..."}`
    (or `{"ok": false, "error": "..."}` on malformed request JSON). -/
@[export prospecta_lean_stages_validate_recall_config]
public def leanStagesValidateRecallConfig (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    match getRequiredField req "config" with
    | .error err => errJson err
    | .ok rawConfig =>
      match parseRawRecallConfig rawConfig with
      | .ok _ =>
        (Json.mkObj [
          ("ok", Json.bool true),
          ("valid", Json.bool true)
        ]).compress
      | .error err =>
        (Json.mkObj [
          ("ok", Json.bool true),
          ("valid", Json.bool false),
          ("error", Json.str err.toString)
        ]).compress

private def wordSetFast (text : String) : Array String × Std.HashSet String := Id.run do
  let mut set : Std.HashSet String := {}
  let mut arr : Array String := #[]
  let mut cur : List Char := []
  for c in text.toList do
    if isWordChar c then
      cur := toLowerAscii c :: cur
    else if !cur.isEmpty then
      let tok := String.ofList cur.reverse
      cur := []
      if !set.contains tok then
        set := set.insert tok
        arr := arr.push tok
  if !cur.isEmpty then
    let tok := String.ofList cur.reverse
    if !set.contains tok then
      set := set.insert tok
      arr := arr.push tok
  return (arr, set)

private def jaccardExceedsFast (aArr : Array String) (bSet : Std.HashSet String) (threshold : ExactRat) : Bool :=
  if aArr.isEmpty || bSet.isEmpty then
    false
  else Id.run do
    let mut inter : Nat := 0
    for t in aArr do
      if bSet.contains t then
        inter := inter + 1
    let union := aArr.size + bSet.size - inter
    if union == 0 then
      return false
    -- threshold < inter / union  <=>  threshold.num * union < inter * threshold.den
    return decide (threshold.num * Int.ofNat union < Int.ofNat inter * Int.ofNat threshold.den)

private def prefixLen (n : Nat) (threshold : ExactRat) : Nat :=
  if threshold.num ≤ 0 then
    n
  else
    -- ceil(threshold * n): smallest k such that k * den >= num * n
    let numN : Int := threshold.num * Int.ofNat n
    let den : Int := Int.ofNat threshold.den
    let ceilVal : Int := (numN + den - 1) / den
    let raw : Int := Int.ofNat n - ceilVal + 1
    if raw < 1 then 1 else raw.toNat

private def deduplicateNearCopiesFast (texts : List String) (order : List Nat) (threshold : ExactRat) :
    List Nat × List (Nat × Nat) := Id.run do
  let textArr := texts.toArray
  let mut wordArrs : Std.HashMap Nat (Array String) := {}
  let mut wordSets : Std.HashMap Nat (Std.HashSet String) := {}
  let mut freq : Std.HashMap String Nat := {}
  for i in order do
    if !wordArrs.contains i then
      let txt := textArr[i]?.getD ""
      let (arr, set) := wordSetFast txt
      wordArrs := wordArrs.insert i arr
      wordSets := wordSets.insert i set
      for t in arr do
        freq := freq.insert t ((freq.getD t 0) + 1)
  let mut invIndex : Std.HashMap String (Array Nat) := {}
  let mut survivors : Array Nat := #[]
  let mut collapsed : Array (Nat × Nat) := #[]
  for i in order do
    let arr := wordArrs.getD i #[]
    if arr.isEmpty then
      survivors := survivors.push i
    else
      let ranked := arr.qsort fun a b =>
        let fa := freq.getD a 0
        let fb := freq.getD b 0
        if fa != fb then fa < fb else a < b
      let pLen := min ranked.size (prefixLen ranked.size threshold)
      let mut candSet : Std.HashSet Nat := {}
      let mut cands : Array Nat := #[]
      for k in [0:pLen] do
        let t := ranked[k]!
        for pos in invIndex.getD t #[] do
          if !candSet.contains pos then
            candSet := candSet.insert pos
            cands := cands.push pos
      let sortedCands := cands.qsort (· < ·)
      let mut twin? : Option Nat := none
      for pos in sortedCands do
        let s := survivors[pos]!
        let sSet := wordSets.getD s {}
        if jaccardExceedsFast arr sSet threshold then
          twin? := some s
          break
      match twin? with
      | some twin =>
        collapsed := collapsed.push (i, twin)
      | none =>
        let pos := survivors.size
        survivors := survivors.push i
        for k in [0:pLen] do
          let t := ranked[k]!
          invIndex := invIndex.insert t ((invIndex.getD t #[]).push pos)
  return (survivors.toList, collapsed.toList)

/-- Greedy near-copy deduplication over token Jaccard (`prospecta/stages.py:deduplicate_near_copies`).
    Request: `{"texts": [str, ...], "order": [nat, ...], "threshold": ExactRat | number | null}`
    Response: `{"ok": true, "survivors": [nat, ...], "collapsed": {"<idx>": <survivor_idx>, ...}}`
    or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_stages_deduplicate_near_copies]
public def leanStagesDeduplicateNearCopies (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let texts ← decodeStrList (← getRequiredField req "texts")
      let order ← decodeNatList (← getRequiredField req "order")
      let threshold := (← decodeOptExactRat req "threshold").getD defaultNearCopyJaccard
      let (survivors, collapsed) := deduplicateNearCopiesFast texts order threshold
      let collapsedJson := Json.mkObj (collapsed.map fun (k, v) => (ToString.toString k, Json.num ⟨Int.ofNat v, 0⟩))
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("survivors", Json.arr (survivors.map fun n => Json.num ⟨Int.ofNat n, 0⟩).toArray),
        ("collapsed", collapsedJson)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

end ProspectaSpec.FFI.Stages
