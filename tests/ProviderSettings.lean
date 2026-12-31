import ProspectaSpec.FFI.Engine

open ProspectaSpec.Engine ProspectaSpec.FFI.Engine

-- A blank label and a missing endpoint are deliberately different results.
def receipt (role : Provider) : Program := .model role fun label =>
  .done ⟨200, label.getD "disabled"⟩

def expect (p : Program) (label : String) : IO Unit := do
  let .done r := p | throw (IO.userError "unexpected effect")
  unless r.body == label do throw (IO.userError "provider selection mismatch")

def main (args : List String) : IO Unit := do
  let roles : List Provider := [.rerank, .synth, .judge, .writer, .decision, .probe, .witness]
  if args == ["--inventory"] then
    for role in roles do
      for name in providerNames (receipt role) do IO.println name
    return
  for role in roles do
    let p := receipt role
    expect (← advanceHosted p "untrusted" #[] false 0) "disabled"
    expect (← advanceHosted p "untrusted" #[] true 0) (if role.name == "probe" then "" else role.name)
    -- A stepped host's own model label wins even under a different deployment.
    expect (advance p "embedded" #[] true 0) "embedded"
    expect (advance p "embedded" #[] false 0) "disabled"
    unless role.selectModel (some "bank") "process" == "bank" &&
        role.selectModel none "process" == "process" do throw (IO.userError "wrong precedence")
  unless Provider.rerank.selectModel none "" == "qwen/qwen3-reranker-8b" &&
      Provider.decision.selectModel none "" == "typesafe/jev-1.14" &&
      Provider.writer.selectModel none "" == "" do throw (IO.userError "wrong fallback")
  IO.println "provider settings: role selection, receipt isolation and defaults passed"
