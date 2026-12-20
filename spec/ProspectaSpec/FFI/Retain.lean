module
public import ProspectaSpec.FFI.NativeJson
import ProspectaSpec.Expand.Types
import ProspectaSpec.SourceContract.Types
import VbmLlm.Wire
public import ProspectaSpec.Retain.Types
public import ProspectaSpec.FFI.Codec

namespace ProspectaSpec.FFI.Retain
open LeanJson NativeJson

private def safeString (v : Value) : Option String := do
  let .str s := v | none
  guard (!s.contains '\x00')
  return s

/-- Unlike the query writer, retention requires a complete, canonical date. -/
private def canonicalDate (s : String) : Bool :=
  (Expand.parseDay s false).any fun date => date.toIso == s

private def validateMeta (v : Value) : Except String Unit := do
  let invalid := "metadata must be an object with only created_on, project, person, kind"
  let .obj fields := v | throw invalid
  for (k, x) in fields do
    unless ["created_on", "project", "person", "kind"].contains k do throw invalid
    let s := (safeString x).getD ""
    if s.isEmpty then throw s!"metadata.{k} must be a non-empty string"
    if k == "created_on" && !canonicalDate s then throw "metadata.created_on must be a YYYY-MM-DD date"

/-- Preserve the HTTP distinction between absent tags/create and explicit null.
    Use the same last-binding rule as the native view. -/
public def normalize (v : Value) (fallback : String) (promotion := false) : Except String Value := do
  let .obj fields := v | throw "request body must be a JSON object"
  let content := (safeString (VbmLlm.get v "content")).getD ""
  if content.toList.all (fun c => c == ' ' || (9 ≤ c.toNat && c.toNat ≤ 13)) then
    throw "content is required (non-empty string)"
  let source := (safeString (VbmLlm.get v "source")).getD ""
  if source.isEmpty then throw "source is required (non-empty string): it is the note's key"
  let metadata := VbmLlm.get v "metadata"
  unless promotion || VbmLlm.isNull metadata do validateMeta metadata
  let tags := VbmLlm.go fields "tags" (.arr [])
  let tagsError := "tags must be a list of strings"
  let .arr xs := tags | throw tagsError
  unless xs.all (fun x => (safeString x).isSome) do throw tagsError
  let .bool create := VbmLlm.go fields "create" (.bool false) | throw "create must be true or false"
  let b := VbmLlm.get v "bank"
  let bank := if VbmLlm.isNull b then fallback else (safeString b).getD ""
  if bank.isEmpty then throw "bank must be a non-empty string"
  unless SourceContract.isValidBankId bank do throw "Invalid bank_id"
  return .obj [("bank", .str bank), ("source", .str source), ("content", .str content),
    ("metadata", if VbmLlm.isNull metadata then .obj [] else metadata),
    ("tags", tags), ("create", .bool create)]

@[export prospecta_lean_retain_request]
public def request (body : View) (fallback : String) : View :=
  let reject := fun msg => View.node (.str msg) msg #[]
  match normalize body.value fallback with
  | .error msg => reject msg
  | .ok obj => (project 129 obj).getD (reject "invalid retain request")

@[export prospecta_lean_retain_reply]
public def reply (id status : String) : String :=
  String.fromUTF8! (printBytes (.obj [("document_id", .str id), ("status", .str status)]))

open ProspectaSpec.Retain
open ProspectaSpec.FFI.Codec.Persistence
open LeanJson.Compat (Json)

/-- All retain and promotion writers serialize by source before digest (native
    ep_retain_db.c, "Lock the source before the digest"). The second lock
    depends on the materialized first row. Check for collisions in a separate
    statement so READ COMMITTED sees whoever held the locks before us. -/
@[export prospecta_lean_retain_locks]
public def locks (driver : String) : String :=
  let py := driver == "psycopg"
  let bank := if py then "%(bank)s" else "$1"
  let source := if py then "%(source)s" else "$2"
  let digest := if py then "%(digest)s" else "$3"
  let lock := fun (key arg : String) => "pg_advisory_xact_lock(hashtextextended('" ++ key ++
    ":' || " ++ bank ++ "::text || ':' || " ++ arg ++ "::text, 0))"
  "WITH source_lock AS MATERIALIZED (SELECT " ++ lock "retain-source" source ++
    ") SELECT " ++ lock "retain" digest ++ " FROM source_lock"

public def sqlStep : Effect → Option (String × List Param × String)
  | .insert => some ("WITH inserted AS (INSERT INTO documents (bank_id, source, original_text, content_hash, tags, document_metadata, created_on, person, source_kind) VALUES ($1,$2,$3,$4,$5::text[],$6::jsonb,COALESCE($7::date,$8::date),$9,$10) RETURNING id::text) SELECT id FROM inserted",
    [.bank,.source,.content,.digest,.tags,.meta,.createdOn,.today,.person,.sourceKind], "id")
  | .update => some ("UPDATE documents SET original_text=$2,tags=$3::text[],document_metadata=$4::jsonb,created_on=COALESCE($5::date,created_on,$6::date),person=$7,source_kind=$8,updated_at=now() WHERE id=$1::uuid AND bank_id=$9 AND source=$10 AND NOT versioned AND retain_params->>'origin' IS DISTINCT FROM 'file' AND NOT EXISTS (SELECT FROM source_refs r WHERE r.document_id=documents.id)",
    [.docId,.content,.tags,.meta,.createdOn,.today,.person,.sourceKind,.bank,.source], "one")
  | .clearItems => some ("DELETE FROM memory_items WHERE document_id=$1::uuid AND bank_id=$2", [.docId,.bank], "many")
  | .pruneSource => some ("DELETE FROM documents WHERE bank_id = $1 AND source = $2 AND id <> $3::uuid AND NOT versioned AND retain_params->>'origin' IS DISTINCT FROM 'file' AND NOT EXISTS (SELECT FROM source_refs r WHERE r.document_id=documents.id)",
    [.bank,.source,.docId], "many")
  | .embed => none

private def encodeEffect (e : Effect) : Json :=
  match sqlStep e with
  | some (sql, params, op) => statement sql params op
  | none => Json.mkObj [("op", .str "embed")]

/-- Tags are ordered. Only caller-supplied metadata is compared; derived fields
    may also be present in storage. -/
public def existing (a : Array String) : Option Existing := do
  let .ok (.arr tags) := parseFast a[2]!.toUTF8 | none
  let .ok (.obj wanted) := parseFast a[3]!.toUTF8 | none
  let .ok (.arr stored) := parseFast a[7]!.toUTF8 | none
  let .ok metadata@(.obj _) := parseFast a[8]!.toUTF8 | none
  return { id := a[4]!, source := a[5]!, digest := a[6]!, tagsMatch := tags == stored
           metadataMatch := wanted.all fun (k,v) => VbmLlm.get metadata k == v }

@[export prospecta_lean_retain_plan]
public def plan (a : Array String) : String := Id.run do
  let row := if a[4]!.isEmpty then none else existing a
  if !a[4]!.isEmpty && row.isNone then return ""
  let decision := decideRetain a[0]! a[1]! row
  let id := match decision with | .unchanged key | .refresh key => key | _ => ""
  return (Json.mkObj [("status", .str decision.status), ("id", .str id),
    ("steps", .arr (decision.effects.map encodeEffect).toArray)]).compress
end ProspectaSpec.FFI.Retain
