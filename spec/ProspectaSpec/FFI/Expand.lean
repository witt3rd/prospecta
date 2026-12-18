module

public import LeanJson.Compat
public import ProspectaSpec.Basic
public import ProspectaSpec.Expand.Terms
import ProspectaSpec.FFI.Codec

namespace ProspectaSpec.FFI.Expand

open LeanJson.Compat (Json)
open ProspectaSpec
open ProspectaSpec.Stages
open ProspectaSpec.Expand
open ProspectaSpec.FFI.Codec

/-! ## JSON decoding helpers -/

/-- Transitional binding for legacy clients; the engine calls Terms directly. -/
@[export prospecta_lean_expand_terms]
public def termProjection (raw : String) : String :=
  let result : Except String Json := do
    let obj ← Json.parse raw
    let token := (← decodeOptStr obj "token").getD ""
    match (← (obj.getObjValD "op").getStr?) with
    | "plain" => return Json.mkObj [("plain", .bool (Terms.plain token))]
    | "exact" => return Json.mkObj [("exact", optStrJson (Terms.exact (← decodeStrList (obj.getObjValD "terms"))))]
    | "scan" =>
      let ctx := Terms.scan token
      let list := fun (xs : List String) => Json.arr (xs.map Json.str).toArray
      return Json.mkObj [("quoted", list (ctx.quoted.map normTerm)), ("names", list (ctx.names.flatMap Terms.words)),
        ("verbatim", list ctx.verbatim)]
    | "keep" =>
      let ctx : Terms.Context := ⟨← decodeStrList (obj.getObjValD "quoted"), [], ← decodeStrList (obj.getObjValD "names")⟩
      return Json.mkObj [("keep", .bool (Terms.keep ctx token))]
    | _ => throw "unknown term operation"
  match result with
  | .ok j => j.compress
  | .error e => errJson e

private def decodeOptVecList (j : Json) : Except String (List (Option (List Int))) := do
  let arr ← j.getArr?
  let mut out : List (Option (List Int)) := []
  for v in arr do
    if v.isNull then
      out := out ++ [none]
    else
      out := out ++ [some (← decodeIntList v)]
  .ok out



private def decodeSimpleDate (j : Json) : Except String SimpleDate := do
  match j with
  | .str s =>
    match parseDay s false with
    | some d => .ok d
    | none => .error s!"invalid date string: {s}"
  | .obj _ =>
    let y ← (← getRequiredField j "year").getNat?
    let m ← (← getRequiredField j "month").getNat?
    let d ← (← getRequiredField j "day").getNat?
    let sd : SimpleDate := { year := y, month := m, day := d }
    if sd.isValid then .ok sd
    else .error s!"invalid SimpleDate: {y}-{m}-{d}"
  | _ => .error "expected SimpleDate object or YYYY-MM-DD string"

private def decodeSearchSpec (j : Json) : Except String SearchSpec := do
  let query ← (← getRequiredField j "query").getStr?
  let terms ← match getOptField? j "terms" with
    | none => .ok []
    | some v => decodeStrList v
  let dateFrom ← decodeOptStr j "date_from"
  let dateTo ← decodeOptStr j "date_to"
  .ok { query := query, terms := terms, dateFrom := dateFrom, dateTo := dateTo }

private def decodeGateDecision (j : Json) : Except String GateDecision := do
  let needsMemory ← decodeExactRat (← getRequiredField j "needs_memory")
  let skip := (← decodeOptBool j "skip").getD false
  let reason ← decodeOptStr j "reason"
  let model ← decodeOptStr j "model"
  let tokensIn ← decodeOptInt j "tokens_in"
  let tokensOut ← decodeOptInt j "tokens_out"
  let costUsd ← decodeOptExactRat j "cost_usd"
  .ok {
    needsMemory := needsMemory
    skip := skip
    reason := reason
    model := model
    tokensIn := tokensIn
    tokensOut := tokensOut
    costUsd := costUsd
  }

private def decodeRawDecisionInput (j : Json) : Except String RawDecisionInput := do
  let kind ← (← getRequiredField j "kind").getStr?
  match kind with
  | "decision" =>
    let d ← decodeGateDecision (← getRequiredField j "decision")
    .ok (.decision d)
  | "bool" =>
    let b ← (← getRequiredField j "value").getBool?
    .ok (.boolVal b)
  | "num" =>
    let isFinite := (← decodeOptBool j "is_finite").getD true
    if isFinite then
      let r ← decodeExactRat (← getRequiredField j "value")
      .ok (.numVal r true)
    else
      .ok (.numVal ExactRat.zero false)
  | "mapping" =>
    let isNum := (← decodeOptBool j "is_num").getD true
    let nm? ← if isNum then decodeOptExactRat j "needs_memory" else .ok none
    let skip := (← decodeOptBool j "skip").getD false
    let reason ← decodeOptStr j "reason"
    let model ← decodeOptStr j "model"
    let tokensIn ← decodeOptInt j "tokens_in"
    let tokensOut ← decodeOptInt j "tokens_out"
    let costUsd ← decodeOptExactRat j "cost_usd"
    .ok (.mappingVal nm? isNum skip reason model tokensIn tokensOut costUsd)
  | "invalid" =>
    let invKind := (← decodeOptStr j "invalid_kind").getD "unknown"
    .ok (.invalid invKind)
  | other => .error s!"unknown RawDecisionInput kind: {other}"

private def decodeMergeRecordInput (j : Json) : Except String MergeRecordInput := do
  let documentId ← (← getRequiredField j "document_id").getStr?
  let itemId ← decodeOptStr j "item_id"
  let source ← (← getRequiredField j "source").getStr?
  let originalChunk ← (← getRequiredField j "original_chunk").getStr?
  let score ← decodeExactRat (← getRequiredField j "score")
  let relevanceScore ← decodeOptExactRat j "relevance_score"
  let hasExactSnippet := (← decodeOptBool j "has_exact_snippet").getD false
  .ok {
    documentId := documentId
    itemId := itemId
    source := source
    originalChunk := originalChunk
    score := score
    relevanceScore := relevanceScore
    hasExactSnippet := hasExactSnippet
  }

private def decodePerSearch (j : Json) : Except String (List (Nat × List MergeRecordInput)) := do
  let obj ← j.getObj?
  let mut out : List (Nat × List MergeRecordInput) := []
  for (k, arrJ) in obj.toList do
    let some n := k.toNat?
      | throw s!"invalid search index key: {k}"
    let arr ← arrJ.getArr?
    let mut items : List MergeRecordInput := []
    for itJ in arr do
      items := items ++ [← decodeMergeRecordInput itJ]
    out := out ++ [(n, items)]
  .ok out

private def decodeVectorsMap (j : Json) : Except String (List (String × List Int)) := do
  let obj ← j.getObj?
  let mut out : List (String × List Int) := []
  for (k, vecJ) in obj.toList do
    out := out ++ [(k, ← decodeIntList vecJ)]
  .ok out

/-! ## JSON encoding helpers -/

private def searchSpecJson (s : SearchSpec) : Json :=
  Json.mkObj [
    ("query", Json.str s.query),
    ("terms", Json.arr (s.terms.map Json.str).toArray),
    ("date_from", optStrJson s.dateFrom),
    ("date_to", optStrJson s.dateTo)
  ]

private def gateDecisionJson (d : GateDecision) : Json :=
  Json.mkObj [
    ("needs_memory", exactRatJson d.needsMemory),
    ("skip", Json.bool d.skip),
    ("reason", optStrJson d.reason),
    ("model", optStrJson d.model),
    ("tokens_in", optIntJson d.tokensIn),
    ("tokens_out", optIntJson d.tokensOut),
    ("cost_usd", optExactRatJson d.costUsd)
  ]

private def mergedOutputJson (m : MergedOutput) : Json :=
  Json.mkObj [
    ("document_id", Json.str m.documentId),
    ("source", Json.str m.source),
    ("relevance_score", exactRatJson m.relevanceScore),
    ("found_by", Json.arr (m.foundBy.map fun n => Json.num ⟨Int.ofNat n, 0⟩).toArray),
    ("collapsed_ids", Json.arr (m.collapsedIds.map Json.str).toArray),
    ("collapsed_sources", Json.arr (m.collapsedSources.map Json.str).toArray)
  ]



/-! ## Exported C23 ABI entry points -/

/-- Validate and format a `(date_from, date_to)` window relative to `today`.
    Request: `{"date_from": str|null, "date_to": str|null, "today": SimpleDate|"YYYY-MM-DD"}`
    Response: `{"ok": true, "date_from": str|null, "date_to": str|null}` or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_expand_clean_window]
public def leanExpandCleanWindow (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let dateFrom ← decodeOptStr req "date_from"
      let dateTo ← decodeOptStr req "date_to"
      let today ← decodeSimpleDate (← getRequiredField req "today")
      let (df', dt') := cleanWindow dateFrom dateTo today
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("date_from", optStrJson df'),
        ("date_to", optStrJson dt')
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Normalize a verbatim search term (`prospecta/_expand.py:_norm`).
    Response: `{"ok": true, "norm": "..."}`. -/
@[export prospecta_lean_expand_norm_term]
public def leanExpandNormTerm (term : String) : String :=
  (Json.mkObj [
    ("ok", Json.bool true),
    ("norm", Json.str (normTerm term))
  ]).compress

/-- Enforce verbatim terms guard (`prospecta/_expand.py:guard_terms`).
    Request: `{"searches": [SearchSpec, ...], "verbatim_terms": [str, ...]}`
    Response: `{"ok": true, "searches": [SearchSpec, ...], "put_back": [str, ...]}` or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_expand_guard_terms]
public def leanExpandGuardTerms (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let arr ← (← getRequiredField req "searches").getArr?
      let mut searches : List SearchSpec := []
      for sj in arr do
        searches := searches ++ [← decodeSearchSpec sj]
      let verbatimTerms ← decodeStrList (← getRequiredField req "verbatim_terms")
      let (searches', putBack) := guardTerms searches verbatimTerms
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("searches", Json.arr (searches'.map searchSpecJson).toArray),
        ("put_back", Json.arr (putBack.map Json.str).toArray)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Normalize a Stage 0 gate decision (`prospecta/_expand.py:normalize_decision`).
    Response: `{"ok": true, "decision": GateDecision}` or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_expand_normalize_decision]
public def leanExpandNormalizeDecision (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let raw ← decodeRawDecisionInput req
      match normalizeDecision raw with
      | .ok d =>
        .ok (Json.mkObj [
          ("ok", Json.bool true),
          ("decision", gateDecisionJson d)
        ])
      | .error err => throw err
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Deduplicate records by meaning over exact integer vectors (`prospecta/stages.py:deduplicate_by_meaning`).
    Request: `{"vectors": [[int, ...]|null, ...], "order": [nat, ...], "threshold": ExactRat|null}`
    Response: `{"ok": true, "survivors": [nat, ...], "collapsed": [[nat, nat], ...]}` or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_expand_deduplicate_by_meaning]
public def leanExpandDeduplicateByMeaning (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let vectors ← decodeOptVecList (← getRequiredField req "vectors")
      let order ← decodeNatList (← getRequiredField req "order")
      let threshold := (← decodeOptExactRat req "threshold").getD defaultNearCopyCosine
      let (survivors, collapsed) := deduplicateByMeaning vectors order threshold
      let collJson := collapsed.map fun (i, twin) =>
        Json.arr #[Json.num ⟨Int.ofNat i, 0⟩, Json.num ⟨Int.ofNat twin, 0⟩]
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("survivors", Json.arr (survivors.map fun n => Json.num ⟨Int.ofNat n, 0⟩).toArray),
        ("collapsed", Json.arr collJson.toArray)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Merge per-search recalled records with Jaccard and optional meaning deduplication (`prospecta/_expand.py:merge_records`).
    Request: `{"per_search": {"<nat>": [MergeRecordInput, ...]}, "near_copy_jaccard": ExactRat|null, "vectors": {"<id>": [int, ...]}|null, "near_copy_cosine": ExactRat|null}`
    Response: `{"ok": true, "records": [MergedOutput, ...]}` or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_expand_merge_records]
public def leanExpandMergeRecords (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let perSearch ← decodePerSearch (← getRequiredField req "per_search")
      let nearCopyJaccard := (← decodeOptExactRat req "near_copy_jaccard").getD defaultNearCopyJaccard
      let vectors? ← match getOptField? req "vectors" with
        | none => .ok none
        | some v => (decodeVectorsMap v).map some
      let nearCopyCosine := (← decodeOptExactRat req "near_copy_cosine").getD defaultNearCopyCosine
      let merged := mergeRecords perSearch nearCopyJaccard vectors? nearCopyCosine
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("records", Json.arr (merged.map mergedOutputJson).toArray)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

end ProspectaSpec.FFI.Expand
