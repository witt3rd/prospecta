module
public import ProspectaSpec.Engine.Configuration
public import ProspectaSpec.Engine.Program

namespace ProspectaSpec.Engine.Provider
open Configuration
@[expose] public section

/-- Deployment names only. Neither endpoints nor credentials belong in the
    program's inspectable effects. See native/engine.c:provider_step at 0622635.
    The writer and reranker have non-uniform historical names. -/
def envStem : Provider → String
  | .rerank => "PROSPECTA_RERANK"
  | .writer => "PROSPECTA_QUERY_WRITER"
  | .decision => "PROSPECTA_DECISION"
  | .synth => "PROSPECTA_SYNTH"
  | .probe => "PROSPECTA_PROBE"
  | .witness => "PROSPECTA_WITNESS"
  | .judge => "PROSPECTA_JUDGE"

def urlName (role : Provider) := role.envStem ++ "_URL"
def keyName (role : Provider) := role.envStem ++ "_API_KEY"

def model (role : Provider) : Setting String :=
  let name := match role with
    | .rerank => "PROSPECTA_RERANKER_MODEL"
    | _ => role.envStem ++ "_MODEL"
  ⟨name, s!"Model for {role.name}", fun raw => raw.getD ""⟩

/-- At 0622635, Rerank.run, Sufficiency.judge and Expansion.gate choose the
    caller/bank label first, then a nonempty deployment label, then their
    role-specific default. Only call this after confirming endpoint presence. -/
def selectModel (role : Provider) (preferred : Cell) (configured : String) : String :=
  preferred.getD (if !configured.isEmpty then configured else match role with
    | .rerank => "qwen/qwen3-reranker-8b"
    | .decision => "typesafe/jev-1.14"
    | _ => "")

theorem preferred_wins (role : Provider) (label configured : String) :
    role.selectModel (some label) configured = label := rfl

theorem configured_wins (role : Provider) (label : String) (h : label.isEmpty = false) :
    role.selectModel none label = label := by simp [selectModel, h]

example : "fixture".isEmpty = false := rfl

def roles : List Provider := [.rerank, .decision, .writer, .synth, .judge, .probe, .witness]

def help (role : Provider) : List (String × String) :=
  [(role.urlName, if role matches .rerank then "Full cross-encoder endpoint" else "Full chat completions endpoint"),
    role.model.help, (role.keyName, s!"Separate credential for {role.name}")]

/-- At 0622635 `provider_step` returned `(url && *url, model ? model : "")`.
    The transport still reports endpoint presence. Absence disables the role;
    an enabled endpoint with no model must preserve `some ""` for downstream
    bank/request overrides, fallback or refusal. Never inherit another model. -/
def hostedModel (role : Provider) (available : Bool) : BaseIO Cell := do
  if !available then return none
  return some (← role.model.read)

theorem no_endpoint (role : Provider) : hostedModel role false = pure none := by rfl

theorem absent_label (role : Provider) : role.model.decode none = "" := rfl

/-- Each closed capability selects its own model setting. This establishes
    separation of names, not provider identity or remote retention behavior. -/
theorem model_separation (a b : Provider) (same : a.model.name = b.model.name) : a = b := by
  cases a <;> cases b <;> first | rfl | contradiction

example : Provider.rerank.model.name = "PROSPECTA_RERANKER_MODEL" := rfl

end
end ProspectaSpec.Engine.Provider
