module
public import ProspectaSpec.Engine.Configuration

namespace ProspectaSpec.Engine.EmbeddingSettings
open Configuration
@[expose] public section

-- Names and descriptions are safe for help. Neither Inputs nor Connection
-- derives Repr or a wire encoder. Values stay in the process that opens curl.
def base : Setting String :=
  ⟨"PROSPECTA_EMBED_BASE_URL", "Optional OpenAI-compatible embeddings base URL", (·.getD "")⟩
def model : Setting String :=
  ⟨"PROSPECTA_EMBED_MODEL", "Embedding model name (when embedder configured)", (·.getD "")⟩
def routerKey : Setting String :=
  ⟨"OPENROUTER_API_KEY", "Optional Bearer key for embeddings client", (·.getD "")⟩
def openAIKey : Setting String :=
  ⟨"OPENAI_API_KEY", "Optional OpenAI embedding credential", (·.getD "")⟩

def routerBase := "https://openrouter.ai/api/v1"
def openAIBase := "https://api.openai.com/v1"

structure Inputs where
  url : String
  label : String
  router : String
  openAI : String

structure Connection where
  url : String
  label : String
  key : String

/-- `native/embed_client.c:prospecta_embed_from_env` at f8855b8. Preserve
    nonempty strings exactly; the explicit URL wins even when keyless. A custom
    endpoint still receives the first configured key. The operator must approve
    that destination. Do not infer a different embedding space from the URL. -/
def resolve (i : Inputs) : Option Connection :=
  let key := if i.router.isEmpty then i.openAI else i.router
  let url := if !i.url.isEmpty then i.url else if !i.router.isEmpty then routerBase else openAIBase
  if i.label.isEmpty || (i.url.isEmpty && key.isEmpty) then none else some ⟨url, i.label, key⟩

def read : BaseIO (Option Connection) := do
  return resolve ⟨← base.read, ← model.read, ← routerKey.read, ← openAIKey.read⟩

/-- docs/embedding-migration.md: “The label defaults to the model identifier.”
    The connection constructor is given the exact configured label. OpenRouter
    prefix handling is a later wire-only operation, not a stored identity change. -/
theorem identity_preserved (i : Inputs) (c : Connection) (h : resolve i = some c) :
    c.label = i.label := by
  simp [resolve] at h
  exact congrArg Connection.label h.2.symm

theorem explicit_destination (url label router openAI : String)
    (u : url.isEmpty = false) (m : label.isEmpty = false) :
    resolve ⟨url,label,router,openAI⟩ = some ⟨url,label,if router.isEmpty then openAI else router⟩ := by
  simp [resolve, u, m]

theorem no_route (label : String) : resolve ⟨"",label,"",""⟩ = none := by
  simp [resolve]

example : resolve ⟨"local","fixture","",""⟩ = some ⟨"local","fixture",""⟩ := rfl

end
end ProspectaSpec.Engine.EmbeddingSettings
