import ProspectaSpec.FFI.Engine

open ProspectaSpec Engine Expansion LeanJson VbmLlm

-- Exercise the production join and final release with synthetic worker and SQL
-- receipts. A failed slot deliberately carries a perfectly usable body.
def policy : Array Row := #[#["trial", "3", "task_domain", "{}", "{}"]]
def blank := r#"{"items":[],"fallbacks":[]}"#
def found := r#"{"items":[[["item","document","fixture",null,"Copper lantern","{}","2024-05-03",null,null,"1","0.7",null,null,"3","17"],0.9]],"fallbacks":[]}"#

def plan : Except String Plan := do
  let input ← Expansion.decode (.obj [("prompt",.str "lamp"),("gate",.bool false)]) "trial"
  let base := { input.base with authorization := policy, config := Compat.Json.mkObj [] }
  options input base 3 ⟨2026,4,15⟩

def join (p : Plan) (rows : Array Row) : Program :=
  joined p (List.replicate rows.size {query := "lamp"}) [] rows

def sql (p : Program) (expected : String) (rows : Array Row := #[]) : Except String Program := do
  let .sql query _ next := p | throw s!"missing SQL: {expected}"
  unless query.contains expected do throw s!"expected {expected}"
  let tag := if query.startsWith "SELECT" then "SELECT " ++ toString rows.size else expected
  return next (some ⟨tag, rows⟩)

def validated (p : Program) (hasHit := false) : Except String Program := do
  let after ← sql (← sql p "BEGIN") "FROM banks" policy
  let result ← if hasHit then sql after "SELECT count" #[#["1"]] else pure after
  sql result "ROLLBACK"

def expect (p : Program) (outcome : String) (status := 200) : Except String Value := do
  let (code,raw) ← match p with
    | .done r => pure (r.status,r.body)
    | .structured n body => pure (n,body)
    | _ => throw s!"unexpected effect: {outcome}"
  let .ok v := parseFast raw.toUTF8 | throw "invalid recall JSON"
  unless code == status && text v "outcome" == outcome do throw s!"expected {outcome} got {raw}"
  if outcome == "evidence" || outcome == "partial" then
    unless raw.contains "Copper lantern" && !(text v "block").isEmpty do throw "lost evidence"
  else
    let .arr [] := get v "items" | throw "unexpected evidence"
    unless text v "block" == "" && !raw.contains "Copper" do throw "leaked evidence"
  return v

-- The same decoded Stage 1 rows cross two different cutoffs. Check the
-- provider payload and the worker receipt, not another call to the cut.
def relativeBoundary (p : Plan) : Except String Unit := do
  let row := fun (id value : String) => (#[id,id,id,none,id,"{}",none,"1",none,none,value,none,none,"0",toString id.length] : Row)
  let rows := #[row "best" "0.3", row "half" "0.15", row "below" "0.149999",
    row "standard" "0.045", row "middle" "0.044999", row "deep" "0.015", row "low" "0.014999"]
  let some hits := FFI.Lookup.hits rows | throw "invalid decimal fixture"
  let cfg ← Compat.Json.parse r#"{"rerank":{"enabled":true,"stage":"cross_encoder"}}"#
  let standard := ["best", "half", "below", "standard"]
  for (depth, ids) in [(none, standard), (some RecallDepth.deep, standard ++ ["middle", "deep"])] do
    let .model .rerank send := Rerank.run Program.post cfg none depth "lamp" hits (fun _ _ => .done ⟨500,""⟩)
      | throw "reranker did not select a model"
    let .post .rerank raw _ _ := send (some "fixture") | throw "no reranker payload"
    let .ok body := parseFast raw.toUTF8 | throw "bad payload"
    unless get body "documents" == .arr (ids.map fun id => .str (id ++ "\n" ++ id)) do
      throw "incorrect rerank pool at decimal boundary"
  let .done reply ← sql (pack p rows hits false (some .unavailable)) "ROLLBACK"
    | throw "missing fallback receipt"
  let some result := unpack 0 {query := "lamp"} reply.body | throw "bad fallback receipt"
  unless result.items.map (·.1.itemId) == ["best", "half"] do throw "incorrect fallback boundary"

def check : Except String Unit := do
  let p ← plan
  relativeBoundary p
  let hit : Row := #["ok", found]
  let empty : Row := #["ok", blank]
  let late : Row := #["late", none]
  let failed : Row := #["failed", found]
  let _ ← expect (← validated (join p #[empty])) "empty"
  let _ ← expect (← validated (join p #[hit]) true) "evidence"
  let _ ← expect (join p #[late]) "deadline"
  let _ ← expect (join p #[failed]) "unavailable"
  let _ ← expect (← validated (join p #[empty,failed])) "incomplete"
  let partialResult ← expect (← validated (join p #[hit,late,failed]) true) "partial"
  unless jsonText (get partialResult "late") == "[2]" && jsonText (get partialResult "failed") == "[3]" do
    throw "wrong slot attribution"
  for bad in [#[some "unknown",some found], #[some "ok",none], #[some "ok",some blank,none],
      #[some "ok",some r#"{"items":[],"fallbacks":[false]}"#],
      #[some "ok",some r#"{"items":[],"fallbacks":["invented"]}"#]] do
    let _ ← expect (join p #[bad]) "unavailable"
  let collect := joined p [{query := "lamp"}] []
  let _ ← expect (collect #[]) "unavailable"
  let parallel := Program.parallel #[.done ⟨200,found⟩] 1 100 collect
  let _ ← expect (FFI.Engine.advance parallel "" #[hit] false 0) "unavailable"
  let _ ← expect (← validated (FFI.Engine.advance parallel "" #[hit] true 0) true) "evidence"
  let denied ← sql (← sql (join p #[hit]) "BEGIN") "FROM banks" #[]
  let _ ← expect (← sql denied "ROLLBACK") "withheld" 503
  let stale ← sql (← sql (join p #[hit]) "BEGIN") "FROM banks" policy
  let _ ← expect (← sql (← sql stale "SELECT count" #[#["0"]]) "ROLLBACK") "withheld" 503
  let .elapsed resume := launch p [] none | throw "missing deadline check"
  let _ ← expect (resume p.budget) "deadline"
  pure ()

def main : IO Unit := do
  unless Expand.Terms.common.size == 7462 && Expand.Terms.common.toList.all (fun w =>
      !w.isEmpty && w.toList.all (fun c => 'a' ≤ c && c ≤ 'z')) do
    throw (IO.userError "invalid embedded vocabulary")
  match check with
  | .error e => throw (IO.userError e)
  | .ok _ => IO.println "automatic recall: clean, partial, late, malformed and withheld receipts passed"
