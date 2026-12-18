module
public import ProspectaSpec.FFI.NativeJson
import ProspectaSpec.Expand.Types
import ProspectaSpec.SourceContract.Types
import VbmLlm.OpenAI.Request

namespace ProspectaSpec.FFI.LookupRequest
open LeanJson NativeJson VbmLlm

private def text (v : Value) : Option String := do
  let s ← str? v
  guard (!s.contains '\x00')
  return s

private def nonblank (v : Value) : Bool :=
  (text v).any fun s => s.toList.any fun c => !Expand.isSpaceChar c

private def optText (v : Value) (err : String) : Except String String := do
  if isNull v then return ""
  let some s := text v | throw err
  return s

private def checkList (body : Value) (key : String) : Except String Value := do
  let v := get body key
  if isNull v then return .null
  let err := key ++ " must be a list of strings"
  let .arr items := v | throw err
  unless items.all (fun x => (text x).isSome) do throw err
  return v

private def filters (body : Value) : Except String Value := do
  let mut fields := []
  for k in ["kind", "project", "person", "audience_key"] do
    let v := get body k
    if !isNull v then
      unless (text v).isSome do throw "filters must be strings"
      fields := (k, v) :: fields
  let mut allowed := []
  for (key, k) in [("allowed_audience_keys", "audience_key"), ("allowed_projects", "project")] do
    let v ← checkList body key
    if !isNull v then allowed := (k,v) :: allowed
  if !allowed.isEmpty then fields := ("_allow", Value.obj allowed) :: fields
  return if fields.isEmpty then .null else .obj fields

private def taskFields (fields : List (String × Value)) (task : Value) : Except String (List (String × Value)) := do
  let title := get task "title"
  let ask := get task "ask"
  unless nonblank title && nonblank ask do throw "task needs a title and an ask (non-empty strings)"
  let doneText ← optText (get task "done") "task.done must be a string"
  let project ← optText (get task "project") "task.project must be a string"
  if fields.any (fun x => x.1 == "limit") then
    throw "limit does not apply to a task: its block is sized by relevance (max_tokens is the safety valve)"
  let some tokens := nat? (go fields "max_tokens" (.num (OpenAI.natNumber 0)))
    | throw "max_tokens must be an integer >= 0 (0: no valve)"
  if tokens > 9223372036854775807 then throw "max_tokens must be an integer >= 0 (0: no valve)"
  let mut query := (str? title).getD "" ++ "\n" ++ (str? ask).getD ""
  if !doneText.isEmpty then query := query ++ "\nDone when: " ++ doneText
  if !project.isEmpty then query := query ++ "\nProject: " ++ project
  return [("questions", .arr [.str query]), ("own", .str project), ("limit", .num (OpenAI.natNumber 0))]

private def questionFields (fields : List (String × Value)) : Except String (List (String × Value)) := do
  let err := "questions must be a non-empty list of strings"
  let .arr qs := lookup fields "questions" | throw err
  unless !qs.isEmpty && qs.all nonblank do throw err
  if qs.length > 50 then throw "at most 50 questions per call"
  let lim := go fields "limit" (.num (OpenAI.natNumber 10))
  let some n := nat? lim | throw "limit must be an integer 1..100"
  unless 1 ≤ n && n ≤ 100 do throw "limit must be an integer 1..100"
  let .bool explain := go fields "explain" (.bool false) | throw "explain must be true or false"
  return [("questions", .arr qs), ("limit", lim), ("explain", .bool explain)]

private def normalize (v : Value) (fallback : String) : Except String Value := do
  let .obj fields := v | throw "request body must be a JSON object"
  let b := get v "bank"
  let bank := if isNull b then fallback else (text b).getD ""
  if bank.isEmpty then throw "bank must be a non-empty string"
  unless SourceContract.isValidBankId bank do throw "invalid bank_id"
  for k in ["date_from", "date_to"] do
    let value := get v k
    if !isNull value then
      let s := (text value).getD ""
      unless (Expand.parseDay s false).any (fun date => date.toIso == s) do
        throw (k ++ " must be a YYYY-MM-DD date")
  let exclude ← checkList v "excluded_sources"
  let .bool inc := go fields "include_superseded" (.bool false) | throw "include_superseded must be true or false"
  for k in ["reranker_model", "decision_model"] do
    let value := get v k
    if !isNull value && ((text value).getD "").isEmpty then throw (k ++ " must be a non-empty string")
  let t := get v "task"
  let args ← if isNull t then questionFields fields else taskFields fields t
  let scope ← filters v
  return .obj (args ++ [("bank", .str bank), ("date_from", get v "date_from"), ("date_to", get v "date_to"),
    ("include_superseded", .bool inc), ("excluded_sources", exclude), ("scope", scope)])

@[export prospecta_lean_lookup_request]
public def request (body : View) (fallback : String) : View :=
  let reject := fun msg => View.node (.str msg) msg #[]
  match normalize body.value fallback with
  | .error msg => reject msg
  | .ok obj => (project 129 obj).getD (reject "invalid lookup request")
end ProspectaSpec.FFI.LookupRequest
