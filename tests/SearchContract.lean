import ProspectaSpec.Engine.Commands

open ProspectaSpec.Engine
open LeanJson.Compat (Json)

def one (row : Row) : Option Result := some ⟨"SELECT 1",#[row]⟩
def closed := some (Result.mk "ROLLBACK" #[])

def check (p : Program) (code : Nat) (outcome : String) : Except String Unit := do
  let (status,body) ← match p with
    | .structured n text => pure (n,text)
    | .done r => pure (r.status,r.body)
    | _ => throw "unexpected effect"
  let result ← Json.parse body
  unless status == code && result.getObjValD "outcome" == .str outcome do throw outcome
  if code != 200 && ((result.getObjVal? "results").isOk || body.contains "lantern") then throw "evidence leaked"

def closeRead (p : Program) (code : Nat) (outcome : String) : Except String Unit := do
  let .sql "ROLLBACK" [] finish := p | throw "missing close"
  check (finish closed) code outcome
  for bad in [none,some ⟨"COMMIT",#[]⟩,one #["1"]] do
    check (finish bad) 503 "unavailable"

def receipts : Except String Unit := do
  let r ← Search.decode (.obj [("questions",.arr [.str "lamp"])]) "trial"
  let .sql "BEGIN" [] start := Search.run r | throw "missing begin"
  check (start (some ⟨"ROLLBACK",#[]⟩)) 503 "unavailable"
  let .sql _ _ bank := start (some ⟨"BEGIN",#[]⟩) | throw "missing bank"
  closeRead (bank (some ⟨"SELECT 0",#[]⟩)) 404 "unknown_bank"
  closeRead (bank (some ⟨"SELECT 1",#[]⟩)) 503 "unavailable"
  closeRead (bank (one #["trial","3","staging","{}","{}"])) 403 "withheld"
  let .sql _ _ classify := bank (one #["trial","3","task_domain","{}","{}"]) | throw "no classification"
  closeRead (classify (one #["t","t"])) 200 "skipped"
  closeRead (classify (one #["t","bad"])) 503 "unavailable"
  let .embed ["lamp"] 3 embed := classify (one #["f","f"]) | throw "no embedding"
  let .sql _ _ lexical := embed none | throw "no lexical fallback"
  closeRead (lexical (some ⟨"SELECT 0",#[]⟩)) 200 "incomplete"
  closeRead (lexical (some ⟨"SELECT 1",#[]⟩)) 503 "unavailable"
  closeRead (lexical (one #["malformed"])) 503 "unavailable"
  let row : Row := #["item","doc","fixture",none,"Copper lantern","{}","2025-01-02",none,none,"1","0.7",none,none,"3","17"]
  closeRead (lexical (one row)) 200 "partial"
  -- Check the actual provider payload, including omission, explicit null and
  -- an instruction-like query which plain mode must not trim or reinterpret.
  let some hits := ProspectaSpec.FFI.Lookup.hits #[row] | throw "bad fixture"
  let q := "Instruct: café\nQuery:  lamp "
  let run := fun (fields : List (String × Json)) =>
    let cfg := Json.mkObj [("rerank", Json.mkObj ([("enabled", .bool true),
      ("stage", .str "cross_encoder")] ++ fields))]
    Rerank.run (fun _ body _ _ => .done ⟨200, body⟩) cfg none none q hits fun _ reason =>
      .done ⟨400, (reason.map Rerank.Fallback.code).getD "missing fallback"⟩
  for (fields, expected) in [([], Rerank.instruction ++ q),
      ([("query_format", Json.str "instruct")], Rerank.instruction ++ q),
      ([("query_format", Json.str "plain")], q)] do
    let .model .rerank send := run fields | throw "no rerank request"
    let .done reply := send (some "fixture") | throw "missing payload"
    let body ← Json.parse reply.body
    unless body.getObjValD "query" == .str expected do throw "wrong query format"
  -- Exercise the provider boundary, not a second call to the batcher. An
  -- oversized first candidate must reach the wire intact and alone. A failed
  -- receipt for the next batch must fall back to the complete original list.
  let [hit] := hits | throw "expected one candidate"
  let large := String.ofList (List.replicate 128000 'x')
  let cfg := Json.mkObj [("rerank", Json.mkObj [("enabled",.bool true),("stage",.str "cross_encoder")])]
  let .model .rerank send := Rerank.run Program.post cfg none none q
      [{hit with source := "big", content := large}, hit] (fun hs why =>
        .done ⟨200, if why.isSome && hs.map (·.source) == ["big", "fixture"] then "fallback" else "bad"⟩)
    | throw "missing batch model"
  let .post .rerank first _ resume := send (some "fixture") | throw "missing first batch"
  let .arr #[.str a] := (← Json.parse first).getObjValD "documents" | throw "first batch size"
  unless a.endsWith ("\n" ++ large) do throw "oversized input clipped"
  let .post .rerank second _ finish := resume ⟨200, 0, some r#"{"results":[{"index":0,"relevance_score":1}]}"#⟩
    | throw "missing second batch"
  let .arr #[.str b] := (← Json.parse second).getObjValD "documents" | throw "second batch size"
  unless b.endsWith "\nCopper lantern" do throw "second input lost"
  let .done fallback := finish ⟨200, 0, some r#"{"results":[]}"#⟩ | throw "incomplete receipt accepted"
  unless fallback.body == "fallback" do throw "partial scores published"
  for bad in [Json.null, .bool true, .str "", .str "auto"] do
    let .done reply := run [("query_format", bad)] | throw "invalid format reached provider"
    unless reply.body == "invalid_rerank_config" do throw "unreported format error"
  -- No provider request is reachable if even one previously selected row
  -- is no longer in the active view. A successful check must still send.
  let .sql sql _ before := Search.guarded r #[row] .synth "fixture" 100 (fun _ => .done ⟨200,""⟩)
    | throw "missing pre-send check"
  unless sql == Search.recheckSql do throw "different disclosure scope"
  closeRead (before (one #["0"])) 503 "withheld"
  let .sql "ROLLBACK" [] releaseRead := before (one #["1"]) | throw "missing read close"
  let .post .synth "fixture" 100 _ := releaseRead closed | throw "valid send lost"
  let .sql _ _ verify := Search.recheck r #[row] (fun _ => Search.finish ⟨200,"lantern"⟩) | throw "no recheck"
  for bad in [none,one #["0"],some ⟨"SELECT 0",#[#["1"]]⟩] do
    closeRead (verify bad) 503 "withheld"
  let .sql "ROLLBACK" [] release := verify (one #["1"]) | throw "missing control"
  let .done reply := release closed | throw "valid receipt rejected"
  unless reply.body == "lantern" do throw "lost evidence"

def main : IO Unit := do
  if let .error e := receipts then throw (IO.userError e)
  IO.println "explicit retrieval: skip, missing bank, failed receipts, fallback and release checks passed"
