module

public import LeanJson.Compat
public import ProspectaSpec.FiltersIgnore.Types
import ProspectaSpec.FFI.Codec
import ProspectaSpec.Retain.Frontmatter

namespace ProspectaSpec.FFI.FiltersIgnore

open LeanJson.Compat (Json)
open ProspectaSpec
open ProspectaSpec.Expand
open ProspectaSpec.FiltersIgnore
open ProspectaSpec.FFI.Codec

/-! ## JSON decoding helpers -/

private def decodeTaggedDate? (j : Json) : Option SimpleDate :=
  match j.getObjVal? "__date__" with
  | .error _ => none
  | .ok dj =>
    match (dj.getObjVal? "year").bind Json.getNat?,
          (dj.getObjVal? "month").bind Json.getNat?,
          (dj.getObjVal? "day").bind Json.getNat? with
    | .ok y, .ok m, .ok d => some { year := y, month := m, day := d }
    | _, _, _ => none

private def jsonToScalarValue : Json → ScalarValue
  | .null => .null
  | .bool b => .bool b
  | .num n =>
    if n.exponent == 0 then .int n.mantissa
    else .str n.toString
  | .str s => .str s
  | j@(.obj _) =>
    match decodeTaggedDate? j with
    | some d => .date d
    | none => .mapping
  | .arr _ => .mapping

private def jsonToFilterValue : Json → FilterValue
  | .arr arr => .list (arr.toList.map jsonToScalarValue)
  | other => .scalar (jsonToScalarValue other)

private def decodeFilterSource (j : Json) : Except String FilterSource :=
  match j with
  | .null => .ok []
  | .obj m =>
    .ok (m.toList.map fun (k, v) => (k, jsonToFilterValue v))
  | _ => .error "expected JSON object or null for FilterSource"

private def decodeFilterSourceOptField (j : Json) (k : String) : Except String FilterSource :=
  match j.getObjVal? k with
  | .error _ => .ok []
  | .ok v => decodeFilterSource v

/-! ## JSON encoding helpers -/

private def scalarValueToJson : ScalarValue → Json
  | .null => Json.null
  | .bool b => Json.bool b
  | .int n => Json.num ⟨n, 0⟩
  | .str s => Json.str s
  | .date d => Json.str d.toIso
  | .mapping => Json.mkObj []

private def filterValueToJson : FilterValue → Json
  | .scalar v => scalarValueToJson v
  | .list xs => Json.arr (xs.map scalarValueToJson).toArray

private def filterSourceToJson (src : FilterSource) : Json :=
  Json.mkObj (src.map fun (k, v) => (k, filterValueToJson v))

/-! ## Exported C23 ABI entry points -/

/-- Coerce a JSON-encoded `FilterValue` to an ISO `YYYY-MM-DD` date string (or `null`).
    Request: `{"value": <json>}`
    Response: `{"ok": true, "date": "YYYY-MM-DD" | null}` or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_coerce_date]
public def leanCoerceDate (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    match req.getObjVal? "value" with
    | .error err => errJson err
    | .ok valJ =>
      let fv := jsonToFilterValue valJ
      let d? := (coerceDate fv).map SimpleDate.toIso
      (Json.mkObj [
        ("ok", Json.bool true),
        ("date", optStrJson d?)
      ]).compress

/-- Extract `(created_on, person, source_kind)` from an ordered list of `FilterSource` objects.
    Request: `{"sources": [<obj|null>, ...]}`
    Response: `{"ok": true, "created_on": str|null, "person": str|null, "source_kind": str|null}`
    or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_filter_fields]
public def leanFilterFields (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let arr ← (← req.getObjVal? "sources").getArr?
      let mut srcs : List FilterSource := []
      for sj in arr do
        srcs := srcs ++ [← decodeFilterSource sj]
      let fields := filterFields srcs
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("created_on", optStrJson (fields.createdOn.map SimpleDate.toIso)),
        ("person", optStrJson fields.person),
        ("source_kind", optStrJson fields.sourceKind)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Derive document metadata from caller `metadata` and parsed `frontmatter` (caller keys win).
    Request: `{"metadata": <obj|null>, "frontmatter": <obj|null>}`
    Response: `{"ok": true, "metadata": {...}}` or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_doc_metadata]
public def leanDocMetadata (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let meta_ ← decodeFilterSourceOptField req "metadata"
      let fm ← decodeFilterSourceOptField req "frontmatter"
      let merged := docMetadata meta_ fm
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("metadata", filterSourceToJson merged)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Compute `(body, offset)` from `content` and `parsedBody`.
    Response: `{"ok": true, "body": "...", "offset": nat}`. -/
@[export prospecta_lean_body_and_offset]
public def leanBodyAndOffset (content parsedBody : String) : String :=
  let (body, off) := bodyAndOffset content parsedBody
  (Json.mkObj [
    ("ok", Json.bool true),
    ("body", Json.str body),
    ("offset", Json.num ⟨Int.ofNat off, 0⟩)
  ]).compress

/-- Parse `.memoryignore` content into patterns (with `defaultIgnorePatterns` prepended).
    Response: `{"ok": true, "patterns": [...]}`. -/
@[export prospecta_lean_parse_ignore_patterns]
public def leanParseIgnorePatterns (content : String) : String :=
  let pats := parseIgnorePatterns content
  (Json.mkObj [
    ("ok", Json.bool true),
    ("patterns", Json.arr (pats.map Json.str).toArray)
  ]).compress

/-- Evaluate `shouldIgnore` on `(path_parts, root_parts, patterns)`.
    Request: `{"path_parts": [str, ...], "root_parts": [str, ...], "patterns": [str, ...]}`
    Response: `{"ok": true, "ignored": bool}` or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_should_ignore]
public def leanShouldIgnore (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let pathParts ← decodeStrList (← req.getObjVal? "path_parts")
      let rootParts ← decodeStrList (← req.getObjVal? "root_parts")
      let patterns ← decodeStrList (← req.getObjVal? "patterns")
      let ignored := shouldIgnore pathParts rootParts patterns
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("ignored", Json.bool ignored)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Resolve and validate a docs re-index mode (`sync` | `async` | `none`).
    Request: `{"mode": str|null, "env_mode": str|null}`
    Response: `{"ok": true, "mode": "sync"|"async"|"none"}` or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_resolve_reindex_mode]
public def leanResolveReindexMode (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let mode? ← decodeOptStr req "mode"
      let envMode? ← decodeOptStr req "env_mode"
      match resolveReindexMode mode? envMode? with
      | .ok m =>
        .ok (Json.mkObj [
          ("ok", Json.bool true),
          ("mode", Json.str m.toString)
        ])
      | .error err =>
        .ok (Json.mkObj [
          ("ok", Json.bool false),
          ("error", Json.str err)
        ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

@[export prospecta_lean_index_action]
public def leanIndexAction (mode : String) (changed : Bool) : UInt8 :=
  match indexAction (resolveReindexMode none (some mode)) changed with
  | .reject => 0
  | .keep => 1
  | .clear => 2
  | .replace => 3

/-- One projection for document metadata, typed filters and the body used for chunking. -/
@[export prospecta_lean_retain_projection]
public def retainProjection (content metadata : String) : String :=
  match (Json.parse metadata).bind decodeFilterSource with
  | .error e => errJson e
  | .ok caller =>
    let p := ProspectaSpec.Retain.Frontmatter.project content caller
    (Json.mkObj [("body", .str p.body), ("offset", .num ⟨Int.ofNat p.offset, 0⟩),
      ("metadata", filterSourceToJson p.metadata),
      ("created_on", optStrJson (p.fields.createdOn.map SimpleDate.toIso)),
      ("person", optStrJson p.fields.person), ("source_kind", optStrJson p.fields.sourceKind)]).compress

end ProspectaSpec.FFI.FiltersIgnore
