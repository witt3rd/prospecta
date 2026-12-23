import ProspectaSpec.Engine.Commands

open ProspectaSpec.Engine
open LeanJson.Compat (Json)

def load (dry : Bool) : Except String (Option Result → Program) := do
  let request := LeanJson.Value.obj [("dry_run",.bool dry),("limit",.num (VbmLlm.OpenAI.natNumber 1))]
  let .utc time := Dreaming.run "trial" request [("trial",.retire)] | throw "missing clock"
  let .sql beginSql [] start := time (some "2026-04-01") | throw "missing begin"
  unless beginSql == (if dry then "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY" else "BEGIN") do
    throw "wrong transaction"
  let .sql _ _ bank := start (some ⟨"BEGIN",#[]⟩) | throw "missing profile"
  let .sql _ params notes := bank (some ⟨"SELECT 1",#[#["task_domain","{}"]]⟩) | throw "missing snapshot"
  unless params == [some "trial",some "2"] do throw "missing lookahead"
  return notes

def checkClose (p : Program) (dry : Bool) (expected : String) : Except String Unit := do
  let .sql cmd [] finish := p | throw "expected close"
  unless cmd == (if dry then "ROLLBACK" else "COMMIT") do throw "wrong close"
  let .done reply := finish (some ⟨cmd,#[]⟩) | throw "valid close refused"
  let obj ← Json.parse reply.body
  unless reply.status == 200 && obj.getObjValD "outcome" == .str expected do throw expected
  for bad in [none, some ⟨if dry then "COMMIT" else "ROLLBACK",#[]⟩, some ⟨cmd,#[#["unexpected"]]⟩] do
    let .structured 500 body := finish bad | throw "unconfirmed close accepted"
    let err ← Json.parse body
    let why := if dry then "rollback_unconfirmed" else "commit_unconfirmed"
    unless err.getObjValD "outcome" == .str why && !body.contains "fixture" &&
        ["summary","proposals","transaction"].all (fun k => !(err.getObjVal? k).isOk) do
      throw "unconfirmed report escaped"

def runChecks : Except String Unit := do
  let preview ← load true
  let note : Row := #["id","fixture","synthetic note","{}","[]",none,none,"0","0","0","0","unverified",none,"2026-04-01"]
  let harmful := note.set! 10 "1"
  checkClose (preview (some ⟨"SELECT 0",#[]⟩)) true "empty"
  checkClose (preview (some ⟨"SELECT 1",#[note]⟩)) true "no_proposals"
  checkClose (preview (some ⟨"SELECT 1",#[harmful]⟩)) true "preview"
  -- A sentinel with no decodable fields cannot enter planning.
  checkClose (preview (some ⟨"SELECT 2",#[note,#[]]⟩)) true "incomplete"
  for bad in [none,some ⟨"SELECT 1",#[]⟩,some ⟨"SELECT 0",#[note]⟩,some ⟨"SELECT 3",#[note,note,note]⟩] do
    let .sql "ROLLBACK" [] finish := preview bad | throw "bad snapshot did not abort"
    let .done reply := finish (some ⟨"ROLLBACK",#[]⟩) | throw "missing failure"
    unless reply.status == 500 do throw "bad snapshot published"
  let apply ← load false
  checkClose (apply (some ⟨"SELECT 1",#[note]⟩)) false "no_proposals"
  let .sql sql _ feedback := apply (some ⟨"SELECT 1",#[harmful]⟩) | throw "missing retirement control"
  unless sql.contains "INSERT INTO recall_feedback" do throw "unexpected write"
  let projection : Row := #["trial","id","0","0","0","1","superseded","stamp","1","stamp"]
  checkClose (feedback (some ⟨"SELECT 1",#[projection]⟩)) false "applied"

-- Exercise the compiled planner's row and policy boundary without a Python
-- database simulator. A qualifying proposal is not a grant to execute it.
def policyChecks : Except String Unit := do
  let some today := ProspectaSpec.Dream.Input.day "2026-04-15" | throw "invalid fixture date"
  let req : ProspectaSpec.Dream.Run.Request := {
    bank := "trial", profile := .taskDomain, stored := {window := some 5, retentionDays := some 5},
    target := none, dry := true, promoteMin := 1, asOf := today, superseded := false,
    harmful := true, cosine := ProspectaSpec.DreamCluster.defaultCosineThreshold,
    jaccard := ProspectaSpec.DreamCluster.defaultJaccardThreshold }
  let row := fun (id : String) (date : Cell) =>
    (#[id,id,id,"{}","[]",none,none,"0","0","0","0","unverified",date,none] : Row)
  let edge := (row "edge" none).set! 13 "2026-04-10"
  let rows := #[row "today" "2026-04-15", edge, row "old" "2026-04-09",
    row "future" "2026-04-16", row "undated" none]
  let windowed ← Dreaming.snapshot req 5 rows
  unless windowed.scan.eligible == 2 && windowed.items.map (·.note.documentId) == ["edge"] &&
      windowed.items.all (·.decision.retireReason? == some .retentionExpired) do throw "date boundary"
  let all ← Dreaming.snapshot {req with stored := {}} 5 rows
  unless all.scan.eligible == 5 && all.items.isEmpty do throw "unexpected date policy"
  let diary ← Dreaming.snapshot {req with profile := .livedExperience} 5 rows
  unless diary.items.isEmpty do throw "diary age retirement"
  let active := row "active" "2026-04-15"
  let old := ((row "prior" "2026-04-15").set! 11 "superseded").set! 2 "active"
  let harm := fun id => ((row id "2026-04-15").set! 10 "1").set! 2 "duplicate"
  for (sup, harmful, expected, clusters) in [(false,true,3,1),(true,true,4,2),(false,false,1,0)] do
    let s ← Dreaming.snapshot {req with superseded := sup, harmful := harmful} 4 #[active,old,harm "a",harm "b"]
    let summary := s.report.getObjValD "summary"
    unless s.scan.eligible == expected && summary.getObjValD "clusters_found" == .num clusters &&
        summary.getObjValD "superseded_excluded" == .num (if sup then 0 else 1) &&
        summary.getObjValD "harmful_excluded" == .num (if harmful then 0 else 2) do throw "guardrail counts"
  -- The public FFI accepts a proposal value, but its claimed authority cannot
  -- override the bank policy. Independent expected outcomes, not adapter parity.
  for (profile, allowed, dry, count) in [("lived_experience",true,false,0),
      ("task_domain",false,false,0),("task_domain",true,true,0),("task_domain",true,false,1)] do
    let forged ← Json.parse r#"{"kind":"retire","bank_id":"trial","dry_run":false,"applied":false,"auto_apply_allowed":true,"retire_reason":"harmful_feedback"}"#
    let input := Json.mkObj [("profile",.str profile),("dry_run",.bool dry),
      ("stored",Json.mkObj [("auto_retire",.bool allowed)]),("proposals",.arr #[forged])]
    let result ← Json.parse (ProspectaSpec.FFI.Dream.leanDreamApplyProposalsJson input.compress)
    unless result.getObjValD "applied_count" == .num count do throw "forged retirement"

def main : IO Unit := do
  if let .error e := runChecks *> policyChecks then throw (IO.userError e)
  IO.println "dream receipts: scan boundary, read-only preview, commit and rollback controls passed"
