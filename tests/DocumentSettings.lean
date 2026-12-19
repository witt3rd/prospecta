import ProspectaSpec.FFI.Engine

open ProspectaSpec.Engine ProspectaSpec.FFI.Engine
open LeanJson.Compat (Json)

-- The harness sets service ZDR=1 and mode=async. A failed database acquisition
-- exposes the resolved retention label without granting any SQL or provider calls.
def retention (p : Program) (expected : String) : IO Unit := do
  let .connect ready := p | throw (IO.userError "missing database effect")
  let .structured _ body := ready false | throw (IO.userError "missing failure receipt")
  let .ok result := Json.parse body | throw (IO.userError "invalid failure receipt")
  unless result.getObjValD "retention" == .str expected do
    throw (IO.userError "wrong attestation boundary")

def main : IO Unit := do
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
