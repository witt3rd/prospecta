import ProspectaSpec.Engine.Commands

open ProspectaSpec.Engine
open LeanJson.Compat (Json)

def id1 := "00000000-0000-4000-8000-000000000001"
def id2 := "00000000-0000-4000-8000-000000000002"
def selected (rows : Array Row) : Option Result := some ⟨"SELECT " ++ toString rows.size,rows⟩

def check (p : Program) (code : Nat) (expected : String) : Except String Unit := do
  let (status,body) ← match p with
    | .done reply => pure (reply.status,reply.body)
    | .structured status body => pure (status,body)
    | _ => throw "unexpected effect"
  let v ← Json.parse body
  unless code == status && v.getObjValD "outcome" == .str expected &&
      (v.getObjVal? "accounting").isOk == (code == 200) do throw expected

def writes : Except String Unit := do
  let .sql _ _ bank := Ledger.run (.record "trial" id1 .harmful "{}" none) | throw "missing bank check"
  check (bank (selected #[])) 404 "unknown_bank"
  let .sql "BEGIN" _ start := bank (selected #[#["task_domain","{}"]]) | throw "missing transaction"
  let .sql _ _ write := start (some ⟨"BEGIN",#[]⟩) | throw "missing event"
  let good : Row := #["trial",id1,"1","0","0","1","harmful","stamp","4","stamp"]
  for row in [good.set! 0 "other",good.set! 1 id2,good.set! 5 "0",good.set! 6 "verified",
      good.set! 7 "wrong",good.set! 8 "0",good.set! 9 none] do
    let .sql "ROLLBACK" _ abort := write (selected #[row]) | throw "unconfirmed write accepted"
    check (abort none) 500 "inconsistent"
  let .sql "COMMIT" _ finish := write (selected #[good]) | throw "no commit"
  for receipt in [none,some ⟨"ROLLBACK",#[]⟩,some ⟨"COMMIT",#[good]⟩] do
    check (finish receipt) 500 "commit_unconfirmed"
  check (finish (some ⟨"COMMIT",#[]⟩)) 200 "recorded"
  let .sql _ _ checkBank := Ledger.run (.record "trial" id1 .harmful "{}" (some id2)) | throw "missing scope"
  let .sql "BEGIN" _ beginTxn := checkBank (selected #[#["task_domain","{}"]]) | throw "missing begin"
  let .sql _ _ insert := beginTxn (some ⟨"BEGIN",#[]⟩) | throw "missing insert"
  let .sql _ _ replay := insert (selected #[Array.replicate 10 none]) | throw "missing replay lookup"
  let prior := (good.set! 7 "later") ++ #[some "harmful", some "true"]
  for bad in [prior.set! 1 id2, prior.set! 10 "used", prior.set! 11 "false"] do
    let .sql "ROLLBACK" _ fail := replay (selected #[bad]) | throw "conflict accepted"
    check (fail none) 409 "event_conflict"
  let .sql "COMMIT" _ release := replay (selected #[prior]) | throw "missing replay commit"
  check (release none) 500 "commit_unconfirmed"
  check (release (some ⟨"COMMIT",#[]⟩)) 200 "replayed"

def summaries : Except String Unit := do
  let .sql _ _ bank := Ledger.run (.summary "trial" 2) | throw "missing summary scope"
  let .sql _ _ read := bank (selected #[#["task_domain","{}"]]) | throw "no summary"
  let zero : Row := #[("0" : String),"0","0","0","0","0","0","0","0"]
  let totals : Row := #["2","3","4","0","1","1","0","1","0"]
  let empty : Row := Array.replicate 9 none
  let a : Row := #["trial",id1,"guide","2","1","0","1","harmful","stamp"]
  let b : Row := #["trial",id2,none,"1","3","0","0","unverified",none]
  check (read (selected #[zero ++ empty])) 200 "empty"
  check (read (selected #[#[some "1","1","0","0","0","0","1","0","0"] ++ empty])) 200 "tracked"
  check (read (selected #[totals ++ a,totals ++ b])) 200 "tracked"
  check (read none) 500 "unavailable"
  for rows in [#[],#[zero ++ empty.set! 1 id1],#[zero.set! 1 "2" ++ empty],
      #[totals.set! 0 "9" ++ a],#[totals ++ a,totals ++ a],#[totals ++ a,zero ++ b],
      #[totals ++ a,totals ++ b.set! 0 "other"],#[totals ++ a,totals ++ b.set! 4 "4"],
      #[totals ++ b.set! 7 "verified"],#[totals ++ a,totals ++ empty]] do
    check (read (selected rows)) 500 "inconsistent"

def main : IO Unit := do
  if let .error e := writes *> summaries then throw (IO.userError e)
  IO.println "ledger: scoped candidates, totals, event identity, signal effects and commit receipts passed"
