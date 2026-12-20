module
public import ProspectaSpec.Engine.SourceSync
public import ProspectaSpec.Engine.Routes
public import ProspectaSpec.Engine.Configuration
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

def actionOf (op : Option Routes.Source) (v : Value) : Except String ActionRequest := do
  match op with
  | none => return .check
  | some .coverage =>
    for k in ["kind", "project"] do
      unless isNull (get v k) || (text v k).isSome do throw "invalid coverage filter"
    return .coverage (text v "kind") (text v "project")
  | some .reconcile =>
    let .arr (first :: rest) := get v "references" | throw "references must be a non-empty list"
    return .reconcile (first :: rest)
  | some .index =>
    let some kind := nonempty v "kind" | throw "kind is required (string)"
    match get v "reindex" with
    | .bool true => return .all kind
    | .null | .bool false => return .one (← reference v) false
    | _ => throw "reindex must be true or false"
  | some .remove => return .one (← reference v) true

def decode (op : Option Routes.Source) (bank : String) (v : Value) : Except String Request := do
  let .obj _ := v | throw "request body must be a JSON object"
  unless isValidBankId bank do throw "invalid configured bank"
  for key in ["bank", "bank_id"] do
    if !isNull (get v key) && text v key != some bank then throw "source bank is fixed by the host"
  let c := get v "concurrency"
  let count := nat? c
  unless isNull c || count.any (fun n => n ≥ 1 && n ≤ maxIndexConcurrency) do
    throw "concurrency must be an integer 1..32"
  return ⟨bank, count, ← actionOf op v⟩

/-- Parallel workers return the engine's own canonical reply bytes, not
    arbitrary client JSON. Rebind each result to its requested slot. -/
def decodeOutcome (raw : String) : Option Outcome := do
  let .ok item := parseFast raw.toUTF8 | none
  match ← text item "status" with
  | "indexed" => return .indexed (← text item "revision") (← nat? (get item "items"))
  | "unchanged" => return .unchanged (← text item "revision")
  | "removed" => return .removed (← text item "revision")
  | "absent" => return .absent
  | _ => none

def accept (ref : Ref) (raw : String) : Option Outcome := do
  let some outcome := decodeOutcome raw | none
  if raw = (reply ref outcome).body then some outcome else none

theorem accepted_bound (ref : Ref) (raw : String) (outcome : Outcome)
    (h : accept ref raw = some outcome) : raw = (reply ref outcome).body := by
  unfold accept at h
  split at h <;> simp_all

def worker (v : Value) (row : Row) : Option Outcome := do
  let #[some "ok", some raw] := row | none
  accept (← (reference v).toOption) raw

theorem failed_worker_rejected (v : Value) (body : Cell) :
    worker v #[some "failed",body] = none := rfl

inductive Batch where
  | empty | complete | incomplete | unavailable
  deriving DecidableEq

def classify (successes failures : Nat) : Batch :=
  if failures == 0 then (if successes == 0 then .empty else .complete)
  else if successes == 0 then .unavailable else .incomplete

theorem complete_iff (successes failures : Nat) :
    classify successes failures = .complete ↔ successes ≠ 0 ∧ failures = 0 := by
  by_cases h : failures = 0 <;> by_cases k : successes = 0 <;> simp [classify, h, k]

def batchReply (kind : Cell) (refs : List Value) (receipts : Array Row) : Reply := Id.run do
  if receipts.size != refs.length then return failure "incomplete source job receipts" 503
  let mut statuses := #[]
  let mut errors := #[]
  for (v, i) in refs.zipIdx do
    match worker v receipts[i]! with
    | some outcome => statuses := statuses.push outcome.fields.1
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
  let result := match classify statuses.size errors.size with
    | .complete => "complete"
    | .empty => "empty"
    | .incomplete => "partial"
    | .unavailable => "unavailable"
  return ⟨200, jsonText (.obj (("outcome", .str result) :: counts ++ extra))⟩

def batch (view bank : String) (workers : Nat) (kind : Cell) (refs : List Value) : Program :=
  let jobs := refs.map fun v => match reference v with
    | .error e => Program.done (failure e 400)
    | .ok ref => sync view bank ref
  if jobs.isEmpty then .done (batchReply kind [] #[]) else
    .parallel jobs.toArray workers 0 (fun rows => .done (batchReply kind refs rows))

def check (cfg : SourceConfig) (view : String) : Program :=
  let ready := query ("SELECT * FROM (" ++ view ++ ") s LIMIT 0") [] "source view is not readable or castable"
      (fun r => if selectRows (some r) == some #[] then .done (ok (.mkObj [("configured", .bool true)]))
        else .done (failure "invalid source view receipt"))
  cfg.views.foldr (fun v next =>
    let name := cfg.schema ++ "." ++ v
    let qualified := "\"" ++ cfg.schema ++ "\".\"" ++ v ++ "\""
    query "SELECT attname FROM pg_attribute WHERE attrelid=to_regclass($1) AND attnum>0 AND NOT attisdropped"
      [qualified] "cannot read source catalog" fun result => Id.run do
        let some rows := selectRows (some result) | return .done (failure "invalid source catalog receipt")
        let some columns := rows.toList.mapM (fun row => row[0]?.join) | return .done (failure "invalid source catalog column")
        let missing := sourceColumns.filter (!columns.contains ·)
        return if columns.isEmpty then .done (failure ("source view " ++ name ++ " does not exist") 409)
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
      let some rows := selectRows (some result) | return .done (failure "invalid source enumeration" 503)
      let some refs := rows.toList.mapM (fun row => do
        let #[some id] := row | none
        guard (!id.isEmpty)
        return Ref.wire ⟨kind,id,none⟩) | return .done (failure "invalid source id")
      return batch view r.bank workers kind refs

def run (r : Request) (inputs : Configuration.SourceInputs) : Program :=
  let workers := r.concurrency.getD inputs.workers
  match inputs.config with
  | none => match r.action with
    | .check => .done (ok (.mkObj [("configured",.bool false)]))
    | _ => .done (failure s!"no source configured (set {Configuration.sourceSchema.name})" 409)
  | some (.error e) => .done (failure e.toString 409)
  | some (.ok config) => match projection config with
    | .error e => .done (failure e.toString 409)
    | .ok view => dispatch config view r workers

end
end ProspectaSpec.Engine.Sources
