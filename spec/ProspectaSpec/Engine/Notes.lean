module
public import ProspectaSpec.Engine.Banks
public import ProspectaSpec.Retain.Frontmatter
public import ProspectaSpec.Retain.Types
public import ProspectaSpec.ChunkerRegistry.Types
public import ProspectaSpec.FFI.Retain
public import ProspectaSpec.FFI.FiltersIgnore
public import ProspectaSpec.FFI.Codec
public import ProspectaSpec.FFI.Digest
public import VbmLlm.Wire

namespace ProspectaSpec.Engine
open LeanJson
@[expose] public section

def pgArray (values : List String) : String :=
  let quote := fun (s : String) => "\"" ++ ((s.replace "\\" "\\\\").replace "\"" "\\\"") ++ "\""
  "{" ++ String.intercalate "," (values.map quote) ++ "}"

def jsonText (v : Value) := String.fromUTF8! (printBytes v)

namespace Notes
open Retain ChunkerRegistry VbmLlm FFI.Codec.Persistence

structure Note where
  bank : String
  source : String
  content : String
  digest : String
  create : Bool
  promotion : Bool
  tags : String
  tagsJson : String
  metadata : String
  projection : Frontmatter.Projection

def decode (raw : Value) (fallback : String) (promotion : Bool) : Except String Note := do
  let v ← FFI.Retain.normalize raw fallback promotion
  let .str bank := get v "bank" | throw "invalid bank"
  let .str source := get v "source" | throw "invalid source"
  let .str content := get v "content" | throw "invalid content"
  let .arr tags := get v "tags" | throw "invalid tags"
  let .bool create := get v "create" | throw "invalid create"
  let metadata := jsonText (get v "metadata")
  let caller ← FFI.FiltersIgnore.decodeFilterSource (← Compat.Json.parse metadata)
  let digest := String.fromUTF8! (FFI.Digest.digestHex content.toUTF8)
  return ⟨bank, source, content, digest, create && !promotion, promotion, pgArray (tags.filterMap str?),
    jsonText (.arr tags), metadata, Frontmatter.project content caller⟩

def matching := "SELECT id::text, content_hash, source, COALESCE(array_to_json(tags)::text,'[]'), COALESCE(document_metadata::text,'{}') FROM documents WHERE bank_id=$1 AND NOT versioned AND (source=$2 OR content_hash=$3) ORDER BY (content_hash=$3) DESC NULLS LAST LIMIT 1 FOR UPDATE"

def decide (n : Note) (rows : Array Row) : Option Decision := do
  if rows.isEmpty then return .create
  let #[#[some id, some hash, source, some tags, some md]] := rows | none
  let row ← FFI.Retain.existing #[n.source, n.digest, n.tagsJson, n.metadata, id,
    source.getD "", hash, tags, md]
  return decideRetain n.source n.digest (some row)

/-- Documents index verbatim text. Notes index the projected body, with its
    offset in the original text. The insertion and receipt checks are shared. -/
structure IndexInput where
  bank : String
  body : String
  offset : Nat
  metadata : String
  tags : String

def chunkSql := "INSERT INTO memory_items (bank_id, document_id, content, original_chunk, embedding, metadata, tags, update_mode, llm_generated, kind, ordinal, char_start, char_end) VALUES ($1, $2::uuid, $3, $4, $5::vector, $6::jsonb, $7::text[], $8, FALSE, 'chunk', $9::int, $10::int, $11::int)"

def insertChunks (n : IndexInput) (id : String) (chunks : List ParagraphChunk) (finish : Finish)
    (next : Program) (vectors : Option (List String)) : Program := Id.run do
  let err := finish (failure "embedding failed" 503)
  let some vs := vectors | return err
  unless vs.length == chunks.length do return err
  let off := n.offset
  return (chunks.zip vs).foldr (fun (c, v) tail =>
    query chunkSql [n.bank, id, c.content, c.content, v, n.metadata, n.tags, "append",
      toString c.ordinal, toString (off + c.charStart), toString (off + c.charEnd)] "failed to insert memory_item"
      (fun r => if r.tag == "INSERT 0 1" then tail else finish (failure "chunk insert not confirmed")) finish) next

def index (n : IndexInput) (id : String) (dim : Nat) (finish : Finish) (next : Program) : Program :=
  match chunkParagraphs n.body with
  | .error _ => finish (failure "chunking failed")
  | .ok [] => next
  | .ok chunks => .embed (chunks.map (·.content)) dim (insertChunks n id chunks finish next)

def bind (n : Note) (today id : String) : Param → Cell
  | .bank => n.bank
  | .source => n.source
  | .content => n.content
  | .digest => n.digest
  | .tags => n.tags
  | .meta => (FFI.FiltersIgnore.filterSourceToJson n.projection.metadata).compress
  | .docId => id
  | .createdOn => n.projection.fields.createdOn.map Expand.SimpleDate.toIso
  | .today => today
  | .person => n.projection.fields.person
  | .sourceKind => n.projection.fields.sourceKind
  | _ => none

def persist (n : Note) (dim : Nat) (today : String) (finish : Finish) (d : Decision) : Program := Id.run do
  if n.promotion && d != .create then return finish (failure "promotion target already exists" 409)
  if let .conflict s := d then return finish (failure s!"the same content is already stored under source '{s}'" 409)
  let initial := match d with | .unchanged id | .refresh id => id | _ => ""
  let success := fun id => finish ⟨200, FFI.Retain.reply id d.status⟩
  let run := d.effects.foldr (fun effect next id =>
    match FFI.Retain.sqlStep effect with
    | none => index ⟨n.bank, n.projection.body, n.projection.offset, n.metadata, n.tags⟩ id dim finish (next id)
    | some (sql, args, mode) => query sql (args.map (bind n today id)) "failed to persist note" (fun r =>
        if mode == "id" then match r.rows with
          | #[#[some key]] => next key
          | _ => finish (failure "insert did not return a document")
        else if mode == "one" && r.tag != "UPDATE 1" then finish (failure "note update not confirmed")
        else next id) finish) success
  return run initial

def locked (n : Note) (dim : Nat) (today : String) (finish : Finish) : Program :=
  let args : List Cell := [n.bank, n.source, n.digest]
  query (FFI.Retain.locks "libpq") args "failed to lock note" (fun _ =>
    query matching args "failed to inspect note" (fun r =>
      match decide n r.rows with
      | none => finish (failure "invalid existing note")
      | some d => persist n dim today finish d) finish) finish

/-- A promotion belongs to the dreamer's outer transaction. SAVEPOINT also
    rejects attempts to use this internal command outside a transaction. -/
def nested (body : Finish → Program) : Program :=
  query "SAVEPOINT promote_note" [] "missing promotion transaction" fun _ =>
    body fun r =>
      let action := if r.status == 200 then "RELEASE SAVEPOINT promote_note" else "ROLLBACK TO SAVEPOINT promote_note"
      query action [] "failed to close promotion savepoint" (fun _ => .done r)

def run (env : Banks.Environment) (n : Note) : Program :=
  Banks.ensure env n.bank n.create fun dim => .today fun today =>
    match today with
    | none => .done (failure "clock unavailable")
    | some date => (if n.promotion then nested else transaction) (locked n dim date)

end Notes
end
end ProspectaSpec.Engine
