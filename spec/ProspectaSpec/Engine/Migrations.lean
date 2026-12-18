module
public import ProspectaSpec.Engine.Builders
public import ProspectaSpec.Engine.Schema

namespace ProspectaSpec.Engine.Migrations
open LeanJson.Compat Builders
@[expose] public section

-- Only the dedicated session adapter supplies trusted deployment scripts.
-- Caller JSON never supplies executable text. Scripts must not manage transactions.
structure Entry where
  version : Nat
  name : String
  sql : String

def render (text : String) := text.replace "{{EXACT_TSV_EXPRESSION}}"
  "(to_tsvector('simple'::regconfig, original_chunk) || to_tsvector('simple'::regconfig, translate(original_chunk, '/\\', '  ')))"

def ledgerSql := "CREATE TABLE IF NOT EXISTS prospecta_schema_version (version INTEGER PRIMARY KEY, applied_at TIMESTAMPTZ NOT NULL DEFAULT now(), description TEXT NOT NULL DEFAULT '')"

def filename (name : String) : Option (Nat × String) := do
  guard (name.endsWith ".sql" && name.contains '_')
  let some digits := (name.splitOn "_").head? | none
  let v ← digits.toNat?
  guard (v ≤ 2147483647)
  return (v,(name.dropEnd 4).toString)

/-- Emit indexes into the host's directory listing, not paths to open. -/
def discover : Program := .migrations fun receipt => Id.run do
  let some rows := receipt | return .done (failure "directory listing unavailable")
  let files := rows.toList.zipIdx.filterMap fun (row,i) => do
    let name ← row[0]?.join
    let (v,stem) ← filename name
    return (v,stem,i)
  let ordered := files.mergeSort fun (v,a,_) (w,b,_) => v < w || (v == w && a <= b)
  return .done (ok (.arr (ordered.map fun (v,stem,i) => Json.mkObj
    [("version",count v),("stem",.str stem),("index",count i)]).toArray))

def entries (rows : Array Row) : Option (List Entry) := do
  let mut seen := Std.HashSet.emptyWithCapacity
  let mut files := []
  for row in rows do
    let #[some raw, some name, some sql] := row | none
    let v ← raw.toNat?
    guard (v ≤ 2147483647 && !seen.contains v && !sql.trimAscii.isEmpty)
    seen := seen.insert v
    files := (⟨v,name,sql⟩ : Entry) :: files
  return files.mergeSort fun a b => a.version ≤ b.version

def pending (current : List Nat) (files : List Entry) :=
  files.filter fun file => !current.contains file.version

-- db/migrate.py at 64e7911: "if version in current: ... continue".
-- This uses ledger membership, not MAX(version): a missing 0020 must be reapplied.
theorem pending_iff (current : List Nat) (files : List Entry) (e : Entry) :
    e ∈ pending current files ↔ e ∈ files ∧ e.version ∉ current := by simp [pending]

example : (pending [19,21] [⟨20,"exact","SELECT 1"⟩]).length = 1 := by decide

def response (current : List Nat) (files todo : List Entry) : Reply :=
  let versions := files.map Entry.version
  ok (.mkObj [("applied",.arr (todo.map (count ∘ Entry.version)).toArray),
    ("skipped",.arr ((versions.filter current.contains).map count).toArray),
    ("highest",count ((versions ++ current).foldl max 0))])

def post (versions : List Nat) (size : Nat) (reply : Reply) : Program :=
  let steps : List (Nat × (Finish → Program)) := [
    (4,lockedWith (chunks size 0)), (5,lockedWith (documents size 0 none)),
    (20,exactWith false), (20,lexicalWith)]
  steps.foldr (fun (v,run) next => if versions.contains v then
    run fun r => if r.status == 200 then next else .done (failure ("ledger committed; " ++ r.body) r.status)
    else next) (.done reply)

def afterCommit (next : Unit → Program) (r : Option Result) : Program :=
  if r.any (·.tag == "COMMIT") then next () else .done (failure "migration commit not confirmed")

theorem rollback_blocks_builders (next : Unit → Program) (rows : Array Row) :
    afterCommit next (some ⟨"ROLLBACK",rows⟩) = .done (failure "migration commit not confirmed") := rfl

def step (e : Entry) (next : Program) : Program :=
  let error := "migration " ++ toString e.version ++ " failed"
  query (render e.sql) [] error (fun _ =>
    query "INSERT INTO prospecta_schema_version (version, description) VALUES ($1::integer, $2)"
      [toString e.version,e.name] error (fun r => if r.tag == "INSERT 0 1" then next
        else closeTransaction (failure "ledger insert not confirmed")) closeTransaction) closeTransaction

-- Native failure receipt = none (engine_sql.h:sql_step). In particular
-- the continuation cannot record this version or issue the next script.
theorem failed_script_rolls_back (e : Entry) (next : Program) :
    ∃ k, step e next = .sql (render e.sql) [] k ∧
      k none = .sql "ROLLBACK" [] (fun _ => .done (failure ("migration " ++ toString e.version ++ " failed"))) := by
  unfold step query
  exact ⟨_, rfl, rfl⟩

theorem unconfirmed_commit_stops (next : Unit → Program) (r : Option Result)
    (h : r.any (·.tag == "COMMIT") = false) :
    afterCommit next r = .done (failure "migration commit not confirmed") := by simp [afterCommit,h]

def applyFiles (files : List Entry) (size : Nat) (skip : Bool) (r : Result) : Program := Id.run do
  let some current := r.rows.toList.mapM (fun row => row[0]?.join.bind String.toNat?)
    | return closeTransaction (failure "invalid ledger row")
  let todo := pending current files
  let reply := response current files todo
  return todo.foldr step (.sql "COMMIT" [] (afterCommit fun _ =>
    if skip then .done reply else post (current ++ todo.map Entry.version) size reply))

def migrate (files : List Entry) (size : Nat) (skip : Bool) : Program :=
  transaction fun rollback =>
    .sql "SELECT pg_advisory_xact_lock($1::bigint)" [toString (0x70726F73706563 : Nat)] fun lock =>
      if lock.isNone then rollback (failure "migration lock failed" 503) else
      query ledgerSql [] "ledger creation failed" (fun _ =>
        query "SELECT version FROM prospecta_schema_version" [] "ledger read failed"
          (applyFiles files size skip) rollback) rollback

def run (schema : String) (size : Nat) (skip : Bool) : Program := .migrations fun rows =>
  match rows.bind entries with
  | none => .done (failure "invalid migration catalog" 400)
  | some files =>
    let next := migrate files size skip
    if schema.isEmpty then next else Schema.prepare schema true true (
      query "SELECT current_schema()" [] "schema selection failed" fun r =>
        if r.rows == #[#[some schema]] then next else Schema.refused "incorrect search path")

end
end ProspectaSpec.Engine.Migrations
