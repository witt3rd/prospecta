import ProspectaSpec.Engine.Commands

open ProspectaSpec.Engine
open LeanJson.Compat (Json)

def one (row : Row) : Option Result := some ⟨"SELECT 1",#[row]⟩

def denied (p : Program) (code : Nat) (reason : String) : Except String Unit := do
  let .structured status body := p | throw "missing refusal"
  let v ← Json.parse body
  unless status == code && v.getObjValD "outcome" == .str reason &&
      !(v.getObjVal? "document_id").isOk do throw reason

def rolledBack (p : Program) (code : Nat) (reason : String) : Except String Unit := do
  let .sql "ROLLBACK" [] finish := p | throw "missing rollback"
  denied (finish (some ⟨"ROLLBACK",#[]⟩)) code reason

def confirmed (p : Program) (why : String) : Except String Unit := do
  let .sql sql _ inspect := p | throw "missing state readback"
  unless sql == Notes.stateSql do throw "unexpected effect before commit"
  rolledBack (inspect none) 500 "unavailable"
  rolledBack (inspect (one #["other","state"])) 500 "unavailable"
  let .sql "COMMIT" [] finish := inspect (one #["id","state"]) | throw "no commit"
  for receipt in [none,some ⟨"ROLLBACK",#[]⟩,some ⟨"COMMIT",#[#["unexpected"]]⟩] do
    denied (finish receipt) 500 "commit_unconfirmed"
  let .done reply := finish (some ⟨"COMMIT",#[]⟩) | throw "no success"
  let v ← Json.parse reply.body
  unless reply.status == 200 && v.getObjValD "document_id" == .str "id" &&
      v.getObjValD "source_state" == .str (Notes.stateToken "state") &&
      v.getObjValD "outcome" == .str why do throw why

def receipts : Except String Unit := do
  let .retain note ← decode "notes.retain" "trial"
    r#"{"source":"guide","content":"Blue lamp","explain":true}"#.toUTF8 | throw "missing note"
  let w : Notes.Withdrawal := ⟨"trial","guide","id",.ordinary (some (Notes.stateToken "old"))⟩
  let .sql "BEGIN" _ start := Notes.withdraw w | throw "missing withdrawal transaction"
  let .sql _ _ read := start (some ⟨"BEGIN",#[]⟩) | throw "missing withdrawal lock"
  rolledBack (read (one #["id","old","active","f"])) 403 "denied"
  rolledBack (read (one #["id","new","retracted","t"])) 409 "state_conflict"
  let .sql _ _ mark := read (one #["id","old","active","t"]) | throw "missing update"
  rolledBack (mark (some ⟨"UPDATE 0",#[]⟩)) 500 "unavailable"
  rolledBack (mark (some ⟨"UPDATE 1",#[#["id","active"]]⟩)) 500 "unavailable"
  let .sql "COMMIT" [] done := mark (some ⟨"UPDATE 1",#[#["id","retracted"]]⟩) | throw "no commit"
  denied (done none) 500 "commit_unconfirmed"
  let .sql "COMMIT" [] replay := read (one #["id","old","retracted","t"]) | throw "replay mutated"
  let .done reply := replay (some ⟨"COMMIT",#[]⟩) | throw "no withdrawal receipt"
  unless (← Json.parse reply.body).getObjValD "outcome" == .str "withdrawn" do throw "wrong receipt"
  let guarded := {note with expected := some (Notes.stateToken "old")}
  for d in [ProspectaSpec.Retain.Decision.create, .refresh "id", .replace] do
    let .sql sql _ check := Notes.applyDecision guarded 3 "2026-01-01" d | throw "missing guard"
    unless sql == Notes.stateSql do throw "mutation before guard"
    rolledBack (check none) 500 "unavailable"
    rolledBack (check (one #["id","new"])) 409 "state_conflict"
    rolledBack (check (some ⟨"SELECT 0",#[]⟩)) 409 "state_conflict"
  let .sql _ _ lock := Notes.locked note 3 "2026-01-01" | throw "missing lock"
  for bad in [none,some ⟨"SELECT 0",#[]⟩,one #["wrong"]] do
    rolledBack (lock bad) 500 "unavailable"
  let .sql _ _ inspect := lock (one #[""]) | throw "missing lookup"
  let existing : Row := #["id",note.digest,"guide","[]","{}","t"]
  for flag in [none,some "f",some "invalid"] do
    rolledBack (inspect (one (existing.set! 5 flag))) 409 "state_conflict"
  rolledBack (inspect (some ⟨"SELECT 2",#[existing,existing]⟩)) 409 "state_conflict"
  confirmed (inspect (one existing)) "unchanged"
  rolledBack (inspect (one (existing.set! 2 "other"))) 409 "source_conflict"
  rolledBack (inspect (one (existing.set! 4 none))) 500 "corrupt"
  rolledBack (inspect (some ⟨"SELECT 1",#[]⟩)) 500 "unavailable"
  let .sql _ _ insert := inspect (some ⟨"SELECT 0",#[]⟩) | throw "missing insert"
  rolledBack (insert (one #[""])) 500 "unavailable"
  -- An ordinary vacant source, like a vacant promotion target, needs no DELETE.
  let .embed ["Blue lamp"] 3 vectors := insert (one #["id"]) | throw "wrong indexing plan"
  rolledBack (vectors none) 503 "embedding_failed"
  rolledBack (vectors (some [])) 503 "embedding_failed"
  let .sql _ _ chunk := vectors (some ["[1,0,0]"]) | throw "missing chunk"
  rolledBack (chunk (some ⟨"INSERT 0 0",#[]⟩)) 500 "unavailable"
  confirmed (chunk (some ⟨"INSERT 0 1",#[]⟩)) "created"
  let .sql _ _ update := inspect (one (existing.set! 3 (some r#"["old"]"#))) | throw "missing refresh"
  rolledBack (update (some ⟨"UPDATE 0",#[]⟩)) 500 "unavailable"
  let .sql _ _ clear := update (some ⟨"UPDATE 1",#[]⟩) | throw "missing clear"
  rolledBack (clear (some ⟨"UPDATE 1",#[]⟩)) 500 "unavailable"

def main : IO Unit := do
  if let .error e := receipts then throw (IO.userError e)
  IO.println "retain contract: locks, replay, conflicts, corruption, vector and commit receipts passed"
