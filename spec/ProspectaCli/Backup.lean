module
namespace ProspectaSpec.BackupCli
open System
@[expose] public section

/-- Protocol for trusted UTF-8 plain pg_dump output, not a SQL sanitizer.
    Only pg_dump's initial SET block has a version-dependent timeout setting. -/
def skipTimeout (preamble : Bool) (line : String) :=
  preamble && line.trimAscii == "SET transaction_timeout = 0;".toSlice

theorem preserve_data (line : String) : skipTimeout false line = false := rfl

-- Run this check inside the same psql transaction as the restore. This is a
-- refusal guard for an operator error, not isolation against concurrent DDL.
def emptyTarget := "DO $$ BEGIN
 IF EXISTS (SELECT FROM pg_catalog.pg_namespace WHERE nspname NOT IN ('public','information_schema')
            AND left(nspname,3) <> 'pg_')
 OR EXISTS (SELECT FROM pg_catalog.pg_class WHERE relnamespace='public'::regnamespace)
 OR EXISTS (SELECT FROM pg_catalog.pg_type WHERE typnamespace='public'::regnamespace)
 OR EXISTS (SELECT FROM pg_catalog.pg_proc WHERE pronamespace='public'::regnamespace)
 OR EXISTS (SELECT FROM pg_catalog.pg_extension WHERE extname <> 'plpgsql')
 THEN RAISE EXCEPTION 'restore requires an empty database'; END IF;
 END $$"

abbrev Environment := Array (String × Option String)

def postgres (cmd : String) (args : Array String) (env : Environment) : IO Unit := do
  let child ← IO.Process.spawn {cmd, args, env, stdin := .null, stdout := .null, stderr := .null}
  unless (← child.wait) == 0 do throw (IO.userError s!"{cmd} failed")

def backup (path : FilePath) (env : Environment) : IO Unit := do
  -- mktemp creates a private file on the destination filesystem. Publish
  -- only on pg_dump success. link(2) refuses even a racing existing path.
  if ← path.pathExists then throw (IO.userError "destination already exists")
  let dir := path.parent.getD "."
  let tmp ← IO.Process.output {cmd := "mktemp", args := #["--", (dir / ".prospecta.XXXXXXXXXX").toString]}
  unless tmp.exitCode == 0 do throw (IO.userError "cannot create private dump file")
  let file := FilePath.mk (tmp.stdout.dropSuffix "\n").toString
  try
    postgres "pg_dump" #["--no-password","--no-owner","--no-privileges","--encoding=UTF8","--file",file.toString] env
    if (← file.metadata).byteSize == 0 then throw (IO.userError "empty dump")
    IO.FS.hardLink file path
  finally
    IO.FS.removeFile file

/-- Stage before invoking psql so an input read failure cannot look like EOF
    to the database client. Memory scales with the longest line, not the dump. -/
def stage (src dst : IO.FS.Handle) : IO Unit := do
  let mut header := true
  let mut started := false
  let mut complete := false
  repeat
    let line ← src.getLine
    if line.isEmpty then break
    let text := line.trimAscii.toString
    if text == "-- PostgreSQL database dump" then started := true
    if text == "-- PostgreSQL database dump complete" then complete := true
    else if complete && !text.isEmpty && text != "--" && !text.startsWith "\\unrestrict " then complete := false
    if header && !(text.isEmpty || text.startsWith "--" || text.startsWith "\\restrict " || text.startsWith "SET ") then
      header := false
    unless skipTimeout header line do dst.putStr line
  unless started && complete && !header do throw (IO.userError "not a complete plain pg_dump file")
  dst.flush

def restore (path : FilePath) (env : Environment) : IO Unit :=
  IO.FS.withTempFile fun dst temp => do
    IO.FS.withFile path .read fun src => stage src dst
    postgres "psql" #["-X","--no-password","--quiet","--single-transaction","--set=ON_ERROR_STOP=1",
      "--command",emptyTarget,"--file",temp.toString] env

def run (cmd : String) (args : List String) (settings : Array String) : IO UInt32 := do
  let [raw] := args | IO.eprintln s!"usage: prospecta-cli {cmd} FILE"; return 2
  unless settings[1]!.isEmpty do IO.eprintln "whole-database operation: unset PROSPECTA_SCHEMA and omit --schema"; return 2
  let mut env : Environment := #[]
  for i in [2:settings.size / 2] do
    env := env.push (settings[2*i]!, some settings[2*i+1]!)
  unless env.any (fun (k,v) => k == "PGDATABASE" && v.any (!·.trimAscii.isEmpty)) do
    IO.eprintln "explicit database name required"
    return 2
  try
    if cmd == "backup" then backup raw env else restore raw env
    IO.println s!"{cmd} complete: {raw}"
    return 0
  catch _ =>
    IO.eprintln (if cmd == "backup" then "backup failed: check pg_dump, destination and database access"
      else "restore failed: check trusted plain dump, psql and empty target")
    return 2
end
end ProspectaSpec.BackupCli
