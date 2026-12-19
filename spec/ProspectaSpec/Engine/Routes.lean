module
public import ProspectaSpec.Engine.Http
public import LeanJson.PrintBytes

namespace ProspectaSpec.Engine.Routes
open LeanJson
@[expose] public section

/-- Only these operations have an application HTTP binding. In particular,
    source.check, unscoped builders, local files and administrative commands
    cannot be represented here. GET /healthz belongs to the transport. -/
inductive Document where
  | get | put | list | history
  deriving DecidableEq, BEq

inductive Source where
  | index | remove | reconcile | coverage
  deriving DecidableEq

inductive Route where
  | banks | createBank | profile | changeProfile
  | retain | lookup | search | recall | ask | expand
  | document (op : Document) | indexStatus
  | feedback | accounting | dream
  | source (op : Source)
  | putEpoch | getEpoch | probe
  deriving DecidableEq

inductive Input where
  | body | object | ignoreQuery | bank | query (keys : List String)

structure Descriptor where
  path : String
  command : String
  input : Input
  unlimited : Bool

def Route.describe : Route → Descriptor
  | .banks => ⟨"/banks", "banks.list", .ignoreQuery, false⟩
  | .createBank => ⟨"/banks", "banks.create", .body, false⟩
  | .profile => ⟨"/banks/profile", "banks.profile", .bank, false⟩
  | .changeProfile => ⟨"/banks/profile", "banks.change", .body, false⟩
  | .retain => ⟨"/retain", "notes.retain", .body, true⟩
  | .lookup => ⟨"/lookup", "notes.lookup", .body, false⟩
  | .document .get => ⟨"/docs/get", "docs.get", .object, false⟩
  | .document .put => ⟨"/docs/put", "docs.put", .object, true⟩
  | .document .list => ⟨"/docs/list", "docs.list", .object, false⟩
  | .indexStatus => ⟨"/docs/index-status", "docs.index_status", .object, false⟩
  | .document .history => ⟨"/docs/history", "docs.history", .object, false⟩
  | .feedback => ⟨"/feedback", "feedback.record", .body, false⟩
  | .accounting => ⟨"/accounting", "accounting.summary", .query ["bank", "limit"], false⟩
  | .dream => ⟨"/dream", "dream.run", .object, false⟩
  | .source .index => ⟨"/index", "source.index", .body, false⟩
  | .source .remove => ⟨"/remove", "source.remove", .body, false⟩
  | .source .reconcile => ⟨"/reconcile", "source.reconcile", .body, true⟩
  | .source .coverage => ⟨"/coverage", "source.coverage", .query ["bank", "kind", "project"], false⟩
  | .search => ⟨"/search", "notes.search", .body, false⟩
  | .recall => ⟨"/recall", "notes.recall", .body, false⟩
  | .ask => ⟨"/ask", "notes.ask", .body, false⟩
  | .expand => ⟨"/expand", "notes.expand", .body, false⟩
  | .putEpoch => ⟨"/epochs/put", "epochs.put", .body, false⟩
  | .getEpoch => ⟨"/epochs/get", "epochs.get", .body, false⟩
  | .probe => ⟨"/ghost-probe", "ghost.probe", .body, false⟩

def Route.path (r : Route) := r.describe.path
def Route.command (r : Route) := r.describe.command
def Route.unlimited (r : Route) := r.describe.unlimited
def Route.target (r : Route) (direct : Bool) := if direct then r.command else r.path

def Route.method (r : Route) : String := match r.describe.input with
  | .body | .object => "POST"
  | _ => "GET"

def Route.key (r : Route) := "/" ++ r.method ++ r.path

def table : List Route := [
  .banks, .createBank, .profile, .changeProfile, .retain, .lookup,
  .document .get, .document .put, .document .list, .indexStatus, .document .history,
  .feedback, .accounting, .dream, .source .index, .source .remove, .source .reconcile,
  .source .coverage, .search, .recall, .ask, .expand, .putEpoch, .getEpoch, .probe]

-- A07: one public contract. Every inhabitant must be registered; both
-- wire names must be unique. Check the finite strings at build time too.
theorem complete (r : Route) : r ∈ table := by
  cases r <;> first | decide | (rename_i op; cases op <;> decide)

#guard (table.map Route.key).eraseDups.length == table.length
#guard (table.map Route.command).eraseDups.length == table.length

def ofCommand (name : String) : Option Route := table.find? (·.command == name)
def ofKey (key : String) : Option Route := table.find? (·.key == key)

/-- docs/roadmap.md A07: “one typed application contract”. Every operation
    round-trips through both external identifiers, including same-path GET and
    POST. A duplicate mapping would make at least one direction fail. -/
theorem command_round_trip (r : Route) : ofCommand r.command = some r := by
  cases r <;> first | decide +kernel | (rename_i op; cases op <;> decide +kernel)

theorem wire_round_trip (r : Route) : ofKey r.key = some r := by
  cases r <;> first | decide +kernel | (rename_i op; cases op <;> decide +kernel)

structure Call where
  route : Route
  bank : String
  body : ByteArray

def Call.command (c : Call) := c.route.command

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
  match r.describe.input with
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
  return ⟨r, scope, bytes⟩

def resolve (key bank : String) (raw : ByteArray) : Except String Call := do
  let some route := ofKey key | throw "unknown service route"
  bind route bank raw

/-- docs/source-contract.md, service routes: public method/path selects the
    operation. No query, body or default bank can substitute a local operation.
    Assumes the host passes the registered key and the audited allowlist. -/
theorem bound_command (r : Route) (bank : String) (raw : ByteArray) (c : Call)
    (h : bind r bank raw = .ok c) : c.route = r := by
  unfold bind at h
  cases he : arguments r bank raw with
  | error e => rw [he] at h; cases h
  | ok pair => rw [he] at h; cases h; rfl

theorem registered_only (key bank : String) (raw : ByteArray) (c : Call)
    (h : resolve key bank raw = .ok c) :
    ∃ r ∈ table, r.key = key ∧ c.route = r := by
  unfold resolve ofKey at h
  cases he : table.find? (·.key == key) with
  | none => rw [he] at h; cases h
  | some r =>
    rw [he] at h
    have same := List.find?_some he
    exact ⟨r, List.mem_of_find?_eq_some he, eq_of_beq same, bound_command r bank raw c h⟩

end
end ProspectaSpec.Engine.Routes
