module
public import ProspectaSpec.Engine.SourceSync
public import VbmLlm.OpenAI.Request
public import ProspectaSpec.Engine.SourceCoverage

namespace ProspectaSpec.Engine.Sources
open LeanJson VbmLlm SourceContract
@[expose] public section

inductive ActionRequest where
  | check
  | one (ref : Ref) (remove : Bool)
  | all (kind : String)
  | reconcile (refs : List Value)
  | coverage (kind project : Cell)

structure Request where
  bank : String
  concurrency : Option Nat
  action : ActionRequest

def actionOf (op : String) (v : Value) : Except String ActionRequest := do
  match op with
  | "source.check" => return .check
  | "source.coverage" =>
    for k in ["kind", "project"] do
      unless isNull (get v k) || (text v k).isSome do throw "invalid coverage filter"
    return .coverage (text v "kind") (text v "project")
  | "source.reconcile" =>
    let .arr (first :: rest) := get v "references" | throw "references must be a non-empty list"
    return .reconcile (first :: rest)
  | "source.index" =>
    let some kind := nonempty v "kind" | throw "kind is required (string)"
    match get v "reindex" with
    | .bool true => return .all kind
    | .null | .bool false => return .one (← reference v) false
    | _ => throw "reindex must be true or false"
  | "source.remove" => return .one (← reference v) true
  | _ => throw "unknown source command"

def decode (op bank : String) (v : Value) : Except String Request := do
  let .obj _ := v | throw "request body must be a JSON object"
  unless isValidBankId bank do throw "invalid configured bank"
  for key in ["bank", "bank_id"] do
    if !isNull (get v key) && text v key != some bank then throw "source bank is fixed by the host"
  let c := get v "concurrency"
  let count := nat? c
  unless isNull c || count.any (fun n => n ≥ 1 && n ≤ maxIndexConcurrency) do
    throw "concurrency must be an integer 1..32"
  return ⟨bank, count, ← actionOf op v⟩

def batchReply (kind : Cell) (refs : List Value) (receipts : Array Row) : Reply := Id.run do
  if receipts.size != refs.length then return failure "incomplete source job receipts" 503
  let mut statuses := #[]
  let mut errors := #[]
  for (v, i) in refs.zipIdx do
    let row := receipts[i]!
    let outcome := do
      let #[some "ok", some raw] := row | none
      let .ok item := parseFast raw.toUTF8 | none
      text item "status"
    match outcome with
    | some s => statuses := statuses.push s
    | none =>
      let msg := match reference v with
        | .error e => e
        | .ok _ => "source synchronization failed"
      errors := errors.push (Value.obj [("reference",v), ("error",.str msg)])
  let counts := ["indexed", "unchanged", "removed", "absent"].map fun k =>
    (k, Value.num (OpenAI.natNumber (statuses.toList.count k)))
  let extra := match kind with
    | none => [("unreadable", Value.arr errors.toList)]
    | some k => [("kind", Value.str k)] ++ (if errors.isEmpty then [] else [("unreadable", Value.arr errors.toList)])
  return ⟨200, jsonText (.obj (counts ++ extra))⟩

def batch (view bank : String) (workers : Nat) (kind : Cell) (refs : List Value) : Program :=
  let jobs := refs.map fun v => match reference v with
    | .error e => Program.done (failure e 400)
    | .ok ref => sync view bank ref
  if jobs.isEmpty then .done (batchReply kind [] #[]) else
    .parallel jobs.toArray workers 0 (fun rows => .done (batchReply kind refs rows))

def check (cfg : SourceConfig) (view : String) : Program :=
  let ready := query ("SELECT * FROM (" ++ view ++ ") s LIMIT 0") [] "source view is not readable or castable"
      (fun _ => .done (ok (.mkObj [("configured", .bool true)])))
  cfg.views.foldr (fun v next =>
    let name := cfg.schema ++ "." ++ v
    let qualified := "\"" ++ cfg.schema ++ "\".\"" ++ v ++ "\""
    query "SELECT attname FROM pg_attribute WHERE attrelid=to_regclass($1) AND attnum>0 AND NOT attisdropped"
      [qualified] "cannot read source catalog" fun result =>
        let columns := result.rows.toList.filterMap fun row => row[0]?.join
        let missing := sourceColumns.filter (!columns.contains ·)
        if columns.isEmpty then .done (failure ("source view " ++ name ++ " does not exist") 409)
        else if !missing.isEmpty then .done (failure ("source view " ++ name ++ " lacks columns: " ++ String.intercalate ", " missing) 409)
        else next) ready

def dispatch (cfg : SourceConfig) (view : String) (r : Request) (workers : Nat) : Program :=
  match r.action with
  | .check => check cfg view
  | .one ref remove => sync view r.bank ref remove
  | .reconcile refs => batch view r.bank workers none refs
  | .coverage kind project => coverage view r.bank kind project
  | .all kind =>
    let sql := "SELECT record_id FROM (" ++ view ++ ") s WHERE kind=$2 UNION SELECT record_id FROM source_refs WHERE bank_id=$1 AND kind=$2 ORDER BY record_id"
    query sql [r.bank,kind] "failed to enumerate references" fun result => Id.run do
      let some refs := result.rows.toList.mapM (fun row => do
        let id ← row[0]?.join
        return Ref.wire ⟨kind,id,none⟩) | return .done (failure "invalid source id")
      return batch view r.bank workers kind refs

def run (r : Request) : Program := .sources fun schema views concurrency =>
  let workers := r.concurrency.getD (clampConcurrency (concurrency.toInt?.getD (Int.ofNat defaultIndexConcurrency)))
  match sourceConfigFromEnv schema (views.splitOn ",") with
  | none => match r.action with
    | .check => .done (ok (.mkObj [("configured",.bool false)]))
    | _ => .done (failure "no source configured (set PROSPECTA_SOURCE_SCHEMA)" 409)
  | some (.error e) => .done (failure e.toString 409)
  | some (.ok config) => match projection config with
    | .error e => .done (failure e.toString 409)
    | .ok view => dispatch config view r workers

end
end ProspectaSpec.Engine.Sources
