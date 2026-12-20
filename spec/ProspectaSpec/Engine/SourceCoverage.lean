module
public import ProspectaSpec.Engine.SourceRows
public import Std.Data.HashMap
public import Std.Data.HashSet

namespace ProspectaSpec.Engine.Sources
open SourceContract
open LeanJson.Compat (Json)
@[expose] public section

/-- One snapshot of host and derived revisions. Do not load the body column
    or send any evidence to providers to compute coverage. -/
def coverageSql (view : String) :=
  "WITH h AS (SELECT * FROM (" ++ view ++ ") v WHERE ($2::text IS NULL OR kind=$2)
     AND ($3::text IS NULL OR project=$3)),
   r AS (SELECT r.*, d.id IS NOT NULL AS bound FROM source_refs r LEFT JOIN documents d ON " ++ anchorValid ++ "
     WHERE r.bank_id=$1 AND ($2 IS NULL OR r.kind=$2) AND ($3 IS NULL OR r.project=$3))
   SELECT COALESCE(h.kind,r.kind), COALESCE(h.record_id,r.record_id), h.revision,
    h.title,NULL::text,h.person,CASE WHEN h.kind IS NULL THEN r.project ELSE h.project END,to_char(h.created_date,'YYYY-MM-DD'),
    h.audience_key,h.deleted_at,r.revision,h.kind IS NULL,r.bound
   FROM h FULL JOIN r USING (kind,record_id)
   ORDER BY h.created_date ASC NULLS LAST,h.record_id COLLATE \"C\""

structure Bucket where
  host : List (HostRow × Option String) := []
  derived : List (String × String × Option String) := []
  indexedRev : Std.HashMap String String := {}
  want : Std.HashMap String String := {}

abbrev Group := String × Option String

def bucketJson (key : Group) (b : Bucket) : Json :=
  let host := b.host.mergeSort fun x y => decide (x.1.recordId ≤ y.1.recordId)
  let extra := b.derived.mergeSort fun x y => decide (x.1 ≤ y.1)
  let c := tallyCoverage key.1 key.2 host extra
  let detail := fun (id : String) =>
    let wanted := (b.want[id]?.toList.map fun rev => ("revision", Json.str rev))
    let indexed := (b.indexedRev[id]?.toList.map fun rev => ("indexed_revision", Json.str rev))
    Json.mkObj (("record_id", Json.str id) :: wanted ++ indexed)
  Json.mkObj [("kind",.str key.1), ("project",FFI.ProfilePolicy.optStrJson key.2),
    ("live",.num c.live), ("indexed",.num c.indexed), ("missing",.arr (c.missing.map detail).toArray),
    ("stale",.arr (c.stale.map detail).toArray), ("orphaned",.arr (c.orphaned.map detail).toArray)]

def summarize (kind project : Cell) (rows : Array Row) : Except String Reply := do
  let mut groups : Std.HashMap Group Bucket := {}
  let mut pieces : Std.HashMap (String × String × String) (List Record) := {}
  let mut unmatched := #[]
  let mut seen : Std.HashSet (String × String) := {}
  for row in rows do
    let #[some k,some id,_,_,_,_,p,_,_,_,indexedRev,some missing,bound] := row | throw "invalid coverage row"
    unless kind.all (· == k) && project.all (fun filter => p == some filter) &&
        !k.isEmpty && !id.isEmpty && (missing == "t" || missing == "f") do throw "invalid coverage scope"
    unless bound == (if indexedRev.isSome then some "t" else none) do throw "invalid source binding"
    if seen.contains (k,id) then throw "duplicate source identity"
    seen := seen.insert (k,id)
    let key := (k,p)
    let mut b := groups.getD key {}
    if let some rev := indexedRev then b := {b with indexedRev := b.indexedRev.insert id rev}
    if missing == "t" then
      let some rev := indexedRev | throw "missing derived revision"
      unmatched := unmatched.push (key,id,rev)
    else
      let some r := readRow (row.extract 0 10) | throw "invalid host row"
      let h : HostRow := ⟨k,p,id,r.revision,r.deleted⟩
      b := {b with host := (h,indexedRev) :: b.host}
      if !r.deleted then
        b := {b with want := b.want.insert id r.revision}
        if let (some group, some title) := (p,r.title) then
          let g := (k,group,title)
          pieces := pieces.insert g (r :: pieces.getD g [])
    groups := groups.insert key b
  for (key,id,indexedRev) in unmatched do
    let mut b := groups.getD key {}
    let mut current := none
    if let some (p,t) := document? id then
      let parts := (pieces.getD (key.1,p,t) []).reverse
      if let some r ← grouped ⟨key.1,id,some (p,t)⟩ p t parts then
        current := some r.revision
        b := {b with want := b.want.insert id r.revision}
    groups := groups.insert key {b with derived := (id,indexedRev,current) :: b.derived}
  if let some k := kind then
    if groups.isEmpty then groups := groups.insert (k,project) {}
  let sorted := groups.toList.mergeSort fun a b =>
    if a.1.1 == b.1.1 then decide (a.1.2.getD "" ≤ b.1.2.getD "") else decide (a.1.1 ≤ b.1.1)
  return ok (Json.mkObj [("outcome",.str (if rows.isEmpty then "empty" else "reported")),
    ("coverage", .arr (sorted.map fun (key,b) => bucketJson key b).toArray)])

def coverage (view bank : String) (kind project : Cell) : Program :=
  query (coverageSql view) [bank,kind,project] "coverage read failed" fun r =>
    match selectRows (some r) with
    | none => .done (failure "invalid coverage receipt" 503)
    | some rows => match summarize kind project rows with
      | .error e => .done (failure e 409)
      | .ok result => .done result

end
end ProspectaSpec.Engine.Sources
