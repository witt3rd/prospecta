module
public import ProspectaSpec.Engine.Banks
public import ProspectaSpec.Engine.Ledger

namespace ProspectaSpec.Engine.Stats
open LeanJson.Compat (Json)
@[expose] public section

-- The six counters from db/queries.py:stats at a22e45f. Only these fixed
-- identifiers enter SQL; every counter and the ledger use the same selector.
def tables := ["banks", "documents", "memory_items", "retain_events", "recall_events", "sweep_passes"]

def sql := "SELECT " ++ String.intercalate "," (tables.map fun t =>
  "(SELECT count(*) FROM " ++ t ++ " WHERE ($1::text IS NULL OR bank_id=$1))") ++
  ", (SELECT profile FROM banks WHERE bank_id=$1), (SELECT profile_config::text FROM banks WHERE bank_id=$1)"

def selector (bank : String) (bankOnly : Bool) : Cell := if bankOnly then some bank else none

theorem global_iff (bank : String) (bankOnly : Bool) :
    selector bank bankOnly = none ↔ bankOnly = false := by cases bankOnly <;> simp [selector]

abbrev Fields := List (String × Json)

def decode (bank : String) (bankOnly : Bool) (row : Row) : Option Fields := do
  guard (row.size == tables.length + 2)
  let counts ← (tables.zip row.toList).mapM fun (key,raw) => do
    let n ← raw.bind String.toNat?
    return (key, Json.num ⟨n,0⟩)
  let profile ← if bankOnly then Banks.profileFields (← row[tables.length]?.join) (← row[tables.length+1]?.join)
    else some []
  return [("bank",.str bank),("bank_only",.bool bankOnly),("counters",.mkObj counts)] ++ profile

def run (bank : String) (bankOnly accounting : Bool) : Program := transaction fun finish =>
  let scope := selector bank bankOnly
  let bad := failure "invalid stats receipt"
  query "SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY" [] "stats snapshot failed" (fun _ =>
    query sql [scope] "counter query failed" (fun r => Id.run do
      let #[row] := r.rows | return finish bad
      if bankOnly && row[0]? == some (some "0") then return finish (Banks.missing bank)
      let some fields := decode bank bankOnly row | return finish bad
      if !accounting then return finish (ok (.mkObj fields))
      return query (FFI.Feedback.sql true) [scope,"50"] "accounting query failed" (fun result => Id.run do
        unless result.rows.all (·.size == 18) do return finish bad
        let .ok envelope := Json.parse (FFI.Feedback.summary result.rows) | return finish bad
        let .ok totals := envelope.getObjVal? "accounting" | return finish bad
        return finish (ok (.mkObj (("accounting",totals) :: fields)))) finish) finish) finish
end
end ProspectaSpec.Engine.Stats
