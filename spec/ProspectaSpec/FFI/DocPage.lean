module
import VbmLlm.OpenAI.Request
public import LeanJson.Value
import LeanJson.Parse
import LeanJson.PrintBytes

namespace ProspectaSpec.FFI.DocPage
open LeanJson

public abbrev Row := Array (Option String)

private def nullable (s : Option String) := (s.map Value.str).getD Value.null
private def number (s : Option String) : Option Value := do
  return .num (VbmLlm.OpenAI.natNumber (← (← s).toNat?))
private def json (s : Option String) : Option Value := do
  (parseFast (← s).toUTF8).toOption

private def doc (r : Row) : Option Value := do
  let rev ← number r[3]!
  let bank := Value.str (← r[0]!)
  let source := Value.str (← r[1]!)
  return .obj [("bank_id", bank), ("bank", bank), ("source", source), ("path", source),
    ("document_id", .str (← r[2]!)), ("head_rev", rev), ("version", rev),
    ("content_hash", .str (← r[4]!)), ("size_bytes", ← number r[5]!),
    ("metadata", ← json r[6]!), ("tags", ← json r[7]!),
    ("created_at", nullable r[8]!), ("updated_at", nullable r[9]!)]

private def opt (key : String) : Option String → List (String × Value)
  | some s => if s.isEmpty then [] else [(key, .str s)]
  | none => []

/-- The compact version list omits empty authors/messages; the full history
    distinguishes an empty string from SQL NULL. Both use the same row order. -/
private def revision (r : Row) : Option (Value × Value) := do
  let rev ← number r[2]!
  let stamp := nullable r[9]!
  let version := Value.obj ([("version", rev), ("updated_at", stamp)] ++
    opt "author" r[6]! ++ opt "reason" r[7]!)
  return (version, .obj [("bank_id", .str (← r[0]!)), ("source", .str (← r[1]!)), ("rev", rev),
    ("document_id", .str (← r[3]!)), ("content_sha256", .str (← r[4]!)),
    ("size_bytes", ← number r[5]!), ("author", nullable r[6]!), ("message", nullable r[7]!),
    ("metadata", ← json r[8]!), ("created_at", stamp)])

public def fields (rows : Array Row) (history : Bool) : Option (List (String × Value)) := do
  guard (rows.all (·.size == 10))
  if !history then return [("docs", .arr (← rows.toList.mapM doc))]
  let entries ← rows.toList.mapM revision
  return [("versions", .arr (entries.map Prod.fst)), ("history", .arr (entries.map Prod.snd))]

@[export prospecta_lean_doc_page_reply]
public def reply (rows : Array (Array (Option String))) (retention : String) (history : Bool) (offset : UInt64) : String :=
  let output := if history && rows.isEmpty && offset == 0 then
      [("status", Value.str "unavailable"), ("reason", .str "scope"), ("detail", .str "document not found")]
    else match fields rows history with
      | some data => ("status", .str "ok") :: data
      | none => [("status", .str "unavailable"), ("reason", .str "provider")]
  String.fromUTF8! (printBytes (.obj (("retention", .str retention) :: output)))
end ProspectaSpec.FFI.DocPage
