module
public import ProspectaSpec.Engine.Notes
public import ProspectaSpec.FFI.Lookup
public import ProspectaSpec.FFI.LookupRequest
public import ProspectaSpec.Lookup.Postgres

namespace ProspectaSpec.Engine.Search
open LeanJson VbmLlm ProspectaSpec.Lookup
@[expose] public section

structure Request where
  bank : String
  fallback : String
  questions : List String
  limit : Nat
  own : String
  lo : Cell
  hi : Cell
  excluded : Cell
  superseded : Bool
  scope : Cell
  explain : Bool

def decode (raw : Value) (fallback : String) : Except String Request := do
  let v ← FFI.LookupRequest.normalize raw fallback
  let .arr qs := get v "questions" | throw "missing questions"
  let some bank := str? (get v "bank") | throw "missing bank"
  let some limit := nat? (get v "limit") | throw "missing limit"
  let excluded := match get v "excluded_sources" with
    | .arr items => some (pgArray (items.filterMap str?))
    | _ => none
  let scope := get v "scope"
  return ⟨bank, fallback, qs.filterMap str?, limit, (str? (get v "own")).getD "",
    str? (get v "date_from"), str? (get v "date_to"), excluded,
    get v "include_superseded" == .bool true, if isNull scope then none else some (jsonText scope),
    get v "explain" == .bool true⟩

def finish (r : Reply) : Program :=
  query "ROLLBACK" [] "failed to close lookup" fun _ => .done r

def render (r : Request) (q : String) (rows : Array Row) (next : Value → Program) : Program :=
  match FFI.Lookup.renderValue rows #[q, r.own, r.lo.getD "", r.hi.getD ""] r.limit r.explain with
  | none => finish (failure "invalid retrieval result")
  | some v => next v

def search (r : Request) (q : String) (window : Bool) (dim : Nat) (vector : Cell)
    (next : Value → Program) : Program :=
  let params : List Cell := [some r.bank, some q, r.lo, r.hi, r.excluded, some (toString r.superseded), r.scope,
    some (toString (candidatePool r.limit))] ++ (if vector.isSome then [vector] else [])
  let sql := Postgres.render (makePlan window q (if vector.isSome then dim else 0))
  let run := query sql params "lookup query failed" (fun rows => render r q rows.rows next) finish
  if vector.isNone then run else
    query "SET LOCAL hnsw.iterative_scan = relaxed_order" [] "failed to configure search" (fun _ =>
      query "SET LOCAL hnsw.ef_search = 100" [] "failed to configure search" (fun _ => run) finish) finish

def classifySql := "SELECT numnode(websearch_to_tsquery('english', $1)) = 0, numnode(websearch_to_tsquery('simple', $2)) = 0"

def askOne (r : Request) (dim : Nat) (q : String) (next : Value → Bool → Program) : Program :=
  query classifySql [q, q] "failed to classify stage1 query" (fun result => Id.run do
    let #[#[some stem, some simple]] := result.rows | return finish (failure "invalid query classification")
    unless ["t", "f"].contains stem && ["t", "f"].contains simple do
      return finish (failure "invalid query classification")
    let mode := classify (stem == "t") (simple == "t") (r.lo.isSome || r.hi.isSome)
    match mode with
    | .skip => return render r q #[] (fun v => next v false)
    | .window => return search r q true dim none (fun v => next v false)
    | .text =>
      return .embed [q] dim (fun vectors =>
        let vector := vectors.bind List.head?
        search r q false dim vector (fun v => next v vector.isNone))) finish

def results (r : Request) (values : Array Value) (degraded : Bool) : Program :=
  let base := if r.limit == 0 then values[0]?.getD .null else .obj [("results", .arr values.toList)]
  let output := match base with
    | .obj fields => if degraded then Value.obj (fields ++ [("degraded", .bool true),
        ("reason", .str "semantic_unavailable")]) else base
    | _ => base
  finish ⟨200, jsonText output⟩

def questions (r : Request) (dim : Option Nat) : List String → Array Value → Bool → Program
  | [], acc, degraded => results r acc degraded
  | q :: qs, acc, degraded =>
    let next := fun v failed => questions r dim qs (acc.push v) (degraded || failed)
    match dim with
    | none => render r q #[] (fun v => next v false)
    | some width => askOne r width q next

/-- No provider or evidence query before authorization. The shared row lock
    prevents a concurrent profile change between checking and using the bank. -/
def authorize (r : Request) (profile config : String) (dim : Nat) : Program :=
  if FFI.ProfilePolicy.recallAllowed profile config then questions r (some dim) r.questions #[] false
  else
    let reason := if profile == "staging" then "" else " (recall_allowed=false)"
    finish (failure s!"{profile} bank cannot be queried for recall{reason}: {r.bank}" 403)

def run (r : Request) : Program :=
  query "BEGIN" [] "failed to begin lookup" fun _ =>
  .sql "SELECT bank_id, embedding_dim, COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') FROM banks WHERE bank_id = $1 FOR SHARE" [r.bank] fun result => Id.run do
    let unavailable := finish (failure "bank configuration unavailable" 503)
    let some info := result | return unavailable
    if info.rows.isEmpty then
      if r.bank != r.fallback then return finish (Banks.missing r.bank)
      return questions r none r.questions #[] false
    let #[#[some bank, some raw, some profile, some config]] := info.rows | return unavailable
    let some dim := raw.toNat? | return unavailable
    if bank != r.bank || dim == 0 || dim > 2147483647 then return unavailable
    return authorize r profile config dim

end
end ProspectaSpec.Engine.Search
