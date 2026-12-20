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

def main : IO Unit := do
  if let .error e := runChecks then throw (IO.userError e)
  IO.println "dream receipts: scan boundary, read-only preview, commit and rollback controls passed"
