module
public import ProspectaSpec.Engine.FileInput

namespace ProspectaSpec.Engine.Files
open LeanJson VbmLlm ChunkerRegistry
@[expose] public section

def response (status : String) (ids : List String := []) (items : Nat := 0) : Reply :=
  ⟨200, jsonText (.obj [("status",.str status), ("document_ids",.arr (ids.map Value.str)),
    ("items_added",num items)])⟩

/-- A local adapter can check eligibility before opening the file. -/
def selectFile (v : Value) : Except String Reply := do
  let some path := string (get v "path") | throw "path required"
  let rel ← opt (get v "relative") path
  let ignore ← opt (get v "ignore") ""
  return ok (.mkObj [("selected",.bool (eligible path rel ignore (get v "plugin" == .bool true)))])

structure Counts where
  created : Nat := 0
  replaced : Nat := 0
  unchanged : Nat := 0
  skipped : Nat := 0
  errors : Nat := 0
  items : Nat := 0

def Counts.indexed (c : Counts) := c.created + c.replaced
def Counts.seen (c : Counts) := c.indexed + c.unchanged + c.skipped + c.errors

def record (c : Counts) (status : String) (items : Nat) : Option Counts :=
  match status with
  | "new" => some {c with created := c.created+1, items := c.items+items}
  | "replaced" => some {c with replaced := c.replaced+1, items := c.items+items}
  | "unchanged" => some {c with unchanged := c.unchanged+1}
  | "skipped" => some {c with skipped := c.skipped+1}
  | "error" => some {c with errors := c.errors+1}
  | _ => none

-- _sweeper.py:run_one_pass at 14a99e9: each file is counted once,
-- including a parser failure. Assumes one honest receipt per attempted file.
theorem recorded_once (c d : Counts) (s : String) (n : Nat) (h : record c s n = some d) :
    d.seen = c.seen + 1 := by
  unfold record at h
  split at h <;> cases h <;> simp [Counts.seen, Counts.indexed] <;> omega

example : record {} "error" 0 = some {errors := 1} := rfl

def tally (files : List Value) : Except String Counts := do
  let mut c : Counts := {}
  for file in files do
    let some status := string (get file "status") | throw "invalid file outcome"
    let some n := nat? (get file "items_added") | throw "invalid item count"
    let some next := record c status n | throw "unknown file status"
    c := next
  return c

def summary (v : Value) : Except String Reply := do
  let .arr files := get v "files" | throw "files required"
  let c ← tally files
  return ⟨200,jsonText (.obj [("documents_added",num c.created),("documents_replaced",num c.replaced),
    ("files_unchanged",num c.unchanged),("files_skipped",num c.skipped),("errors",num c.errors),
    ("files_scanned",num c.seen),("memory_items_added",num c.items)])⟩

def chunkMetadata (p : Part) (path : String) (c : ParagraphChunk) : String :=
  let fields := match p.metadata with | .obj entries => entries | _ => []
  jsonText (.obj (fields ++ [("source_path",.str path), ("chunk_index",num c.ordinal),
    ("start_char",num c.charStart), ("end_char",num c.charEnd)]))

def protectedSql := " NOT d.versioned AND NOT EXISTS (SELECT FROM source_refs sr WHERE sr.document_id=d.id) "

/-- Recognize a legacy file only by its positional chunk metadata. A display
    name ending in .md does not give a file ownership over an ordinary note. -/
def ownedSql := "(d.retain_params->>'origin'='file' OR (NOT (d.document_metadata ? 'source_path') AND EXISTS (
 SELECT FROM memory_items i WHERE i.document_id=d.id AND i.bank_id=d.bank_id AND i.kind='chunk'
 AND i.metadata ?& ARRAY['source_path','chunk_index','start_char','end_char'])))"

def repairSql := "UPDATE documents d SET original_text=$3,tags=$5::text[],document_metadata=$6::jsonb,
 created_on=$7::date,person=$8,source_kind=$9,updated_at=now(),retain_params=d.retain_params ||
 jsonb_build_object('origin','file','path',$10::text)
 WHERE d.bank_id=$1 AND d.source=$2 AND d.content_hash=$4 AND d.id=$11::uuid AND " ++
 protectedSql ++ " AND " ++ ownedSql ++ " RETURNING id::text"

def insertSql := "INSERT INTO documents (bank_id,source,original_text,content_hash,tags,document_metadata,
 created_on,person,source_kind,retain_params) VALUES ($1,$2,$3,$4,$5::text[],$6::jsonb,$7::date,$8,$9,
 jsonb_build_object('origin','file','path',$10::text)) RETURNING id::text"

/-- One commit for the whole parser output; never prune between siblings. -/
def store (s : Snapshot) (dim : Nat) (finish : Finish) (status : String) (bound : List (String × String)) : Program :=
  let count := (s.parts.map (·.chunks.length)).sum
  let success := fun ids => finish (response status ids.reverse count)
  let write := s.parts.foldr (fun part next ids =>
    let md := jsonText part.metadata
    let tags := pgArray part.tags
    let args : List Cell := [s.bank,s.source,part.body,part.digest,tags,md,
      part.fields.createdOn.map Expand.SimpleDate.toIso,part.fields.person,part.fields.sourceKind,s.path]
    let continueWith := fun (id : String) => Id.run do
      let tail := next (id :: ids)
      if part.chunks.isEmpty then return tail
      let input : Notes.IndexInput := ⟨s.bank,part.body,0,md,tags⟩
      return Program.embed (part.chunks.map (·.content)) dim fun vectors =>
        Notes.insertChunks input id part.chunks finish tail vectors (chunkMetadata part s.path)
    let previous := bound.lookup part.digest
    let stmt := if previous.isSome then repairSql else insertSql
    query stmt (args ++ previous.toList.map some) "file write failed" (fun receipt => Id.run do
      let #[#[some id]] := receipt.rows | return finish (failure "missing file receipt")
      if previous.isNone then return continueWith id
      return query "DELETE FROM memory_items WHERE bank_id=$1 AND document_id=$2::uuid AND kind='chunk'"
        [s.bank,id] "failed to clear old chunks" (fun _ => continueWith id) finish) finish) success
  write []

def existingSql := "SELECT d.id::text, d.content_hash, d.source, COALESCE(" ++ ownedSql ++ ",false),
 d.original_text=w->>'body' AND d.document_metadata=w->'metadata' AND to_jsonb(d.tags)=w->'tags'
 AND d.retain_params->>'path'=$5 AND (SELECT count(*) FROM memory_items i
   WHERE i.document_id=d.id AND i.bank_id=d.bank_id AND i.kind='chunk')=(w->>'count')::int
 FROM documents d LEFT JOIN LATERAL (SELECT $4::jsonb->d.content_hash AS w) input ON true
 WHERE d.bank_id=$1 AND " ++ protectedSql ++ " AND (d.source=$2 OR d.content_hash=ANY($3::text[]))
 ORDER BY d.id FOR UPDATE OF d"

def manifest (parts : List Part) : String := jsonText (.obj (parts.map fun p =>
  (p.digest, .obj [("body",.str p.body),("metadata",p.metadata),("tags",.arr (p.tags.map Value.str)),
    ("count",num p.chunks.length)])))

inductive Decision where
  | conflict
  | replay (ids : List String)
  | write (obsolete : List String) (bound : List (String × String))

def decideFile (source : String) (hashes : List String) (rows : Array Row) : Decision := Id.run do
  let mut obsolete := []
  let mut bound := []
  let mut complete := []
  for row in rows do
    let #[some id,some hash,name,some owned,matched] := row | return .conflict
    if owned == "t" && name == some source then
      if hashes.contains hash then bound := (hash,id) :: bound else obsolete := id :: obsolete
      if matched == some "t" then complete := (hash,id) :: complete
    else if hashes.contains hash then return .conflict
  let ids := hashes.filterMap fun hash => (complete.lookup hash)
  if ids.length == hashes.length && obsolete.isEmpty then return .replay ids
  return .write obsolete bound

def applyDecision (s : Snapshot) (dim : Nat) (finish : Finish) : Decision → Program
  | .conflict => finish (failure "file content already bound to another owner" 409)
  | .replay ids => finish (response "unchanged" ids)
  | .write [] bound => store s dim finish (if bound.isEmpty then "new" else "replaced") bound
  | .write ids bound =>
    let sql := "DELETE FROM documents d WHERE d.bank_id=$1 AND d.source=$2 AND d.id=ANY($3::uuid[]) AND " ++
      protectedSql ++ " AND " ++ ownedSql
    query sql [s.bank,s.source,pgArray ids] "file replacement failed" (fun r =>
      if r.tag == s!"DELETE {ids.length}" then store s dim finish "replaced" bound
      else finish (failure "file binding changed" 409)) finish

def index (s : Snapshot) : Program :=
  if s.parts.isEmpty then .done (response "skipped") else transaction fun finish =>
    let hashes := s.parts.map (·.digest)
    let args : List Cell := [s.bank,s.source,pgArray hashes]
    let locks := "WITH src AS MATERIALIZED (SELECT pg_advisory_xact_lock(hashtextextended('retain-source:' || $1::text || ':' || $2::text, 0)))
     SELECT pg_advisory_xact_lock(hashtextextended('retain:' || $1::text || ':' || h, 0)) FROM src,
     unnest($3::text[]) AS h ORDER BY h COLLATE \"C\""
    query locks args "file lock failed" (fun _ =>
      query Banks.checkSql [s.bank] "failed to read bank" (fun r => Id.run do
        let #[#[some raw]] := r.rows | return finish (Banks.missing s.bank)
        let some dim := raw.toNat? | return finish (failure "invalid bank width")
        unless dim > 0 && dim ≤ 2147483647 do return finish (failure "invalid bank width")
        return query existingSql (args ++ [some (manifest s.parts),some s.path]) "file lookup failed"
          (fun rows => applyDecision s dim finish (decideFile s.source hashes rows.rows)) finish) finish) finish

def remove (bank : String) (sources : List String) (onlyFiles : Bool) : Program :=
  let sql := "DELETE FROM documents d WHERE d.bank_id=$1 AND d.source=ANY($2::text[]) AND " ++
    protectedSql ++ " AND d.standing <> 'retracted'" ++ (if onlyFiles then " AND " ++ ownedSql else "")
  query sql [bank,pgArray sources] "removal failed" fun r =>
    match (r.tag.dropPrefix "DELETE ").toString.toNat? with
    | some n => .done (ok (.mkObj [("removed",.num n)]))
    | none => .done (failure "removal not confirmed")

-- PRINCIPLES.md P7: sweeper and direct ingestion share one path. A replay
-- must not request embedding, retirement, or any other mutation.
theorem replay_no_write (s : Snapshot) (dim : Nat) (finish : Finish) (ids : List String) :
    applyDecision s dim finish (.replay ids) = finish (response "unchanged" ids) := rfl

theorem skipped_no_effects (s : Snapshot) (h : s.parts = []) :
    index s = .done (response "skipped") := by
  cases s with
  | mk bank path source parts =>
    change parts = [] at h
    subst parts
    rfl

end
end ProspectaSpec.Engine.Files
