module
public import LeanJson.Compat

namespace ProspectaSpec.Engine
open LeanJson.Compat (Json)
@[expose] public section

abbrev Cell := Option String
abbrev Row := Array Cell
structure Result where
  tag : String
  rows : Array Row

structure Reply where
  status : Nat
  body : String
  deriving DecidableEq

def ok (value : Json) : Reply := ⟨200, value.compress⟩
def failure (msg : String) (status := 500) : Reply := ⟨status, msg⟩

/-- A command is an executable tree of effects. Only the current effect crosses
    the host boundary. The continuation, including all validated input, stays
    inside the compiled program. A failed operation is not an empty result. -/
inductive Program where
  | done (reply : Reply)
  | sql (text : String) (params : List Cell) (next : Option Result → Program)
  | dimension (sample : String) (next : Option Nat → Program)

abbrev Finish := Reply → Program

def query (sql : String) (args : List Cell) (error : String) (next : Result → Program)
    (finish : Finish := .done) : Program :=
  .sql sql args fun result => match result with
    | none => finish (failure error)
    | some r => next r

/-- No success is released on a failed COMMIT or a command-complete ROLLBACK.
    Receipt tags are supplied by libpq, not parsed from request data. -/
def committed (reply : Reply) (result : Option Result) : Reply :=
  if result.any (·.tag == "COMMIT") then reply else failure "failed to commit transaction"

def closeTransaction (reply : Reply) : Program :=
  if reply.status == 200 then .sql "COMMIT" [] fun r => .done (committed reply r)
  else .sql "ROLLBACK" [] fun _ => .done reply

def transaction (body : Finish → Program) : Program :=
  .sql "BEGIN" [] fun r =>
    if r.any (·.tag == "BEGIN") then body closeTransaction else .done (failure "failed to begin transaction")

-- Transaction contract, native/ep_retain.c:exec_cmd_ok at 36cc3ca:
-- "PGRES_COMMAND_OK && !strcmp(PQcmdStatus(r), sql)". Here the host maps
-- failure to none; this proves the gate, not database durability.
theorem success_requires_commit (reply : Reply) (r : Option Result)
    (h : (committed reply r).status = 200) : ∃ receipt, r = some receipt ∧ receipt.tag = "COMMIT" := by
  cases r <;> simp [committed, failure] at *
  split at h <;> simp_all

example : (committed ⟨200, "ok"⟩ (some ⟨"COMMIT", #[]⟩)).status = 200 := by decide
example : (committed ⟨200, "ok"⟩ (some ⟨"ROLLBACK", #[]⟩)).status = 500 := by decide

theorem refusal_rolls_back (reply : Reply) (h : reply.status ≠ 200) :
    closeTransaction reply = .sql "ROLLBACK" [] (fun _ => .done reply) := by
  simp [closeTransaction, h]

end
end ProspectaSpec.Engine
