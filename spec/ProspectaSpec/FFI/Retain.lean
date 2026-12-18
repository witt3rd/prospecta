module
public import ProspectaSpec.FFI.NativeJson
import ProspectaSpec.Expand.Types
import ProspectaSpec.SourceContract.Types
import VbmLlm.Wire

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
private def normalize (v : Value) (fallback : String) : Except String Value := do
  let .obj fields := v | throw "request body must be a JSON object"
  let content := (safeString (VbmLlm.get v "content")).getD ""
  if content.toList.all (fun c => c == ' ' || (9 ≤ c.toNat && c.toNat ≤ 13)) then
    throw "content is required (non-empty string)"
  let source := (safeString (VbmLlm.get v "source")).getD ""
  if source.isEmpty then throw "source is required (non-empty string): it is the note's key"
  let metadata := VbmLlm.get v "metadata"
  unless VbmLlm.isNull metadata do validateMeta metadata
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
end ProspectaSpec.FFI.Retain
