module
public import ProspectaSpec.FFI.NativeJson
import ProspectaSpec.Dream.FeedbackSql
import ProspectaSpec.SourceContract.Types
import ProspectaSpec.FiltersIgnore.Types
import VbmLlm.OpenAI.Request

namespace ProspectaSpec.FFI.Feedback
open LeanJson NativeJson VbmLlm ProspectaSpec.Dream.Feedback

private def number (n : Nat) := Value.num (OpenAI.natNumber n)
private def render (v : Value) := String.fromUTF8! (printBytes v)

private def uuid (raw : String) : Option String := do
  let s := FiltersIgnore.asciiLower (FiltersIgnore.stripWS raw)
  let digits := s.replace "-" ""
  guard (digits.length == 32 && digits.toList.all fun c => c.isDigit || ('a' ≤ c && c ≤ 'f'))
  let canonical := String.intercalate "-" ([(0,8), (8,12), (12,16), (16,20), (20,32)].map
    fun (i,j) => FiltersIgnore.sliceChars digits i j)
  guard (s == digits || s == canonical)
  return canonical

private def normalize (v : Value) (fallback : String) : Except String Value := do
  let raw := (str? (get v "document_id")).getD ""
  if raw.isEmpty then throw "document_id is required"
  let some id := uuid raw | throw "invalid document_id"
  let signal := (str? (get v "signal")).getD ""
  if signal.isEmpty then throw "signal is required"
  if (Signal.parse signal).isNone then
    throw "invalid signal; expected one of considered, recalled, used, harmful, verified, unverified, superseded"
  let ctx := get v "context"
  let .obj fields := (if isNull ctx then Value.obj [] else ctx) | throw "context must be a JSON object"
  let b := get v "bank"
  let bank := if isNull b then fallback else (str? b).getD ""
  if bank.isEmpty then throw "bank must be a non-empty string"
  unless SourceContract.isValidBankId bank do throw "invalid bank_id"
  return .obj [("bank", .str bank), ("document_id", .str id), ("signal", .str signal), ("context", .obj fields)]

@[export prospecta_lean_feedback_request]
public def request (body : View) (fallback : String) : View :=
  let reject := fun msg => View.node (.str msg) msg #[]
  match normalize body.value fallback with
  | .error msg => reject msg
  | .ok obj => (project 129 obj).getD (reject "invalid feedback request")

@[export prospecta_lean_feedback_delta]
public def delta (signal : String) : String :=
  match Signal.parse signal with
  | none => "null"
  | some s =>
    let d := effect s
    render (.arr [number d.considered, number d.recalled, number d.used, number d.harmful,
      (d.status.map Value.str).getD .null])

@[export prospecta_lean_review_reasons]
public def review (r u h status : String) : String :=
  match r.toNat?, u.toNat?, h.toNat? with
  | some a, some b, some c => render (.arr ((reasons a b c status).map Value.str))
  | _, _, _ => "null"

private abbrev Row := Array (Option String)
private def count (s : Option String) : Option Value := do return number (← (← s).toNat?)
private def opt (s : Option String) := (s.map Value.str).getD .null

private def counters (r : Row) (base : Nat) : Option (List (String × Value)) := do
  return [("considered", ← count r[base]!), ("recalled", ← count r[base+1]!),
    ("used", ← count r[base+2]!), ("harmful", ← count r[base+3]!)]

private def note (r : Row) (base : Nat) : Option (List (String × Value)) := do
  return [("bank_id", .str (← r[0]!)), ("document_id", .str (← r[1]!))] ++ (← counters r base) ++
    [("verification_status", .str (← r[base+4]!)), ("last_feedback_at", opt r[base+5]!)]

private def envelope (result : Option (List (String × Value))) : String :=
  match result with
  | none => ""
  | some fields => render (.obj [("status", .str "ok"), ("accounting", .obj fields)])

@[export prospecta_lean_feedback_reply]
public def reply (row : Array (Option String)) : String := envelope do
  return [("feedback_id", ← count row[8]!), ("feedback_at", opt row[9]!)] ++ (← note row 2)

private def candidate (r : Row) : Option Value := do
  let why := reasons (← (← r[4]!).toNat?) (← (← r[5]!).toNat?) (← (← r[6]!).toNat?) (← r[7]!)
  return .obj ((← note r 3) ++ [("source", opt r[2]!), ("reasons", .arr (why.map Value.str))])

@[export prospecta_lean_feedback_sql]
public def sql (summary : Bool) : String := if summary then summarySql else writeSql

@[export prospecta_lean_accounting_reply]
public def summary (rows : Array (Array (Option String))) : String := envelope do
  let some totals := rows[0]? | none
  let entries := rows.toList.filterMap fun r => if r[9]!.isSome then some (r.extract 9 18) else none
  let byStatus := Value.obj [("unverified", ← count totals[5]!), ("verified", ← count totals[6]!),
    ("harmful", ← count totals[7]!), ("superseded", ← count totals[8]!)]
  return [("notes_tracked", ← count totals[0]!)] ++ (← counters totals 1) ++
    [("by_status", byStatus), ("review_candidates", .arr (← entries.mapM candidate))]
end ProspectaSpec.FFI.Feedback
