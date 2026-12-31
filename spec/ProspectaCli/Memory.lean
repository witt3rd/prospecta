module
public import ProspectaCli.Bank
public import ProspectaSpec.Dream.Input
public import ProspectaSpec.Engine.Health

namespace ProspectaSpec.MemoryCli
open Engine LeanJson VbmLlm BankCli
@[expose] public section

/-- Only render parsed endpoints. Never display query options, passwords,
    fragments, opaque key/value connection strings or service path tokens. -/
def endpoint (raw : String) (database : Bool) : String := Id.run do
  if raw.isEmpty then return "(unset)"
  let some uri := Std.Http.URI.parse? raw | return "****"
  let some a := uri.authority | return "****"
  let user := match a.userInfo with
    | none => ""
    | some u => if database then toString u.username ++ ":****@" else "****@"
  return toString uri.scheme ++ "://" ++ user ++ toString {a with userInfo := none} ++
    (if database then toString uri.path else "")

def config (bank : String) (env : Array String) : IO Unit := do
  IO.println s!"database_url:  {endpoint env[0]! true}"
  IO.println s!"schema:        {if env[1]!.isEmpty then "(default)" else env[1]!}"
  IO.println s!"bank:          {bank}"
  IO.println s!"service_url:   {endpoint env[2]! false}"
  IO.println s!"service_token: {if env[3]!.isEmpty then "(unset)" else "****"}"

def health (invoke : Invoke) (bank schema : String) (json : Bool) : IO UInt32 := do
  let (code,raw) ← invoke "health" (jsonText (.obj [("schema",.str schema)]))
  let response := if code == 200 then raw else (Health.report bank false none none none).body
  let .ok v := parseFast response.toUTF8 | return 1
  let good := get v "ok" == .bool true
  let ready := get v "bank_ready" == .bool true
  if json then IO.println response
  else if good then
    let bankNote := if ready then s!"bank {(str? (get v "bank_id")).getD bank} ready" else s!"bank {(str? (get v "bank_id")).getD bank} unprovisioned"
    IO.println s!"PROSPECTA OK: database reachable, {bankNote}, embedder {jsonText (get v "embed_model")} dim={jsonText (get v "embed_dim")}"
  else IO.println s!"PROSPECTA DOWN: {jsonText (get v "problems")}"
  return if good then 0 else 1

abbrev Fields := List (String × Value)

def dream (bank : String) (opts : Fields) : Except String Value := do
  let flag := fun k => get (.obj opts) k == .bool true
  if flag "no_include_harmful" && flag "include_harmful" then throw "conflicting harmful flags"
  let fields := opts.filter fun f => !["apply","include_harmful","no_include_harmful"].contains f.1
  let v := Value.obj ([("bank",.str bank),("dry_run",.bool (!flag "apply")),
    ("include_harmful",.bool (!flag "no_include_harmful"))] ++ fields)
  -- Check user inputs before transport. The engine supplies today's date
  -- when omitted; the validation-only value below is never sent.
  let _ ← Dream.Input.normalize v bank "2000-01-01"
  return v

def search (bank : String) (opts : Fields) : Except String Value := do
  let some q := str? (get (.obj opts) "input") | throw "query required"
  let fields := opts.filter fun f => f.1 != "input" && f.1 != "rrf_k"
  let v := Value.obj ([("bank",.str bank),("questions",.arr [.str q])] ++ fields)
  let _ ← Search.decode v bank
  return v

def retain (bank : String) (opts : Fields) : IO (Except String Value) := do
  let v := Value.obj opts
  let input := str? (get v "input")
  let stdin := get v "stdin" == .bool true
  if stdin == input.isSome then return .error "supply exactly one of content, @file or --stdin"
  let arg := input.getD ""
  let fromFile := arg.startsWith "@"
  let file := (arg.drop 1).toString
  let text ← if stdin then (← IO.getStdin).readToEnd else if fromFile then IO.FS.readFile file else pure arg
  let destination := str? (get v "path")
  let source := ((str? (get v "source")).or destination).getD
    (if fromFile then file else "retain://" ++ (FFI.DocWrite.hashText text |>.take 12).toString)
  let tags := LocalTags ((str? (get v "tags")).getD "")
  let body := Value.obj [("bank",.str bank),("source",.str source),("content",.str text),
    ("tags",.arr (tags.map Value.str)),("create",.bool (get v "create" == .bool true))]
  if let .error e := FFI.Retain.normalize body bank then return .error e
  return .ok body
where
  LocalTags (raw : String) := ((raw.splitOn ",").map FiltersIgnore.stripWS).filter (!·.isEmpty)

/-- As with the old --path convenience, do not overwrite an existing file.
    Exclusive creation also protects against a concurrent creator. -/
def mirror (path text : String) : IO Unit := do
  let p : System.FilePath := path
  if ← p.pathExists then return
  if let some dir := p.parent then IO.FS.createDirAll dir
  IO.FS.withFile p .writeNew fun h => h.putStr text

def showHits (obj : Value) : IO Unit := do
  let .arr outer := get obj "results" | throw (IO.userError "missing search results")
  let hits := match outer with
    | [group] => match get group "results" with | .arr rows => rows | _ => outer
    | _ => outer
  if hits.isEmpty then
    match str? (get obj "outcome") with
    | some "skipped" => IO.println "(no searchable terms or date window)"
    | some "incomplete" => IO.println "(search incomplete; no results returned)"
    | _ => IO.println "(no results)"
  for (h,i) in hits.zipIdx do
    let score := if isNull (get h "relevance_score") then get h "score" else get h "relevance_score"
    IO.println s!"--- [{i+1}] score={jsonText score}  source={(str? (get h "source")).getD ""}"
    IO.println ((str? (get h "content")).getD "")
  if get obj "degraded" == .bool true then
    IO.eprintln ("search degraded" ++ ((str? (get obj "reason")).elim "" (": " ++ ·)))

def run (invoke : Invoke) (bank cmd : String) (args : List String) (connected : Bool) : IO UInt32 := do
  if args.contains "--help" || args.contains "-h" then IO.println (usage cmd); return 0
  unless SourceContract.isValidBankId bank do IO.eprintln "invalid bank id"; return 4
  let .ok opts := options cmd args | IO.eprintln "invalid arguments; see --help"; return 4
  let direct := args.contains "--local"
  if direct && !connected then IO.eprintln "DATABASE_URL required for --local"; return 2
  let fields := opts.filter fun f => f.1 != "json" && f.1 != "local"
  -- `search` constructs a questions array, not the single-query alias.
  let route : Routes.Route ← match cmd with
    | "retain" => pure .retain
    | "search" => pure .lookup
    | "dream" => pure .dream
    | _ => IO.eprintln "unknown memory command"; return 2
  try
    let body ← if cmd == "retain" then retain bank fields else if cmd == "search" then do
      if args.contains "--stdin" then
        if fields.any (·.1 == "input") then pure (.error "supply either QUERY or --stdin")
        else
          let query ← (← IO.getStdin).readToEnd
          pure (search bank (("input",.str query) :: fields.filter (·.1 != "stdin")))
      else pure (search bank fields)
    else pure (dream bank fields)
    match body with
    | .error msg => IO.eprintln msg; return 4
    | .ok payload =>
      let (code,raw) ← invoke (route.target direct) (jsonText payload)
      unless 200 ≤ code && code < 300 do
        IO.eprintln s!"{cmd} failed: {raw}"
        return exitCode code
      let .ok obj := parseFast raw.toUTF8 | IO.eprintln "invalid response"; return 2
      if cmd == "retain" then
        let some id := str? (get obj "document_id") | IO.eprintln "missing document receipt"; return 2
        if let some dest := str? (get (.obj fields) "path") then
          try mirror dest ((str? (get payload "content")).getD "")
          catch _ => IO.eprintln "note retained but local copy failed"
        IO.println (if args.contains "--json" then raw else id)
      else if args.contains "--json" then IO.println raw
      else if cmd == "search" then showHits obj
      else
        let mode := if get obj "dry_run" == .bool false then "apply" else "dry-run"
        let outcome := (str? (get obj "outcome")).getD "unknown"
        IO.println s!"dream [{mode}] bank={bank} outcome={outcome} summary={jsonText (get obj "summary")}"
        if get obj "scan_complete" == .bool false then
          IO.eprintln "incomplete scan: more notes exist beyond this batch"
        if let .arr proposals := get obj "proposals" then
          for p in proposals do IO.println (jsonText p)
      return 0
  catch e => IO.eprintln s!"{cmd}: {e}"; return 2
end
end ProspectaSpec.MemoryCli
