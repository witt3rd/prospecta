import ProspectaSpec.FFI.Engine

open ProspectaSpec.Engine ProspectaSpec.FFI.Engine
open LeanJson.Compat (Json)

-- The harness sets service ZDR=1 and mode=async. A failed database acquisition
-- exposes the resolved retention label without granting any SQL or provider calls.
def retention (p : Program) (expected : String) : IO Unit := do
  let .connect ready := p | throw (IO.userError "missing database effect")
  let .structured _ body := ready false | throw (IO.userError "missing failure receipt")
  let .ok result := Json.parse body | throw (IO.userError "invalid failure receipt")
  unless result.getObjValD "retention" == .str expected && result.getObjValD "outcome" == .str "unavailable" do
    throw (IO.userError "wrong attestation boundary")

-- Resume the production commit continuation. An absent receipt is not a
-- rollback guarantee, and cannot report a new revision or index action.
def confirmation : Except String Unit := do
  let ctx : Documents.Context := ⟨⟨.put,"trial","guide",.obj []⟩,"unattested",.ok .async⟩
  let .execute plan := ProspectaSpec.DocsStore.Write.decideWrite id 0 (some 0) "" "" "fixture" false ctx.mode
    | throw "missing fixture plan"
  let w : Documents.Write := ⟨ctx,"fixture","{}","{}",3,0,plan,none⟩
  let .utc stamp := Documents.commit w "key" | throw "missing clock"
  let .sql "COMMIT" [] finish := stamp (some "fixture") | throw "missing commit"
  for receipt in [none, some ⟨"ROLLBACK",#[]⟩, some ⟨"COMMIT",#[#["unexpected"]]⟩] do
    let .structured 200 body := finish receipt | throw "unconfirmed success"
    let r ← Json.parse body
    unless r.getObjValD "outcome" == .str "commit_unconfirmed" &&
        ["doc","result","index_action"].all (fun k => !(r.getObjVal? k).isOk) do throw "unconfirmed release"
  let .done reply := finish (some ⟨"COMMIT",#[]⟩) | throw "missing receipt"
  let saved ← Json.parse reply.body
  unless saved.getObjValD "outcome" == .str "created" && saved.getObjValD "index_action" == .str "queued" do
    throw "wrong confirmation"
  for (failures,state) in [(none,"covered"),(some 0,"pending"),(some 3,"pending")] do
    unless (DocIndex.coverage 1 1 failures).fields == (state,failures.getD 0) do throw "job masked by count"
  let .sql _ _ head := Documents.read ctx | throw "missing head query"
  for bad in [none, some ⟨"SELECT 1",#[]⟩, some ⟨"ROLLBACK",#[]⟩] do
    let .structured 200 raw := head bad | throw "bad head receipt accepted"
    let v ← Json.parse raw
    unless v.getObjValD "outcome" == .str "unavailable" do throw "storage fault reported as absence"

def main : IO Unit := do
  if let .error e := confirmation then throw (IO.userError e)
  let request := r#"{"source":"fixture","retention":"attested","zdr_attested":true}"#.toUTF8
  retention (← beginService "docs.get" "trial" request 0 false) "attested"
  for entry in [beginCommand, beginHosted] do
    let p ← entry "docs.get" "trial" request 0 false
    let .settings _ := p | throw (IO.userError "missing host receipt")
    retention (advance p "none" #[] false 0) "unattested"
    retention (advance p "sync" #[] true 0) "attested"
    let tick ← entry "docs.tick" "trial" "{}".toUTF8 0 false
    for mode in ["", "none", "sync", "invalid"] do
      let .done ⟨204, _⟩ := advance tick mode #[] true 0 | throw (IO.userError "unexpected worker effect")
    let .embeddingModel _ := advance tick " ASYNC " #[] false 0 | throw (IO.userError "worker disabled")
  let .embeddingModel _ ← beginService "docs.tick" "trial" "{}".toUTF8 0 false |
    throw (IO.userError "missing service worker")
  for raw in ["", "  "] do
    let .ok .none := (Configuration.callerDocuments raw false true).mode | throw (IO.userError "file sync default")
    let .ok .sync := (Configuration.callerDocuments raw false false).mode | throw (IO.userError "document default")
  IO.println "document receipts: attestation isolation, sync defaults and worker selection passed"
