import ProspectaSpec.Engine.Commands

open ProspectaSpec.Engine
open LeanJson.Compat (Json)

def bankRow (bank : String) (model : Cell) (profile := "task_domain") : Row :=
  #[bank,"3",model,none,none,"created","updated",profile,"{}"]

def one (row : Row) : Option Result := some ⟨"SELECT 1",#[row]⟩

def check (p : Program) (code : Nat) (expected : String) : Except String Unit := do
  let (status,body) ← match p with
    | .done reply => pure (reply.status,reply.body)
    | .structured status body => pure (status,body)
    | _ => throw "unexpected effect"
  let obj ← Json.parse body
  unless status == code && obj.getObjValD "outcome" == .str expected do throw expected
  if code != 200 && (obj.getObjVal? "bank").isOk then throw "unverified bank"

def runChecks : Except String Unit := do
  let request : Banks.Create := {bank := "trial", dim := some 3, model := some "fixture"}
  let .sql _ _ checked := Banks.run ⟨3,false⟩ (.create request) | throw "missing check"
  let empty := some (Result.mk "SELECT 0" #[])
  let .sql _ _ inserted := checked empty | throw "missing insert"
  check (inserted (one #["wrong","3"])) 500 "inconsistent"
  check (inserted (some ⟨"SELECT 0",#[#["trial","3"]]⟩)) 500 "unavailable"
  let .sql _ _ index := inserted (one #["trial","3"]) | throw "missing index"
  check (index none) 500 "indexes_unconfirmed"
  -- Both an already present bank and a concurrent winner must pass the
  -- same readback. Neither path may run DDL or replace the stored model.
  for p in [checked (one #["3"]),inserted empty] do
    let .sql _ _ read := p | throw "missing readback"
    check (read (one (bankRow "trial" "fixture"))) 200 "existing"
    check (read (one (bankRow "wrong" "fixture"))) 500 "inconsistent"
    for label in [none,some "different"] do
      check (read (one (bankRow "trial" label))) 409 "model_mismatch"
    check (read (one ((bankRow "trial" "fixture").set! 1 "4"))) 409 "dimension_mismatch"
  let .sql "BEGIN" _ beginChange := Banks.change ⟨"trial",some .staging,none⟩ | throw "missing begin"
  let .sql _ _ lock := beginChange (some ⟨"BEGIN",#[]⟩) | throw "missing lock"
  let .sql _ _ update := lock (one #["task_domain","{} "]) | throw "missing update"
  let .sql _ _ read := update (some ⟨"UPDATE 1",#[]⟩) | throw "missing verification"
  for row in [bankRow "other" none "staging",bankRow "trial" none,
      (bankRow "trial" none "staging").set! 8 (some r#"{"window":3}"#)] do
    let .sql "ROLLBACK" _ rollback := read (one row) | throw "mismatch did not roll back"
    check (rollback none) 500 "inconsistent"
  let .sql "COMMIT" _ commit := read (one (bankRow "trial" none "staging")) | throw "missing commit"
  for receipt in [none,some ⟨"ROLLBACK",#[]⟩,some ⟨"COMMIT",#[#["unexpected"]]⟩] do
    check (commit receipt) 500 "commit_unconfirmed"
  check (commit (some ⟨"COMMIT",#[]⟩)) 200 "updated"

def main : IO Unit := do
  if let .error reason := runChecks then throw (IO.userError reason)
  IO.println "bank contract: concurrent identity, index refusal, profile readback and commit passed"
