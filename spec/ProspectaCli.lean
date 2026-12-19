module
public import ProspectaCli.Memory
public import ProspectaCli.Globals
public import ProspectaCli.Database
public import ProspectaCli.Backup
public import ProspectaCli.Sweep
public import ProspectaCli.Evaluate
public import ProspectaCli.Import

/-! Local client only. Paths come from argv, never from the command dispatcher.
    One file snapshot at a time; the engine, not this client, owns persistence. -/
namespace ProspectaSpec.LocalCli
open System LeanJson VbmLlm Engine FiltersIgnore
@[expose] public section

abbrev Invoke := BankCli.Invoke

structure Options where
  root : FilePath
  sync : Bool
  preview : Bool := false
  json : Bool := false
  pre : String := ""
  ext : List String := ["md", "markdown", "txt", "rst"]
  tags : List String := []
  author : Option String := none
  message : Option String := none

def csv (s : String) := ((s.splitOn ",").map stripWS).filter (!·.isEmpty)

def parse (sync : Bool) (args : List String) : Except String Options := do
  let mut opts : Options := {root := "", sync}
  let mut pending : Option String := none
  for arg in args do
    if let some key := pending then
      pending := none
      match key with
      | "--source-prefix" =>
        let pre := String.intercalate "/" (((stripWS arg).splitOn "/").filter (!·.isEmpty))
        opts := {opts with pre := if sync then pre else arg}
      | "--ext" =>
        let ext := (csv arg.toLower).map fun x => (x.dropPrefix ".").toString
        if ext.contains "" then throw "invalid extension"
        if !ext.isEmpty then opts := {opts with ext}
      | "--tags" => opts := {opts with tags := csv arg}
      | "--author" => opts := {opts with author := some arg}
      | _ => opts := {opts with message := some arg}
    else if arg == "--json" then opts := {opts with json := true}
    else if arg == "--dry-run" && sync then opts := {opts with preview := true}
    else if arg == "--source-prefix" || (sync && ["--ext","--tags","--author","--message"].contains arg) then
      pending := some arg
    else if arg.startsWith "-" || !opts.root.toString.isEmpty then throw "unexpected argument"
    else opts := {opts with root := arg}
  if pending.isSome || opts.root.toString.isEmpty then throw "missing path or option value"
  return opts

def candidates (o : Options) : IO (Array (FilePath × String)) := do
  let root := o.root
  match (← root.symlinkMetadata).type with
  | .file => return #[(root,root.fileName.getD root.toString)]
  | .dir => pure ()
  | _ => throw (IO.userError "expected regular file or directory")
  let policy := root / ".memoryignore"
  let ignore ← try
    unless (← policy.symlinkMetadata).type == .file do throw (IO.userError "invalid ignore file")
    IO.FS.readFile policy
  catch e => match e with
    | .noFileOrDirectory .. => pure ""
    | _ => throw e
  let patterns := parseIgnorePatterns ignore
  let paths ← root.walkDir fun p => do
    return (← p.symlinkMetadata).type == .dir && !defaultIgnoreDirs.contains (p.fileName.getD "")
  let mut files := #[]
  for p in paths do
    unless (← p.symlinkMetadata).type == .file do continue
    let parts := p.components.drop root.components.length
    if shouldIgnore parts [] patterns then continue
    if o.sync && !(o.ext.contains "all" || o.ext.contains "*" || o.ext.contains (p.extension.getD "").toLower) then continue
    files := files.push (p, String.intercalate "/" parts)
  return files.qsort fun a b => a.2 < b.2

def call (invoke : Invoke) (op : String) (body : Value) : IO Value := do
  let (status,raw) ← invoke op (jsonText body)
  unless status == 200 do throw (IO.userError s!"{op} failed ({status})")
  let .ok result := parseFast raw.toUTF8 | throw (IO.userError "engine command failed")
  return result

def send (invoke : Invoke) (o : Options) (path : FilePath) (rel : String) : IO Value := do
  let source := if o.pre.isEmpty then rel else o.pre ++ "/" ++ rel
  let item := fun status => Value.obj [("source",.str source),("path",.str path.toString),("status",.str status)]
  try
    if !o.sync && !Files.eligible path.toString rel "" false then return item "skipped"
    unless (← path.symlinkMetadata).type == .file do return item "error"
    let some text := String.fromUTF8? (← IO.FS.readBinFile path) | return item "skipped"
    if text.contains '\x00' then return item "skipped"
    if !o.sync then
      return ← call invoke "files.index" (.obj [("path",.str path.toString),("relative",.str rel),
        ("source_prefix",.str o.pre),("content",.str text)])
    let reply ← call invoke "docs.sync" (.obj [("source",.str source),("content",.str text),
      ("metadata",.obj [("relative_path",.str rel)]),("tags",.arr (o.tags.map Value.str)),
      ("author",(o.author.map Value.str).getD .null),("message",(o.message.map Value.str).getD .null),
      ("dry_run",.bool o.preview)])
    let .obj fields := get reply "result" | return item "error"
    return .obj (("path",.str path.toString) :: ("source",.str source) :: fields.filter (·.1 != "source"))
  catch _ => return item "error"

def scan (invoke : Invoke) (o : Options) (sweep : Bool) : IO (Array Value) := do
  let mut items := #[]
  for (path,rel) in ← candidates o do
    if sweep && !Files.eligible path.toString rel "" false then continue
    let reply ← send invoke o path rel
    if o.sync then items := items.push reply else
      items := items.push (.obj [("path",.str path.toString),("status",get reply "status"),
        ("items_added",Files.num ((nat? (get reply "items_added")).getD 0))])
  return items

def run (invoke : Invoke) (bank : String) (args env : Array String) : IO UInt32 := do
  let connected := !env[0]!.isEmpty
  let cmd := args[0]!
  if cmd == "migrate-bank" then return ← DatabaseCli.reembed invoke args.toList.tail connected
  if ["init","migrate","backup","restore"].contains cmd then
    let init := cmd == "init"
    if args.contains "--help" || args.contains "-h" then
      let usage := if init then "[--compose|--no-substrate] [--substrate-timeout SECONDS] [--embedding-dim N] [--migrations-dir DIR]"
        else if cmd == "migrate" then "[--migrations-dir DIR] [--skip-post-commit] [--json]" else "FILE"
      IO.println s!"Usage: prospecta-cli {cmd} {usage}"
      return 0
    if !connected then IO.eprintln "DATABASE_URL required"; return if cmd == "migrate" then 2 else 1
    if cmd == "backup" || cmd == "restore" then return ← BackupCli.run cmd args.toList.tail env
    if !env[1]!.isEmpty && !Schema.valid env[1]! then IO.eprintln "invalid schema name"; return 2
    let .ok o := DatabaseCli.options init args.toList.tail | IO.eprintln "invalid arguments; see --help"; return 2
    try
      if init then return ← DatabaseCli.bootstrap invoke bank o
      return if ← DatabaseCli.migrate invoke o then 0 else 1
    catch _ => IO.eprintln s!"{cmd} failed"; return 2
  if cmd == "config" || cmd == "health" then
    if args.contains "--help" || args.contains "-h" then IO.println s!"Usage: prospecta-cli {cmd}"; return 0
    if cmd == "config" then
      unless args.size == 1 do return 2
      MemoryCli.config bank env
      return 0
    unless args.toList.tail.all (· == "--json") do return 2
    return ← MemoryCli.health invoke bank env[1]! (args.contains "--json")
  if ["retain","search","dream"].contains cmd then
    return ← MemoryCli.run invoke bank cmd args.toList.tail connected
  if cmd == "import" then return ← ImportCli.run invoke bank args.toList.tail connected
  if cmd == "eval" then return ← EvalCli.run invoke args.toList.tail connected
  if cmd == "sweep" then
    if args.contains "--help" || args.contains "-h" then
      IO.println "Usage: prospecta-cli sweep PATH... [--once|--watch] [--interval SECONDS] [--json]"
      return 0
    unless SourceContract.isValidBankId bank do IO.eprintln "invalid bank"; return 4
    unless connected do IO.eprintln "DATABASE_URL required"; return 2
    return ← SweepCli.run args.toList.tail (fun root => scan invoke {root, sync := false} true)
      (call invoke "files.sweep")
  unless cmd == "index" || cmd == "sync-docs" do
    return ← BankCli.run invoke bank cmd args.toList.tail connected
  if args.contains "--help" then
    IO.println s!"Usage: prospecta-cli {cmd} PATH [--source-prefix PREFIX] [--json]"
    if cmd == "sync-docs" then IO.println "  [--dry-run] [--ext md,txt|*] [--tags a,b] [--author NAME] [--message TEXT]"
    return 0
  unless SourceContract.isValidBankId bank do IO.eprintln "invalid bank"; return 4
  unless connected do IO.eprintln "DATABASE_URL required"; return 2
  let .ok o := parse (cmd == "sync-docs") args.toList.tail | IO.eprintln "invalid arguments; see --help"; return 2
  try
    let _ ← call invoke Routes.Route.profile.command (.obj [])
    let items ← scan invoke o false
    let statuses := items.toList.map fun i => (str? (get i "status")).getD "error"
    let count := fun k => Files.num (statuses.count k)
    let report ← if o.sync then pure (Value.obj [("bank_id",.str bank),("root",.str o.root.toString),
      ("dry_run",.bool o.preview),("files_scanned",Files.num items.size),
      ("created",count (if o.preview then "would_create" else "created")),
      ("updated",count (if o.preview then "would_update" else "updated")),
      ("unchanged",count "unchanged"),("skipped",count "skipped"),("errors",count "error"),
      ("items",.arr items.toList)]) else do
        call invoke "files.summary" (.obj [("files",.arr items.toList)])
    if o.json || !o.sync then IO.println (jsonText report) else
      IO.println s!"sync-docs bank={bank} scanned={items.size} errors={statuses.count "error"}"
      for item in items do
        IO.println s!"  [{(str? (get item "status")).getD "error"}] {(str? (get item "source")).getD ""}"
    return if statuses.contains "error" then 2 else 0
  catch e => IO.eprintln s!"{cmd}: {e}"; return 2
end

/-- Bootstrap output owns the strings borrowed by the transport, the untouched
    command tail and the command's restricted view of the settings. -/
public abbrev Launch := Except UInt32 (Array (Option String) × Array String × Array String)

def prepare (args : Array String) (version : String) : IO Launch := do
  let abi := FFI.Runtime.leanAbiVersion ()
  let ping := FFI.Runtime.leanPing 0
  match CliGlobals.parse (← CliGlobals.read) args.toList.tail with
  | .error message => IO.eprintln message; return .error 2
  | .ok .help => IO.println CliGlobals.usage; return .error 0
  | .ok .version =>
    IO.println s!"prospecta-cli {version} (abi={abi}, lean_ping={ping})"
    return .error (if ping == 42 then 0 else 1)
  | .ok .check =>
    if ping != 42 then IO.eprintln "prospecta-cli: Lean core ping failed"; return .error 1
    IO.println s!"ok abi={abi} version={version} ping={ping}"
    return .error 0
  | .ok (.run values cmd rest) =>
    let fields := (CliGlobals.keys.map values).toArray.push (CliGlobals.toolDatabase values cmd)
    return .ok (fields, (cmd :: rest).toArray, CliGlobals.settings values cmd)

@[export prospecta_cli_prepare]
public def bootstrap (args : Array String) (version : String) : BaseIO Launch := do
  match ← (prepare args version).toBaseIO with
  | .ok result => return result
  | .error _ => return .error 2

-- The callback returns a status and body from the engine or HTTP adapter.
@[extern "prospecta_cli_invoke"]
opaque invokeHost (host : USize) (op body : @& String) : IO (Nat × String)

@[export prospecta_cli_run]
public def client (host : USize) (bank : String) (args env : Array String) : IO UInt32 :=
  run (invokeHost host) bank args env

end ProspectaSpec.LocalCli
