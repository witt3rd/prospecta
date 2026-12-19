module
public import ProspectaSpec.Engine.Archive

namespace ProspectaSpec.Engine.Probe
open GhostProbe
open LeanJson.Compat (Json)
@[expose] public section

abbrev Escalated := List (String × List EscalationReason)

structure Output where
  answers : List Json := []
  clues : List Json := []
  citations : List Json := []
  escalated : Escalated := []

inductive Issue where
  | disabled | denied | storage | search | snapshot | provider | worker | deadline
  | reply | decision | witness | changed | trace
  deriving DecidableEq

-- Keep the established reason codes. In particular the old unavailable
-- reason alone cannot distinguish storage failure from absent model setup.
def Issue.reason : Issue → String
  | .disabled => "feature_disabled"
  | .denied => "recall_not_allowed"
  | .storage | .provider | .worker => "archive_probe_unavailable"
  | .search => "archive_search_unavailable"
  | .snapshot => "invalid_archive_snapshot"
  | .deadline => "deadline_exceeded"
  | .reply => "invalid_archive_reply"
  | .decision => "invalid_decision"
  | .witness => "invalid_witness"
  | .changed => "archive_changed"
  | .trace => "trace_unavailable"

inductive Outcome where
  | preview (count : Nat) (es : Escalated) (compiled : Json)
  | complete (count : Nat) (data : Output)
  | failed (issue : Issue) (verified : Option Nat)

-- No failed outcome carries partial decisions, escalations, clues or citations.
def Outcome.output : Outcome → Output
  | .preview _ es _ => {escalated := es}
  | .complete (_+1) data => data
  | _ => {}

def Outcome.code : Outcome → String
  | .preview .. => "preview"
  | .complete 0 _ => "empty"
  | .complete (_+1) data =>
    if !data.clues.isEmpty then "witnessed"
    else if !data.escalated.isEmpty then "escalated"
    else if !data.citations.isEmpty then "decided"
    else "no_clue"
  | .failed why _ => match why with
    | .disabled => "disabled"
    | .provider => "provider_unavailable"
    | .deadline => "deadline"
    | .denied | .changed | .snapshot => "withheld"
    | .trace => "trace_unavailable"
    | .reply | .decision | .witness => "invalid_response"
    | .storage | .search | .worker => "unavailable"

inductive Confirmation where
  | current | degradedCurrent | changed | missing
  deriving DecidableEq

/-- `traceSql` returns two booleans from the same statement: the recorded
    degradation flag and the version/standing/retraction check. Require a
    single-row receipt. Neither field alone authorizes disclosure. -/
def confirm : Option Result → Confirmation
  | some ⟨"SELECT 1", #[#[some "f", some "t"]]⟩ => .current
  | some ⟨"SELECT 1", #[#[some "t", some "t"]]⟩ => .degradedCurrent
  | some ⟨"SELECT 1", #[#[some "t", some "f"]]⟩ => .changed
  | _ => .missing

abbrev Attempt := Except Issue Output

/-- docs/queryable-memory.md: “A missing count on a degraded response is not
    zero.” Only an actual inference attempt can attest a positive candidate
    count after failure. Discovery failures use an empty internal work list,
    which must never be published as a successful zero. -/
def afterTrace (count : Nat) (attempt : Attempt) (receipt : Confirmation) : Outcome :=
  match receipt, attempt with
  | .changed, _ => .failed .changed none
  | .current, .ok data => .complete count data
  | .degradedCurrent, .error issue =>
    let known := match issue with
      | .provider | .worker | .deadline | .reply | .decision | .witness => decide (count > 0)
      | _ => false
    .failed issue (if known then some count else none)
  | _, _ => .failed .trace none

theorem failed_no_evidence (why : Issue) (count : Option Nat) :
    (Outcome.failed why count).output = {} := rfl

theorem only_confirmed_success (count : Nat) (attempt : Attempt) (receipt : Confirmation)
    (n : Nat) (data : Output) (h : afterTrace count attempt receipt = .complete n data) :
    receipt = .current ∧ attempt = .ok data ∧ n = count := by
  cases receipt <;> cases attempt <;> simp_all [afterTrace]

theorem failed_count_verified (count : Nat) (attempt : Attempt) (receipt : Confirmation)
    (n : Nat) (why : Issue) (h : afterTrace count attempt receipt = .failed why (some n)) :
    receipt = .degradedCurrent ∧ attempt = .error why ∧ n = count ∧ 0 < n := by
  cases receipt <;> cases attempt <;> simp_all [afterTrace]
  rename_i issue
  cases issue <;> simp_all <;> omega

theorem failed_discovery_not_zero (why : Issue) :
    afterTrace 0 (.error why) .degradedCurrent = .failed why none := by
  cases why <;> rfl

example : afterTrace 14 (.error .provider) .degradedCurrent = .failed .provider (some 14) := rfl
example : afterTrace 0 (.ok {}) .current = .complete 0 {} := rfl

end
end ProspectaSpec.Engine.Probe
