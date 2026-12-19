import ProspectaSpec.Engine.ProviderSettings
import ProspectaSpec.Engine.EmbeddingSettings

open ProspectaSpec.Engine

open ProspectaSpec.Engine.Configuration

-- Public descriptions only. Never read settings while building help.
def environment : List (String × String) := [
  ("DATABASE_URL", "Required Postgres connection URI"),
  ("PROSPECTA_SCHEMA", "Optional shared-database Postgres schema"),
  ("PROSPECTA_BANK", "Default bank id (default: prospecta)"),
  ("PROSPECTA_MIGRATIONS_DIR", "Optional path to NNNN_*.sql migrations"),
  ("PROSPECTA_SKIP_MIGRATE", "Set to 1 to skip startup migrations"),
  ("PROSPECTA_SERVICE_HOST", "Bind address (default: 127.0.0.1)"),
  ("PROSPECTA_SERVICE_PORT", "Bind port (default: 8080)"),
  ("PROSPECTA_SERVICE_TOKEN", "Bearer token (required for non-loopback bind)"),
  ("PROSPECTA_DB_POOL_MAX", "Max DB connections (default: 10)"),
  ("PROSPECTA_DB_POOL_IDLE_SECONDS", "Idle eviction threshold (default: 60)"),
  ("PROSPECTA_REQUEST_TIMEOUT", "Pool acquire timeout in seconds (default: 30)"),
  EmbeddingSettings.base.help,
  sourceSchema.help, sourceViews.help, sourceConcurrency.help,
  EmbeddingSettings.model.help,
  queryable.help, (archiveAcl "").help, dream.help] ++ Provider.roles.flatMap Provider.help ++ [
  ("PROSPECTA_EMBEDDING_DIM", "Optional default embedding dimension override"),
  EmbeddingSettings.routerKey.help, EmbeddingSettings.openAIKey.help,
  ("PROSPECTA_TIMEZONE", "Timezone for note dates"),
  reindex.help, zdr.help]

def helpLines : List String :=
  ["Options:", "  --help, -h       Show this help message and exit",
   "  --version, -V    Print version and ABI info and exit",
   "  --check-core     Initialize the Lean core and print ping status", "", "Environment:"] ++
  environment.map fun (name, description) =>
    "  " ++ name ++ String.ofList (List.replicate (max 2 (27 - name.length)) ' ') ++ description

/-- The bootstrap prints help before runtime initialization. Embed constant data
    only in its build copy, never statements or policy. Reject unsupported bytes
    rather than letting a description change the format string or source. -/
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected service bootstrap path")
  let source ← IO.FS.readFile path
  let anchor := "\"Usage: prospecta-serve [options]\\n\"\n"
  let [pre, post] := source.splitOn anchor | throw (IO.userError "expected one service usage anchor")
  let data ← helpLines.mapM fun line => do
    unless line.toList.all (fun c => c.toNat ≥ 32 && c.toNat < 127 && !['%', '"', '\\'].contains c) do
      throw (IO.userError "unsupported service help character")
    pure ("        \"" ++ line ++ "\\n\"\n")
  IO.print (pre ++ anchor ++ String.join data ++ post)
