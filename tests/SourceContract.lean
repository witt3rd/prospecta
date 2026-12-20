import ProspectaSpec.FFI.Engine

open ProspectaSpec.Engine ProspectaSpec.Engine.Sources ProspectaSpec.FFI.Engine
open LeanJson.Compat (Json)

def one (row : Row) : Option Result := some ⟨"SELECT 1",#[row]⟩

def rollback (p : Program) (status : Nat) (msg : String) : Except String Unit := do
  let .sql "ROLLBACK" [] finish := p | throw "missing rollback"
  let .done reply := finish (some ⟨"ROLLBACK",#[]⟩) | throw "effect after rollback"
  unless reply.status == status && reply.body == msg do throw msg

-- Real stepped command, matching libpq receipts, no service or live source.
def readChecks : IO Unit := do
  let req := r#"{"kind":"note","record_id":"item'42"}"#.toUTF8
  let p ← beginCommand "source.index" "trial" req 0 false
  let .sources _ := p | throw (IO.userError "missing host settings")
  let cfg := advance p "host_app" #[#["records","8"]] true 0
  let .sql "BEGIN" [] start := cfg | throw (IO.userError "missing begin")
  let .sql lockSql _ lock := start (some ⟨"BEGIN",#[]⟩) | throw (IO.userError "missing lock")
  if let .error e := rollback (lock (some ⟨"",#[]⟩)) 500 "source lock not confirmed" then throw (IO.userError e)
  let .sql lookup _ bound := lock (one #[""]) | throw (IO.userError "missing binding lookup")
  if let .error e := rollback (bound (some ⟨"SELECT 1",#[]⟩)) 500 "invalid source reference" then throw (IO.userError e)
  let .sql sql params read := bound (one #["opaque","existing"]) | throw (IO.userError "missing host read")
  unless lockSql.contains "pg_advisory_xact_lock" && lookup.contains "source_refs" &&
      sql.contains "\"host_app\".\"records\"" && !sql.contains "item'42" && params == [some "note",some "item'42"] do
    throw (IO.userError "unsafe host selector")
  for receipt in [none,some ⟨"SELECT 1",#[]⟩,some ⟨"ROLLBACK",#[]⟩] do
    if let .error e := rollback (read receipt) 500 "source view read failed" then throw (IO.userError e)
  let wrong : Row := #["note","other","r",none,none,none,none,none,none,"gone"]
  if let .error e := rollback (read (one wrong)) 409 "source identity mismatch" then throw (IO.userError e)
  if let .error e := rollback (bound (one #["opaque",none])) 409 "invalid source binding" then throw (IO.userError e)
  let .sql del args _ := read (some ⟨"SELECT 0",#[]⟩) | throw (IO.userError "missing retirement control")
  unless del == deleteSql && args == [some "trial",some "note",some "item'42",some "existing",some "opaque"] do
    throw (IO.userError "wrong retirement target")
  let .done bad := advance p "host_app" #[#["not.an.identifier","8"]] true 0 | throw (IO.userError "bad view accepted")
  unless bad.status == 409 && bad.body.contains "invalid source view" do throw (IO.userError "wrong view error")
  let .done other ← beginCommand "source.remove" "trial"
    r#"{"kind":"note","record_id":"1","bank":"other"}"#.toUTF8 0 false | throw (IO.userError "wrong bank accepted")
  unless other.status == 400 && other.body.contains "fixed by the host" do throw (IO.userError "wrong bank error")

def batches : Except String Unit := do
  let ref : Ref := ⟨"note","a",none⟩
  let indexed := (Sources.reply ref (.indexed "opaque" 2)).body
  let wrong := (Sources.reply {ref with id := "other"} .absent).body
  let okRow : Row := #["ok",indexed]
  let bad : Array Row := #[#["failed",indexed],#["ok",wrong],#["ok",indexed.replace "indexed" "unknown"],
    #["ok",indexed.replace "indexed" "unchanged"],#["ok",indexed,"extra"],#["ok","{}"]]
  for (rows,name) in [(#[okRow],"complete"),(bad,"unavailable"),(bad.push okRow,"partial"),(#[],"empty")] do
    let result := batchReply none (List.replicate rows.size ref.wire) rows
    let obj ← Json.parse result.body
    let .arr failed := obj.getObjValD "unreadable" | throw "missing failures"
    let indexedCount ← (obj.getObjValD "indexed").getNat?
    unless obj.getObjValD "outcome" == .str name && indexedCount + failed.size == rows.size &&
        obj.getObjValD "absent" == .num 0 do throw name
  unless (batchReply none [ref.wire] #[]).status == 503 do throw "accepted incomplete batch"

def main : IO Unit := do
  readChecks
  if let .error e := batches then throw (IO.userError e)
  IO.println "source contract: scoped host reads, retirement controls and worker receipts passed"
