module
public import ProspectaSpec.Engine.Configuration
public import ProspectaSpec.Engine.Schema
public import ProspectaSpec.Engine.Authority

namespace ProspectaSpec.Engine.ServiceSettings
open Configuration
@[expose] public section

/-- Empty strings behave as unset. No trimming of identifiers or credentials. -/
def nonempty (raw : Option String) := raw.filter (!·.isEmpty)

def database : Setting (Option String) :=
  ⟨"DATABASE_URL", "Required Postgres connection URI", nonempty⟩
def schema : Setting (Except String (Option String)) :=
  ⟨"PROSPECTA_SCHEMA", "Optional shared-database Postgres schema", fun raw =>
    let scope := nonempty raw
    if scope.all Schema.valid then .ok scope else .error "invalid PROSPECTA_SCHEMA"⟩
def bank : Setting String :=
  ⟨"PROSPECTA_BANK", "Default bank id (default: prospecta)", fun raw => (nonempty raw).getD "prospecta"⟩
def directory : Setting (Option String) :=
  ⟨"PROSPECTA_MIGRATIONS_DIR", "Optional path to NNNN_*.sql migrations", nonempty⟩
def skip : Setting Bool :=
  ⟨"PROSPECTA_SKIP_MIGRATE", "Set to 1 to skip startup migrations", (· == some "1")⟩
def host : Setting String :=
  ⟨"PROSPECTA_SERVICE_HOST", "Bind address (default: 127.0.0.1)", fun raw => (nonempty raw).getD "127.0.0.1"⟩
def token : Setting (Option String) :=
  ⟨"PROSPECTA_SERVICE_TOKEN", "Bearer token (required for non-loopback bind)", nonempty⟩

/-- `parse_u32_env` at 6731744: nonempty, unsigned ASCII decimal only.
    Check bounds before converting to a machine integer. -/
def decimal (fallback : Nat) (raw : Option String) : Option Nat :=
  match nonempty raw with
  | none => some fallback
  | some text => if text.toList.all Char.isDigit then text.toNat? else none

def bounded (fallback low high : Nat) (raw : Option String) : Option Nat :=
  (decimal fallback raw).filter (fun n => low ≤ n && n ≤ high)

def number (name description : String) (fallback low high : Nat) : Setting (Option Nat) :=
  ⟨name, s!"{description} (default: {fallback})", bounded fallback low high⟩

def port := number "PROSPECTA_SERVICE_PORT" "Bind port" 8080 0 65535
def poolMax := number "PROSPECTA_DB_POOL_MAX" "Max DB connections" 10 1 1024
def idle := number "PROSPECTA_DB_POOL_IDLE_SECONDS" "Idle eviction threshold in seconds" 60 1 86400
def timeout := number "PROSPECTA_REQUEST_TIMEOUT" "Pool acquire and HTTP read timeout in seconds" 30 1 3600
def dimension := number "PROSPECTA_EMBEDDING_DIM" "Embedding width override; 0 means discover" 0 0 65536

def help := [database.help, schema.help, bank.help, directory.help, skip.help, host.help,
  port.help, token.help, poolMax.help, idle.help, timeout.help, dimension.help,
  (Authority.credentialName, "Bearer for a single actor (exclusive with service token)"),
  (Authority.policyName, "Actor binding: [bank,actor,owner,grants]")]

-- Keep the same loopback spellings as the transport's independent bind guard.
def loopback (h : String) := h == "127.0.0.1" || h.toLower == "localhost" || h == "::1" || h == "[::1]"

structure Options where
  database : String
  schema : Option String
  bank : String
  host : String
  token : Option String
  port : Nat
  poolMax : Nat
  idle : Nat
  timeout : Nat
  dimension : Nat
  background : Bool

/-- No error text contains a supplied setting value. Validate before migration. -/
def resolve (env : String → Option String) : Except String Options := do
  let some db := database.decode (env database.name) | throw "DATABASE_URL is required"
  let bindHost := host.decode (env host.name)
  let (auth, _) ← Authority.resolve (token.decode (env token.name))
    (env Authority.credentialName) (env Authority.policyName)
  unless loopback bindHost || auth.isSome do
    throw "refusing to listen on a non-loopback address without PROSPECTA_SERVICE_TOKEN"
  let some p := port.decode (env port.name) | throw "invalid PROSPECTA_SERVICE_PORT"
  let poolError := "invalid pool/timeout environment configuration"
  let some max := poolMax.decode (env poolMax.name) | throw poolError
  let some seconds := idle.decode (env idle.name) | throw poolError
  let some acquire := timeout.decode (env timeout.name) | throw poolError
  let some width := dimension.decode (env dimension.name) | throw "invalid PROSPECTA_EMBEDDING_DIM"
  let b := bank.decode (env bank.name)
  unless SourceContract.isValidBankId b do throw "invalid PROSPECTA_BANK"
  let scope ← schema.decode (env schema.name)
  let background := match reindex.decode (env reindex.name) with
    | .ok .async => true
    | _ => false
  return ⟨db, scope, b, bindHost, auth, p, max, seconds, acquire, width, background⟩

def bundled := "db/migrations"
def installed := "/usr/local/share/prospecta/migrations"

def migrationPath (provided : Option String) (requireExisting : Bool) : BaseIO (Option String) := do
  if provided.isSome then return provided
  if ← (System.FilePath.mk bundled).isDir then return some bundled
  if !requireExisting then return some installed
  if ← (System.FilePath.mk installed).isDir then return some installed
  return none

/-- Host settings are read once before opening connections. A missing migration
    directory retains the old service behavior; the explicit CLI reports it. -/
def load : BaseIO (Except String (Options × Option String)) := do
  let values ← (help.map Prod.fst ++ [reindex.name]).mapM fun key => do return (key, ← IO.getEnv key)
  let env := fun k => (values.lookup k).join
  match resolve env with
  | .error message => return .error message
  | .ok opts =>
    let path ← if skip.decode (env skip.name) then pure none else migrationPath (directory.decode (env directory.name)) true
    return .ok (opts, path)

/-- `docs/source-contract.md`, Shared-database mode: an invalid explicit
    schema must not fall through to the public bank. This proves the input
    decision, not libpq's execution of search_path. -/
theorem invalid_schema_refused (s : String) (present : s.isEmpty = false)
    (invalid : Schema.valid s = false) :
    schema.decode (some s) = .error "invalid PROSPECTA_SCHEMA" := by
  simp [schema, nonempty, present, invalid]

example : "public".isEmpty = false ∧ Schema.valid "public" = false := by
  exact ⟨rfl, by simp [Schema.valid]⟩

/-- The service skips startup migrations only for the exact opt-out. -/
theorem explicit_skip (raw : Option String) : skip.decode raw = true ↔ raw = some "1" := by
  simp [skip]

/-- Service startup at 6731744: pool seconds are multiplied by 1000 for
    uint32_t libpq pool timeouts and signed HTTP read timeouts. Both maxima
    fit even the narrower signed target. -/
theorem milliseconds_fit (fallback low high n : Nat) (raw : Option String)
    (limit : high ≤ 86400) (h : bounded fallback low high raw = some n) :
    low ≤ n ∧ n ≤ high ∧ n * 1000 ≤ 2147483647 := by
  simp [bounded, Option.filter_eq_some_iff] at h
  omega

example : bounded 60 1 86400 none = some 60 := by decide

end
end ProspectaSpec.Engine.ServiceSettings
