import ProspectaSpec.Engine.Commands

open ProspectaSpec.Engine
open LeanJson.Compat (Json)

-- Exercise the real decoder, opt-in decision and continuations. Never open a
-- database or grant a model call: unexpected effects fail the test.
def probe (flag : Option String) : Except String Program := do
  let cmd ← decode "ghost.probe" "trial"
    r#"{"query":"lamp","ambient_ghost":{"enabled":true},"deadline_ms":100}"#.toUTF8
  let cfg : Configuration.Inputs := {
    probes := Configuration.queryable.decode flag
    ceiling := (Configuration.archiveAcl "trial").decode none }
  return execute ⟨3,false⟩ cfg cmd

def reply (p : Program) (status : Nat) : Except String Json := do
  let r ← match p with
    | .done r => pure r
    | .structured code body => pure (⟨code,body⟩ : Reply)
    | _ => throw "unexpected effect"
  unless r.status == status do throw "wrong status"
  Json.parse r.body

def discover (standing visibility : String) : Except String Program := do
  let .connect connect ← probe (some "1") | throw "missing connection"
  let .sql _ _ profile := connect true | throw "missing profile"
  let .sql _ _ select := profile (some ⟨"SELECT 1", #[#["task_domain","{}","1"]]⟩) | throw "missing discovery"
  -- Independent sha256sum of '[user#0] lamp'. Inject forbidden rows even
  -- though the production SELECT should already have excluded them.
  let row : Row := #["trial","unit","session","0","[user#0] lamp","4","[]",none,
    "914dcd0047beea6256a9d1b589f174d9f845bc49697dff6a32118035b1d27eed",
    visibility,"[\"other\"]",none,standing,"[]","1"]
  return select (some ⟨"SELECT 1", #[row]⟩)

def traceFailure (p : Program) : Except String Json := do
  let .sql sql _ finish := p | throw "provider effect before refusal"
  unless sql.contains "INSERT INTO ghost_probe_runs" do throw "missing trace"
  let r ← reply (finish (some ⟨"SELECT 1", #[#["t","t"]]⟩)) 200
  unless r.getObjValD "degraded" == .bool true && r.getObjValD "clues" == .arr #[] do
    throw "failed probe leaked evidence"
  return r

def epoch : Except String Unit := do
  unless ProspectaSpec.FFI.Digest.proposalId "merge" "trial" #["b","a"] == "ff699513b4fe7bb7" do
    throw "proposal identity changed"
  let project := ProspectaSpec.FFI.EpochSkeletal.epochSkeletonizeJson
  let bad ← Json.parse (project r#"{"agent_id":"unit","session_id":"test","turns":[{"role":"bogus","content":"x","turn_index":0}]}"#)
  unless bad.compress.contains "invalid turn role" do throw "invalid role accepted"
  let body := r#"{"agent_id":"agent-1","session_id":"sess-9","epoch_seq":1,"raw_wire_uri":"fixture://wire",
    "max_tool_chars":16,"visibility_scope":"confined","acl_principals":["agent-1"],"acl":{"principal":"agent-1"},
    "provenance_refs":[{"source_key":"src-a","content_hash":"h1"}],"turns":[
    {"role":"compaction_summary","turn_index":0,"content":"drop me"},
    {"role":"user","turn_index":1,"content":"check hypothesis"},
    {"role":"tool","turn_index":2,"content":"XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX",
     "wire_uri":"fixture://wire","byte_start":10,"byte_end":90,"sha256":"fixture"}]}"#
  let projected ← Json.parse (project body)
  let .arr #[user,tool] := projected.getObjValD "turns" | throw "wrong turn count"
  let ptr ← Json.parse r#"{"wire_uri":"fixture://wire","byte_start":10,"byte_end":90,"sha256":"fixture"}"#
  unless user.getObjValD "content" == .str "check hypothesis" && tool.getObjValD "trimmed" == .bool true &&
      tool.getObjValD "escape_pointer" == ptr && projected.getObjValD "escape_pointers" == .arr #[ptr] do
    throw "invalid epoch projection"
  let put ← decode "epochs.put" "trial" body.toUTF8
  let grants := some r#"{"trial":{"principal":"agent-1"}}"#
  let cfg : Configuration.Inputs := {ceiling := (Configuration.archiveAcl "trial").decode grants}
  let _ ← reply (execute ⟨3,false⟩ {ceiling := .ok Configuration.sharedOnly} put) 403
  let .connect connect := execute ⟨3,false⟩ cfg put | throw "missing storage"
  let .sql _ params finish := connect true | throw "missing insert"
  let row := (params.toArray.set! 10 (some "[\"agent-1\"]")).push (some "1")
  let check := fun (p : Program) => match p with
    | .sql _ _ k => k (some ⟨"SELECT 1", #[row]⟩)
    | _ => p
  let inserted := finish (some ⟨"INSERT 0 1", #[]⟩)
  let .sql _ _ confirm := inserted | throw "missing readback"
  let _ ← reply (confirm (some ⟨"SELECT 0", #[]⟩)) 503
  let _ ← reply (confirm (some ⟨"SELECT 1", #[row.set! 4 (some "bad")]⟩)) 503
  let saved ← reply (check inserted) 200
  unless saved.getObjValD "readback" == .bool true do throw "unreadable receipt"
  unless saved.getObjValD "outcome" == .str "created" do throw "not created"
  let .sql _ _ append := finish (some ⟨"INSERT 0 0", #[]⟩) | throw "missing extension check"
  let .sql _ _ replay := append (some ⟨"UPDATE 0", #[]⟩) | throw "missing replay check"
  for (program,code,outcome) in [(append (some ⟨"UPDATE 1", #[]⟩),200,"appended"),
      (replay (some ⟨"SELECT 1", #[#["1"]]⟩),200,"replayed"),
      (replay (some ⟨"SELECT 0", #[]⟩),409,"conflict"), (finish none,503,"unavailable"),
      (append (some ⟨"INSERT 0 1", #[]⟩),503,"unavailable"), (replay none,503,"unavailable"),
      (replay (some ⟨"SELECT 1", #[#["0"]]⟩),503,"unavailable")] do
    let r ← reply (check program) code
    unless r.getObjValD "outcome" == .str outcome && (code == 200 || !r.compress.contains "hypothesis") do
      throw "incorrect write receipt"
  -- sha256sum of the expected UTF-8 projection, not the engine's digest helper.
  let digest := Json.str "be2c3ce4998a85d97e2239a7c4343803750785330037699356cf6813f5a3be66"
  let text := "[user#1] check hypothesis\n[tool_result#2] XXXXXXXX\n...[trimmed]...\nXXXXXXXX"
  let .arr pointers := saved.getObjValD "escape_pointers" | throw "missing pointers"
  unless saved.getObjValD "skeletal_text" == .str text && saved.getObjValD "content_sha256" == digest && pointers.size == 1 do
    throw "wrong projection"
  for (who, gone, status) in [("agent-1", [], 200), ("agent-2", [], 404), ("agent-1", ["src-a"], 404)] do
    let request := Json.mkObj [("agent_id",.str "agent-1"),("session_id",.str "sess-9"),("epoch_seq",.num 1),
      ("acl",Json.mkObj [("principal",.str who)]),("retracted_sources",.arr (gone.map Json.str).toArray)]
    let get ← decode "epochs.get" "trial" request.compress.toUTF8
    let .connect openRead := execute ⟨3,false⟩ cfg get | throw "missing connection"
    let offline ← reply (openRead false) 503
    unless offline.getObjValD "outcome" == .str "unavailable" do throw "storage outage"
    let .sql _ _ resume := openRead true | throw "missing read"
    let result ← reply (resume (some ⟨"SELECT 1", #[row]⟩)) status
    let absent ← reply (resume (some ⟨"SELECT 0", #[]⟩)) 404
    let broken ← reply (resume (some ⟨"SELECT 1", #[row.set! 4 (some "bad projection")]⟩))
      (if status == 200 then 503 else 404)
    if status == 200 then
      unless result.getObjValD "outcome" == .str "found" &&
          (result.getObjValD "epoch").getObjValD "content_sha256" == digest &&
          broken.getObjValD "outcome" == .str "corrupt" do throw "digest mismatch"
    else unless result == absent && broken == absent do throw "disclosing denial"
    for receipt in [none, some ⟨"SELECT 2", #[row,row]⟩, some ⟨"SELECT 1", #[row.set! 3 (some "2")]⟩] do
      let unavailable ← reply (resume receipt) 503
      unless unavailable.getObjValD "outcome" == .str "unavailable" do throw "wrong receipt"

def receipts : Except String Unit := do
  let .model .witness configure ← discover "active" "shared" | throw "missing witness"
  let .elapsed start := configure (some "test") | throw "missing budget"
  let .parallel _ _ _ join := start 0 | throw "missing jobs"
  let hit := some r#"{"quote":"lamp","summary":"Recorded light"}"#
  for (status, body, expected) in [("ok", hit, "witnessed"), ("failed", hit, "unavailable"),
      ("late", hit, "deadline"), ("ok", some "{}", "invalid_response"),
      ("ok", some r#"{"mentioned":false}"#, "no_clue")] do
    let .elapsed stop := join #[#[some status, body]] | throw "missing join time"
    let .sql _ _ release := stop 12 | throw "missing trace"
    let bad := expected != "witnessed" && expected != "no_clue"
    let flag := if bad then "t" else "f"
    let confirmed ← reply (release (some ⟨"SELECT 1", #[#[flag,"t"]]⟩)) 200
    unless confirmed.getObjValD "outcome" == .str expected && confirmed.getObjValD "degraded" == .bool bad &&
        confirmed.getObjValD "visible_epoch_count" == .num 1 &&
        (confirmed.getObjValD "citations" == .arr #[]) == (expected != "witnessed") do throw expected
    for (receipt, outcome) in [(none, "trace_unavailable"),
        (some ⟨"SELECT 1", #[#["t","f"]]⟩, "withheld"),
        (some ⟨"SELECT 1", #[#["f"]]⟩, "trace_unavailable"),
        (some ⟨"ROLLBACK", #[#[flag,"t"]]⟩, "trace_unavailable"),
        (some ⟨"SELECT 1", #[#[if bad then "f" else "t","t"]]⟩, "trace_unavailable")] do
      let denied ← reply (release receipt) 200
      unless denied.getObjValD "outcome" == .str outcome && denied.getObjValD "count_source" == .str "unknown" &&
          (denied.getObjVal? "visible_epoch_count").isOk == false && !denied.compress.contains "lamp" &&
          ["answers","citations","escalated","clues"].all (fun k => denied.getObjValD k == .arr #[]) do
        throw "unconfirmed release"

def check : Except String Unit := do
  epoch
  receipts
  for flag in [none, some "", some "0", some "false", some "unknown", some " true "] do
    let r ← reply (← probe flag) 200
    unless r.getObjValD "reason" == .str "feature_disabled" do throw "caller enabled probe"
  for flag in ["1", "TRUE", "yes", "on"] do
    let .connect _ ← probe (some flag) | throw "opt-in refused"
  for (standing, visibility) in [("active","confined"),("retracted","shared"),("disputed","shared")] do
    let invalid ← traceFailure (← discover standing visibility)
    unless invalid.getObjValD "outcome" == .str "withheld" && invalid.getObjValD "count_source" == .str "unknown" do
      throw "snapshot failure reported as a match count"
  let .model .witness configured ← discover "active" "shared" | throw "no witness selection"
  let .elapsed tick := configured (some "fixture") | throw "missing deadline"
  let r ← traceFailure (tick 101)
  unless r.getObjValD "reason" == .str "deadline_exceeded" && r.getObjValD "engine" == .str "A" &&
      r.getObjValD "outcome" == .str "deadline" && r.getObjValD "visible_epoch_count" == .num 1 do
    throw "wrong failure"

def main : IO Unit := do
  match check with
  | .error e => throw (IO.userError e)
  | .ok _ => IO.println "archive receipts: opt-in, visibility faults and witness deadline passed"
