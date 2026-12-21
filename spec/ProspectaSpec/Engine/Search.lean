module
public import ProspectaSpec.Engine.Answer
public import ProspectaSpec.Engine.Sufficiency
public import ProspectaSpec.FFI.Lookup
public import ProspectaSpec.FFI.LookupRequest
public import ProspectaSpec.Lookup.Postgres

namespace ProspectaSpec.Engine.Search
open LeanJson VbmLlm ProspectaSpec.Lookup
@[expose] public section

structure Request where
  bank : String
  questions : List String
  limit : Nat
  own : String
  lo : Cell
  hi : Cell
  excluded : Cell
  superseded : Bool
  scope : Cell
  explain : Bool
  answer : Bool
  model : Cell
  sufficiency : Option Bool
  threshold : Option ExactRat
  decision : Cell
  depth : Option RecallDepth
  config : Compat.Json := .null
  authorization : Array Row := #[]
  exact : Cell := none
  automatic : Bool := false

def alias (raw : Value) (answer : Bool) : Except String Value := do
  let .obj fields := raw | throw "request body must be a JSON object"
  let mut fields := fields
  if !isNull (get raw "metadata_filter") then
    let .obj filters := get raw "metadata_filter" | throw "invalid metadata_filter"
    for (key, value) in filters do
      unless ["kind", "project", "person", "audience_key"].contains key && isNull (lookup fields key) do
        throw "unsupported or duplicate metadata_filter"
      let .str _ := value | throw "invalid metadata_filter"
      fields := (key, value) :: fields
  if answer && isNull (get raw "limit") then fields := ("limit", .num (OpenAI.natNumber 8)) :: fields
  if isNull (get raw "questions") && isNull (get raw "task") then
    let key := if answer then "question" else "query"
    let some q := (str? (get raw key)).or (str? (get raw "query"))
      | throw "query/question or questions is required"
    fields := fields ++ [("questions", .arr [.str q])]
  return .obj fields

def decode (raw : Value) (fallback : String) (answer := false) : Except String Request := do
  let v ← FFI.LookupRequest.normalize raw fallback
  let .arr qs := get v "questions" | throw "missing questions"
  let some bank := str? (get v "bank") | throw "missing bank"
  let some limit := nat? (get v "limit") | throw "missing limit"
  if answer && (qs.length != 1 || limit == 0) then throw "ask requires one question"
  let gate ← match get raw "sufficiency" with
    | .null => pure none
    | .bool b => pure (some b)
    | _ => throw "sufficiency must be true or false"
  let threshold ← match get raw "sufficiency_threshold" with
    | .null => pure none
    | .num n => match Rerank.score n with
      | some t => pure (some t)
      | none => throw "sufficiency_threshold must be in [0,1]"
    | _ => throw "sufficiency_threshold must be in [0,1]"
  let depth := (str? (get raw "depth")).bind RecallDepth.ofString?
  if !isNull (get raw "depth") && depth.isNone then throw "invalid depth"
  let excluded := match get v "excluded_sources" with
    | .arr items => some (pgArray (items.filterMap str?))
    | _ => none
  let scope := get v "scope"
  return ⟨bank, qs.filterMap str?, limit, (str? (get v "own")).getD "",
    str? (get v "date_from"), str? (get v "date_to"), excluded,
    get v "include_superseded" == .bool true, if isNull scope then none else some (jsonText scope),
    get v "explain" == .bool true, answer, str? (get raw "reranker_model"), gate, threshold,
    str? (get raw "decision_model"), depth, .null, #[], none, false⟩

inductive Refusal where
  | unavailable | withheld | unknownBank | denied

def refusal (why : Refusal) (message : String) : Program :=
  let (status, code) := match why with
    | .unavailable => (503, "unavailable")
    | .withheld => (503, "withheld")
    | .unknownBank => (404, "unknown_bank")
    | .denied => (403, "withheld")
  .structured status (jsonText (.obj [("error",.str message),("outcome",.str code),("degraded",.bool true)]))

def close (next : Program) : Program :=
  .sql "ROLLBACK" [] fun receipt =>
    if rollbackConfirmed receipt then next
    else refusal .unavailable "failed to close lookup"

theorem release_requires_close (next : Program) (receipt : Option Result) (released : Reply)
    (resume : Option Result → Program) (step : close next = .sql "ROLLBACK" [] resume)
    (h : resume receipt = .done released) : receipt = some ⟨"ROLLBACK", #[]⟩ := by
  simp [close] at step
  subst resume
  obtain _ | ⟨tag, rows⟩ := receipt
  · contradiction
  simp only at h
  split at h <;> simp_all [refusal, rollbackConfirmed]

def finish (r : Reply) : Program := close (.done r)

def stop (why : Refusal) (message : String) : Program := close (refusal why message)

def beginRead (next : Unit → Program) : Program :=
  .sql "BEGIN" [] fun receipt =>
    if receipt.any (fun r => r.tag == "BEGIN" && r.rows.isEmpty) then next ()
    else refusal .unavailable "failed to begin lookup"

def bankSql := "SELECT bank_id, embedding_dim, COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}'), COALESCE(recall_config::text, '{}') FROM banks WHERE bank_id = $1 FOR SHARE"

/-- Re-evaluate the same SQL scope after untrusted provider latency. An item
    ID alone is not a witness: require identical document, chunk, source, date
    and metadata. Reject the whole result on revision or retraction. -/
def recheckSql := "SELECT count(*)" ++ Postgres.scope ++ r#" AND EXISTS (
 SELECT 1 FROM jsonb_array_elements($2::jsonb) e WHERE m.id::text=e->>0
 AND m.document_id::text=e->>1 AND COALESCE(d.source,'')=e->>2
 AND m.original_chunk=e->>3 AND m.metadata::text=e->>4
 AND m.char_start::text IS NOT DISTINCT FROM (e->>6)
 AND m.char_end::text IS NOT DISTINCT FROM (e->>7)
 AND to_char(COALESCE(d.created_on,d.created_at::date),'YYYY-MM-DD')=e->>5)"#

def witness (row : Row) : Value :=
  .arr ([0,1,2,4,5,6,13,14].map fun i => ((row[i]?.join).map Value.str).getD .null)

/-- P24: “soft-retracting a source immediately hides every derived item
    that references it.” Assumes a truthful snapshot count over distinct
    candidate IDs. No match authorizes a later snapshot. -/
def checkedCount (expected : Nat) (actual : Option Nat) (stale : Program) (next : Unit → Program) :=
  if actual = some expected then next () else stale

theorem checkedCount_result (n : Nat) (actual : Option Nat) (stale : Program) (next : Unit → Program) :
    (actual ≠ some n → checkedCount n actual stale next = stale) ∧
    (actual = some n → checkedCount n actual stale next = next ()) := by
  by_cases h : actual = some n <;> simp [checkedCount, h]

example : (some 2 : Option Nat) ≠ some 8 ∧ (some 8 : Option Nat) = some 8 := by decide

def recheckWith (r : Request) (rows : Array Row) (stale : Program) (next : Unit → Program) : Program :=
  let args : List Cell := [r.bank, jsonText (.arr (rows.toList.map witness)), r.lo, r.hi, r.excluded,
    toString r.superseded, r.scope]
  .sql recheckSql args fun result => match selectRows result with
    | some #[#[some n]] => checkedCount rows.size n.toNat? stale next
    | _ => stale

def recheck (r : Request) (rows : Array Row) : (Unit → Program) → Program :=
  recheckWith r rows (stop .withheld "evidence changed during retrieval")

def guarded (r : Request) (rows : Array Row) : Remote := fun service payload timeout resume =>
  recheck r rows fun _ => close <| .post service payload timeout fun response =>
      beginRead fun _ =>
        .sql bankSql [r.bank] fun info =>
          if selectRows info != some r.authorization then stop .withheld "bank policy changed" else
          recheck r rows fun _ => resume response

def search (r : Request) (q : String) (window : Bool) (dim : Nat) (vector : Cell)
    (next : Array Row → Program) : Program :=
  let params : List Cell := [some r.bank, some q, r.lo, r.hi, r.excluded, some (toString r.superseded), r.scope,
    some (toString (if r.automatic then 50 else if r.answer then max 50 (candidatePool r.limit) else candidatePool r.limit))] ++ (if vector.isSome then [vector] else [])
  let plan := makePlan window q (if vector.isSome then dim else 0)
  let (sql, params) := match r.exact with
    | some terms => if window then (Postgres.render plan, params) else
        (Postgres.renderWithExact plan (if vector.isSome then "$10" else "$9"), params ++ [some terms])
    | none => (Postgres.render plan, params)
  let run := Program.sql sql params fun receipt => match selectRows receipt with
    | some rows => next rows
    | none => stop .unavailable "lookup query failed"
  if vector.isNone then run else
    let configure := fun sql next => Program.sql sql [] fun receipt =>
      if receipt.isSome then next else stop .unavailable "failed to configure search"
    configure "SET LOCAL hnsw.iterative_scan = relaxed_order" (configure "SET LOCAL hnsw.ef_search = 100" run)

def classifySql := "SELECT numnode(websearch_to_tsquery('english', $1)) = 0, numnode(websearch_to_tsquery('simple', $2)) = 0"

def askOne (r : Request) (dim : Nat) (q : String) (next : Mode → Array Row → Bool → Program) : Program :=
  let sql := if r.exact.isSome then classifySql ++ ", numnode(websearch_to_tsquery('simple', $3)) = 0" else classifySql
  let args : List Cell := [some q, some q] ++ (if r.exact.isSome then [r.exact] else [])
  .sql sql args fun result => Id.run do
    let some #[row] := selectRows result | return stop .unavailable "invalid query classification"
    unless row.size == args.length && row.all (fun x => x == some "t" || x == some "f") do
      return stop .unavailable "invalid query classification"
    -- db/queries.py:_stage1_mode: exact terms can carry searchable words even
    -- when the natural-language query itself is a stop word or punctuation.
    let mode := if row[2]?.join == some "f" then Mode.text else
      classify (row[0]?.join == some "t") (row[1]?.join == some "t") (r.lo.isSome || r.hi.isSome)
    let next := next mode
    match mode with
    | .skip => return next #[] false
    | .window => return search r q true dim none (fun v => next v false)
    | .text =>
      let resume := fun (vectors : Option (List String)) =>
        let vector := vectors.bind List.head?
        search r q false dim vector (fun v => next v vector.isNone)
      if !r.automatic then return .embed [q] dim resume
      return close <| .embed [q] dim fun vectors =>
          beginRead fun _ =>
            .sql bankSql [r.bank] fun info =>
              if selectRows info == some r.authorization then resume vectors
              else stop .withheld "bank policy changed"

structure Selection where
  hits : List Hit
  rows : Array Row
  fallback : Option Rerank.Fallback := none
  degraded : Bool := false

/-- The same ordered candidate list and score cut feed explicit search and
    paired evaluation. Apply the caller's display limit only after ranking. -/
def rank (r : Request) (q : String) (rows : Array Row) (failed : Bool)
    (next : List Hit → Selection → Program) : Program := Id.run do
  let some hits := FFI.Lookup.hits rows | return stop .unavailable "invalid retrieval result"
  if r.limit == 0 then return next hits ⟨hits, rows, none, failed⟩
  let initial := distinctFrom [] hits
  return Rerank.run (guarded r rows) r.config r.model r.depth q initial fun ranked fallback =>
    next initial ⟨ranked, rows, fallback, failed⟩

def retrieveWithMode (r : Request) (dim : Nat) (q : String) (next : Mode → Selection → Program) : Program :=
  askOne r dim q fun mode rows failed => rank r q rows failed fun _ s =>
    next mode (if r.limit == 0 then s else {s with hits := s.hits.take r.limit})

def retrieve (r : Request) (dim : Nat) (q : String) (next : Selection → Program) : Program :=
  retrieveWithMode r dim q (fun _ => next)

def trace (s : Selection) : List (String × Value) :=
  match s.fallback with
  | none => []
  | some reason => [("fallback_reason", .str reason.code)]

def question (r : Request) (q : String) (s : Selection) (ran := true) : Value :=
  match FFI.Lookup.question q s.hits s.hits.length r.explain ran with
  | .obj fields => .obj (fields ++ trace s)
  | other => other

structure Answered where
  selection : Selection
  verdict : Sufficiency.Verdict
  retried : Bool
  outcome : Answer.Outcome

def Answered.wire (a : Answered) (r : Request) (q : String) : Value :=
  let info : List (String × Value) := [("sufficient", (a.verdict.sufficient.map Value.bool).getD .null),
    ("gate", a.verdict.gate), ("retried", .bool a.retried), ("results", .arr [question r q a.selection])]
  -- A more specific synthesis failure must not hide a simultaneous outage.
  let partialSearch := if a.selection.degraded then [("semantic_degraded", Value.bool true)] else []
  .obj (info ++ trace a.selection ++ a.outcome.fields ++ partialSearch)

def answer (r : Request) (q : String) (s : Selection) (v : Sufficiency.Verdict) (retried : Bool)
    (next : Answered → Program) : Program :=
  Answer.synthesize (guarded r s.rows) q s.hits s.degraded fun outcome => next ⟨s,v,retried,outcome⟩

/-- Memory.ask: under the threshold, ONE deep retry without a date window.
    The same exclusions, bank, metadata scope and supersession rule still apply. -/
def broaden (r : Request) : Request :=
  {r with lo := none, hi := none, limit := 2 * r.limit, depth := some .deep}

def combine (first second : Selection) : Selection := Id.run do
  let mut rows := first.rows
  for row in second.rows do
    unless rows.any (fun old => old[0]? == row[0]?) do rows := rows.push row
  return ⟨distinctFrom [] (first.hits ++ second.hits), rows, first.fallback.or second.fallback,
    first.degraded || second.degraded⟩

def respondAnswer (r : Request) (dim : Nat) (q : String) (s : Selection)
    (next : Answered → Program) : Program := Id.run do
  let cfg := r.config.getObjValD "stage3_sufficiency"
  let enabled := r.sufficiency.getD (cfg.getObjValD "enabled" == .bool true)
  if !enabled || s.hits.isEmpty then return answer r q s {} false next
  let model := r.decision.or (((r.config.getObjValD "models").getObjValD "decision_model").getStr?.toOption)
  let bankThreshold := (FFI.Codec.decodeExactRat (cfg.getObjValD "threshold")).toOption
  let threshold := (r.threshold.or bankThreshold).getD Stages.defaultStage3Threshold
  let judge := fun request (selection : Selection) =>
    Sufficiency.judge (guarded request selection.rows) model threshold q selection.hits
  return judge r s fun verdict =>
    if verdict.sufficient != some false then answer r q s verdict false next else
    let wider := broaden r
    retrieve wider dim q fun more =>
      let joined := combine s more
      -- A first-pass hit may have changed while reranking the wider pool.
      recheck wider joined.rows fun _ =>
        judge wider joined fun finalVerdict => answer wider q joined finalVerdict true next

inductive Outcome where
  | skipped | empty | evidence | incomplete | partialEvidence
  deriving DecidableEq

def Outcome.code : Outcome → String
  | .skipped => "skipped"
  | .empty => "empty"
  | .evidence => "evidence"
  | .incomplete => "incomplete"
  | .partialEvidence => "partial"

/-- Quality of the selected evidence (after ranking), not of the raw pool.
    Keep embedding loss separate from loss of reranking. A date window can
    complete successfully without either provider. -/
structure Report where
  searched : Bool := false
  found : Bool := false
  semanticMissing : Bool := false
  rerank : Option Rerank.Fallback := none

def Report.add (a : Report) (mode : Mode) (s : Selection) : Report :=
  ⟨a.searched || mode != .skip, a.found || !s.hits.isEmpty,
    a.semanticMissing || s.degraded, a.rerank.or s.fallback⟩

def Report.degraded (a : Report) := a.semanticMissing || a.rerank.isSome

def Report.outcome (a : Report) : Outcome :=
  if a.degraded then (if a.found then .partialEvidence else .incomplete)
  else if a.found then .evidence else if a.searched then .empty else .skipped

theorem clean_empty_iff (a : Report) : a.outcome = .empty ↔
    a.searched = true ∧ a.found = false ∧ a.semanticMissing = false ∧ a.rerank = none := by
  obtain ⟨searched,found,missing,ranker⟩ := a
  cases searched <;> cases found <;> cases missing <;> cases ranker <;> simp [Report.outcome, Report.degraded]

theorem degradation_survives (a : Report) (mode : Mode) (s : Selection) :
    (a.add mode s).degraded = (a.degraded || s.degraded || s.fallback.isSome) := by
  simp [Report.add, Report.degraded, Bool.or_assoc, Bool.or_left_comm, Bool.or_comm]

def Report.reasons (a : Report) : List String :=
  (if a.semanticMissing then [Answer.Failure.semantic.code] else []) ++ a.rerank.toList.map (·.code)

def Report.fields (a : Report) : List (String × Value) :=
  [("outcome",.str a.outcome.code),("degraded",.bool a.degraded),
    ("semantic_degraded",.bool a.semanticMissing)] ++ match a.reasons with
    | [] => []
    | first :: _ => [("reason",.str first)]

def group (r : Request) (q : String) (mode : Mode) (s : Selection) : Value :=
  let report := Report.add {} mode s
  if r.limit == 0 then FFI.Lookup.task q r.own (r.lo.getD "") (r.hi.getD "") s.hits report.reasons else
  let name := match mode with | .skip => "skip" | .window => "window" | .text => "text"
  match question r q s (mode != .skip) with
  | .obj fields => .obj ([("mode",.str name)] ++ report.fields ++ fields)
  | other => other

def results (r : Request) (values : Array Value) (report : Report) : Program :=
  let base := if r.limit == 0 then values[0]?.getD .null else .obj [("results", .arr values.toList)]
  match base with
  | .obj fields => finish ⟨200,jsonText (.obj (report.fields ++ fields))⟩
  | _ => stop .unavailable "invalid search response"

def questions (r : Request) (dim : Nat) : List String → Array Value → Report → List (Array Row) → Program
  | [], acc, report, prior =>
    -- A provider call for a later question can invalidate an earlier answer.
    prior.foldr (fun rows rest => recheck r rows (fun _ => rest)) (results r acc report)
  | q :: qs, acc, report, prior =>
    retrieveWithMode r dim q fun mode s =>
      -- `decode` requires exactly one question for ask. Never serialize an
      -- answer for a malformed batch or bypass revalidation of earlier rows.
      if r.answer then
        if !qs.isEmpty || !acc.isEmpty || !prior.isEmpty then finish (failure "ask requires one question" 400)
        else respondAnswer r dim q s fun a => finish ⟨200, jsonText (a.wire r q)⟩
      else
        let earlier := if qs.isEmpty || s.rows.isEmpty then prior else s.rows :: prior
        questions r dim qs (acc.push (group r q mode s)) (report.add mode s) earlier

/-- No provider or evidence query before authorization. Recheck the bank after
    provider calls that temporarily release the shared lock. -/
def standard (r : Request) (dim : Nat) := questions r dim r.questions #[] {} []

def authorize (r : Request) (profile config : String) (dim : Nat)
    (next : Request → Nat → Program := standard) : Program :=
  if FFI.ProfilePolicy.recallAllowed profile config then next r dim
  else
    let reason := if profile == "staging" then "" else " (recall_allowed=false)"
    stop .denied s!"{profile} bank cannot be queried for recall{reason}: {r.bank}"

def withBank (r : Request) (next : Request → Nat → Program) : Program :=
  beginRead fun _ =>
  .sql bankSql [r.bank] fun result => Id.run do
    let unavailable := stop .unavailable "bank configuration unavailable"
    let some rows := selectRows result | return unavailable
    if rows.isEmpty then return stop .unknownBank (Banks.missing r.bank).body
    let #[#[some bank, some raw, some profile, some config, some stored]] := rows | return unavailable
    let some dim := raw.toNat? | return unavailable
    if bank != r.bank || dim == 0 || dim > 2147483647 then return unavailable
    let .ok cfg := Compat.Json.parse stored | return unavailable
    return authorize {r with config := cfg, authorization := rows} profile config dim next

def run (r : Request) : Program := withBank r standard

end
end ProspectaSpec.Engine.Search
