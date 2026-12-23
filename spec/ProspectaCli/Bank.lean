module
public import ProspectaSpec.Engine.Commands
public import ProspectaSpec.Engine.Http

namespace ProspectaSpec.BankCli
open Engine LeanJson VbmLlm
@[expose] public section

abbrev Invoke := String → String → IO (Nat × String)

structure Request where
  op : String
  body : String
  json : Bool
  direct : Bool
  fields : Value

def usage (cmd : String) : String :=
  let options := match cmd with
    | "create-bank" => "--id ID --embedding-dim N [--embedding-model-id ID] [--mission TEXT] [--retain-mission TEXT] [--profile NAME] [--profile-config JSON]"
    | "set-profile" => "[--profile NAME] [--profile-config JSON]"
    | "retain" => "(CONTENT|@FILE|--stdin) [--source ID] [--path FILE] [--tags a,b] [--create]"
    | "search" => "(QUERY|--stdin) [--limit N] [--depth standard|deep] [--include-superseded]"
    | "dream" => "[--apply] [--target-bank ID] [--as-of-date DATE] [--limit N] [--promote-used-min N] [--cosine-threshold N] [--jaccard-threshold N] [--include-superseded] [--no-include-harmful]"
    | "feedback" => "--document-id UUID --signal SIGNAL [--context JSON]"
    | _ => "[--bank-only] [--accounting]"
  s!"Usage: prospecta-cli {cmd} {options} [--json] [--local]\n--local uses PostgreSQL directly; otherwise use the configured service."

def options (cmd : String) (args : List String) : Except String (List (String × Value)) := do
  let keys := match cmd with
    | "migrate-bank" => ["source-bank","target-bank","embedding-dim","embedding-model-id","embed-model","batch-size","max-documents","retries"]
    | "create-bank" => ["id","embedding-dim","embedding-model-id","mission","retain-mission","profile","profile-config"]
    | "set-profile" => ["profile","profile-config"]
    | "retain" => ["source","tags","path"]
    | "search" => ["limit","depth","rrf-k"]
    | "dream" => ["target-bank","cosine-threshold","jaccard-threshold","limit","promote-used-min","as-of-date"]
    | "feedback" => ["document-id","signal","context"]
    | _ => []
  let flags := if cmd == "migrate-bank" then ["confirm-backup","verify-only","json"] else ["local","json"] ++ match cmd with
    | "stats" => ["bank-only","accounting"]
    | "retain" => ["create","stdin"]
    | "search" => ["include-superseded","stdin"]
    | "dream" => ["apply","include-superseded","include-harmful","no-include-harmful"]
    | _ => []
  let mut result : List (String × Value) := []
  let mut pending : Option String := none
  for arg in args do
    if let some key := pending then
      if arg == "--local" then throw s!"missing value for {key} before --local"
      pending := none
      let value ← match key with
        | "profile_config" | "context" => do
          let .ok (.obj kv) := parseFast arg.toUTF8 | throw s!"{key} must be a valid JSON object"
          pure (Value.obj kv)
        | "rrf_k" =>
          if arg != "60" then throw "the engine uses fixed RRF k=60" else pure (Files.num 60)
        | "batch_size" | "max_documents" | "retries" | "limit" | "promote_used_min" | "cosine_threshold" | "jaccard_threshold" => do
          let .ok (.num n) := parseFast arg.toUTF8 | throw s!"invalid {key}"
          pure (.num n)
        | "embedding_dim" => do
          let msg := "--embedding-dim must be an integer in 1..4096"
          let some n := arg.toNat? | throw msg
          unless n > 0 && n ≤ 4096 do throw msg
          pure (Files.num n)
        | "profile" => do
          let .ok _ := decodeProfile (.str arg) | throw "invalid --profile"
          pure (.str arg)
        | _ => pure (.str arg)
      result := (key,value) :: result
    else
      unless arg.startsWith "--" do
        unless (cmd == "retain" || cmd == "search") && !result.any (·.1 == "input") do throw "unexpected argument"
        result := ("input",.str arg) :: result
        continue
      let flag := (arg.drop 2).toString
      let key := if flag == "id" then "bank_id" else flag.replace "-" "_"
      if result.any (·.1 == key) then throw s!"duplicate {arg}"
      if flags.contains flag then result := (key,.bool true) :: result
      else if keys.contains flag then pending := some key
      else throw s!"unknown option {arg}"
  if pending.isSome then throw "missing option value"
  return result

def plan (bank cmd : String) (args : List String) : Except String Request := do
  let opts ← options cmd args
  let flag := fun name => get (.obj opts) name == .bool true
  let direct := flag "local"
  let fields := opts.filter fun f => f.1 != "json" && f.1 != "local"
  let make := fun op body => Request.mk op body (flag "json") direct (.obj fields)
  if cmd != "create-bank" then let _ ← validateBank bank
  match cmd with
  | "create-bank" =>
    let body := Value.obj fields
    if isNull (get body "embedding_dim") then throw "--embedding-dim is required"
    let _ ← create body
    return make (Routes.Route.createBank.target direct) (jsonText body)
  | "set-profile" =>
    let body := Value.obj (("bank_id",.str bank) :: fields)
    let _ ← update body bank
    -- The local-only variant returns the profile rather than the whole bank.
    return make (if direct then "banks.set" else Routes.Route.changeProfile.path) (jsonText body)
  | "feedback" =>
    let body := Value.obj (("bank",.str bank) :: fields)
    let _ ← Ledger.record bank body
    return make (Routes.Route.feedback.target direct) (jsonText body)
  | "stats" =>
    let only := flag "bank_only"
    let accounting := flag "accounting"
    if direct then return make "banks.stats" (jsonText (.obj [("bank_only",.bool only),("accounting",.bool accounting)]))
    let suffix := "?bank=" ++ Http.encode bank
    let path := if accounting then Routes.Route.accounting.path ++ suffix
      else if only then Routes.Route.profile.path ++ suffix else Routes.Route.banks.path
    return make path ""
  | _ => throw "unknown command"

def showStats (v : Value) : IO Unit := do
  if let .arr banks := get v "banks" then
    if banks.isEmpty then IO.println "(no banks)"
    for b in banks do IO.println (jsonText b)
  if let .obj counters := get v "counters" then
    IO.println s!"bank: {jsonText (get v "bank")}"
    for (key,n) in counters do IO.println s!"{key}: {jsonText n}"
  if !isNull (get v "profile") then
    for key in ["profile","profile_config","effective_profile_config"] do
      IO.println s!"{key}: {jsonText (get v key)}"
  let acc := get v "accounting"
  if !isNull acc then
    IO.println "accounting:"
    for k in ["notes_tracked","considered","recalled","used","harmful","by_status"] do
      IO.println s!"  {k}{String.ofList (List.replicate (18-k.length) ' ')}{jsonText (get acc k)}"
    if let .arr candidates := get acc "review_candidates" then
      IO.println s!"review_candidates: {candidates.length}"
      for item in candidates do IO.println (jsonText item)

def exitCode (status : Nat) : UInt32 :=
  if [403,404,409].contains status then 3 else if [400,422].contains status then 4 else 2

def run (invoke : Invoke) (bank cmd : String) (args : List String) (connected : Bool) : IO UInt32 := do
  if args.contains "--help" || args.contains "-h" then IO.println (usage cmd); return 0
  match plan bank cmd args with
  | .error msg => IO.eprintln s!"error: {msg}"; return 4
  | .ok req =>
    if args.contains "--local" && req.op.startsWith "/" then IO.eprintln "refusing remote dispatch"; return 2
    if req.direct && !connected then IO.eprintln "DATABASE_URL required for --local"; return 2
    let (status,raw) ← invoke req.op req.body
    unless 200 ≤ status && status < 300 do
      IO.eprintln s!"{cmd} failed: {raw}"
      return exitCode status
    let .ok obj := parseFast raw.toUTF8 | IO.eprintln "invalid response"; return 2
    if req.json || cmd == "set-profile" then IO.println raw
    else if cmd == "create-bank" then
      let stored := if isNull (get obj "bank") then obj else get obj "bank"
      let some id := str? (get stored "bank_id") | IO.eprintln "missing bank identity"; return 2
      let some dim := nat? (get stored "embedding_dim") | IO.eprintln "missing bank width"; return 2
      if get stored "bank_id" != get req.fields "bank_id" || get stored "embedding_dim" != get req.fields "embedding_dim" then
        IO.eprintln "bank receipt mismatch"; return 2
      let profile := (str? (get stored "profile")).getD "unknown"
      IO.println s!"Bank '{id}' ready (embedding_dim={dim}, profile={profile})"
    else if cmd == "feedback" then IO.println s!"feedback recorded: bank={bank} {jsonText (get obj "accounting")}"
    else showStats obj
    return 0
end
end ProspectaSpec.BankCli
