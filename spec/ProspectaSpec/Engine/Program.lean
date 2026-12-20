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

/-- Capabilities, not URLs. Only the trusted host resolves endpoints and credentials. -/
inductive Provider where
  | rerank | synth | decision | writer | probe | witness | judge

def Provider.name : Provider → String
  | .rerank => "rerank"
  | .synth => "synth"
  | .decision => "decision"
  | .writer => "writer"
  | .probe => "probe"
  | .witness => "witness"
  | .judge => "judge"

structure Response where
  status : Nat
  elapsedMs : Nat
  body : Option String

/-- A command is an executable tree of effects. Only the current effect crosses
    the host boundary. The continuation, including all validated input, stays
    inside the compiled program. A failed operation is not an empty result. -/
inductive Program where
  | done (reply : Reply)
  | sql (text : String) (params : List Cell) (next : Option Result → Program)
  | structured (status : Nat) (json : String)
  | inputSql (text : String) (params : List Cell) (next : Option Result → Program)
  | migrations (next : Option (Array Row) → Program)
  | sources (next : String → String → String → Program)
  | embeddingModel (next : Cell → Program)
  | settings (next : String → Bool → Program)
  | connect (next : Bool → Program)
  | utc (next : Option String → Program)
  | today (next : Option String → Program)
  | embed (texts : List String) (width : Nat) (next : Option (List String) → Program)
  | model (service : Provider) (next : Option String → Program)
  | post (service : Provider) (body : String) (timeoutMs : Nat) (next : Response → Program)
  | sleep (ms : Nat) (next : Unit → Program)
  | elapsed (next : Nat → Program)
  | parallel (jobs : Array Program) (workers budgetMs : Nat) (next : Array Row → Program)
  | dimension (sample : String) (next : Option Nat → Program)

abbrev Remote := Provider → String → Nat → (Response → Program) → Program

/-- A batch receipt has exactly one vector per requested input, in provider
    order. The vector codec is responsible for finite elements and row width.
    Reject inconsistent dimensions and shape before resuming the command. -/
def batch (count width actual : Nat) (success : Bool) (rows : Array Row) : Option (List String) := do
  guard (success && actual > 0 && (width == 0 || actual == width) && rows.size == count)
  rows.toList.mapM fun row => do
    guard (row.size == 1)
    row[0]?.join

def selectRows (receipt : Option Result) : Option (Array Row) := do
  let r ← receipt
  guard (r.tag == "SELECT " ++ toString r.rows.size)
  return r.rows

def rollbackConfirmed (receipt : Option Result) : Bool :=
  receipt.any (fun r => r.tag == "ROLLBACK" && r.rows.isEmpty)

theorem rollbackConfirmed_iff (receipt : Option Result) :
    rollbackConfirmed receipt = true ↔ receipt = some ⟨"ROLLBACK",#[]⟩ := by
  obtain _ | ⟨tag,rows⟩ := receipt <;> simp [rollbackConfirmed]

def commitConfirmed (receipt : Option Result) : Bool :=
  receipt.any (fun r => r.tag == "COMMIT" && r.rows.isEmpty)

theorem commitConfirmed_iff (receipt : Option Result) :
    commitConfirmed receipt = true ↔ receipt = some ⟨"COMMIT",#[]⟩ := by
  obtain _ | ⟨tag,rows⟩ := receipt <;> simp [commitConfirmed]

abbrev Finish := Reply → Program

def query (sql : String) (args : List Cell) (error : String) (next : Result → Program)
    (finish : Finish := .done) : Program :=
  .sql sql args fun result => match result with
    | none => finish (failure error)
    | some r => next r

/-- No success is released on a failed COMMIT or a command-complete ROLLBACK.
    Receipt tags are supplied by libpq, not parsed from request data. -/
def committed (reply : Reply) (result : Option Result) : Reply :=
  if commitConfirmed result then reply else failure "failed to commit transaction"

def closeTransaction (reply : Reply) : Program :=
  if reply.status == 200 then .sql "COMMIT" [] fun r => .done (committed reply r)
  else .sql "ROLLBACK" [] fun _ => .done reply

def beginChecked (readOnly : Bool) (next : Unit → Program) : Program :=
  .sql (if readOnly then "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY" else "BEGIN") [] fun r =>
    if r.any (·.tag == "BEGIN") then next () else .done (failure "failed to begin transaction")

def transaction (body : Finish → Program) : Program :=
  beginChecked false fun _ => body closeTransaction

-- Transaction contract, native/ep_retain.c:exec_cmd_ok at 36cc3ca:
-- "PGRES_COMMAND_OK && !strcmp(PQcmdStatus(r), sql)". Here the host maps
-- failure to none; this proves the gate, not database durability.
theorem success_requires_commit (reply : Reply) (r : Option Result)
    (h : (committed reply r).status = 200) : ∃ receipt, r = some receipt ∧ receipt.tag = "COMMIT" := by
  cases r <;> simp [committed, commitConfirmed, failure] at *
  split at h <;> simp_all

example : (committed ⟨200, "ok"⟩ (some ⟨"COMMIT", #[]⟩)).status = 200 := by decide
example : (committed ⟨200, "ok"⟩ (some ⟨"ROLLBACK", #[]⟩)).status = 500 := by decide

theorem refusal_rolls_back (reply : Reply) (h : reply.status ≠ 200) :
    closeTransaction reply = .sql "ROLLBACK" [] (fun _ => .done reply) := by
  simp [closeTransaction, h]

end
end ProspectaSpec.Engine
