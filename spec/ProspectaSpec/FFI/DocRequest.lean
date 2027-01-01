module
public import ProspectaSpec.FFI.NativeJson
public import ProspectaSpec.Engine.Routes
public import VbmLlm.Wire
import VbmLlm.OpenAI.Request
import ProspectaSpec.FFI.Retain

namespace ProspectaSpec.FFI.DocRequest
open LeanJson NativeJson

/-- The SQL and HTTP boundaries use signed 64-bit integers. Line numbers start at
    1, row offsets and create-only expected revisions at 0. -/
@[expose] public def bounded (v : Value) (lo hi fallback : Nat) (error : String) : Except String Nat :=
  if VbmLlm.isNull v then .ok fallback else
    match VbmLlm.nat? v with
    | some n => if lo ≤ n ∧ n ≤ hi then .ok n else .error error
    | none => .error error

public theorem bounded_ok_iff (v : Value) (lo hi fallback n : Nat) (error : String) :
    bounded v lo hi fallback error = .ok n ↔
      (VbmLlm.isNull v = true ∧ fallback = n) ∨
      (VbmLlm.isNull v = false ∧ VbmLlm.nat? v = some n ∧ lo ≤ n ∧ n ≤ hi) := by
  unfold bounded
  cases hn : VbmLlm.isNull v <;> simp
  cases hp : VbmLlm.nat? v with
  | none => simp
  | some k => by_cases h : k = n <;> simp [h] <;> split <;> simp_all

example : bounded .null 1 500 50 "limit" = .ok 50 := rfl

private def maxInt : Nat := 9223372036854775807
private def num (n : Nat) := Value.num (VbmLlm.OpenAI.natNumber n)
private def safe (s : String) := !s.contains '\x00'
private def stringVal (v : Value) : Bool := match v with
  | .str s => safe s
  | _ => false

private def count (obj : Value) (key : String) (lo hi fallback : Nat) (error : String) :
    Except String Nat := bounded (VbmLlm.get obj key) lo hi fallback error

private def putFields (obj : Value) : Except String (List (String × Value)) := do
  let expected ← count obj "expected_rev" 0 maxInt 0 "expected_rev must be an integer >= 0"
  let mut result := []
  if !VbmLlm.isNull (VbmLlm.get obj "expected_rev") then result := [("expected_rev", num expected)]
  for k in ["metadata", "tags", "author", "message"] do
    let v := VbmLlm.get obj k
    if VbmLlm.isNull v then continue
    if k == "metadata" then
      let day := VbmLlm.get v "created_on"
      unless VbmLlm.isNull day || (VbmLlm.str? day).any Retain.canonicalDate do
        throw "metadata.created_on must be a YYYY-MM-DD date"
    let valid := match k, v with
      | "metadata", .obj _ => true
      | "tags", .arr xs => xs.all stringVal
      | "author", x | "message", x => stringVal x
      | _, _ => false
    unless valid do throw "invalid metadata, tags, author, or message"
    result := (k,v) :: result
  let content := VbmLlm.get obj "content"
  unless stringVal content do throw "source and content are required"
  return ("content", content) :: result

public def normalize (obj : Value) (op : Engine.Routes.Document) (defaultBank : String) : Except String Value := do
  let .obj _ := obj | throw "body must be a JSON object"
  let b := VbmLlm.get obj "bank"
  let bank := if VbmLlm.isNull b then defaultBank else (VbmLlm.str? b).getD ""
  let source := (VbmLlm.str? (VbmLlm.get obj "source")).getD ""
  let list := op == .list
  let fields ← match op with
    | .put => putFields obj
    | .get => do
      let rev ← count obj "rev" 1 maxInt 0 "rev must be an integer >= 1"
      let offset ← count obj "offset" 1 maxInt 1 "offset must be an integer >= 1"
      let limit ← count obj "limit" 1 maxInt 0 "limit must be an integer >= 1"
      pure [("rev", num rev), ("offset", num offset), ("limit", num limit)]
    | .list | .history => do
      let p := VbmLlm.get obj "prefix"
      if list && !VbmLlm.isNull p && !stringVal p then throw "prefix must be a string"
      let limit ← count obj "limit" 1 500 (if list then 100 else 50) "limit must be an integer 1..500"
      let offset ← count obj "offset" 0 maxInt 0 "offset must be an integer >= 0"
      pure [("limit", num limit), ("offset", num offset), ("prefix", if list then p else .null)]
  if bank.isEmpty || !safe bank || (!list && (source.isEmpty || !safe source)) then
    if list then throw "bank must be a non-empty string"
    if op == .put then throw "source and content are required"
    throw "source is required (non-empty string)"
  return .obj (("bank", .str bank) :: ("source", .str source) :: fields)

/-- A normalized object or a string refusal. No second JSON encoding or parse. -/
@[export prospecta_lean_doc_request]
public def request (body : View) (path defaultBank : String) : View :=
  let reject := fun msg => View.node (.str msg) msg #[]
  let result := match Engine.Routes.ofKey ("/POST" ++ path) with
    | some (.document op) => normalize body.value op defaultBank
    | _ => .error "unknown document route"
  match result with
  | .error msg => reject msg
  | .ok obj => (project 129 obj).getD (reject "invalid document request")
end ProspectaSpec.FFI.DocRequest
