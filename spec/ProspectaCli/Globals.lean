module
public import ProspectaSpec.Engine.ServiceSettings
public import ProspectaSpec.FFI.Runtime

namespace ProspectaSpec.CliGlobals
open Engine Engine.Configuration
@[expose] public section

-- The only global options that take values. Do not derive Repr for settings.
inductive Key where
  | database | schema | bank | service | token
  deriving DecidableEq

def keys := [Key.database, .schema, .bank, .service, .token]

def Key.flag : Key → String
  | .database => "--database-url"
  | .schema => "--schema"
  | .bank => "--bank"
  | .service => "--service-url"
  | .token => "--token"

def Key.variableName : Key → String
  | .database => ServiceSettings.database.name
  | .schema => ServiceSettings.schema.name
  | .bank => ServiceSettings.bank.name
  | .service => "PROSPECTA_SERVICE_URL"
  | .token => ServiceSettings.token.name

def Key.field : Key → String
  | .database => "database_url"
  | .schema => "schema"
  | .bank => "bank_id"
  | .service => "service_url"
  | .token => "service_token"

def defaultService := "http://127.0.0.1:8080"

def Key.description : Key → String
  | .database => "URL     Postgres connection URL"
  | .schema => "NAME          Shared-database Postgres schema"
  | .bank => "ID              Bank id (default: prospecta; init: default)"
  | .service => s!"URL      Service endpoint (default: {defaultService})"
  | .token => "TOKEN          Service bearer token"

-- Membership and top-level help share this list. Subcommands own the tail.
def commands : List (String × String) := [
  ("health", "Check database and embedder"), ("sync-docs", "Sync a local tree to versioned documents"),
  ("import", "Import a read-only Hindsight snapshot"), ("eval", "Measure retrieval on a question panel"),
  ("sweep", "Refresh local Markdown once or on a schedule"), ("index", "Index local Markdown snapshots"),
  ("init", "Migrate and initialize a bank; --compose starts local Postgres"),
  ("backup", "Create a new private whole-database SQL dump"), ("restore", "Replay a trusted SQL dump into an empty database"),
  ("migrate-bank", "Re-embed notes into a distinct target bank"), ("migrate", "Apply pending database migrations locally"),
  ("create-bank", "Create a bank"), ("set-profile", "Update a bank profile"), ("retain", "Write a note"),
  ("search", "Search using hybrid retrieval and reranking"), ("dream", "Preview consolidation; apply requires authority"),
  ("feedback", "Record a document feedback signal"), ("stats", "Show counters and accounting"),
  ("config", "Print loaded configuration (redacted)")]

def usage := String.intercalate "\n" <|
  ["Usage: prospecta-cli [global-options] <command> [options]", "", "Global options:",
   "  --help, -h             Show help", "  --version, -V          Print version and ABI info",
   "  --check-core           Check the Lean core"] ++
  keys.map (fun key => s!"  {key.flag} {key.description} [${key.variableName}]") ++ ["", "Commands:"] ++
  commands.map fun (cmd,doc) => "  " ++ cmd ++ String.ofList (List.replicate (23 - cmd.length) ' ') ++ doc

abbrev Values := Key → Option String

def override (env : Values) (key : Key) (value : String) : Values :=
  fun k => if k = key then some value else env k

/-- `native/prospecta_cli_main.c` at 42a701e: environment ignores empty strings;
    an explicit option, including `--bank=`, wins. Only init defaults to default. -/
def resolve (env : Values) (cmd : String) : Values := fun k =>
  match k with
  | .bank => some ((env k).getD (if cmd == "init" then "default" else ServiceSettings.bank.decode none))
  | .service => some ((env k).getD defaultService)
  | _ => env k

theorem explicit_wins (env : Values) (cmd : String) (key : Key) (value : String) :
    resolve (override env key value) cmd key = some value := by cases key <;> simp [resolve, override]

inductive Selection where
  | help | version | check
  | run (values : Values) (cmd : String) (rest : List String)

def command (env : Values) : List String → Except String Selection
  | [] => .error usage
  | cmd :: rest => if commands.any (·.1 == cmd) then .ok (.run (resolve env cmd) cmd rest)
                   else .error "prospecta-cli: unknown command"

def parse (env : Values) : List String → Except String Selection
  | [] => .error usage
  | arg :: rest =>
    if arg == "--" then command env rest
    else if !arg.startsWith "-" then command env (arg :: rest)
    else if arg == "-h" || arg == "--help" then .ok .help
    else if arg == "-V" || arg == "--version" then .ok .version
    else if arg == "--check-core" then .ok .check
    else match keys.find? (fun k => k.flag == arg || arg.startsWith (k.flag ++ "=")) with
      | none => .error "prospecta-cli: unknown option"
      | some k => if arg == k.flag then match rest with
          | [] => .error s!"error: {k.flag} requires a value"
          | value :: tail => parse (override env k value) tail
        else parse (override env k (arg.drop (k.flag.length + 1)).toString) rest

/-- Global parsing stops at `--` even if a later argument looks like a global. -/
theorem terminator (env : Values) (rest : List String) :
    parse env ("--" :: rest) = command env rest := by rw [parse]; rfl

/-- Only the redacted config renderer needs the URL itself. Subcommands
    otherwise receive presence markers; only backup/restore request libpq's
    child environment. No command receives the bearer in the settings array. -/
def settings (values : Values) (cmd : String) : Array String :=
  let database := (values .database).map fun uri => if cmd == "config" then uri else "set"
  #[database.getD "", (values .schema).getD "", (values .service).getD "",
    if (values .token).isSome then "set" else ""]

def toolDatabase (values : Values) (cmd : String) : Option String :=
  if cmd == "backup" || cmd == "restore" then values .database else none

theorem token_presence_only (values : Values) (cmd : String) (a b : String) :
    settings (override values .token a) cmd = settings (override values .token b) cmd := rfl

theorem tools_only (values : Values) (cmd : String) (h : (toolDatabase values cmd).isSome) :
    cmd = "backup" ∨ cmd = "restore" := by
  unfold toolDatabase at h
  split at h <;> simp_all

example : (toolDatabase (fun _ => some "fixture") "backup").isSome := rfl

def read : BaseIO Values := do
  let pairs ← keys.mapM fun k => do return (k, ServiceSettings.nonempty (← IO.getEnv k.variableName))
  return fun k => (pairs.lookup k).join

end
end ProspectaSpec.CliGlobals
