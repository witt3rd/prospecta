module
public import ProspectaSpec.Engine.ProbeWire

namespace ProspectaSpec.Engine.Probe
open Archive GhostProbe
open LeanJson.Compat (Json)
@[expose] public section

structure Run where
  request : Request
  reader : Reader
  version : String
  entries : List Entry

def candidates := selectSql ++ " AND prospecta_epoch_terms(e.skeletal_text) && prospecta_epoch_terms($2)
 AND ($3::text IS NULL OR agent_id=$3) AND ($4::text IS NULL OR session_id=$4)
 AND ((visibility_scope='shared' AND $5::boolean)
   OR (visibility_scope='confined' AND $6::text<>'' AND $6=ANY(acl_principals))
   OR (visibility_scope='scoped' AND scope_id=ANY($7::text[])))
 AND NOT EXISTS (SELECT FROM jsonb_array_elements(e.provenance_refs) ref WHERE ref->>'source_key'=ANY($8::text[]))
 ORDER BY e.created_at DESC, agent_id, session_id, epoch_seq"

/-- The trace and final authorization use one database snapshot. Version
    witnesses are transient, not persisted IDs. A change in any participating
    epoch, its source retractions or the bank invalidates the whole result. -/
def traceSql := "WITH valid AS (
 SELECT b.xmin::text=$10 AND (SELECT count(*) FROM jsonb_to_recordset($9::jsonb)
   AS v(agent text,session text,seq int,version text)
   JOIN skeletal_epochs e ON e.bank_id=b.bank_id AND e.agent_id=v.agent AND e.session_id=v.session
    AND e.epoch_seq=v.seq AND e.xmin::text=v.version AND e.standing='active'
   WHERE NOT EXISTS (SELECT FROM retracted_sources x WHERE x.bank_id=b.bank_id
     AND e.provenance_refs @> jsonb_build_array(jsonb_build_object('source_key',x.source_key))))=$3::int AS current_run
 FROM banks b WHERE bank_id=$1)
 INSERT INTO ghost_probe_runs (bank_id,engine,candidate_count,escalated_count,escalation_reasons,decision_ms,witness_ms,degraded)
 SELECT $1,$2,$3::int,$4::int,CASE WHEN current_run THEN $5::jsonb ELSE '[]'::jsonb END,
   $6::int,$7::int,($8::boolean OR NOT current_run) FROM valid RETURNING degraded"

def release (s : Run) (out : Output) (stored : Option Result) : Program :=
  let r := s.request
  match stored.map (·.rows) with
  | some #[#[some "f"]] => .done (result r out [("visible_epoch_count",.num s.entries.length)])
  | some #[#[some "t"]] => degraded r (out.error.getD "archive_changed")
  | _ => degraded r "trace_unavailable"

def trace (s : Run) (out : Output) (decisionMs witnessMs : Nat) : Program :=
  let r := s.request
  let versions := Json.arr (s.entries.map fun e => Json.mkObj [("agent",.str e.key.agent),
    ("session",.str e.key.session),("seq",.num e.key.seq),("version",.str e.version)]).toArray
  let codes := Json.arr (out.escalated.map fun e => reasons e.2).toArray
  let args : List Cell := [r.bank,r.engine,toString s.entries.length,toString out.escalated.length,
    codes.compress,toString decisionMs,toString witnessMs,toString out.error.isSome,versions.compress,s.version]
  .sql traceSql args (release s out)

def checkedKey := byKey ++ " AND e.xmin::text=$5 AND EXISTS (SELECT FROM banks b WHERE b.bank_id=$1 AND b.xmin::text=$6)"

/-- Do not queue plaintext provider requests. Each worker repeats the ACL,
    provenance, digest and version checks immediately before its own send. -/
def send (s : Run) (service : Provider) (model : String) (ep : Entry) (width : Nat) : Program :=
  let denied := Program.done (failure "archive unavailable")
  .sql checkedKey (ep.key.params ++ [some ep.version,some s.version]) fun receipt => Id.run do
    let some #[row] := receipt.map (·.rows) | return denied
    let some current := visible s.reader row | return denied
    if current.key.label != ep.key.label || current.digest != ep.digest then return denied
    let literal := match service with | .witness => true | _ => false
    return .post service (payload s.request current model literal) width fun response =>
      match response.body.bind Answer.completedJson with
      | none => .done (failure "provider unavailable")
      | some v => .done ⟨200,jsonText v⟩

def collect (entries : List Entry) (rows : Array Row) : Except String (List (Entry × Json)) := do
  unless rows.size == entries.length do throw "archive_probe_unavailable"
  if rows.any (fun row => row[0]?.join == some "late") then throw "deadline_exceeded"
  (entries.zip rows.toList).mapM fun (ep,row) => do
    let #[some "ok",some body] := row | throw "archive_probe_unavailable"
    let .ok v := Json.parse body | throw "invalid_archive_reply"
    return (ep,v)

abbrev Received := Except String (List (Entry × Json)) → Nat → Program

def pass (s : Run) (service : Provider) (entries : List Entry) (next : Received) : Program :=
  if entries.isEmpty then next (.ok []) 0 else
  .model service fun name => match name with
    | none | some "" => next (.error "archive_probe_unavailable") 0
    | some model => .elapsed fun start =>
      if start ≥ s.request.deadline then next (.error "deadline_exceeded") 0 else
      let budget := s.request.deadline - start
      let jobs := entries.map fun ep => send s service model ep budget
      .parallel jobs.toArray jobs.length budget fun rows => .elapsed fun now =>
        next (collect entries rows) (now - start)

def witnesses (s : Run) (entries : List Entry) (out : Output) (ms : Nat) : Program :=
  pass s .witness entries fun received elapsed => Id.run do
    match received with
    | .error reason => return trace s {out with error := some reason} ms elapsed
    | .ok rows =>
      let .ok clues := rows.mapM (fun (ep,v) => witness ep v) |
        return trace s {out with error := some "invalid_witness"} ms elapsed
      let found := clues.filterMap id
      return trace s {out with clues := found.map Prod.fst, citations := out.citations ++ found.map Prod.snd} ms elapsed

def infer (s : Run) : Program :=
  let r := s.request
  if r.engine == "A" then witnesses s s.entries {} 0 else
  pass s .probe s.entries fun received elapsed => Id.run do
    match received with
    | .error reason => return trace s {error := some reason} elapsed 0
    | .ok rows =>
      let .ok answers := rows.mapM (fun (ep,v) => decision r ep v) |
        return trace s {error := some "invalid_decision"} elapsed 0
      let es := evaluateEscalation r.needs r.entropy (answers.map Prod.fst)
      let targets := s.entries.filter fun ep => es.any (fun e => e.1 == ep.key.label)
      let out : Output := {answers := answers.map (·.2.1), escalated := es, citations := answers.flatMap (·.2.2)}
      return witnesses s targets out elapsed

def discover (r : Request) (caller : Reader) : Program := .connect fun connected =>
  let failed := degraded r "archive_probe_unavailable"
  if !connected then failed else
  .sql "SELECT profile,profile_config::text,xmin::text FROM banks WHERE bank_id=$1" [r.bank] fun info => Id.run do
    let some #[#[some profile,some cfg,some version]] := info.map (·.rows) | return failed
    unless FFI.ProfilePolicy.recallAllowed profile cfg do return .done (failure "recall not allowed" 403)
    let search := String.intercalate " " (r.query :: r.compiled.questions.map (·.prompt))
    let args : List Cell := [r.bank,search,r.agent,r.session,toString caller.acl.allowShared,
      caller.acl.principal,pgArray caller.acl.authorizedScopes,pgArray caller.withdrawn]
    return .sql candidates args fun result => match result with
    | none => trace ⟨r,caller,version,[]⟩ {error := some "archive_search_unavailable"} 0 0
    | some rows => match rows.rows.toList.mapM (visible caller) with
      | none => trace ⟨r,caller,version,[]⟩ {error := some "invalid_archive_snapshot"} 0 0
      | some entries => infer ⟨r,caller,version,entries⟩

def run (r : Request) (cfg : Configuration.Inputs) : Program := Id.run do
  unless cfg.probes do return degraded r "feature_disabled"
  if let some v := FFI.Codec.getOptField? r.body "epochs" then
    let .arr rows := v | return .done (failure "epochs must be an array" 400)
    if !rows.isEmpty then
      match preview r rows with
      | .error _ => return .done (failure "invalid preview" 400)
      | .ok reply => return .done reply
  unless safe r.query || !r.compiled.questions.isEmpty do return .done (failure "query or questions required" 400)
  match reader r.bank r.body cfg.ceiling with
  | .error _ => return .done (failure "invalid archive access" 400)
  | .ok caller => return discover r caller

end
end ProspectaSpec.Engine.Probe
