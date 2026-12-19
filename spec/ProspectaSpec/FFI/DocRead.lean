module
public import ProspectaSpec.DocsStore.Read
public import LeanJson.Value
import ProspectaSpec.FFI.DocsChunker
import ProspectaSpec.FFI.Digest
import VbmLlm.OpenAI.Request

namespace ProspectaSpec.FFI.DocRead
open LeanJson
open ProspectaSpec.DocsStore

private def num (n : Nat) := Value.num (VbmLlm.OpenAI.natNumber n)
private def optional (n : UInt64) := if n == 0 then none else some n.toNat
private def timestamp (s : String) := if s.isEmpty then Value.null else Value.str s
private def hashText (text : String) := String.fromUTF8! (Digest.digestHex text.toUTF8)

private def field (s : String) : Except DocError Value :=
  (parseFast s.toUTF8).mapError fun _ => .integrityMismatch 0

/-- Positional layout of the two libpq result sets. Decode the persisted v1 codec,
    not the byte-delta format of a different storage profile. -/
private def decodeStep (row : Array String) : Except DocError Read.Step := do
  let some rev := row[0]!.toNat? | throw (.integrityMismatch 0)
  let some size := row[2]!.toNat? | throw (.integrityMismatch rev)
  let delta ← if row[3]!.isEmpty then pure { noop := true : ReverseDelta } else do
    let .ok j := Compat.Json.parse row[3]! | throw (.integrityMismatch rev)
    let .ok d := DocsChunker.decodeReverseDelta j | throw (.integrityMismatch rev)
    pure d
  return ⟨⟨rev, row[1]!, size, row[4]!, row[5]!⟩, delta⟩

public def read (h : Array String) (rows : Array (Array String))
    (rev offset limit : UInt64) : Except DocError Value := do
  let some head := h[1]!.toNat? | throw (.integrityMismatch 0)
  let some size := h[3]!.toNat? | throw (.integrityMismatch head)
  let target := (optional rev).getD head
  if head == 0 then throw (.integrityMismatch head)
  if target > head then throw (.documentNotFound (some target))
  if rows.size != head - target then throw (.integrityMismatch target)
  let steps ← rows.toList.mapM decodeStep
  -- A gap inside the committed range is corruption, not an absent request.
  let (f, text) ← (Read.replay hashText target ⟨head, h[2]!, size, h[4]!, h[6]!⟩ h[8]! steps).mapError
    (fun _ => .integrityMismatch target)
  let .ok slice := sliceDocLines text (optional offset) (optional limit) | throw .invalidSource
  let bank := Value.str h[10]!
  let source := Value.str h[11]!
  return .obj [("bank_id", bank), ("bank", bank), ("source", source), ("path", source),
    ("document_id", .str h[0]!), ("rev", num f.rev), ("version", num f.rev), ("head_rev", num head),
    ("content", .str slice.content), ("content_hash", .str f.digest), ("size_bytes", num f.bytes),
    ("total_lines", num slice.totalLines), ("line_offset", num slice.lineOffset),
    ("lines_returned", num slice.linesReturned), ("truncated", .bool slice.truncated),
    ("metadata", ← field f.metadata), ("tags", ← field h[5]!), ("created_at", timestamp f.created),
    ("updated_at", timestamp (if h[7]!.isEmpty then f.created else h[7]!)), ("versioned", .bool (h[9]! == "t"))]

@[export prospecta_lean_doc_read_reply]
public def reply (h : Array String) (rows : Array (Array String)) (rev offset limit : UInt64) : String :=
  let retention := ("retention", Value.str h[12]!)
  let refusal := fun reason detail => Value.obj [("status", .str "unavailable"),
    ("reason", .str reason), ("detail", .str detail), retention]
  let out := match read h rows rev offset limit with
    | .ok doc => Value.obj [("status", .str "ok"), ("doc", doc), retention]
    | .error (.documentNotFound _) => refusal "scope" "revision not found"
    | .error _ => refusal "provider" "integrity check failed"
  String.fromUTF8! (printBytes out)
end ProspectaSpec.FFI.DocRead
