import ProspectaSpec.FFI.Embeddings

open ProspectaSpec.Engine.EmbeddingSettings
open ProspectaSpec.FFI.Embeddings

-- Independent compatibility matrix for f8855b8: explicit endpoint first;
-- router before OpenAI for credentials. No network and no real credentials.
def check (i : Inputs) (expected : Option (String × String)) : IO Unit := do
  match resolve i, expected with
  | none, none => pure ()
  | some c, some (url, key) =>
    unless c.url == url && c.label == i.label && c.key == key do
      throw (IO.userError "wrong endpoint, model or credential")
  | _, _ => throw (IO.userError "unexpected embedding availability")

def main : IO Unit := do
  for url in ["", "https://fixture.invalid/v1"] do
    for key in ["", "openai-fixture"] do
      for router in ["", "router-fixture"] do
        check ⟨url,"",router,key⟩ none
        let expected := if !url.isEmpty then some (url, if router.isEmpty then key else router)
          else if !router.isEmpty then some ("https://openrouter.ai/api/v1",router)
          else if !key.isEmpty then some ("https://api.openai.com/v1",key) else none
        check ⟨url,"openrouter/openai/fixture",router,key⟩ expected
  let some args ← config () | throw (IO.userError "missing host settings")
  unless args == #["https://fixture.invalid/v1", "router-fixture", "openrouter/openai/fixture"] do
    throw (IO.userError "wrong constructor arguments")
  let routed := encode "https://openrouter.ai/api/v1/embeddings" args[2]! #["sample"] 3
  let direct := encode "https://fixture.invalid/v1/embeddings" args[2]! #["sample"] 3
  unless routed.contains "\"model\":\"openai/fixture\"" && direct.contains "\"model\":\"openrouter/openai/fixture\"" &&
      routed.contains "\"dimensions\":3" && direct.contains "\"dimensions\":3" do
    throw (IO.userError "wire model or width changed")
  IO.println "embedding settings: enablement, routing, key precedence and model identity passed"
