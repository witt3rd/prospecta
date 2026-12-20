module
public import ProspectaSpec.Engine.Program
public import ProspectaSpec.FFI.Feedback
public import ProspectaSpec.SourceContract.Types
public import VbmLlm.Wire

namespace ProspectaSpec.Engine.Ledger
open LeanJson VbmLlm Dream.Feedback
open LeanJson.Compat (Json)
@[expose] public section

inductive Command where
  | record (bank id : String) (signal : Signal) (context : String)
  | summary (bank : Option String) (limit : Nat)

def record (fallback : String) (body : Value) : Except String Command := do
  let .obj _ := body | throw "request body must be a JSON object"
  let v ← FFI.Feedback.normalize body fallback
  let some bank := str? (get v "bank") | throw "invalid bank_id"
  let some id := str? (get v "document_id") | throw "invalid document_id"
  let some signal := (str? (get v "signal")).bind Signal.parse | throw "invalid signal"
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

inductive Refusal where
  | bank | document | unavailable | inconsistent | unconfirmed

def refuse (why : Refusal) : Program :=
  let (code,kind,msg) := match why with
    | .bank => (404,"unknown_bank","no such bank")
    | .document => (404,"not_found","no such document")
    | .unavailable => (500,"unavailable","ledger operation unavailable")
    | .inconsistent => (500,"inconsistent","invalid ledger receipt")
    | .unconfirmed => (500,"commit_unconfirmed","feedback commit not confirmed")
  .structured code (Json.mkObj [("error",.str msg),("outcome",.str kind)]).compress

def checked (bank : Option String) (next : Program) : Program :=
  match bank with
  | none => next
  | some id => .sql "SELECT profile, profile_config::text FROM banks WHERE bank_id = $1" [id] fun r =>
    match selectRows r with
    | some #[] => refuse .bank
    | some #[#[some _,some _]] => next
    | _ => refuse .unavailable

/-- The projection must name the exact requested note and reflect at least
    this signal. Absolute counters can include earlier feedback. -/
def attributed (bank id : String) (signal : Signal) (row : Row) : Bool :=
  let d := effect signal
  let enough := fun (i n : Nat) => (row[i]?.join.bind String.toNat?).any (· ≥ n)
  row[0]?.join == some bank && row[1]?.join == some id &&
    enough 2 d.considered && enough 3 d.recalled && enough 4 d.used && enough 5 d.harmful &&
    d.status.all (fun s => row[6]?.join == some s)

theorem attributed_identity (bank id : String) (signal : Signal) (row : Row)
    (h : attributed bank id signal row = true) :
    row[0]?.join = some bank ∧ row[1]?.join = some id := by
  simp [attributed] at h
  exact h.1.1.1.1.1

def recordWith (bank id : String) (signal : Signal) (context : String)
    (finish : Except Refusal Json → Program) : Program :=
  .sql (FFI.Feedback.sql false) [bank,id,signal.code,context,FFI.Feedback.encodeDelta signal] fun receipt =>
    match selectRows receipt with
    | none => finish (.error .unavailable)
    | some #[] => finish (.error .document)
    | some #[row] =>
      if attributed bank id signal row then
        finish ((FFI.Feedback.event row).elim (.error .inconsistent) Except.ok)
      else finish (.error .inconsistent)
    | _ => finish (.error .inconsistent)

def publish (signal : Signal) (data : Json) (receipt : Option Result) : Program :=
  if commitConfirmed receipt then .done (ok (Json.mkObj [("status",.str "ok"),("outcome",.str "recorded"),
    ("signal",.str signal.code),("accounting",data)])) else refuse .unconfirmed

theorem recorded_requires_commit (s : Signal) (data : Json) (receipt : Option Result) (reply : Reply)
    (h : publish s data receipt = .done reply) : receipt = some ⟨"COMMIT",#[]⟩ := by
  unfold publish at h
  split at h <;> simp_all [refuse, commitConfirmed_iff]

inductive State where
  | empty | tracked
  deriving DecidableEq

def state (r : FFI.Feedback.Report) : State := if r.tracked == 0 then .empty else .tracked

theorem empty_iff (r : FFI.Feedback.Report) : state r = .empty ↔ r.tracked = 0 := by
  simp [state]

def accounting (bank : Cell) (limit : Nat) (receipt : Option Result) : Except Refusal FFI.Feedback.Report := do
  let some rows := selectRows receipt | throw .unavailable
  if rows.size > limit then throw .inconsistent
  let some report := FFI.Feedback.report bank rows | throw .inconsistent
  return report

def run : Command → Program
  | .record bank id signal context => checked bank <| beginChecked false fun _ =>
    recordWith bank id signal context fun result => match result with
    | .error why => .sql "ROLLBACK" [] fun _ => refuse why
    | .ok data => .sql "COMMIT" [] (publish signal data)
  | .summary bank limit => checked bank <|
    .sql (FFI.Feedback.sql true) [bank,toString limit] fun receipt =>
      match accounting bank limit receipt with
      | .error why => refuse why
      | .ok report =>
        let name := match state report with | .empty => "empty" | .tracked => "tracked"
        .done (ok (Json.mkObj [("status",.str "ok"),("outcome",.str name),("accounting",report.body)]))

end
end ProspectaSpec.Engine.Ledger
