module
public import ProspectaSpec.Engine.Program
public import ProspectaSpec.FFI.Feedback
public import ProspectaSpec.SourceContract.Types
public import VbmLlm.Wire

namespace ProspectaSpec.Engine.Ledger
open LeanJson VbmLlm
@[expose] public section

inductive Command where
  | record (bank id signal context : String)
  | summary (bank : Option String) (limit : Nat)

def record (fallback : String) (body : Value) : Except String Command := do
  let .obj _ := body | throw "request body must be a JSON object"
  let v ← FFI.Feedback.normalize body fallback
  let some bank := str? (get v "bank") | throw "invalid bank_id"
  let some id := str? (get v "document_id") | throw "invalid document_id"
  let some signal := str? (get v "signal") | throw "invalid signal"
  return .record bank id signal (String.fromUTF8! (printBytes (get v "context")))

/-- GET /accounting?bank=&limit= at 36cc3ca. Only absent or empty bank
    selects all banks. A malformed selector must never widen scope. -/
def scope : Value → Except String (Option String)
  | .null | .str "" => .ok none
  | .str s => if SourceContract.isValidBankId s then .ok (some s) else .error "invalid bank_id"
  | _ => .error "invalid bank_id"

theorem all_banks_requires_absent_or_empty (v : Value) (h : scope v = .ok none) :
    v = .null ∨ v = .str "" := by
  unfold scope at h
  split at h <;> simp_all
  split at h <;> simp_all

example : scope (.str "") = .ok none := rfl
example : scope (.str "bad bank") = .error "invalid bank_id" := by rfl

def summary (v : Value) : Except String Command := do
  let .obj _ := v | throw "request body must be a JSON object"
  let limit := get v "limit"
  let some n := (match limit with
    | .null | .str "" => some 50
    | .str s => (s.dropPrefix "+").toString.toNat?
    | _ => nat? limit) | throw "limit must be an integer 1..500"
  unless n > 0 && n ≤ 500 do throw "limit must be an integer 1..500"
  return .summary (← scope (get v "bank")) n

def render (body message : String) : Program :=
  .done (if body.isEmpty then failure message else ⟨200, body⟩)

def checked (fallback : String) (bank : Option String) (missing : String) (next : Program) : Program :=
  match bank with
  | none => next
  | some id => if id == fallback then next else
      query "SELECT profile, profile_config::text FROM banks WHERE bank_id = $1" [id]
        "failed to check bank" fun r => if r.rows.isEmpty then .done (failure missing 404) else next

def recordWith (bank id signal context : String) (finish : Finish) : Program :=
  let err := "feedback failed"
  query (FFI.Feedback.sql false) [bank, id, signal, context, FFI.Feedback.delta signal] err (fun r =>
    match r.rows with
    | #[] => finish (failure "no such document" 404)
    | #[row] =>
      let body := if row.size == 10 then FFI.Feedback.reply row else ""
      finish (if body.isEmpty then failure err else ⟨200, body⟩)
    | _ => finish (failure err)) finish

def run (fallback : String) : Command → Program
  | .record bank id signal context =>
    checked fallback bank "no such bank" (recordWith bank id signal context .done)
  | .summary bank limit =>
    let err := "failed to query accounting summary"
    checked fallback bank ("no such bank: " ++ bank.getD "") <|
      query (FFI.Feedback.sql true) [bank, toString limit] err fun r =>
        if !r.rows.isEmpty && r.rows.all (·.size == 18) then render (FFI.Feedback.summary r.rows) err
        else .done (failure err)

end
end ProspectaSpec.Engine.Ledger
