import ProspectaSpec.Engine.Commands

open ProspectaSpec.Engine
open LeanJson.Compat (Json)

def one (row : Row) : Option Result := some ⟨"SELECT 1",#[row]⟩
def closed := some (Result.mk "ROLLBACK" #[])

def check (p : Program) (code : Nat) (outcome : String) : Except String Unit := do
  let (status,body) ← match p with
    | .structured n text => pure (n,text)
    | .done r => pure (r.status,r.body)
    | _ => throw "unexpected effect"
  let result ← Json.parse body
  unless status == code && result.getObjValD "outcome" == .str outcome do throw outcome
  if code != 200 && ((result.getObjVal? "results").isOk || body.contains "lantern") then throw "evidence leaked"

def closeRead (p : Program) (code : Nat) (outcome : String) : Except String Unit := do
  let .sql "ROLLBACK" [] finish := p | throw "missing close"
  check (finish closed) code outcome
  for bad in [none,some ⟨"COMMIT",#[]⟩,one #["1"]] do
    check (finish bad) 503 "unavailable"

def receipts : Except String Unit := do
  let r ← Search.decode (.obj [("questions",.arr [.str "lamp"])]) "trial"
  let .sql "BEGIN" [] start := Search.run r | throw "missing begin"
  check (start (some ⟨"ROLLBACK",#[]⟩)) 503 "unavailable"
  let .sql _ _ bank := start (some ⟨"BEGIN",#[]⟩) | throw "missing bank"
  closeRead (bank (some ⟨"SELECT 0",#[]⟩)) 404 "unknown_bank"
  closeRead (bank (some ⟨"SELECT 1",#[]⟩)) 503 "unavailable"
  closeRead (bank (one #["trial","3","staging","{}","{}"])) 403 "withheld"
  let .sql _ _ classify := bank (one #["trial","3","task_domain","{}","{}"]) | throw "no classification"
  closeRead (classify (one #["t","t"])) 200 "skipped"
  closeRead (classify (one #["t","bad"])) 503 "unavailable"
  let .embed ["lamp"] 3 embed := classify (one #["f","f"]) | throw "no embedding"
  let .sql _ _ lexical := embed none | throw "no lexical fallback"
  closeRead (lexical (some ⟨"SELECT 0",#[]⟩)) 200 "incomplete"
  closeRead (lexical (some ⟨"SELECT 1",#[]⟩)) 503 "unavailable"
  closeRead (lexical (one #["malformed"])) 503 "unavailable"
  let row : Row := #["item","doc","fixture",none,"Copper lantern","{}","2025-01-02",none,none,"1","0.7",none,none,"3","17"]
  closeRead (lexical (one row)) 200 "partial"
  let .sql _ _ verify := Search.recheck r #[row] (fun _ => Search.finish ⟨200,"lantern"⟩) | throw "no recheck"
  for bad in [none,one #["0"],some ⟨"SELECT 0",#[#["1"]]⟩] do
    closeRead (verify bad) 503 "withheld"
  let .sql "ROLLBACK" [] release := verify (one #["1"]) | throw "missing control"
  let .done reply := release closed | throw "valid receipt rejected"
  unless reply.body == "lantern" do throw "lost evidence"

def main : IO Unit := do
  if let .error e := receipts then throw (IO.userError e)
  IO.println "explicit retrieval: skip, missing bank, failed receipts, fallback and release checks passed"
