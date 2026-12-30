module
public import ProspectaSpec.Engine.Notes
public import ProspectaSpec.Provenance.Types
public import ProspectaSpec.Engine.Configuration
public import VbmLlm.OpenAI.Request
public import ProspectaSpec.FFI.DocRequest
public import ProspectaSpec.FFI.DocRead
public import ProspectaSpec.FFI.DocPage
public import ProspectaSpec.FFI.DocWrite
public import ProspectaSpec.FFI.DocsChunker

namespace ProspectaSpec.Engine.Documents
open LeanJson VbmLlm DocsStore.Write FFI.Codec.Persistence
@[expose] public section

abbrev Operation := Routes.Document

structure Request where
  op : Operation
  bank : String
  source : String
  fields : Value

def decode (op : Operation) (fallback : String) (body : Value) : Except String Request := do
  let v ← FFI.DocRequest.normalize body op fallback
  let some bank := str? (get v "bank") | throw "missing bank"
  let key := if op == .list then "prefix" else "source"
  return ⟨op, bank, (str? (get v key)).getD "", v⟩

structure Context extends Request where
  retention : String
  mode : Configuration.IndexMode

inductive Failure where
  | storage | connection | bank (detail : String) | source | missing | revision
  | corrupt | reconstruction | writeIntegrity | indexing | unconfirmed | incomplete | withheld

def Failure.fields : Failure → String × String × Cell × Nat
  | .storage => ("unavailable", "provider", none, 200)
  | .connection => ("unavailable", "timeout", none, 200)
  | .bank detail => ("unknown_bank", "scope", detail, 200)
  | .source => ("invalid_source", "malformed", "source must be a non-empty string", 200)
  | .missing => ("not_found", "scope", "document not found", 200)
  | .withheld => ("withheld", "scope", none, 403)
  | .revision => ("revision_not_found", "scope", "revision not found", 200)
  | .corrupt => ("corrupt", "provider", "integrity check failed", 200)
  | .reconstruction => ("reconstruction_failed", "provider", "integrity check failed", 200)
  | .writeIntegrity => ("corrupt", "provider", "head integrity check failed", 500)
  | .indexing => ("indexing_failed", "provider", "document indexing failed; retry the write", 503)
  | .unconfirmed => ("commit_unconfirmed", "provider", none, 200)
  | .incomplete => ("history_incomplete", "provider", "revision ledger inconsistent", 200)

def unavailable (c : Context) (failure : Failure := .storage) : Program :=
  let (outcome, reason, detail, code) := failure.fields
  let extra := match detail with | some d => [("detail", Value.str d)] | none => []
  .structured code (jsonText (.obj ([("status", .str "unavailable"), ("reason", .str reason),
    ("outcome", .str outcome), ("retention", .str c.retention)] ++ extra)))

def count (c : Context) (key : String) := (nat? (get c.fields key)).getD 0

def stamp (column : String) := "to_char(" ++ column ++ r#" AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"+00:00"')"#

/-- An exact read can release any passage, including prior text. Require the
    current document and all its chunks to be active. Filter *before* paging;
    leave the separate binding checks intact for damaged heads. -/
def eligibleHead := " EXISTS (SELECT FROM documents d WHERE d.id=h.document_id AND " ++
  Provenance.activeNoteSql ++ ")"

/-- 0023: positive revisions, unique per (bank,source,rev). A count equal to
    head_rev with no revision above it implies a full sequence. The aggregate
    and page share one statement snapshot. NULL document_id signals a failed
    binding/ledger check; a valid id with NULL rev witnesses an exhausted page. -/
def historySql := "SELECT h.bank_id,h.source,p.rev,
    CASE WHEN d.id IS NOT NULL AND audit.n=h.head_rev AND audit.consistent THEN h.document_id::text END,
    p.content_sha256,p.size_bytes,p.author,p.message,p.metadata::text," ++ stamp "p.created_at" ++ "
  FROM doc_heads AS h LEFT JOIN documents AS d ON d.id=h.document_id AND d.bank_id=h.bank_id
    AND d.source=h.source AND d.versioned AND d.content_hash=h.content_hash
  CROSS JOIN LATERAL (SELECT count(*) n, bool_and(r.document_id=h.document_id AND
    (r.rev<h.head_rev OR (r.rev=h.head_rev AND r.content_sha256=h.content_hash AND r.size_bytes=h.size_bytes))) consistent
    FROM document_revisions r WHERE r.bank_id=h.bank_id AND r.source=h.source) audit
  LEFT JOIN LATERAL (SELECT rev,content_sha256,size_bytes,author,message,metadata,created_at
    FROM document_revisions WHERE bank_id=$1 AND source=$2 ORDER BY rev DESC LIMIT $3::int OFFSET $4::bigint) p ON true
  WHERE h.bank_id=$1 AND h.source=$2 AND" ++ eligibleHead ++ " ORDER BY p.rev DESC"

def listSql := "SELECT h.bank_id,h.source,d.id::text,h.head_rev,h.content_hash,h.size_bytes,h.metadata::text,
    array_to_json(h.tags)::text," ++ stamp "h.created_at" ++ "," ++ stamp "h.updated_at" ++ "
  FROM (SELECT * FROM doc_heads h WHERE bank_id=$1 AND starts_with(source,$2) AND" ++ eligibleHead ++ "
    ORDER BY source ASC LIMIT $3::int OFFSET $4::bigint) h
  LEFT JOIN documents d ON d.id=h.document_id AND d.bank_id=h.bank_id AND d.source=h.source
    AND d.versioned AND d.content_hash=h.content_hash ORDER BY h.source ASC"

/-- Migration 0023: document_id is a non-null FK with ON DELETE CASCADE.
    Join by that identity so both rows can be locked. A bad binding must
    produce a row with no text, never a clean miss or another bank's text. -/
def checkedHead := " FROM doc_heads h JOIN documents d ON d.id=h.document_id WHERE h.bank_id=$1 AND h.source=$2"

def visibleHead := checkedHead ++ " AND " ++ Provenance.activeNoteSql

def checkedText := "CASE WHEN d.bank_id=h.bank_id AND d.source=h.source AND d.versioned
    AND d.content_hash=h.content_hash AND octet_length(d.original_text)=h.size_bytes THEN d.original_text END"

def readSql := "SELECT h.document_id::text, h.head_rev, h.content_hash, h.size_bytes, COALESCE(h.metadata::text, '{}'), COALESCE(array_to_json(h.tags)::text, '[]'), " ++
  stamp "h.created_at" ++ ", " ++ stamp "h.updated_at" ++ ", " ++ checkedText ++ ", d.versioned" ++ visibleHead

def revisions := "SELECT rev, content_sha256, size_bytes, reverse_delta, COALESCE(metadata::text, '{}'), " ++ stamp "created_at" ++
  " FROM document_revisions WHERE bank_id=$1 AND source=$2 AND rev >= $3::int AND rev < $4::int AND document_id=$5::uuid
    AND EXISTS (SELECT 1" ++ visibleHead ++ " AND h.document_id=$5::uuid AND h.head_rev=$4::int) ORDER BY rev DESC"

def strings (r : Row) := r.map (·.getD "")

inductive Page where
  | empty | exhausted | last | more (nextOffset : Nat)
  deriving DecidableEq

def classify (offset limit received : Nat) : Page :=
  if received == 0 then (if offset == 0 then .empty else .exhausted)
  else if limit < received then .more (offset + limit) else .last

theorem continuation_iff (offset limit received next : Nat) :
    classify offset limit received = .more next ↔ limit < received ∧ next = offset + limit := by
  by_cases zero : received = 0
  · by_cases first : offset = 0 <;> simp [classify, zero, first]
  by_cases more : limit < received <;> simp [classify, zero, more] <;> omega

def Page.fields : Page → List (String × Value)
  | .empty => [("outcome", .str "empty"), ("has_more", .bool false)]
  | .exhausted => [("outcome", .str "exhausted"), ("has_more", .bool false)]
  | .last => [("outcome", .str "page"), ("has_more", .bool false)]
  | .more n => [("outcome", .str "page"), ("has_more", .bool true),
      ("next_offset", .num (VbmLlm.OpenAI.natNumber n))]

def pageRows (c : Context) (history : Bool) (rows : Array Row) : Except Failure (Array Row) := do
  if history && rows.isEmpty then throw .missing
  for row in rows do
    unless row.size == 10 && row[0]! == some c.bank do throw .storage
    let some source := row[1]! | throw .storage
    if history then
      unless source == c.source do throw .storage
      if row[3]!.isNone then throw .incomplete
    else
      unless source.startsWith c.source do throw .storage
      if row[2]!.isNone then throw .corrupt
  if history && rows.size == 1 && rows[0]![2]!.isNone then
    unless count c "offset" > 0 && (rows[0]!.extract 4 10).all Option.isNone do throw .incomplete
    return #[]
  let mut previous : Option Nat := none
  for row in rows do
    let some rev := (row[if history then 2 else 3]!).bind String.toNat? | throw .storage
    if rev == 0 then throw .storage
    if history && (row[3]! != rows[0]![3]! || previous.any (· != rev + 1)) then throw .incomplete
    previous := some rev
  return rows

theorem missing_not_exhausted (c : Context) : pageRows c true #[] = .error .missing := by rfl

def page (c : Context) : Program :=
  let history := c.op == .history
  let limit := count c "limit"
  let offset := count c "offset"
  .sql (if history then historySql else listSql) [c.bank,c.source,toString (limit+1),toString offset] fun result => Id.run do
    let some rows := selectRows result | return unavailable c
    if rows.size > limit + 1 then return unavailable c
    match pageRows c history rows with
    | .error why => return unavailable c why
    | .ok records =>
      if records.size > limit && (FFI.DocPage.fields #[records[limit]!] history).isNone then return unavailable c
      let some data := FFI.DocPage.fields (records.take limit) history | return unavailable c
      let fields := (classify offset limit records.size).fields
      return .done ⟨200,jsonText (.obj ([("status",.str "ok"),("retention",.str c.retention)] ++ fields ++ data))⟩

def read (c : Context) : Program := .sql readSql [c.bank, c.source] fun result => Id.run do
  let some rows := selectRows result | return unavailable c
  if rows.isEmpty then return unavailable c .missing
  let #[row] := rows | return unavailable c
  if row.size != 10 then return unavailable c
  if row.any Option.isNone || row[9]! != some "t" then return unavailable c .corrupt
  let h := strings row ++ #[c.bank, c.source, c.retention]
  let some actual := h[1]!.toNat? | return unavailable c
  let rev := count c "rev"
  let render := fun rows => match FFI.DocRead.read h rows rev.toUInt64
      (count c "offset").toUInt64 (count c "limit").toUInt64 with
    | .ok doc => Program.done ⟨200, jsonText (.obj [("status",.str "ok"),("outcome",.str "found"),
        ("doc",doc),("retention",.str c.retention)])⟩
    | .error (.documentNotFound _) => unavailable c .revision
    | .error _ => unavailable c (if rev > 0 && rev < actual then .reconstruction else .corrupt)
  if rev == 0 || rev ≥ actual then return render #[]
  return .sql revisions [c.bank, c.source, toString rev, h[1]!, h[0]!] fun receipt =>
    match selectRows receipt with
    | some rs => if rs.all (fun row => row.size == 6 && row.all Option.isSome) then render (rs.map strings)
      else unavailable c .reconstruction
    | none => unavailable c

structure Write extends Context where
  content : String
  metadata : String
  tags : String
  width : Nat
  previous : Nat
  plan : Plan
  delta : Cell

def bind (w : Write) (id : String) : Param → Cell
  | .bank => w.bank
  | .source => w.source
  | .content => w.content
  | .digest => w.plan.digest
  | .tags => w.tags
  | .meta => w.metadata
  | .docId => id
  | .size => toString w.content.utf8ByteSize
  | .rev => toString w.plan.rev
  | .author => str? (get w.fields "author")
  | .message => str? (get w.fields "message")
  | .prev => toString w.previous
  | .delta => w.delta
  | _ => none

def abort (result : Program) : Program := .sql "ROLLBACK" [] fun _ => result

def indexingFailed (c : Context) := unavailable c .indexing

inductive IndexAction where
  | indexed | queued | cleared | unchanged
  deriving DecidableEq

def indexAction (p : Plan) : IndexAction :=
  if p.effects.contains .enqueue then .queued else if p.effects.contains .insertChunks then .indexed
  else if p.effects.contains .clearChunks then .cleared else .unchanged

def IndexAction.code : IndexAction → String
  | .indexed => "indexed"
  | .queued => "queued"
  | .cleared => "cleared"
  | .unchanged => "unchanged"

def confirmed (p : Plan) (receipt : Option Result) : Except Failure (DocsStore.PutStatus × IndexAction) :=
  if commitConfirmed receipt then .ok (p.status, indexAction p)
  else .error .unconfirmed

theorem confirmed_requires_commit (p : Plan) (receipt : Option Result) (saved : DocsStore.PutStatus × IndexAction)
    (h : confirmed p receipt = .ok saved) :
    receipt = some ⟨"COMMIT", #[]⟩ ∧ saved = (p.status, indexAction p) := by
  obtain _ | ⟨tag, rows⟩ := receipt
  · contradiction
  unfold confirmed at h
  split at h <;> simp_all [commitConfirmed]

def commit (w : Write) (id : String) : Program := .utc fun stamp => Id.run do
  let some time := stamp | return abort (unavailable w.toContext)
  return .sql "COMMIT" [] fun receipt => match confirmed w.plan receipt with
    | .error why => unavailable w.toContext why
    | .ok (status, action) =>
      let fields := #[w.bank, w.source, id, time, (bind w id .author).getD "", w.plan.digest,
        status.toString, w.retention]
      let reply := FFI.DocWrite.value fields w.plan.rev.toUInt64 w.content.utf8ByteSize.toUInt64
      .done (ok ((reply.setObjVal! "outcome" (.str status.toString)).setObjVal! "index_action" (.str action.code)))

def persistWith (w : Write) (initial : String) (model : Cell) : Program :=
  let failed := abort (unavailable w.toContext)
  let onIndexError := fun (r : Reply) => if r.status == 503 then abort (indexingFailed w.toContext) else failed
  let run := w.plan.effects.foldr (fun e next id =>
    match FFI.DocWrite.sqlStep e with
    | none => Notes.index ⟨w.bank, w.content, 0, w.metadata, w.tags⟩ id w.width onIndexError (next id)
    | some (sql, args, mode) => Program.sql sql (args.map fun slot => match slot with
        | .providerModel => model
        | _ => bind w id slot) fun result => Id.run do
      let some r := result | return failed
      if mode == "id" then
        let #[#[some key]] := r.rows | return failed
        return next key
      if mode == "one" && r.tag != "UPDATE 1" && r.tag != "INSERT 0 1" then return failed
      return next id) (commit w)
  run initial

def persist (w : Write) (initial : String) : Program :=
  if w.plan.effects.contains .enqueue then .embeddingModel fun model =>
    if model.isNone then abort (indexingFailed w.toContext) else persistWith w initial model
  else persistWith w initial none

def choose (c : Context) (width actual : Nat) (id hash text : String) : Program :=
  let content := (str? (get c.fields "content")).getD ""
  let md := get c.fields "metadata"
  let tags := get c.fields "tags"
  let explicitFields := !isNull md || !isNull tags
  match decideWrite FFI.DocWrite.hashText actual (nat? (get c.fields "expected_rev")) hash text content explicitFields c.mode with
  | .corrupt => abort (unavailable c .writeIntegrity)
  | .invalidMode => abort (indexingFailed c)
  | .conflict e a => abort (.done (ok ((FFI.DocWrite.conflict c.bank c.source c.retention e a).setObjVal! "outcome" (.str "conflict"))))
  | .execute p =>
    let delta := p.delta.map fun d => (FFI.DocsChunker.reverseDeltaJson d).compress
    let tagArray := match tags with | .arr xs => pgArray (xs.filterMap str?) | _ => "{}"
    persist ⟨c, content, if isNull md then "{}" else jsonText md, tagArray, width, actual, p, delta⟩ id

def lockedHead (c : Context) (width : Nat) (result : Option Result) : Program :=
  let failed := abort (unavailable c)
  match selectRows result with
  | some #[] => choose c width 0 "" "" ""
  | some #[#[none, _, _, _]] => abort (unavailable c .withheld)
  | some #[#[_, _, _, none]] => abort (unavailable c .writeIntegrity)
  | some #[#[some id, some rev, some hash, some text]] =>
    match rev.toNat? with
    | some n => if n > 0 then choose c width n id hash text else failed
    | none => failed
  | _ => failed

/-- MISSION.md: “Keep corrections and retractions in the record.” Given the
    locked query's one-row hidden-head sentinel, the next effect is rollback,
    not creation, re-embedding or replacement. SQL correspondence is tested
    separately; this theorem assumes a truthful receipt. -/
theorem hidden_head_rolls_back (c : Context) (width : Nat) (rev hash text : Cell)
    (receipt : Option Result) (hidden : selectRows receipt = some #[#[none,rev,hash,text]]) :
    lockedHead c width receipt = abort (unavailable c .withheld) := by
  unfold lockedHead
  rw [hidden]
  rfl

def withWriteLock (c : Context) (next : List Cell → Program) : Program :=
  let key : List Cell := [c.bank, c.source]
  let failed := abort (unavailable c)
  .sql "BEGIN" [] fun begun =>
    if !begun.any (·.tag == "BEGIN") then failed else
    .sql "SELECT pg_advisory_xact_lock(hashtextextended('doc_put:' || $1::text || ':' || $2::text, 0))" key fun lock =>
      if lock.isNone then failed else next key

def put (c : Context) (width : Nat) : Program :=
  withWriteLock c fun key =>
    -- A hidden head is not absent: do not create over it or clear restricted chunks.
    .sql ("SELECT CASE WHEN " ++ Provenance.activeNoteSql ++ " THEN h.document_id::text END,
      h.head_rev, h.content_hash, " ++ checkedText ++ checkedHead ++ " FOR UPDATE OF h,d") key (lockedHead c width)

def withSettings (service : Option Configuration.DocumentSettings) (fileSync : Bool)
    (next : Configuration.DocumentSettings → Program) : Program :=
  match service with
  | some cfg => next cfg
  | none => .settings fun raw attested => next (Configuration.callerDocuments raw attested fileSync)

def run (request : Request) (service : Option Configuration.DocumentSettings) (fileSync := false) : Program :=
  withSettings service fileSync fun config => Id.run do
  let c : Context := ⟨request, if config.attested then "attested" else "unattested", config.mode⟩
  let unknown := "unknown bank: " ++ c.bank
  unless SourceContract.isValidBankId c.bank do return unavailable c (.bank unknown)
  if c.op != .list && c.source.trimAscii.isEmpty then
    return unavailable c .source
  return .connect fun ready => if !ready then unavailable c .connection else
    .sql "SELECT bank_id, embedding_dim, COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') FROM banks WHERE bank_id = $1" [c.bank] fun result => Id.run do
      let some info := selectRows result | return unavailable c
      if info.isEmpty then return unavailable c (.bank (if c.op == .put then "unknown bank" else unknown))
      let #[#[some bank, some dim, _, _]] := info | return unavailable c
      if bank != c.bank then return unavailable c
      match c.op with
      | .get => return read c
      | .history | .list => return page c
      | .put =>
        let some n := dim.toNat? | return unavailable c
        if n == 0 || n > 2147483647 then return unavailable c
        return put c n

/-- One-way sync compares metadata and tags as well as bytes, unlike a normal
    explicit metadata edit. A preview never constructs a write continuation. -/
def syncResult (preview same : Bool) (rev : Nat) : Option String :=
  if same then some "unchanged" else if preview then
    some (if rev == 0 then "would_create" else "would_update") else none

theorem preview_without_write (same : Bool) (rev : Nat) :
    (syncResult true same rev).isSome := by cases same <;> simp [syncResult]

def sync (req : Request) (preview : Bool) : Program :=
  let text := (str? (get req.fields "content")).getD ""
  let digest := FFI.DocWrite.hashText text
  let md := jsonText (get req.fields "metadata")
  let tags := jsonText (get req.fields "tags")
  let num := fun n => Value.num (VbmLlm.OpenAI.natNumber n)
  let decide := fun (rev : Nat) (same : Bool) => match syncResult preview same rev with
    | some status => Program.done ⟨200,jsonText (.obj [("status",.str "ok"),("result",.obj [
        ("status",.str status),("content_hash",.str digest),("size_bytes",num text.utf8ByteSize),
        ("rev",if preview then .null else num rev)])])⟩
    | none => match req.fields with
      | .obj fields => run {req with fields := .obj (("expected_rev",num rev) :: fields)} none true
      | _ => .done (failure "invalid sync document" 400)
  query ("SELECT CASE WHEN " ++ Provenance.activeNoteSql ++ " THEN h.head_rev END,h.content_hash," ++
    checkedText ++ ",h.metadata=$3::jsonb AND to_jsonb(h.tags)=$4::jsonb" ++ checkedHead)
    [req.bank,req.source,md,tags] "cannot read document head" fun r => match r.rows with
    | #[] => decide 0 false
    | #[#[none,_,_,_]] => .done (failure "document withheld" 403)
    | #[#[some rev,some hash,some old,some equal]] => match rev.toNat? with
      | some n => if FFI.DocWrite.hashText old != hash then .done (failure "head integrity check failed")
        else decide n (hash == digest && equal == "t")
      | none => .done (failure "invalid head revision")
    | _ => .done (failure "invalid document head")

end
end ProspectaSpec.Engine.Documents
