module

public import Lean.Data.Json
public import ProspectaSpec.SourceContract.Types

namespace ProspectaSpec.FFI.SourceContract

open Lean (Json)
open ProspectaSpec
open ProspectaSpec.SourceContract

/-! ## JSON decoding & encoding helpers -/

private def getOptField? (j : Json) (k : String) : Option Json :=
  match j.getObjVal? k with
  | .ok v => if v.isNull then none else some v
  | .error _ => none

private def decodeOptStr (j : Json) (k : String) : Except String (Option String) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getStr?.map some

private def decodeStrList (j : Json) : Except String (List String) := do
  let arr ← j.getArr?
  let mut out : List String := []
  for v in arr do
    out := out ++ [← v.getStr?]
  .ok out

private def optStrJson : Option String → Json
  | none => Json.null
  | some s => Json.str s

private def errJson (msg : String) : String :=
  (Json.mkObj [("ok", Json.bool false), ("error", Json.str msg)]).compress

private def sourceConfigJson (cfg : SourceConfig) : Json :=
  Json.mkObj [
    ("schema", Json.str cfg.schema),
    ("views", Json.arr (cfg.views.map Json.str).toArray)
  ]

private def decodeHostEntry (j : Json) : Except String (HostRow × Option String) := do
  let kind ← (← j.getObjVal? "kind").getStr?
  let project ← decodeOptStr j "project"
  let recordId ← (← j.getObjVal? "record_id").getStr?
  let revision ← (← j.getObjVal? "revision").getStr?
  let deleted ← match getOptField? j "deleted" with
    | none => .ok false
    | some v => v.getBool?
  let haveRev? ← decodeOptStr j "have_rev"
  .ok ({
    kind := kind
    project := project
    recordId := recordId
    revision := revision
    deleted := deleted
  }, haveRev?)

private def decodeUnmatchedEntry (j : Json) : Except String (String × String × Option String) := do
  let recordId ← (← j.getObjVal? "record_id").getStr?
  let haveRev ← (← j.getObjVal? "have_rev").getStr?
  let docRev? ← decodeOptStr j "doc_rev"
  .ok (recordId, haveRev, docRev?)

/-! ## Exported C23 ABI entry points -/

/-- Clamp requested indexing concurrency to `[1, maxIndexConcurrency]` (`1..32`). -/
@[export prospecta_lean_source_clamp_concurrency]
public def leanClampConcurrency (n : Int64) : UInt32 :=
  UInt32.ofNat (clampConcurrency n.toInt)

/-- Validate a SQL identifier (`^[A-Za-z_][A-Za-z0-9_]{0,62}$`): `1` = valid, `0` = invalid. -/
@[export prospecta_lean_source_is_valid_ident]
public def leanIsValidIdent (s : String) : UInt8 :=
  if isValidIdent s then 1 else 0

/-- Validate a bank identifier (`^[a-zA-Z0-9_-]{1,63}$`): `1` = valid, `0` = invalid. -/
@[export prospecta_lean_source_is_valid_bank_id]
public def leanIsValidBankId (s : String) : UInt8 :=
  if isValidBankId s then 1 else 0

/-- Validate a `SourceConfig` from JSON.
    Request: `{"schema": str, "views": [str, ...] | null}` (omitted/null `views` defaults to `["records"]`).
    Response: `{"ok": true, "config": {"schema": str, "views": [str, ...]}}` or `{"ok": false, "error": str}`. -/
@[export prospecta_lean_source_validate_config]
public def leanValidateSourceConfig (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let schema ← (← req.getObjVal? "schema").getStr?
      let views ← match getOptField? req "views" with
        | none => .ok defaultViews
        | some v => decodeStrList v
      let cfg : SourceConfig := { schema := schema, views := views }
      match validateSourceConfig cfg with
      | .ok validCfg =>
        .ok (Json.mkObj [
          ("ok", Json.bool true),
          ("config", sourceConfigJson validCfg)
        ])
      | .error err =>
        .ok (Json.mkObj [
          ("ok", Json.bool false),
          ("error", Json.str err.toString)
        ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Construct and validate `SourceConfig` from environment-style inputs.
    Request: `{"schema": str | null, "views": [str, ...] | null}`.
    Response: `{"ok": true, "config": {"schema": str, "views": [str, ...]} | null}`
    or `{"ok": false, "error": str}`. -/
@[export prospecta_lean_source_config_from_env]
public def leanSourceConfigFromEnv (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let schemaRaw? ← decodeOptStr req "schema"
      let viewsRaw ← match getOptField? req "views" with
        | none => .ok []
        | some v => decodeStrList v
      match sourceConfigFromEnv schemaRaw? viewsRaw with
      | none =>
        .ok (Json.mkObj [
          ("ok", Json.bool true),
          ("config", Json.null)
        ])
      | some (.ok validCfg) =>
        .ok (Json.mkObj [
          ("ok", Json.bool true),
          ("config", sourceConfigJson validCfg)
        ])
      | some (.error err) =>
        .ok (Json.mkObj [
          ("ok", Json.bool false),
          ("error", Json.str err.toString)
        ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Compute `documentRecordId` for `(project, title)`.
    Response: `{"ok": true, "record_id": "doc:[...]"}`. -/
@[export prospecta_lean_source_document_record_id]
public def leanDocumentRecordId (project title : String) : String :=
  (Json.mkObj [
    ("ok", Json.bool true),
    ("record_id", Json.str (documentRecordId project title))
  ]).compress

/-- Build `refMetadata` key-value pairs from a source record JSON object.
    Request: `{"kind": str, "record_id": str, "revision": str, "person": str?, "project": str?, "audience_key": str?, "created_date": str?}`.
    Response: `{"ok": true, "metadata": {...}}` or `{"ok": false, "error": str}`. -/
@[export prospecta_lean_source_ref_metadata]
public def leanRefMetadata (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let kind ← (← req.getObjVal? "kind").getStr?
      let recordId ← (← req.getObjVal? "record_id").getStr?
      let revision ← (← req.getObjVal? "revision").getStr?
      let person ← decodeOptStr req "person"
      let project ← decodeOptStr req "project"
      let audienceKey ← decodeOptStr req "audience_key"
      let createdDate ← decodeOptStr req "created_date"
      let kvs := refMetadata kind recordId revision person project audienceKey createdDate
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("metadata", Json.mkObj (kvs.map fun (k, v) => (k, Json.str v)))
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Tally coverage for a single `(kind, project)` bucket.
    Request: `{"kind": str, "project": str?, "host_entries": [...], "unmatched_derived": [...]}`.
    Response: `{"ok": true, "coverage": {"kind": str, "project": str?, "live": nat, "indexed": nat, "missing": [str, ...], "stale": [str, ...], "orphaned": [str, ...]}}`. -/
@[export prospecta_lean_source_tally_coverage]
public def leanTallyCoverage (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let kind ← (← req.getObjVal? "kind").getStr?
      let project ← decodeOptStr req "project"
      let hostArr ← match getOptField? req "host_entries" with
        | none => .ok #[]
        | some v => v.getArr?
      let mut hostEntries : List (HostRow × Option String) := []
      for hj in hostArr do
        hostEntries := hostEntries ++ [← decodeHostEntry hj]
      let unmArr ← match getOptField? req "unmatched_derived" with
        | none => .ok #[]
        | some v => v.getArr?
      let mut unmatched : List (String × String × Option String) := []
      for uj in unmArr do
        unmatched := unmatched ++ [← decodeUnmatchedEntry uj]
      let cov := tallyCoverage kind project hostEntries unmatched
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("coverage", Json.mkObj [
          ("kind", Json.str cov.kind),
          ("project", optStrJson cov.project),
          ("live", Json.num ⟨Int.ofNat cov.live, 0⟩),
          ("indexed", Json.num ⟨Int.ofNat cov.indexed, 0⟩),
          ("missing", Json.arr (cov.missing.map Json.str).toArray),
          ("stale", Json.arr (cov.stale.map Json.str).toArray),
          ("orphaned", Json.arr (cov.orphaned.map Json.str).toArray)
        ])
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

end ProspectaSpec.FFI.SourceContract
