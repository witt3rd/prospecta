module
public import ProspectaSpec.Engine.Banks
public import ProspectaSpec.Provenance.Types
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
  expected : Option String

def expectedState (fields : List (String × Value)) : Except String Cell :=
  match fields.lookup "expected_state" with
  | none => pure none
  | some (.str s) => do
    unless s == "absent" || (s.length == 64 && s.toList.all fun c => c.isDigit || ('a' ≤ c && c ≤ 'f')) do
      throw "expected_state must be absent or a source_state token"
    pure (some s)
  | some _ => throw "expected_state must be a string"

def decode (raw : Value) (fallback : String) (promotion : Bool) : Except String Note := do
  let v ← FFI.Retain.normalize raw fallback promotion
  let .str bank := get v "bank" | throw "invalid bank"
  let .str source := get v "source" | throw "invalid source"
  let .str content := get v "content" | throw "invalid content"
  let .arr tags := get v "tags" | throw "invalid tags"
  let .bool create := get v "create" | throw "invalid create"
  let .obj fields := raw | throw "invalid request"
  let .bool explain := go fields "explain" (.bool false) | throw "explain must be true or false"
  let expected ← expectedState fields
  let metadata := jsonText (get v "metadata")
  let caller ← FFI.FiltersIgnore.decodeFilterSource (← Compat.Json.parse metadata)
  let digest := String.fromUTF8! (FFI.Digest.digestHex content.toUTF8)
  return ⟨bank, source, content, digest, create && !promotion, promotion, pgArray (tags.filterMap str?),
    jsonText (.arr tags), metadata, Frontmatter.project content caller, explain || expected.isSome, expected⟩

def ordinary := " FROM documents WHERE bank_id=$1 AND NOT versioned AND retain_params->>'origin' IS DISTINCT FROM 'file' AND NOT EXISTS (SELECT FROM source_refs r WHERE r.document_id=documents.id)"

/-- Fingerprint persisted state, not just content: refresh preserves ID.
    Two rows establish ambiguity, never select an arbitrary source owner. -/
def stateFields := "id::text, jsonb_build_array(bank_id,source,id,content_hash,tags,document_metadata,
 created_on,person,source_kind,updated_at AT TIME ZONE 'UTC')::text"

def stateSql := "SELECT " ++ stateFields ++ ordinary ++
 " AND source=$2 LIMIT 2 FOR UPDATE"

def stateToken (raw : String) := String.fromUTF8! (FFI.Digest.digestHex raw.toUTF8)

/-- Keep protected matches in the result: filtering one out would authorize
    creation and pruning. Two matches already preclude a write. Lock the
    parents and every item a replacement/refresh could delete before deciding.
    A NULL metadata cell still signals a damaged digest. -/
def matching := "WITH candidates AS MATERIALIZED (SELECT *" ++ ordinary ++ "
 AND (source=$2 OR content_hash=$3) ORDER BY id LIMIT 2 FOR UPDATE),
 locked_items AS MATERIALIZED (
   SELECT i.document_id,i.bank_id,i.standing,i.visibility_scope,i.scope_id,i.acl_principals,
          i.provenance_refs,i.metadata
   FROM memory_items i JOIN candidates c ON c.id=i.document_id ORDER BY i.id FOR UPDATE OF i)
 SELECT d.id::text, d.content_hash, d.source, COALESCE(array_to_json(d.tags)::text,'[]'),
 CASE WHEN d.content_hash=encode(sha256(convert_to(d.original_text,'UTF8')),'hex') THEN COALESCE(d.document_metadata::text,'{}') END,
 (" ++ Provenance.unprotectedSql "d" ++ " AND NOT (d.document_metadata ? 'audience_key') AND NOT EXISTS (
   SELECT FROM locked_items i WHERE i.document_id=d.id AND
     (i.bank_id<>d.bank_id OR NOT (" ++ Provenance.unprotectedSql "i" ++ ") OR i.metadata ? 'audience_key')))
 FROM candidates d"

def decide (n : Note) (row : Row) : Option Decision := do
  let #[some id, some hash, source, some tags, some md, some "t"] := row | none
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
  | conflict (source : String) | integrity | embedding | storage | unconfirmed | stale | denied

def refuse (why : Refusal) : Program :=
  let (status,outcome,detail) := match why with
    | .conflict source => (409,"source_conflict",s!"the same content is already stored under source '{source}'")
    | .integrity => (500,"corrupt","stored note integrity check failed")
    | .embedding => (503,"embedding_failed","embedding failed")
    | .storage => (500,"unavailable","note operation unavailable")
    | .unconfirmed => (500,"commit_unconfirmed","note commit not confirmed")
    | .denied => (403,"denied","access denied")
    | .stale => (409,"state_conflict","note state changed; reconcile before retrying")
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

def commit (n : Note) (d : Decision) (id : String) : Program := Id.run do
  let outcome ← match d with
    | .create => pure "created"
    | .replace => pure "replaced"
    | .refresh _ => pure "refreshed"
    | .unchanged _ => pure "unchanged"
    | .conflict s => return abort (.conflict s)
  let send := fun body => Program.sql "COMMIT" [] (publish ⟨200,body⟩)
  if !n.explain then return send (FFI.Retain.reply id d.status)
  return .sql stateSql [n.bank,n.source] fun receipt =>
    match selectRows receipt with
    | some #[#[some key,some raw]] =>
      if key != id then abort .storage else
      send (jsonText (.obj [("document_id",.str id),("status",.str d.status),
        ("outcome",.str outcome),("source_state",.str (stateToken raw))]))
    | _ => abort .storage

/-- USER_STORIES.md 1A: “An ambiguous commit is reconciled before retrying
    over newer work.” Only mutations need the guard; state equality cannot
    establish which writer committed. Assumes a truthful locked state. -/
def guardedWrite (expected actual : String) (write : Unit → Program) : Program :=
  if expected = actual then write () else abort .stale

theorem guardedWrite_result (expected actual : String) (write : Unit → Program) :
    (expected ≠ actual → guardedWrite expected actual write = abort .stale) ∧
    (expected = actual → guardedWrite expected actual write = write ()) := by
  by_cases h : expected = actual <;> simp [guardedWrite, h]

example : ("absent" : String) ≠ "current" ∧ ("current" : String) = "current" := by decide

def applyDecision (n : Note) (dim : Nat) (today : String) (d : Decision) : Program :=
  match d with
  | .conflict s => abort (.conflict s)
  | .unchanged id => commit n d id
  | _ =>
    let write := fun _ : Unit => persist n dim today
      (fun err => abort (if err.status == 503 then .embedding else .storage)) d (commit n d)
    match n.expected with
    | none => write ()
    | some expected => .sql stateSql [n.bank,n.source] fun receipt =>
      match selectRows receipt with
      | some #[] => guardedWrite expected "absent" write
      | some #[#[some _,some raw]] => guardedWrite expected (stateToken raw) write
      | some #[_,_] => abort .stale
      | _ => abort .storage

/-- A replay starts no write. The explained path reads the current token;
    the compatibility path still goes straight to COMMIT. -/
theorem replay_only_commits (n : Note) (dim : Nat) (today id : String) :
    ∃ k, applyDecision n dim today (.unchanged id) =
      if n.explain then .sql stateSql [n.bank,n.source] k else .sql "COMMIT" [] k := by
  cases n with
  | mk bank source content digest create promotion tags tagsJson metadata projection explain expected =>
    cases explain <;> exact ⟨_,rfl⟩

theorem conflict_only_rolls_back (n : Note) (dim : Nat) (today source : String) :
    applyDecision n dim today (.conflict source) = abort (.conflict source) := rfl

/-- MISSION.md: “Keep corrections and retractions in the record.” Spire v1 §3:
    “Replaying the original POST /retain payload after withdrawal must not silently
    resurrect the withdrawn note.” A token proves neither authority nor eligibility.
    Only the affirmative locked-row witness admits even equality comparison. -/
def matched (n : Note) (dim : Nat) (today : String) (rows : Array Row) : Program :=
  match rows.toList with
  | [] => applyDecision n dim today .create
  | [row] =>
    if row[5]? ≠ some (some "t") then abort .stale
    else if row[4]?.join.isNone then abort .integrity
    else match decide n row with
      | none => abort .storage
      | some decision => applyDecision n dim today decision
  | _ => abort .stale

/-- Assuming the locked SQL receipt reports protection, refusal precedes all
    mutation and embedding, regardless of the payload and expected_state. -/
theorem protected_match_rolls_back (n : Note) (dim : Nat) (today : String) (row : Row)
    (protectedRow : row[5]? ≠ some (some "t")) :
    matched n dim today #[row] = abort .stale := by
  simp [matched, protectedRow]

def locked (n : Note) (dim : Nat) (today : String) : Program :=
  let args : List Cell := [n.bank, n.source, n.digest]
  .sql (FFI.Retain.locks "libpq") args fun locks =>
    if selectRows locks != some #[#[some ""]] then abort .storage else
    .sql matching args fun receipt => Id.run do
      let some rows := selectRows receipt | return abort .storage
      return matched n dim today rows

def run (env : Banks.Environment) (n : Note) : Program :=
  Banks.ensure env n.bank n.create fun dim => .today fun today =>
    match today with
    | none => .done (failure "clock unavailable")
    | some date => beginChecked false fun _ => locked n dim date

/-- An attributed observation is verbatim, not Markdown to reinterpret. Its
    audience is explicit (including the empty key). No refresh or replacement. -/
structure Capture where
  item : IndexInput
  source : String
  digest : String
  metadata : String
  day : Cell
  person : Cell
  kind : String
  checkOnly : Bool
  preview : Bool
  attributeTo : Cell
  attribution : String
  additional : List String := []

def singleCapture (body : Value) : Except String Capture := do
  let .obj fields := body | throw "invalid capture"
  unless fields.all (fun f => ["action","bank","source","content","tags","metadata","created_on","check_only","attribute_to"].contains f.1) do
    throw "invalid capture fields"
  let .bool checkOnly := go fields "check_only" (.bool false) | throw "invalid check_only"
  let target ← match fields.lookup "attribute_to" with
    | none => pure none
    | some (.str id) => do
      unless !id.isEmpty && !checkOnly && get body "action" == .str "capture" do
        throw "attribute_to requires a capture target"
      pure (some id)
    | _ => throw "invalid attribute_to"
  let .obj md := get body "metadata" | throw "capture metadata required"
  unless (md.lookup "also").isNone && (md.lookup "source").isNone do
    throw "source and also are reserved attribution fields"
  let some kind := str? (get (.obj md) "kind") | throw "capture kind required"
  unless !kind.isEmpty && (str? (get (.obj md) "audience_key")).isSome do throw "invalid capture scope"
  let filters := (md.filter fun f => ["kind","audience_key","project","person","era","author"].contains f.1).mergeSort
    (fun a b => a.1 ≤ b.1)
  unless filters.all (fun f => f.1 == "author" || (str? f.2).isSome) do throw "invalid capture filter"
  let day := get body "created_on"
  unless isNull day || (str? day).any FFI.Retain.canonicalDate do throw "invalid capture date"
  let v ← FFI.Retain.normalize (.obj (fields.filter (·.1 != "metadata"))) ""
  let some bank := str? (get v "bank") | throw "missing bank"
  let some source := str? (get v "source") | throw "missing source"
  let some text := str? (get v "content") | throw "missing content"
  let .arr tags := get v "tags" | throw "missing tags"
  return ⟨⟨bank, text, 0, jsonText (.obj filters), pgArray (tags.filterMap str?)⟩, source,
    String.fromUTF8! (FFI.Digest.digestHex text.toUTF8), jsonText (.obj md), str? day,
    str? (get (.obj md) "person"), kind, checkOnly, get body "action" == .str "preview_capture" || get body "action" == .str "preview_revision", target,
    jsonText (.obj (("source", .str source) :: md)), []⟩

/-- docs/source-contract.md: exact text, ordered tags, day and all projected
    filters must agree. Neither a digest nor semantic similarity suffices. -/
def sameProjection (a b : Capture) : Bool :=
  a.item.body == b.item.body && a.item.tags == b.item.tags && a.day == b.day &&
  a.item.metadata == b.item.metadata

theorem sameProjection_iff (a b : Capture) : sameProjection a b = true ↔
    a.item.body = b.item.body ∧ a.item.tags = b.item.tags ∧ a.day = b.day ∧
    a.item.metadata = b.item.metadata := by simp [sameProjection, and_assoc]

def captureRequest (body : Value) : Except String Capture := do
  let .obj fields := body | throw "invalid capture"
  let some raw := fields.lookup "origins" | return ← singleCapture body
  let .arr origins := raw | throw "invalid origins"
  let c ← singleCapture (.obj (fields.filter (·.1 != "origins")))
  unless !origins.isEmpty && c.attributeTo.isNone && !c.checkOnly &&
      [Value.str "capture", .str "preview_capture"].contains (get body "action") do
    throw "origins require a new capture"
  let .obj md := get body "metadata" | throw "missing metadata"
  let mut sources := [c.source]
  let mut entries := []
  for origin in origins do
    let .obj attrs := origin | throw "invalid origin"
    unless attrs.all (fun f => ["source","content","tags","created_on","metadata"].contains f.1) do
      throw "invalid origin fields"
    let other ← singleCapture (.obj (("bank", .str c.item.bank) :: attrs))
    unless sameProjection c other && !sources.contains other.source do throw "incompatible origin"
    let .obj attributes := get origin "metadata" | throw "missing origin metadata"
    sources := other.source :: sources
    entries := Value.obj (("source", .str other.source) :: attributes) :: entries
  return {c with metadata := jsonText (.obj (("also", .arr entries.reverse) :: md)),
                 additional := sources.reverse.tail}

-- Keep the original row, including additional stored attribution. Compare the
-- complete supplied fields rather than using JSON containment on nested arrays.
-- An attribution describes this exact passage, not a second retrieval key.
def captureMatch := "WITH candidates AS MATERIALIZED (SELECT *" ++ ordinary ++ "
 AND (content_hash=$3 OR (source=ANY($13::text[]) AND NOT (retain_params ? 'capture_successor')))
 ORDER BY id LIMIT 2 FOR UPDATE),
 items AS MATERIALIZED (SELECT i.document_id,i.bank_id,i.kind,i.metadata,i.standing,i.visibility_scope,
   i.scope_id,i.acl_principals,i.provenance_refs FROM memory_items i JOIN candidates c ON c.id=i.document_id
 ORDER BY i.id FOR UPDATE OF i)
 SELECT d.id::text, CASE WHEN d.tags=$5::text[]
 AND d.created_on IS NOT DISTINCT FROM $6::date AND d.person IS NOT DISTINCT FROM $7::text AND d.source_kind=$8
 AND " ++ Provenance.activeDocumentSql ++ " AND EXISTS (SELECT FROM items m WHERE m.document_id=d.id)
 AND NOT EXISTS (SELECT FROM items m WHERE m.document_id=d.id AND
   (m.bank_id<>d.bank_id OR m.kind<>'chunk' OR m.metadata IS DISTINCT FROM $10::jsonb OR NOT (" ++
   Provenance.activeChunkSql ++ "))) THEN CASE
 WHEN d.source=$2 AND d.content_hash=$3 AND d.original_text=$4 AND NOT EXISTS (SELECT FROM jsonb_each($9::jsonb) f
   WHERE d.document_metadata->f.key IS DISTINCT FROM f.value) THEN CASE
   WHEN $12::text IS NULL THEN 't'
   WHEN EXISTS (SELECT FROM documents p WHERE p.bank_id=$1 AND p.source=$2 AND p.id::text=$12
      AND p.retain_params->>'capture_successor'=d.id::text) THEN 'replayed_edit' END
 WHEN d.source=$2 AND d.id::text=$12 AND d.content_hash<>$3
   AND d.content_hash=encode(sha256(convert_to(d.original_text,'UTF8')),'hex')
   AND COALESCE(d.document_metadata->'also','[]')='[]'::jsonb
   AND d.document_metadata->'project' IS NOT DISTINCT FROM $10::jsonb->'project'
   AND NOT EXISTS (SELECT FROM jsonb_each($10::jsonb) f WHERE d.document_metadata->f.key IS DISTINCT FROM f.value)
   AND " ++ Provenance.unprotectedSql "d" ++ "
   AND NOT EXISTS (SELECT FROM items m WHERE m.document_id=d.id AND NOT (" ++ Provenance.unprotectedSql "m" ++ "))
   AND NOT EXISTS (SELECT FROM note_accounting a WHERE a.document_id=d.id AND a.verification_status='superseded')
   THEN 'edit'
 WHEN cardinality($13::text[])=1 AND d.content_hash=$3 AND d.original_text=$4 AND d.source<>$2 AND d.document_metadata->'project' IS NOT DISTINCT FROM $10::jsonb->'project'
   AND NOT EXISTS (SELECT FROM jsonb_each($10::jsonb) f WHERE d.document_metadata->f.key IS DISTINCT FROM f.value)
   AND " ++ Provenance.unprotectedSql "d" ++ "
   AND NOT EXISTS (SELECT FROM items m WHERE m.document_id=d.id AND NOT (" ++ Provenance.unprotectedSql "m" ++ "))
   AND jsonb_typeof(COALESCE(d.document_metadata->'also','[]'))='array'
 THEN (SELECT CASE WHEN count(*)=0 THEN 'attach' WHEN count(*)=1 AND bool_and(a=$11::jsonb) THEN 'present' END
       FROM jsonb_array_elements(d.document_metadata->'also') a WHERE a->>'source'=$2)
 END END FROM candidates d"

def captureCommit (id status : String) : Program :=
  .sql "COMMIT" [] (publish ⟨200, FFI.Retain.reply id status⟩)

/-- Check the existing bank under lock before indexing. Neither a matching
width alone nor a caller-supplied model establishes the embedding space. -/
def captureSpace (bank : String) (dim : Nat) (next : Program) : Program :=
  .embeddingModel fun configured => match configured with
  | none => abort .embedding
  | some model => .sql "SELECT embedding_model_id FROM banks WHERE bank_id=$1 AND embedding_dim=$2::int FOR SHARE"
      [bank,toString dim] fun result => match selectRows result with
      | some #[#[none]] => next
      | some #[#[some label]] =>
        if label == model || label == model ++ "@" ++ toString dim then next else abort .stale
      | _ => abort .storage

/-- Count the same embedding inputs as `indexThen`, including repeated overlap.
    The operator's price estimate is not a provider billing receipt. -/
def previewCapture (body : String) (status := "would_create") : Program :=
  match chunkParagraphs body with
  | .ok (first :: rest) =>
    let chars := rest.foldl (fun n chunk => n + chunk.content.length) first.content.length
    .sql "COMMIT" [] (publish (ok (.mkObj [("status", .str status),
      ("chunks", .num ⟨rest.length + 1, 0⟩), ("embedding_chars", .num ⟨chars, 0⟩)])))
  | _ => abort .storage

def insertCapture (c : Capture) (dim : Nat) (finish : String → Program) : Program := Id.run do
  let some (sql, _, _) := FFI.Retain.sqlStep .insert | return abort .storage
  return captureSpace c.item.bank dim <|
    .sql sql [c.item.bank,c.source,c.item.body,c.digest,c.item.tags,c.metadata,c.day,none,c.person,c.kind]
    fun result => match selectRows result with
    | some #[#[some id]] => indexThen c.item id dim
        (fun err => abort (if err.status == 503 then .embedding else .storage))
        (fun count => if count == 0 then abort .storage else finish id)
    | _ => abort .storage

-- The predecessor stays intact, including its original source, feedback and
-- chunks. Publish both the new index and the succession link in one commit.
def revisionMatched (c : Capture) (dim : Nat) (prior : String) (rows : Array Row) : Program :=
  match rows with
  | #[#[some id,some "replayed_edit"]] => captureCommit id "unchanged"
  | #[#[some id,some "edit"]] =>
    if prior != id then abort .stale else
    if c.preview then captureSpace c.item.bank dim (previewCapture c.item.body "would_revise") else
    insertCapture c dim fun successor =>
      .sql "UPDATE documents SET retain_params=jsonb_set(retain_params,'{capture_successor}',to_jsonb($4::text))
        WHERE bank_id=$1 AND source=$2 AND id=$3::uuid AND NOT (retain_params ? 'capture_successor')
        AND jsonb_typeof(retain_params)='object' RETURNING retain_params->>'capture_successor'"
        [c.item.bank,c.source,prior,successor] fun result =>
          if result.any (fun r => r.tag == "UPDATE 1" && r.rows == #[#[some successor]]) then
            captureCommit successor "revised" else abort .storage
  | _ => abort .stale

/-- docs/source-contract.md: an absent predecessor never authorizes creation.
    These obligations assume the locked query results, not SQL correctness. -/
theorem revision_absent (c : Capture) (dim : Nat) (prior : String) :
    revisionMatched c dim prior #[] = abort .stale := rfl

theorem revision_preview (c : Capture) (dim : Nat) (prior : String) :
    revisionMatched {c with preview := true} dim prior #[#[some prior,some "edit"]] =
      captureSpace c.item.bank dim (previewCapture c.item.body "would_revise") := by
  change (if prior != prior then abort .stale else _) = _
  simp

def captureMatched (c : Capture) (dim : Nat) (rows : Array Row) : Program := Id.run do
  match rows with
  | #[#[some id,some "t"]] =>
    if c.attributeTo.isSome then return abort .stale
    return captureCommit id "unchanged"
  | #[#[some id,some "present"]] =>
    if c.attributeTo.any (· != id) then return abort .stale
    return captureCommit id "unchanged"
  | #[#[some id,some "attach"]] =>
    if c.checkOnly then return abort .stale
    if c.preview then return captureCommit id "would_attribute"
    if c.attributeTo != some id then return abort .stale
    return .sql "UPDATE documents SET document_metadata=jsonb_set(document_metadata,'{also}',
      COALESCE(document_metadata->'also','[]'::jsonb) || jsonb_build_array($3::jsonb)), updated_at=now()
      WHERE bank_id=$1 AND id=$2::uuid AND NOT versioned AND standing='active' RETURNING id::text"
      [c.item.bank,id,c.attribution] fun result =>
        if result.any (fun r => r.tag == "UPDATE 1" && r.rows == #[#[some id]]) then
          captureCommit id "attributed" else abort .storage
  | #[] =>
    if c.checkOnly || c.attributeTo.isSome then return abort .stale
    if c.preview then return captureSpace c.item.bank dim (previewCapture c.item.body)
    return insertCapture c dim fun id => captureCommit id "created"
  | _ => return abort .stale

/-- docs/source-contract.md: “A matching capture only confirms the existing ID.”
Assumes the locked query's equality and visibility witness. -/
theorem capture_replay (c : Capture) (dim : Nat) (id : String) :
    captureMatched {c with attributeTo := none} dim #[#[some id,some "t"]] = captureCommit id "unchanged" := rfl

/-- docs/source-contract.md: a proposed attribution never creates a missing
    target. Assumes an empty locked result, not a prediction about SQL. -/
theorem attribution_missing (c : Capture) (dim : Nat) (id : String) :
    captureMatched {c with attributeTo := some id, checkOnly := false} dim #[] = abort .stale := rfl

theorem attribution_check_only (c : Capture) (dim : Nat) (id : String) :
    captureMatched {c with checkOnly := true} dim #[#[some id,some "attach"]] = abort .stale := rfl

theorem attribution_preview (c : Capture) (dim : Nat) (id : String) :
    captureMatched {c with checkOnly := false, preview := true} dim #[#[some id,some "attach"]] =
      captureCommit id "would_attribute" := rfl

theorem attribution_requires_target (c : Capture) (dim : Nat) (id : String) :
    captureMatched {c with attributeTo := none, checkOnly := false, preview := false} dim
      #[#[some id,some "attach"]] = abort .stale := rfl

/-- docs/source-contract.md: preview on an absent observation only checks the
    bank's embedding space and counts inputs, never entering the insert path.
    Assumes a truthful empty result from the locked matching query. -/
theorem preview_absent (c : Capture) (dim : Nat) :
    captureMatched {c with preview := true, checkOnly := false, attributeTo := none} dim #[] =
      captureSpace c.item.bank dim (previewCapture c.item.body) := rfl

theorem preview_finishes (body : String) :
    ∃ sql k, (sql = "COMMIT" ∨ sql = "ROLLBACK") ∧ previewCapture body = .sql sql [] k := by
  unfold previewCapture
  split <;> first | exact ⟨_, _, .inl rfl, rfl⟩ | exact ⟨"ROLLBACK", _, .inr rfl, rfl⟩

theorem missing_capture_check (c : Capture) (dim : Nat) :
    captureMatched {c with checkOnly := true} dim #[] = abort .stale := rfl

theorem capture_mismatch (c : Capture) (dim : Nat) (id : String) :
    captureMatched c dim #[#[some id,none]] = abort .stale := rfl

-- Take every source lock in a stable order before the shared digest lock.
-- The existing single-source path already locks its source then its digest.
def lockOrigins (c : Capture) (next : Program) : Program :=
  if c.additional.isEmpty then next else
  .sql "SELECT pg_advisory_xact_lock(hashtextextended('retain-source:' || $1::text || ':' || s,0))
    FROM (SELECT s FROM unnest($2::text[]) AS u(s) ORDER BY s COLLATE \"C\") ordered"
    [c.item.bank,pgArray (c.source :: c.additional)] fun result =>
      match selectRows result with
      | some rows => if rows.size == c.additional.length + 1 then next else abort .storage
      | none => abort .storage

-- Keep the indexed source/digest lookup for replay. A new source binding
-- must also rule out reuse of a secondary origin on another passage. All
-- capture writers hold the corresponding source locks across both queries.
def guardOrigins (c : Capture) (rows : Array Row) (next : Program) : Program :=
  match rows with
  | #[] | #[#[some _, some "attach"]] =>
    if c.checkOnly then abort .stale else
    .sql ("SELECT 1" ++ ordinary ++ " AND NOT (retain_params ? 'capture_successor')
      AND document_metadata ? 'also' AND EXISTS (SELECT FROM jsonb_array_elements(document_metadata->'also') x
        WHERE x->>'source'=ANY($2::text[])) LIMIT 1") [c.item.bank,pgArray (c.source :: c.additional)] fun result =>
      match selectRows result with
      | some #[] => next
      | some _ => abort .stale
      | none => abort .storage
  | _ => next

theorem guardOrigins_missing_check (c : Capture) (next : Program) :
    guardOrigins {c with checkOnly := true} #[] next = abort .stale := rfl

def capture (env : Banks.Environment) (c : Capture) (prior : Cell := none) : Program :=
  Banks.ensure env c.item.bank false fun dim => beginChecked false fun _ =>
    let args : List Cell := [c.item.bank,c.source,c.digest]
    lockOrigins c <| .sql (FFI.Retain.locks "libpq") args fun locks =>
      if selectRows locks != some #[#[some ""]] then abort .storage else
      let fields : List Cell := [c.item.body,c.item.tags,c.day,c.person,c.kind,c.metadata,c.item.metadata,c.attribution,prior,
        pgArray (c.source :: c.additional)]
      .sql captureMatch (args ++ fields)
        fun result => match selectRows result with
        | some rows => match prior with
          | none => guardOrigins c rows (captureMatched c dim rows)
          | some id => revisionMatched c dim id rows
        | none => abort .storage

-- Exact, top-level metadata membership in one statement snapshot. Include
-- secondary origins only under their own attributes, never the parent's.
-- A matched but inaccessible row invalidates the snapshot, not a subtraction.
-- Before expanding origins, exclude only rows that cannot supply a match.
-- Never require an additional origin to share the primary's selector.
-- One aggregate checks all items; an empty item set returns NULL (refusal).
def membersSql := "WITH current_docs AS (SELECT *" ++ ordinary ++ "
 AND NOT (retain_params ? 'capture_successor')
 AND (document_metadata ? 'also' OR document_metadata->>$2::text=ANY($3::text[])))
 SELECT a.attrs->>$2::text,a.source,d.id::text,d.content_hash,a.secondary,
 (" ++ Provenance.unprotectedSql "d" ++ " AND jsonb_typeof(d.document_metadata->'audience_key')='string'
  AND d.content_hash=encode(sha256(convert_to(d.original_text,'UTF8')),'hex')
  AND (SELECT bool_and((m.bank_id=d.bank_id AND m.kind='chunk' AND " ++ Provenance.unprotectedSql "m" ++ "
     AND m.metadata->'audience_key' IS NOT DISTINCT FROM d.document_metadata->'audience_key'
     AND m.metadata->'project' IS NOT DISTINCT FROM d.document_metadata->'project') IS TRUE)
     FROM memory_items m WHERE m.document_id=d.id))
 FROM current_docs d CROSS JOIN LATERAL (
   SELECT d.document_metadata,d.source,false
   UNION ALL SELECT x,x->>'source',true FROM jsonb_array_elements(d.document_metadata->'also') x
 ) a(attrs,source,secondary)
 WHERE jsonb_typeof(a.attrs->$2::text)='string' AND a.attrs->>$2::text=ANY($3::text[])
 ORDER BY 1,2,3,5"

def member (row : Row) : Option Value := do
  let #[some value,some source,some id,some digest,some secondary,some "t"] := row | none
  guard (!source.isEmpty && (secondary == "t" || secondary == "f"))
  return .obj [("value",.str value),("source",.str source),("document_id",.str id),
    ("content_hash",.str digest),("secondary",.bool (secondary == "t"))]

def membershipReply (receipt : Option Result) : Program := Id.run do
  let some rows := selectRows receipt | return refuse .storage
  let some members := rows.toList.mapM member | return refuse .stale
  return .done ⟨200, jsonText (.obj [("status",.str "current"),("members",.arr members)])⟩

theorem membership_unavailable : membershipReply none = refuse .storage := rfl

def captureMembers (bank field : String) (values : List String) : Program :=
  .sql Banks.checkSql [bank] fun receipt => match selectRows receipt with
  | some #[#[some _]] => .sql membersSql [bank,field,pgArray values] membershipReply
  | some #[] => .done (Banks.missing bank)
  | _ => refuse .storage

inductive WithdrawalGuard where
  | ordinary (expected : Cell)
  | head (rev : Nat)

structure Withdrawal where
  bank : String
  source : String
  id : String
  guard : WithdrawalGuard

-- Lock the same ordinary parent as retain. No grant on a bank alone can
-- authorize rewriting a separately confined parent or item.
def withdrawSql (g : WithdrawalGuard) :=
  let (parent, state, audience, child) := match g with
    | .ordinary _ => ("SELECT *" ++ ordinary ++ " AND source=$2 AND id=$3::uuid FOR UPDATE",
        stateFields, " AND NOT (d.document_metadata ? 'audience_key')", " OR i.metadata ? 'audience_key'")
    | .head _ => ("SELECT d.*,h.head_rev FROM doc_heads h JOIN documents d ON d.id=h.document_id
        AND d.bank_id=h.bank_id AND d.source=h.source AND d.versioned
        WHERE h.bank_id=$1 AND h.source=$2 AND h.document_id=$3::uuid FOR UPDATE OF h,d",
        "d.id::text,d.head_rev::text", "", "")
  "WITH parent AS MATERIALIZED (" ++ parent ++ "),
 items AS MATERIALIZED (SELECT i.bank_id,i.visibility_scope,i.scope_id,i.acl_principals,i.metadata
 FROM memory_items i JOIN parent d ON i.document_id=d.id
 ORDER BY i.id FOR UPDATE OF i)
 SELECT " ++ state ++ ", standing, (" ++ Provenance.sharedScopeSql "d" ++ audience ++ "
 AND NOT EXISTS (SELECT FROM items i WHERE
 i.bank_id<>d.bank_id OR NOT (" ++ Provenance.sharedScopeSql "i" ++ ")" ++ child ++ ")) FROM parent d"

def confirmWithdrawal (w : Withdrawal) : Program :=
  .sql "COMMIT" [] (publish (ok (.mkObj [("status",.str "withdrawn"),("outcome",.str "withdrawn"),
    ("document_id",.str w.id)])))

def markWithdrawn (w : Withdrawal) (current : Provenance.Standing) : Program :=
  let target := Provenance.meetStanding current .retracted
  if current == target then confirmWithdrawal w else
  let versioned := match w.guard with | .head _ => "true" | .ordinary _ => "false"
  .sql "UPDATE documents SET standing=$4 WHERE bank_id=$1 AND source=$2 AND id=$3::uuid AND versioned=$5::boolean
    RETURNING id::text,standing" [w.bank,w.source,w.id,target.toString,versioned] fun result =>
    if result.any (fun r => r.tag == "UPDATE 1" && r.rows == #[#[some w.id,some "retracted"]]) then
      confirmWithdrawal w
    else abort .storage

/-- Spire v1 §3: withdrawal is idempotent. After authorization and state
    validation a retracted row goes straight to confirmation, never a write. -/
theorem withdrawal_replay (w : Withdrawal) :
    markWithdrawn w .retracted = confirmWithdrawal w := by rfl

theorem withdrawal_target (current : Provenance.Standing) :
    Provenance.meetStanding current .retracted = .retracted := by cases current <;> rfl

def guardedWithdrawal (w : Withdrawal) (current : Provenance.Standing) (state : String) : Program :=
  match w.guard with
  | .ordinary expected => if expected.any (· != stateToken state) then abort .stale else markWithdrawn w current
  | .head rev => if state = toString rev then markWithdrawn w current else abort .stale

/-- docs/source-contract.md: a stale approval cannot withdraw a newer revision.
Assumes the locked result is the current PostgreSQL head revision in decimal. -/
theorem stale_head_rollback (w : Withdrawal) (current : Provenance.Standing) (rev : Nat)
    (state : String) (head : w.guard = .head rev) (changed : state ≠ toString rev) :
    guardedWithdrawal w current state = abort .stale := by
  simp only [guardedWithdrawal, head, ite_eq_right changed]

def withdraw (w : Withdrawal) : Program := beginChecked false fun _ =>
  .sql (withdrawSql w.guard) [w.bank,w.source,w.id] fun receipt => Id.run do
    let some rows := selectRows receipt | return abort .storage
    let #[#[some id,some state,some standing,some "t"]] := rows | return abort .denied
    if id != w.id then return abort .denied
    let some current := Provenance.Standing.ofString? standing | return abort .storage
    return guardedWithdrawal w current state

end Notes
end
end ProspectaSpec.Engine
