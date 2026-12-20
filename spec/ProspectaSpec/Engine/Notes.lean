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
  explain : Bool

def decode (raw : Value) (fallback : String) (promotion : Bool) : Except String Note := do
  let v ← FFI.Retain.normalize raw fallback promotion
  let .str bank := get v "bank" | throw "invalid bank"
  let .str source := get v "source" | throw "invalid source"
  let .str content := get v "content" | throw "invalid content"
  let .arr tags := get v "tags" | throw "invalid tags"
  let .bool create := get v "create" | throw "invalid create"
  let .obj fields := raw | throw "invalid request"
  let .bool explain := go fields "explain" (.bool false) | throw "explain must be true or false"
  let metadata := jsonText (get v "metadata")
  let caller ← FFI.FiltersIgnore.decodeFilterSource (← Compat.Json.parse metadata)
  let digest := String.fromUTF8! (FFI.Digest.digestHex content.toUTF8)
  return ⟨bank, source, content, digest, create && !promotion, promotion, pgArray (tags.filterMap str?),
    jsonText (.arr tags), metadata, Frontmatter.project content caller, explain⟩

/-- Keep the candidate locked even on corruption. A NULL metadata cell is
    the failed integrity witness, not an absent note or an empty object. -/
def matching := "SELECT id::text, content_hash, source, COALESCE(array_to_json(tags)::text,'[]'),
 CASE WHEN content_hash=encode(sha256(convert_to(original_text,'UTF8')),'hex') THEN COALESCE(document_metadata::text,'{}') END FROM documents WHERE bank_id=$1 AND NOT versioned AND retain_params->>'origin' IS DISTINCT FROM 'file' AND NOT EXISTS (SELECT FROM source_refs r WHERE r.document_id=documents.id) AND (source=$2 OR content_hash=$3) ORDER BY (content_hash=$3) DESC NULLS LAST LIMIT 1 FOR UPDATE"

def decide (n : Note) (rows : Array Row) : Option Decision := do
  if rows.isEmpty then return .create
  let #[#[some id, some hash, source, some tags, some md]] := rows | none
  guard (!id.isEmpty && (source == some n.source || hash == n.digest))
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
    (next : Program) (vectors : Option (List String))
    (metadata : ParagraphChunk → String := fun _ => n.metadata) : Program := Id.run do
  let err := finish (failure "embedding failed" 503)
  let some vs := vectors | return err
  unless vs.length == chunks.length do return err
  let off := n.offset
  return (chunks.zip vs).foldr (fun (c, v) tail =>
    query chunkSql [n.bank, id, c.content, c.content, v, metadata c, n.tags, "append",
      toString c.ordinal, toString (off + c.charStart), toString (off + c.charEnd)] "failed to insert memory_item"
      (fun r => if r.tag == "INSERT 0 1" && r.rows.isEmpty then tail else finish (failure "chunk insert not confirmed")) finish) next

def indexThen (n : IndexInput) (id : String) (dim : Nat) (finish : Finish) (next : Nat → Program) : Program :=
  match chunkParagraphs n.body with
  | .error _ => finish (failure "chunking failed")
  | .ok [] => next 0
  | .ok chunks => .embed (chunks.map (·.content)) dim (insertChunks n id chunks finish (next chunks.length))

def index (n : IndexInput) (id : String) (dim : Nat) (finish : Finish) (next : Program) : Program :=
  indexThen n id dim finish (fun _ => next)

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

def persist (n : Note) (dim : Nat) (today : String) (finish : Finish) (d : Decision)
    (stored : String → Program) : Program := Id.run do
  if n.promotion && d != .create then return finish (failure "promotion target already exists" 409)
  if let .conflict s := d then return finish (failure s!"the same content is already stored under source '{s}'" 409)
  let initial := match d with | .unchanged id | .refresh id => id | _ => ""
  let run := d.effects.foldr (fun effect next id =>
    match FFI.Retain.sqlStep effect with
    | none => index ⟨n.bank, n.projection.body, n.projection.offset, n.metadata, n.tags⟩ id dim finish (next id)
    | some (sql, args, mode) => query sql (args.map (bind n today id)) "failed to persist note" (fun r =>
        if mode == "id" then match selectRows (some r) with
          | some #[#[some key]] => if key.isEmpty then finish (failure "empty document id") else next key
          | _ => finish (failure "insert did not return a document")
        else if mode == "one" && r.tag == "UPDATE 1" && r.rows.isEmpty then next id
        else if mode == "many" && r.rows.isEmpty && r.tag.startsWith "DELETE " &&
            (r.tag.drop 7).toString.toNat?.isSome then next id
        else finish (failure "note mutation not confirmed")) finish) stored
  return run initial

inductive Refusal where
  | conflict (source : String) | integrity | embedding | storage | unconfirmed

def refuse (why : Refusal) : Program :=
  let (status,outcome,detail) := match why with
    | .conflict source => (409,"source_conflict",s!"the same content is already stored under source '{source}'")
    | .integrity => (500,"corrupt","stored note integrity check failed")
    | .embedding => (503,"embedding_failed","embedding failed")
    | .storage => (500,"unavailable","note operation unavailable")
    | .unconfirmed => (500,"commit_unconfirmed","note commit not confirmed")
  .structured status (jsonText (.obj [("outcome",.str outcome),("error",.str detail)]))

def abort (why : Refusal) : Program := .sql "ROLLBACK" [] fun _ => refuse why

/-- Only standalone writes publish receipts. Promotion resumes the caller's
    transaction instead; never acknowledge its target independently. -/
def publish (reply : Reply) (receipt : Option Result) : Program :=
  if commitConfirmed receipt then .done reply else refuse .unconfirmed

theorem publication_requires_commit (reply released : Reply) (receipt : Option Result)
    (h : publish reply receipt = .done released) : receipt = some ⟨"COMMIT",#[]⟩ ∧ released = reply := by
  unfold publish at h
  split at h <;> simp_all [refuse, commitConfirmed_iff]

def commit (explain : Bool) (d : Decision) (id : String) : Program := Id.run do
  let outcome ← match d with
    | .create => pure "created"
    | .replace => pure "replaced"
    | .refresh _ => pure "refreshed"
    | .unchanged _ => pure "unchanged"
    | .conflict s => return abort (.conflict s)
  let body := if explain then jsonText (.obj [("document_id",.str id),("status",.str d.status),
    ("outcome",.str outcome)]) else FFI.Retain.reply id d.status
  return .sql "COMMIT" [] (publish ⟨200,body⟩)

def applyDecision (n : Note) (dim : Nat) (today : String) (d : Decision) : Program :=
  match d with
  | .conflict s => abort (.conflict s)
  | .unchanged id => commit n.explain d id
  | _ => persist n dim today (fun err => abort (if err.status == 503 then .embedding else .storage)) d (commit n.explain d)

theorem replay_only_commits (n : Note) (dim : Nat) (today id : String) :
    ∃ k, applyDecision n dim today (.unchanged id) = .sql "COMMIT" [] k := ⟨_,rfl⟩

theorem conflict_only_rolls_back (n : Note) (dim : Nat) (today source : String) :
    applyDecision n dim today (.conflict source) = abort (.conflict source) := rfl

def locked (n : Note) (dim : Nat) (today : String) : Program :=
  let args : List Cell := [n.bank, n.source, n.digest]
  .sql (FFI.Retain.locks "libpq") args fun locks =>
    if selectRows locks != some #[#[some ""]] then abort .storage else
    .sql matching args fun receipt => Id.run do
      let some rows := selectRows receipt | return abort .storage
      if let #[#[some _, some _, _, some _, none]] := rows then return abort .integrity
      let some decision := decide n rows | return abort .storage
      return applyDecision n dim today decision

def run (env : Banks.Environment) (n : Note) : Program :=
  Banks.ensure env n.bank n.create fun dim => .today fun today =>
    match today with
    | none => .done (failure "clock unavailable")
    | some date => beginChecked false fun _ => locked n dim date

end Notes
end
end ProspectaSpec.Engine
