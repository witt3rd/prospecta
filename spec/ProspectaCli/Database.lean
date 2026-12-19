module
public import ProspectaCli.Bank

namespace ProspectaSpec.DatabaseCli
open System Engine LeanJson VbmLlm
@[expose] public section

structure Options where
  compose : Bool := false
  timeout : Nat := 60
  dim : Option Nat := none
  directory : String := ""
  skip : Bool := false
  json : Bool := false

def options (init : Bool) (args : List String) : Except String Options := do
  let mut o : Options := {}
  let mut pending := ""
  let mut seen := []
  for arg in args do
    if pending != "" then
      if pending == "--migrations-dir" then
        if arg.isEmpty then throw "empty migration directory"
        o := {o with directory := arg}
      else
        let some n := arg.toNat? | throw s!"invalid {pending}"
        unless n > 0 do throw s!"invalid {pending}"
        if pending == "--embedding-dim" then o := {o with dim := some n}
        else o := {o with timeout := n}
      pending := ""
    else
      if seen.contains arg then throw s!"duplicate {arg}"
      seen := arg :: seen
      if init && arg == "--compose" then o := {o with compose := true}
      else if init && arg == "--no-substrate" then continue
      else if !init && arg == "--json" then o := {o with json := true}
      else if !init && arg == "--skip-post-commit" then o := {o with skip := true}
      else if arg == "--migrations-dir" || (init && ["--embedding-dim","--substrate-timeout"].contains arg) then pending := arg
      else throw s!"unexpected argument {arg}"
  if o.compose && seen.contains "--no-substrate" then throw "conflicting substrate options"
  if pending != "" then throw s!"missing value for {pending}"
  return o

def directory (explicit : String) : IO String := do
  if !explicit.isEmpty then return explicit
  if let some s ← IO.getEnv "PROSPECTA_MIGRATIONS_DIR" then
    if !s.isEmpty then return s
  if ← (FilePath.mk "db/migrations").isDir then return "db/migrations"
  return "/usr/local/share/prospecta/migrations"

def migrate (invoke : BankCli.Invoke) (o : Options) : IO Bool := do
  let dir ← directory o.directory
  let (code,raw) ← invoke (if o.skip then "schema.migrate-only" else "schema.migrate") dir
  if code != 200 then
    if o.json then IO.println (jsonText (.obj [("ok",.bool false),("error",.str raw)]))
    else IO.eprintln s!"migration failed: {raw}"
    return false
  let .ok v := parseFast raw.toUTF8 | return false
  let applied := get v "applied"
  let skipped := get v "skipped"
  let highest := get v "highest"
  if highest == Files.num 0 then IO.eprintln "empty migration ledger"; return false
  if o.json then
    IO.println (jsonText (.obj [("ok",.bool true),("applied",applied),("skipped",skipped),("schema_version",highest)]))
  else
    IO.println s!"Applied: {jsonText applied}\nSkipped: {jsonText skipped}\nSchema version: {jsonText highest}"
    if applied == .arr [] then IO.println "migrations: already current"
  return true

def bootstrap (invoke : BankCli.Invoke) (bank : String) (o : Options) : IO UInt32 := do
  unless SourceContract.isValidBankId bank do IO.eprintln "invalid bank id"; return 4
  let env := (← IO.getEnv "PROSPECTA_EMBEDDING_DIM").getD ""
  let dim := o.dim.getD (if env.isEmpty then 1536 else env.toNat?.getD 0)
  unless dim > 0 && dim ≤ 4096 do IO.eprintln "invalid embedding dimension"; return 4
  if o.compose then
    let root := FilePath.mk ((← IO.getEnv "PROSPECTA_HOME").getD ".")
    let path := root / "docker-compose.yml"
    let child ← IO.Process.spawn { cmd := "docker", args := #["compose","-f",path.toString,
      "up","-d","--wait","--wait-timeout",toString o.timeout,"postgres"] }
    if (← child.wait) != 0 then IO.eprintln "compose startup failed"; return 2
  IO.println (if o.compose then "substrate: compose ready" else "substrate: external")
  unless ← migrate invoke o do return 3
  let (before,_) ← invoke "banks.profile" "{}"
  if before != 200 && before != 404 then IO.eprintln "cannot read bank"; return 4
  if o.dim.isNone && env.isEmpty then IO.println "default embedding dimension: 1536"
  let payload := jsonText (.obj [("bank_id",.str bank),("embedding_dim",Files.num dim)])
  let (code,_) ← invoke "banks.create" payload
  if code != 200 then IO.eprintln "bank creation failed; check the stored dimension"; return 4
  let state := if before == 200 then "already exists" else "ready"
  IO.println s!"bank: {state} (id={bank}, embedding_dim={dim})"
  return 0

end
end ProspectaSpec.DatabaseCli
