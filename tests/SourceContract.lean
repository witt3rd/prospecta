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

-- Independent expected membership, not a comparison between two calls to
-- tallyCoverage. sha256sum of the UTF-8 bytes of [["r1", "v1"]] (no LF).
def coverageChecks : Except String Unit := do
  let digest := "e99f10e00f89ef72d014d031a3db8817b50fec4c95f7ef9458aea5d6d05b29dc"
  let host := fun (id rev : String) (title gone indexed : Cell) =>
    (#["note",id,rev,title,none,none,"proj-a",none,none,gone,indexed,"f",indexed.map (fun _ => "t")] : Row)
  let derived := fun (id rev : String) =>
    (#["note",id,none,none,none,none,"proj-a",none,none,none,rev,"t","t"] : Row)
  let rows := #[host "r1" "v1" "Doc1" none "v1",host "r2" "v1" none none none,
    host "r3" "v2" none none "v1",host "r4" "v1" none "gone" "v1",
    host "r5" "v1" none "gone" none,derived "r-orphan" "v1",
    derived r#"doc:["proj-a", "Doc1"]"# digest]
  let .sql _ _ finish := Sources.coverage "fixture" "trial" "note" "proj-a" | throw "missing coverage"
  let .done result := finish (some ⟨"SELECT 7",rows⟩) | throw "unexpected effect"
  let expected ← Json.parse r#"{"outcome":"reported","coverage":[{"kind":"note","project":"proj-a",
    "live":4,"indexed":2,"missing":[{"record_id":"r2","revision":"v1"}],
    "stale":[{"record_id":"r3","revision":"v2","indexed_revision":"v1"}],
    "orphaned":[{"record_id":"r4","indexed_revision":"v1"},{"record_id":"r-orphan","indexed_revision":"v1"}]}]}"#
  unless result.status == 200 && (← Json.parse result.body) == expected do throw "wrong membership"
  for bad in [none,some ⟨"SELECT 0",rows⟩,one (rows[0]!.set! 12 "f"),one (rows[0]!.set! 6 "other"),
      some ⟨"SELECT 2",#[rows[0]!,rows[0]!]⟩] do
    let .done refused := finish bad | throw "unexpected coverage effect"
    unless refused.status ≥ 400 do throw "invalid coverage accepted"

def main : IO Unit := do
  readChecks
  if let .error e := coverageChecks then throw (IO.userError e)
  if let .error e := batches then throw (IO.userError e)
  IO.println "source contract: scoped host reads, retirement controls and worker receipts passed"
