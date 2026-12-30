module
public import ProspectaSpec.Engine.Documents
public import ProspectaSpec.Engine.FileInput
public import ProspectaSpec.Engine.Authority
public import VbmMemory.Procedural

/-! USER_STORIES.md §Specialist handoff: one materialized local revision or
its authorized base. The assignment binds project, role, path and base read.
Only project-local material derived from that base is in scope here. -/
namespace ProspectaSpec.Engine.Procedure
open LeanJson VbmLlm VbmMemory.Procedural
open Authority (Skill Binding)
@[expose] public section

structure Head where
  id : String
  rev : Nat
  digest : String
  content : String
  metadata : Value
  updated : String
  width : Nat

-- Both candidates in one statement. A hidden head yields a null body,
-- never the empty set that would certify inheritance.
def heads := "SELECT h.bank_id,h.document_id::text,h.head_rev,h.content_hash,
 CASE WHEN " ++ Provenance.activeNoteSql ++ " THEN " ++ Documents.checkedText ++ " END,
 h.metadata::text," ++ Documents.stamp "h.updated_at" ++ ",b.embedding_dim
 FROM doc_heads h JOIN documents d ON d.id=h.document_id JOIN banks b ON b.bank_id=$1
 WHERE h.bank_id IN ($1,$3) AND h.source=$2 ORDER BY h.bank_id=$3 DESC"

def head (bank : String) (row : Row) : Option Head := do
  let #[some b,some id,some rev,some hash,some body,some metadata,some stamp,some width] := row | none
  guard (b == bank && !body.trimAscii.isEmpty && FFI.DocWrite.hashText body == hash)
  return ⟨id,← rev.toNat?,hash,body,← (parseFast metadata.toUTF8).toOption,stamp,← width.toNat?⟩

def digestId (hash : String) : Option Nat := do
  let bytes ← Files.unhex hash
  guard (bytes.size == 32)
  return bytes.data.foldl (fun n b => n * 256 + b.toNat) 0

def parent (s : Skill) (h : Head) : Value := .arr [.str s.base,.str s.path,
  Files.num s.project,Files.num s.role,Files.num h.rev,.str h.digest]

def recorded (s : Skill) (md : Value) : Option BaseTemplate := do
  let .arr [.str bank,.str path,project,role,rev,.str hash] := get md "parent" | none
  guard (bank == s.base && path == s.path && nat? project == some s.project)
  return ⟨← nat? role,.skill,← nat? rev,← digestId hash⟩

def resolve (actor : VbmAuthority.Principal) (s : Skill) (base : Head) (localHead : Option Head) : Resolution :=
  let snapshot : Option ProcedureSnapshot := do
    let root : BaseTemplate := ⟨s.role,.skill,base.rev,← digestId base.digest⟩
    let delta ← localHead.mapM fun h => do
      let previous ← recorded s h.metadata
      return (previous, ProceduralDelta.mk h.rev s.project .skill [.project s.project] (← digestId h.digest))
    return ⟨root,.confined [actor],delta,fun _ => false,
      fun project => if project == s.project then [actor] else [],[]⟩
  resolveProcedure actor s.project snapshot

def failed := Program.structured 503 "{\"outcome\":\"unavailable\"}"
def stale := Program.structured 409 "{\"outcome\":\"parent_conflict\"}"

def effective (c : Documents.Context) (s : Skill) (base selected : Head) (localRev : Nat) : Program :=
  let doc := Value.obj [("bank",.str c.bank),("path",.str c.source),("version",Files.num selected.rev),
    ("content",.str selected.content),("content_hash",.str selected.digest),("updated_at",.str selected.updated),
    ("document_id",.str selected.id),("truncated",.bool false)]
  .done ⟨200,jsonText (.obj [("status",.str "ok"),("outcome",.str "found"),("retention",.str c.retention),
    ("procedure",.obj [("parent",parent s base),("local_rev",Files.num localRev)]),("doc",doc)])⟩

def actorValue : VbmAuthority.Principal → Value
  | .user n => .arr [.str "user",Files.num n]
  | .agent n => .arr [.str "agent",Files.num n]
  | .plugin n => .arr [.str "plugin",Files.num n]

def save (actor : VbmAuthority.Principal) (c : Documents.Context) (s : Skill) (base : Head) (overlay : Option Head) : Program :=
  let md := get c.fields "metadata"
  if get md "parent" != parent s base then Documents.abort stale else
  if (str? (get c.fields "content")).all (·.trimAscii.isEmpty) then Documents.abort failed else
  let metadata := Value.obj [("parent",parent s base),("actor",actorValue actor)]
  let fields := Value.obj [("content",get c.fields "content"),("expected_rev",get c.fields "expected_rev"),
    ("metadata",metadata),("author",get c.fields "author"),("message",get c.fields "message")]
  Documents.choose {c with fields} base.width (overlay.map (·.rev) |>.getD 0) (overlay.map (·.id) |>.getD "")
    (overlay.map (·.digest) |>.getD "") (overlay.map (·.content) |>.getD "")

def apply (c : Documents.Context) (s : Skill) (actor : VbmAuthority.Principal) (receipt : Option Result) : Program := Id.run do
  let stop := fun p => if c.op == .put then Documents.abort p else p
  let some rows := selectRows receipt | return stop failed
  let some first := rows[0]? | return stop failed
  let some base := head s.base first | return stop failed
  if !isNull (get base.metadata "parent") then return stop failed
  let some overlay := (if rows.size == 1 then some none else if rows.size == 2 then
      (head c.bank rows[1]!).map some else none) | return stop failed
  match resolve actor s base overlay with
  | .conflict => return stop stale
  | .denied | .unavailable => return stop failed
  | .inherited _ => return if c.op == .put then save actor c s base none else effective c s base base 0
  | .refined _ =>
    let some h := overlay | return stop failed
    return if c.op == .put then save actor c s base overlay else effective c s base h h.rev

/-- The trusted binding grants the exact base. Local edits require both
read and write permission and a local CAS, never an implicit parent update. -/
def run (b : Binding) (s : Skill) (d : Documents.Request) (settings : Option Configuration.DocumentSettings) : Program :=
  let denied := Program.structured 403 "{\"outcome\":\"denied\"}"
  if d.source != s.path || !b.permits d.bank (.document d.source) .read then denied else
  Documents.withSettings settings false fun cfg =>
    let c : Documents.Context := ⟨d,if cfg.attested then "attested" else "unattested",cfg.mode⟩
    .connect fun ready => if !ready then failed else
      match d.op with
      | .get => if Documents.count c "rev" != 0 || Documents.count c "limit" != 0 || Documents.count c "offset" != 1 then denied else
          .sql heads [d.bank,d.source,s.base] (apply c s b.actor)
      | .put => if !b.permits d.bank (.document d.source) .write || (nat? (get d.fields "expected_rev")).isNone then denied else
          Documents.withWriteLock c fun key => .sql (heads ++ " FOR UPDATE OF h,d") (key ++ [some s.base]) (apply c s b.actor)
      | _ => denied

/-- A procedure grant cannot be redirected to a different path even when the
same credential has document permission there. No database or model effects. -/
theorem wrong_path (b : Binding) (s : Skill) (d : Documents.Request)
    (settings : Option Configuration.DocumentSettings) (h : d.source ≠ s.path) :
    run b s d settings = .structured 403 "{\"outcome\":\"denied\"}" := by simp [run,h]

example : (Documents.Request.mk .get "project" "other" .null).source ≠
    (Skill.mk "base" "procedure" 1 2).path := by decide

end
end ProspectaSpec.Engine.Procedure
