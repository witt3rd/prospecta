module
public import ProspectaSpec.Engine.Notes
public import ProspectaSpec.FFI.DocRequest
public import ProspectaSpec.FFI.DocWrite
public import LeanJson.Grammar
public import VbmLlm.OpenAI.Request

namespace ProspectaSpec.Engine.Files
open LeanJson VbmLlm FiltersIgnore ChunkerRegistry
@[expose] public section

structure Part where
  digest : String
  body : String
  metadata : Value
  tags : List String
  fields : FilterFields
  chunks : List ParagraphChunk

structure Snapshot where
  bank : String
  path : String
  source : String
  parts : List Part

def num (n : Nat) := Value.num (OpenAI.natNumber n)
def string (v : Value) : Option String := do
  let .str s := v | none
  guard (!s.contains '\x00')
  return s

def opt (v : Value) (defaultVal : String) : Except String String := do
  if isNull v then return defaultVal
  let some s := string v | throw "invalid file field"
  return s

/-- Binary parser inputs need the digest of the file bytes, not of the
    extracted text. No caller-provided digest or path is treated as content. -/
def unhex (s : String) : Option ByteArray := do
  let raw := s.toUTF8
  guard (raw.size % 2 == 0)
  let mut out := ByteArray.emptyWithCapacity (raw.size / 2)
  for i in [:raw.size / 2] do
    let hi ← hexVal raw[2*i]!
    let lo ← hexVal raw[2*i+1]!
    out := out.push (16 * hi + lo).toUInt8
  return out

def markdown (raw : String) : Value := Id.run do
  let content := (raw.replace "\r\n" "\n").replace "\r" "\n"
  let (fm, body) := Retain.Frontmatter.split content
  let tags := match lookupKey fm "tags" with
    | some (.list xs) => xs.filterMap scalarText
    | some (.scalar (.str s)) => (s.splitOn ",").map stripWS
    | _ => []
  let fields := filterFields [fm]
  let extras := [("created_on", fields.createdOn.map Expand.SimpleDate.toIso),
    ("person",fields.person),("source_kind",fields.sourceKind)]
  let tagList := Value.arr (tags.map Value.str)
  let md := extras.filterMap fun (k, v) => v.map (fun s => (k, Value.str s))
  let md := if tags.isEmpty then md else ("frontmatter_tags",tagList) :: md
  return .obj [("original_text", .str (if body.isEmpty then content else body)),
    ("metadata",.obj md),("tags",tagList)]

def decodePart (v : Value) (hash : String) (multiple : Bool) (size overlap : Nat) : Except String Part := do
  let some body := string (get v "original_text") | throw "invalid file body"
  let tags ← match get v "tags" with
    | .null => pure []
    | .arr xs => match xs.mapM string with
      | some tags => pure tags
      | none => throw "invalid file tags"
    | _ => throw "invalid file tags"
  let md := get v "metadata"
  let md := if isNull md then Value.obj [] else md
  let .obj _ := md | throw "invalid file metadata"
  let filters ← FFI.FiltersIgnore.decodeFilterSource (← Compat.Json.parse (jsonText md))
  let digest := if multiple then FFI.DocWrite.hashText (hash ++ body) else hash
  let .ok chunks := chunkParagraphs body size overlap | throw "invalid chunk parameters"
  return ⟨digest,body,md,tags,filterFields [filters],chunks⟩

def eligible (path rel ignore : String) (plugin : Bool) : Bool :=
  (plugin || path.toLower.endsWith ".md" || path.toLower.endsWith ".markdown") &&
    !(path.splitOn "/").any (defaultIgnoreDirs.contains ·) &&
    !shouldIgnore (rel.splitOn "/") [] (parseIgnorePatterns ignore)

def decode (bank : String) (v : Value) : Except String Snapshot := do
  unless SourceContract.isValidBankId bank do throw "invalid bank_id"
  let some path := string (get v "path") | throw "path required"
  if path.isEmpty then throw "path required"
  let rel ← opt (get v "relative") ((path.splitOn "/").getLast?.getD path)
  let pre ← opt (get v "source_prefix") ""
  let ignore ← opt (get v "ignore") ""
  let source := if pre.isEmpty then path else pre ++ "/" ++ rel
  let skipped : Snapshot := ⟨bank,path,source,[]⟩
  let parsed := get v "documents"
  unless eligible path rel ignore (!isNull parsed) do return skipped
  let size ← FFI.DocRequest.bounded (get v "chunk_size") 1 2147483647 1000 "invalid chunk_size"
  let overlap ← FFI.DocRequest.bounded (get v "chunk_overlap") 0 2147483647 200 "invalid chunk_overlap"
  let bytes ← match get v "bytes_hex" with
    | .null => do
      let some content := string (get v "content") | throw "file content required"
      pure content.toUTF8
    | .str hex => do
      let some bytes := unhex hex | throw "invalid file bytes"
      pure bytes
    | _ => throw "invalid file bytes"
  let docs ← match parsed with
    | .arr docs => pure docs
    | .null => do
      let some content := String.fromUTF8? bytes | throw "invalid UTF-8"
      pure [markdown content]
    | _ => throw "invalid file documents"
  let digest := String.fromUTF8! (FFI.Digest.digestHex bytes)
  let parts ← docs.mapM fun part => decodePart part digest (docs.length > 1) size overlap
  let hashes := parts.map (·.digest)
  if hashes.eraseDups.length != hashes.length then throw "duplicate parser output"
  return ⟨bank,path,source,parts⟩

end
end ProspectaSpec.Engine.Files
