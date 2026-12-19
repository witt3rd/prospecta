module
public import ProspectaSpec.Engine.Files

namespace ProspectaSpec.Engine.Sweep
open LeanJson VbmLlm Files
@[expose] public section

-- P14: a scan is evidence of presence, never authority to delete. An
-- incomplete scan cannot even report an absence count. Exclude prefixed
-- imports, ordinary notes, versioned heads and derived source anchors.
def sql := "WITH seen AS (SELECT jsonb_array_elements_text($3::jsonb) AS path),
 drift AS (SELECT CASE WHEN $4::boolean THEN NULL ELSE (
   SELECT count(DISTINCT d.source) FROM documents d WHERE d.bank_id=$1 AND " ++ protectedSql ++ "
   AND d.retain_params->>'origin'='file' AND d.retain_params->>'path'=d.source
   AND (d.source=$2 OR starts_with(d.source,rtrim($2,'/')||'/'))
   AND NOT EXISTS (SELECT FROM seen WHERE seen.path=d.source)) END AS unseen),
 pass AS (INSERT INTO sweep_passes
   (bank_id,corpus_path,started_at,ended_at,duration_ms,files_seen,files_indexed,files_pruned,errors_count,error,pass_metadata)
   SELECT $1,$2,statement_timestamp()-$5::integer*interval '1 millisecond',statement_timestamp(),
     $5::integer,$6::integer,$7::integer,0,$8::integer,$9,
     $10::jsonb || jsonb_build_object('files_unseen',unseen) FROM drift RETURNING *),
 latest AS (INSERT INTO sweeper_state
   (bank_id,corpus_path,last_pass_started_at,last_pass_ended_at,last_pass_duration_ms,
    last_pass_files_seen,last_pass_files_indexed,last_pass_files_pruned,last_pass_errors,last_error)
   SELECT bank_id,corpus_path,started_at,ended_at,duration_ms,files_seen,files_indexed,files_pruned,errors_count,error FROM pass
   ON CONFLICT (bank_id,corpus_path) DO UPDATE SET
     last_pass_started_at=excluded.last_pass_started_at,last_pass_ended_at=excluded.last_pass_ended_at,
     last_pass_duration_ms=excluded.last_pass_duration_ms,last_pass_files_seen=excluded.last_pass_files_seen,
     last_pass_files_indexed=excluded.last_pass_files_indexed,last_pass_files_pruned=0,
     last_pass_errors=excluded.last_pass_errors,last_error=excluded.last_error
   WHERE sweeper_state.last_pass_ended_at IS NULL OR sweeper_state.last_pass_ended_at <= excluded.last_pass_ended_at)
 SELECT started_at::text,ended_at::text,pass_metadata->>'files_unseen' FROM pass"

def run (bank : String) (v : Value) : Except String Program := do
  let some root := string (get v "corpus_path") | throw "missing corpus path"
  let some ms := nat? (get v "duration_ms") | throw "invalid duration"
  let .bool failed := get v "scan_failed" | throw "missing scan outcome"
  let .arr files := get v "files" | throw "missing outcomes"
  let c ← tally files
  let some paths := files.mapM (fun f => string (get f "path")) | throw "invalid path"
  let errors := c.errors + (if failed then 1 else 0)
  let problem : Cell := if failed then some "corpus scan failed" else if errors > 0 then some "file indexing failed" else none
  let bad := files.filterMap fun f => if get f "status" == .str "error" then
      some (Value.obj [("path",get f "path"),("error",.str "file indexing failed")]) else none
  let details := [("error_paths",Value.arr bad),("scan_failed",.bool failed),("files_skipped",num (c.skipped+c.unchanged))]
  let args : List Cell := [bank,root,jsonText (.arr (paths.map Value.str)),toString failed,toString ms,
    toString c.seen,toString c.indexed,toString errors,problem,jsonText (.obj details)]
  return query sql args "failed to record sweep" fun r => match r.rows with
    | #[#[some start,some stop,unseen]] => .done ⟨200,jsonText (.obj (details ++ [
        ("bank_id",.str bank),("corpus_path",.str root),("started_at",.str start),("finished_at",.str stop),
        ("duration_ms",num ms),("files_scanned",num c.seen),("files_indexed",num c.indexed),
        ("files_pruned",num 0),("files_unseen",((unseen.bind String.toNat?).map num).getD .null),
        ("errors",num errors)]))⟩
    | _ => .done (failure "sweep receipt missing")
end
end ProspectaSpec.Engine.Sweep
