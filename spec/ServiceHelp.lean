import ProspectaSpec.Engine.Configuration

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
  ("PROSPECTA_EMBED_BASE_URL", "Optional OpenAI-compatible embeddings base URL"),
  ("PROSPECTA_SOURCE_SCHEMA", "Optional host record schema (read only)"),
  ("PROSPECTA_SOURCE_VIEWS", "Comma-separated host views (default records)"),
  ("PROSPECTA_INDEX_CONCURRENCY", "Source workers (default 8)"),
  ("PROSPECTA_EMBED_MODEL", "Embedding model name (when embedder configured)"),
  ("PROSPECTA_RERANK_URL", "Optional full cross-encoder endpoint; PROSPECTA_RERANKER_MODEL"),
  ("PROSPECTA_DECISION_URL", "Optional System One endpoint; PROSPECTA_DECISION_MODEL"),
  ("PROSPECTA_QUERY_WRITER_URL", "Optional chat completions endpoint; PROSPECTA_QUERY_WRITER_MODEL"),
  ("PROSPECTA_SYNTH_URL", "Optional chat completions endpoint; requires PROSPECTA_SYNTH_MODEL"),
  ("PROSPECTA_QUERYABLE_MEMORY", "Opt in to archive probing (default off)"),
  ("PROSPECTA_ARCHIVE_ACL", "Bank-specific grant ceilings (default shared only)"),
  (dream.name, dream.description),
  ("PROSPECTA_PROBE_URL", "MCQ chat endpoint; requires PROSPECTA_PROBE_MODEL"),
  ("PROSPECTA_WITNESS_URL", "Witness chat endpoint; requires PROSPECTA_WITNESS_MODEL"),
  ("PROSPECTA_{RERANK,DECISION,QUERY_WRITER,SYNTH,PROBE,WITNESS}_API_KEY", "Separate provider credentials"),
  ("PROSPECTA_EMBEDDING_DIM", "Optional default embedding dimension override"),
  ("OPENROUTER_API_KEY", "Optional Bearer key for embeddings client"),
  ("OPENAI_API_KEY", "Optional OpenAI embedding credential"),
  ("PROSPECTA_TIMEZONE", "Timezone for note dates"),
  ("PROSPECTA_DOCS_REINDEX_MODE", "Set to async for durable background document indexing"),
  ("PROSPECTA_ZDR_ATTESTED", "Set to 1 to attest zero-data-retention")]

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
