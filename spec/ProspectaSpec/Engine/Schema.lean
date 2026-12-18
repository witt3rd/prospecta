module
public import ProspectaSpec.Engine.Program
public import ProspectaSpec.SourceContract.Types

namespace ProspectaSpec.Engine.Schema
open LeanJson.Compat
@[expose] public section

-- db/schema.py:validate_schema_name at 64e7911. Do not accept arbitrary
-- identifiers, including the extension namespace, as a shared schema.
def valid (s : String) := SourceContract.isValidIdent s && s == s.toLower &&
  !s.startsWith "pg_" && s != "information_schema" && s != "public"

def refused (msg : String) := Program.done (failure msg 403)

def version (s : String) : Program :=
  if !s.isEmpty && !valid s then refused "invalid schema" else
  -- search_path includes public for vector. Never fall through to its ledger.
  let table := (if s.isEmpty then "" else "\"" ++ s ++ "\".") ++ "prospecta_schema_version"
  let absent := Program.done (ok (.mkObj [("version",.null)]))
  let bad := Program.done (failure "invalid version receipt")
  query s!"SELECT to_regclass('{table}') IS NOT NULL" [] "ledger lookup failed" fun reg =>
    match reg.rows with
    | #[#[some "f"]] => absent
    | #[#[some "t"]] => query s!"SELECT COALESCE(MAX(version), 0), COUNT(*) > 0 FROM {table}" []
        "ledger read failed" fun r => match r.rows with
          | #[#[_,some "f"]] => absent
          | #[#[some raw,some "t"]] => match raw.toNat? with
            | some n => .done (ok (.mkObj [("version",.num ⟨n,0⟩)]))
            | none => bad
          | _ => bad
    | _ => bad

def probe (s : String) (needVector : Bool) (next : Program) : Program :=
  let denied := refused "configured schema is not writable by this role"
  let table := s!"\"{s}\"._prospecta_write_probe"
  let rollback := fun result => Program.sql "ROLLBACK" [] fun r =>
    if r.any (·.tag == "ROLLBACK") then result else denied
  let check := if !needVector then next else
    query "SELECT 1 FROM pg_extension WHERE extname = 'vector'" [] "extension lookup failed" (fun r =>
      if r.rows.isEmpty then refused "vector extension is not installed in this database" else next)
      (fun _ => refused "vector extension lookup failed")
  query "SELECT has_schema_privilege($1, 'USAGE'), has_schema_privilege($1, 'CREATE')" [s] "privilege lookup failed" (fun priv =>
    if priv.rows != #[#[some "t",some "t"]] then denied else
    .sql "BEGIN" [] fun started =>
      if !started.any (·.tag == "BEGIN") then denied else
      .sql s!"CREATE TABLE {table} (x int)" [] fun created =>
        if created.isNone then rollback denied else
        .sql s!"INSERT INTO {table} VALUES (1)" [] fun inserted =>
          rollback (if inserted.isSome then check else denied)) (fun _ => denied)

def prepare (s : String) (create needVector : Bool) (next : Program) : Program :=
  if !valid s then refused "invalid schema" else
  let checked := probe s needVector next
  query "SELECT 1 FROM pg_namespace WHERE nspname = $1" [s] "schema lookup failed" (fun r =>
    if !r.rows.isEmpty then checked else if !create then refused "schema does not exist" else
    .sql s!"CREATE SCHEMA IF NOT EXISTS \"{s}\"" [] fun created =>
      if created.isSome then checked else refused "schema does not exist and cannot be created")
    (fun _ => refused "schema lookup failed")

theorem invalid_no_sql (s : String) (create vector : Bool) (next : Program) (h : valid s = false) :
    prepare s create vector next = refused "invalid schema" := by simp [prepare,h]

end
end ProspectaSpec.Engine.Schema
