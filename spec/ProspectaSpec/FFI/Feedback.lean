module
public import ProspectaSpec.FFI.NativeJson
public import ProspectaSpec.Dream.FeedbackSql
public import LeanJson.Compat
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

public def normalize (v : Value) (fallback : String) : Except String Value := do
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
  let key ← match v with
    | .obj members => match members.lookup "event_id" with
      | none => pure []
      | some (.str s) => do
        let some k := uuid s | throw "event_id must be a UUID"
        pure [("event_id", Value.str k)]
      | _ => throw "event_id must be a UUID"
    | _ => throw "invalid feedback request"
  return .obj (key ++ [("bank", .str bank), ("document_id", .str id), ("signal", .str signal), ("context", .obj fields)])

@[export prospecta_lean_feedback_request]
public def request (body : View) (fallback : String) : View :=
  let reject := fun msg => View.node (.str msg) msg #[]
  match normalize body.value fallback with
  | .error msg => reject msg
  | .ok obj => (project 129 obj).getD (reject "invalid feedback request")

public def encodeDelta (signal : Signal) : String :=
  let d := effect signal
  render (.arr [number d.considered, number d.recalled, number d.used, number d.harmful,
    (d.status.map Value.str).getD .null])

@[export prospecta_lean_feedback_delta]
public def delta (signal : String) : String :=
  (Signal.parse signal).elim "null" encodeDelta

@[export prospecta_lean_review_reasons]
public def review (r u h status : String) : String :=
  match r.toNat?, u.toNat?, h.toNat? with
  | some a, some b, some c => render (.arr ((reasons a b c status).map Value.str))
  | _, _, _ => "null"

open LeanJson.Compat (Json)
public abbrev Row := Array (Option String)
private def count (s : Option String) : Option Nat := s.bind String.toNat?
private def num (n : Nat) := Json.num ⟨n,0⟩
private def opt (s : Option String) := (s.map Json.str).getD .null

private def counters (r : Row) (base : Nat) : Option (List (String × Json)) := do
  return [("considered", num (← count r[base]!)), ("recalled", num (← count r[base+1]!)),
    ("used", num (← count r[base+2]!)), ("harmful", num (← count r[base+3]!))]

private def note (r : Row) (base : Nat) : Option (List (String × Json)) := do
  let status ← r[base+4]!
  guard ((effect (← Signal.parse status)).status == some status)
  return [("bank_id", .str (← r[0]!)), ("document_id", .str (← r[1]!))] ++ (← counters r base) ++
    [("verification_status", .str status), ("last_feedback_at", opt r[base+5]!)]

private def envelope (result : Option Json) : String :=
  match result with
  | none => ""
  | some obj => (Json.mkObj [("status", .str "ok"), ("accounting", obj)]).compress

/-- Replay pairs the original event time with the current projection, which
    may already reflect later observations. New events must still match both. -/
public def event (row : Row) (replay := false) : Option Json := do
  guard (row.size == 10)
  let id ← count row[8]!
  guard (id > 0 && row[9]!.isSome && row[7]!.isSome && (replay || row[7]! == row[9]!))
  return Json.mkObj ([("feedback_id", num id), ("feedback_at", opt row[9]!)] ++ (← note row 2))

@[export prospecta_lean_feedback_reply]
public def reply (row : Array (Option String)) : String := envelope (event row)

private def candidate (r : Row) : Option Json := do
  let why := reasons (← count r[4]!) (← count r[5]!) (← count r[6]!) (← r[7]!)
  guard (!why.isEmpty)
  return Json.mkObj ((← note r 3) ++ [("source", opt r[2]!), ("reasons", .arr (why.map Json.str).toArray)])

@[export prospecta_lean_feedback_sql]
public def sql (summary : Bool) : String := if summary then summarySql else writeSql

public structure Report where
  tracked : Nat
  body : Json

/-- One snapshot, repeated totals and either complete candidates or one
    all-NULL right side. A partial row cannot become an empty report. -/
public def report (scope : Option String) (rows : Array Row) : Option Report := do
  let some first := rows[0]? | none
  let totals := first.take 9
  let #[tracked,considered,recalled,used,harmful,u,v,h,s] ← totals.mapM count | none
  guard (u + v + h + s == tracked)
  if tracked == 0 then guard (considered + recalled + used + harmful == 0)
  let mut entries := #[]
  let mut seen := []
  let mut remaining := #[considered,recalled,used,harmful]
  for row in rows do
    guard (row.size == 18 && row.take 9 == totals)
    let r := row.extract 9 18
    if r.all Option.isNone then
      guard (rows.size == 1)
    else
      let bank ← r[0]!
      let id ← r[1]!
      guard (scope.all (· == bank) && SourceContract.isValidBankId bank && uuid id == some id)
      guard (!seen.contains id)
      seen := id :: seen
      for i in [:4] do
        let n ← count r[i+3]!
        guard (n ≤ remaining[i]!)
        remaining := remaining.set! i (remaining[i]! - n)
      entries := entries.push (← candidate r)
  guard (entries.size ≤ tracked)
  let byStatus := Json.mkObj [("unverified", num u), ("verified", num v),
    ("harmful", num h), ("superseded", num s)]
  return ⟨tracked, Json.mkObj ([("notes_tracked", num tracked)] ++ (← counters totals 1) ++
    [("by_status", byStatus), ("review_candidates", .arr entries)])⟩

@[export prospecta_lean_accounting_reply]
public def summary (rows : Array (Array (Option String))) : String :=
  envelope ((report none rows).map (·.body))
end ProspectaSpec.FFI.Feedback
