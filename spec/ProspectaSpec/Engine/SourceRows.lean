module
public import ProspectaSpec.Engine.Notes
public import ProspectaSpec.SourceContract.Types
public import ProspectaSpec.FFI.DocWrite
public import LeanJson.Print

namespace ProspectaSpec.Engine.Sources
open LeanJson VbmLlm SourceContract
@[expose] public section

structure Ref where
  kind : String
  id : String
  group : Option (String × String) := none

def Ref.key (ref : Ref) (bank : String) : List Cell := [bank,ref.kind,ref.id]

def Ref.wire (ref : Ref) := Value.obj [("kind",.str ref.kind),("record_id",.str ref.id)]

def text (v : Value) (k : String) : Option String := do
  let s ← str? (get v k)
  guard (!s.contains '\x00')
  return s

def nonempty (v : Value) (k : String) := (text v k).filter (!·.isEmpty)

def document? (id : String) : Option (String × String) := do
  guard (id.startsWith "doc:")
  let .ok (.arr [.str p, .str t]) := parseFast (id.drop 4).toString.toUTF8 | none
  guard (documentRecordId p t == id)
  return (p,t)

def reference (v : Value) : Except String Ref := do
  let some kind := nonempty v "kind" | throw "kind is required (string)"
  if let some id := nonempty v "record_id" then return ⟨kind,id,document? id⟩
  let err := "reference needs record_id, or project and title"
  let some project := text v "project" | throw err
  let some title := text v "title" | throw err
  return ⟨kind,documentRecordId project title,some (project,title)⟩

/-- Only validated host configuration supplies identifiers. Every record
    selector and all payload values remain libpq parameters. -/
def projection (config : SourceConfig) : Except SourceIdentError String := do
  let cfg ← validateSourceConfig config
  let cols := "kind::text AS kind,record_id::text AS record_id,revision::text AS revision,
    title::text AS title,text::text AS text,person::text AS person,project::text AS project,
    created_date::date AS created_date,audience_key::text AS audience_key,deleted_at::timestamptz AS deleted_at"
  return String.intercalate " UNION ALL " (cfg.views.map fun view =>
    s!"SELECT {cols} FROM \"{cfg.schema}\".\"{view}\"")

structure Record where
  kind : String
  id : String
  revision : String
  title : Cell
  content : String
  person : Cell
  project : Cell
  date : Cell
  audience : Cell
  deleted : Bool
  deriving BEq

def readRow (row : Row) : Option Record := do
  let #[some kind,some id,some revision,title,body,person,project,date,audience,deleted] := row | none
  guard (!kind.isEmpty && !id.isEmpty && (document? id).isNone)
  return ⟨kind,id,revision,title,body.getD "",person,project,date,audience,deleted.isSome⟩

def Record.body (r : Record) :=
  let title := SortText.trimString (r.title.getD "")
  SortText.trimString (if title.isEmpty then r.content else title ++ "\n\n" ++ r.content)

def Record.metadata (r : Record) := jsonText (.obj ((refMetadata r.kind r.id r.revision r.person r.project r.audience r.date).map
  fun (k,v) => (k,Value.str v)))

def Record.digest (r : Record) := FFI.DocWrite.hashText (r.kind ++ "\x00" ++ r.id ++ "\x00" ++ r.revision)

/-- Legacy document revisions hash the default ASCII JSON spelling including
    spaces and UTF-16 surrogate pairs (prospecta/source.py:_fetch_document). -/
def escapeUnit (n : Nat) : String :=
  "\\u" ++ String.fromUTF8! ([4096,256,16,1].map fun d => hexDigit ((n / d) % 16)).toByteArray

def asciiString (s : String) : String :=
  let esc := fun (c : Char) =>
    let n := c.toNat
    if n < 127 then String.fromUTF8! (printChar c).toByteArray
    else if n < 65536 then escapeUnit n
    else escapeUnit (55296 + (n - 65536) / 1024) ++ escapeUnit (56320 + (n - 65536) % 1024)
  "\"" ++ String.join (s.toList.map esc) ++ "\""

def groupRevision (rows : List Record) :=
  let pairs := rows.map fun r => "[" ++ asciiString r.id ++ ", " ++ asciiString r.revision ++ "]"
  FFI.DocWrite.hashText ("[" ++ String.intercalate ", " pairs ++ "]")

def grouped (ref : Ref) (project title : String) (rows : List Record) : Except String (Option Record) := do
  let first :: rest := rows | return none
  unless rest.all (fun r => r.audience.getD "" == first.audience.getD "") do
    throw "pieces of one document have different audience keys"
  let ids := rows.map (·.id)
  if ids.eraseDups.length != ids.length then throw "duplicate record id"
  let person := if rest.all (·.person == first.person) then first.person else none
  let content := String.intercalate "\n\n" (rows.map fun r => SortText.trimString r.content)
  return some ⟨ref.kind,ref.id,groupRevision rows,some title,content,person,some project,first.date,first.audience,false⟩

/-- docs/source-contract.md, Reconcile: pieces with different audience keys
    are unreadable. A null key and an empty key both denote the empty audience. -/
theorem mixed_pair_rejected (ref : Ref) (project title : String) (a b : Record)
    (h : b.audience.getD "" ≠ a.audience.getD "") :
    grouped ref project title [a,b] = .error "pieces of one document have different audience keys" := by
  simp [grouped, h]
  rfl

/-- A source binding must identify its own unversioned, text-free anchor.
    Shared by lookup, retirement and coverage; NULL metadata is not proof. -/
def anchorValid := "d.id=r.document_id AND d.bank_id=r.bank_id AND NOT d.versioned AND d.original_text=''
 AND d.source=r.kind||':'||r.record_id AND d.document_metadata->>'record_id'=r.record_id
 AND d.document_metadata->>'kind'=r.kind AND d.document_metadata->>'revision'=r.revision
 AND NOT EXISTS (SELECT 1 FROM source_refs other WHERE other.document_id=d.id AND
 (other.bank_id,other.kind,other.record_id)<>(r.bank_id,r.kind,r.record_id))"

def selectFields := "SELECT kind,record_id,revision,title,text,person,project,to_char(created_date,'YYYY-MM-DD'),audience_key,deleted_at FROM ("

def readEffect (sql : String) (args : List Cell) (finish : Finish) (success : Array Row → Program) :=
  Program.sql sql args fun receipt => match selectRows receipt with
    | some rows => success rows
    | none => finish (failure "source view read failed")

/-- docs/source-contract.md, Reconcile: a view error is unreadable, never
    evidence of absence. The failure receipt rolls back without calling the
    continuation which is allowed to retire a missing source. -/
theorem read_error_rolls_back (sql : String) (args : List Cell) (success : Array Row → Program) :
    ∃ resume, readEffect sql args closeTransaction success = .sql sql args resume ∧
      resume none = .sql "ROLLBACK" [] (fun _ => .done (failure "source view read failed")) := by
  exact ⟨_, rfl, rfl⟩

theorem unconfirmed_read_stops (sql : String) (args : List Cell) (finish : Finish)
    (success : Array Row → Program) (receipt : Option Result) (h : selectRows receipt = none) :
    ∃ resume, readEffect sql args finish success = .sql sql args resume ∧
      resume receipt = finish (failure "source view read failed") := by
  refine ⟨_, rfl, ?_⟩
  simp [h]

def belongs (ref : Ref) (r : Record) : Bool := r.kind == ref.kind && match ref.group with
  | none => r.id == ref.id
  | some (p,t) => r.project == some p && r.title == some t && !r.deleted

def load (view : String) (ref : Ref) (finish : Finish) (next : Option Record → Program) : Program :=
  let (predicate, args) : String × List Cell := match ref.group with
    | none => ("record_id=$2", [ref.kind,ref.id])
    | some (p,t) => ("project=$2 AND title=$3 AND deleted_at IS NULL ORDER BY s.created_date NULLS LAST, record_id COLLATE \"C\"", [ref.kind,p,t])
  let sql := selectFields ++ view ++ ") s WHERE kind=$1 AND " ++ predicate
  readEffect sql args finish fun result => Id.run do
    let some rows := result.toList.mapM readRow | return finish (failure "invalid source row" 409)
    unless rows.all (belongs ref) do return finish (failure "source identity mismatch" 409)
    match ref.group with
    | none => match rows with
      | [] => return next none
      | [r] => return next (if r.deleted then none else some r)
      | _ => return finish (failure "duplicate record id" 409)
    | some (p,t) => match grouped ref p t rows with
      | .error err => return finish (failure err 409)
      | .ok record => return next record

end
end ProspectaSpec.Engine.Sources
