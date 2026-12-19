module
public import ProspectaSpec.Engine.Http
public import LeanJson.PrintBytes

namespace ProspectaSpec.Engine.Routes
open LeanJson
@[expose] public section

/-- The application surface registered by prospecta-serve. GET /healthz is
    the transport's unauthenticated liveness check, not an engine operation. -/
inductive Input where
  | body
  | object
  | ignoreQuery
  | bank
  | query (keys : List String)

structure Route where
  path : String
  command : String
  input : Input := .body
  unlimited : Bool := false

def Route.method (r : Route) : String := match r.input with
  | .body | .object => "POST"
  | _ => "GET"

-- The transport supplies this constant from registration, not from client data.
def Route.key (r : Route) := "/" ++ r.method ++ r.path

def table : List Route := [
  ⟨"/banks", "banks.list", .ignoreQuery, false⟩,
  ⟨"/banks", "banks.create", .body, false⟩,
  ⟨"/banks/profile", "banks.profile", .bank, false⟩,
  ⟨"/banks/profile", "banks.change", .body, false⟩,
  ⟨"/retain", "notes.retain", .body, true⟩,
  ⟨"/lookup", "notes.lookup", .body, false⟩,
  ⟨"/docs/get", "docs.get", .object, false⟩,
  ⟨"/docs/put", "docs.put", .object, true⟩,
  ⟨"/docs/list", "docs.list", .object, false⟩,
  ⟨"/docs/index-status", "docs.index_status", .object, false⟩,
  ⟨"/docs/history", "docs.history", .object, false⟩,
  ⟨"/feedback", "feedback.record", .body, false⟩,
  ⟨"/accounting", "accounting.summary", .query ["bank", "limit"], false⟩,
  ⟨"/dream", "dream.run", .object, false⟩,
  ⟨"/index", "source.index", .body, false⟩,
  ⟨"/remove", "source.remove", .body, false⟩,
  ⟨"/reconcile", "source.reconcile", .body, true⟩,
  ⟨"/coverage", "source.coverage", .query ["bank", "kind", "project"], false⟩,
  ⟨"/search", "notes.search", .body, false⟩,
  ⟨"/recall", "notes.recall", .body, false⟩,
  ⟨"/ask", "notes.ask", .body, false⟩,
  ⟨"/expand", "notes.expand", .body, false⟩,
  ⟨"/epochs/put", "epochs.put", .body, false⟩,
  ⟨"/epochs/get", "epochs.get", .body, false⟩,
  ⟨"/ghost-probe", "ghost.probe", .body, false⟩]

structure Call where
  command : String
  bank : String
  body : ByteArray

def queryText (raw : ByteArray) : Except String String := do
  let some q := String.fromUTF8? raw | throw "invalid query parameter"
  if q.contains "%00" then throw "invalid query parameter"
  return q

def param (q key : String) : Except String (Option String) :=
  match Http.checkedParameter q key with
  | none => .error "invalid query parameter"
  | some field => .ok field

/-- Preserve the legacy distinction between an absent and an empty bank and
    between empty JSON and a zero-length body. Only listed GET fields cross. -/
def arguments (r : Route) (bank : String) (raw : ByteArray) : Except String (String × ByteArray) :=
  match r.input with
  | .body => pure (bank, raw)
  | .object => pure (bank, if raw.isEmpty then "{}".toUTF8 else raw)
  | .ignoreQuery => pure (bank, ByteArray.empty)
  | .bank => do
    let q ← queryText raw
    pure ((← param q "bank").getD bank, ByteArray.empty)
  | .query keys => do
    let q ← queryText raw
    let fields ← keys.mapM fun k => do return (k, ((← param q k).map Value.str).getD .null)
    pure (bank, printBytes (.obj fields))

def bind (r : Route) (bank : String) (raw : ByteArray) : Except String Call := do
  let (scope, bytes) ← arguments r bank raw
  return ⟨r.command, scope, bytes⟩

def resolve (key bank : String) (raw : ByteArray) : Except String Call := do
  let some route := table.find? (·.key == key) | throw "unknown service route"
  bind route bank raw

/-- docs/source-contract.md, service routes: public method/path selects the
    operation. No query, body or default bank can substitute a local operation.
    Assumes the host passes the registered key and the audited allowlist. -/
theorem bound_command (r : Route) (bank : String) (raw : ByteArray) (c : Call)
    (h : bind r bank raw = .ok c) : c.command = r.command := by
  unfold bind at h
  cases he : arguments r bank raw with
  | error e => rw [he] at h; cases h
  | ok pair => rw [he] at h; cases h; rfl

theorem registered_only (key bank : String) (raw : ByteArray) (c : Call)
    (h : resolve key bank raw = .ok c) :
    ∃ r ∈ table, r.key = key ∧ c.command = r.command := by
  unfold resolve at h
  cases he : table.find? (·.key == key) with
  | none => rw [he] at h; cases h
  | some r =>
    rw [he] at h
    have same := List.find?_some he
    exact ⟨r, List.mem_of_find?_eq_some he, eq_of_beq same, bound_command r bank raw c h⟩

#guard (table.map Route.key).eraseDups.length == table.length

end
end ProspectaSpec.Engine.Routes
