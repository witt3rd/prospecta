module
public import ProspectaSpec.Engine.Expansion

namespace ProspectaSpec.Engine.Expansion
open LeanJson VbmLlm
@[expose] public section

inductive Skip where
  | emptyPrompt | gate | noTerms

def Skip.code : Skip → String
  | .emptyPrompt => "empty_prompt"
  | .gate => "gate"
  | .noTerms => "no_terms"

inductive Issue where
  | semantic | rerank (why : Rerank.Fallback) | disabled
  | gateUnavailable | gateFailed | gateLate | writerFallback
  | clock | bank | width | config | channels | channelConfig | hybrid
  | parallel | searchFailed (index : Nat) | vectors

def Issue.code : Issue → String
  | .semantic => Answer.Failure.semantic.code
  | .rerank why => why.code
  | .disabled => "rerank_disabled"
  | .gateUnavailable => "gate_unavailable"
  | .gateFailed => "gate_failed"
  | .gateLate => "gate_late"
  | .writerFallback => "writer_fallback"
  | .clock => "clock_unavailable"
  | .bank => "bank_unavailable"
  | .width => "invalid_embedding_width"
  | .config => "invalid_recall_config"
  | .channels => "channel_config_unavailable"
  | .channelConfig => "invalid_channel_config"
  | .hybrid => "hybrid_channel_disabled"
  | .parallel => "parallel_search_unavailable"
  | .searchFailed i => s!"search_{i}_failed"
  | .vectors => "meaning_vectors_unavailable"

-- A child can report retrieval fallbacks, not invent gate or sibling outcomes.
def childIssues : List Issue := [.semantic, .disabled, .rerank .invalidConfig,
  .rerank .unavailable, .rerank .failed]

def childIssue (v : Value) : Option Issue := do
  let name ← str? v
  childIssues.find? (·.code == name)

inductive Outcome where
  | skipped | empty | evidence | incomplete | partialEvidence | unavailable | deadline | withheld
  deriving DecidableEq

def Outcome.code : Outcome → String
  | .skipped => "skipped"
  | .empty => "empty"
  | .evidence => "evidence"
  | .incomplete => "incomplete"
  | .partialEvidence => "partial"
  | .unavailable => "unavailable"
  | .deadline => "deadline"
  | .withheld => "withheld"

/-- docs/recall-stages.md, Mode 1: “Provider errors are not proof of no matches.”
    Only a completed, unskipped search without fallbacks or late slots can
    report a clean miss. This describes the observed run, not truth or recall quality. -/
def classify (skipped completed evidence degraded late : Bool) : Outcome :=
  if skipped then .skipped
  else if !completed then (if late then .deadline else .unavailable)
  else if degraded || late then (if evidence then .partialEvidence else .incomplete)
  else if evidence then .evidence else .empty

theorem clean_miss_iff (s c e d l : Bool) : classify s c e d l = .empty ↔
    s = false ∧ c = true ∧ e = false ∧ d = false ∧ l = false := by
  cases s <;> cases c <;> cases e <;> cases d <;> cases l <;> decide

example : classify false true false false false = .empty := rfl
example : classify false true true false true = .partialEvidence := rfl

inductive Refusal where
  | denied | bank | evidence

def Refusal.detail : Refusal → Nat × String
  | .denied => (403, "recall not allowed")
  | .bank => (503, "bank policy changed")
  | .evidence => (503, "evidence changed during retrieval")

/-- Never retain query text, candidate bodies or citations in a refusal. Keep
    the old HTTP error field and code. A failed recheck is not proof of a change. -/
def withheld (why : Refusal) : Program :=
  let (code, message) := why.detail
  .structured code (jsonText (.obj [("error", .str message), ("outcome", .str Outcome.withheld.code),
    ("degraded", .bool true), ("items", .arr []), ("block", .str "")]))

def rollbackWithheld (why : Refusal) : Program :=
  .sql "ROLLBACK" [] fun _ => withheld why

end
end ProspectaSpec.Engine.Expansion
