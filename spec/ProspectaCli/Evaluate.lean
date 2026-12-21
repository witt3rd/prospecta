module
public import ProspectaCli.Bank
namespace ProspectaSpec.EvalCli
open Engine LeanJson VbmLlm
@[expose] public section

def showReport (report : Value) : IO Unit := do
  let field := fun v key => jsonText (get v key)
  let text := fun v key => (str? (get v key)).getD ""
  IO.println s!"bank {text report "bank"}: {field report "n_questions"} questions"
  IO.println s!"cut: rerank pool >= {field report "rerank_min_rel"} x best fused score (depth: {text report "depth"})"
  let full := get report "full"
  let metrics := fun v => do
    let g := get (get v "summary") "gold"
    IO.println s!"hit@1 {field g "hit1"}  hit@10 {field g "hit10"}  MRR {field g "mrr"}  cover@10 {field g "cover10"}"
  IO.print "full: "
  metrics full
  let summary := get full "summary"
  IO.println s!"gold2: {field summary "gold2"}  classes: {field summary "by_class"}"
  IO.println s!"retrieval: {field summary "abstention"}"
  if let .obj stages := get full "stages" then
    for (name,s) in stages do IO.println s!"  {name}: mean {field s "mean_latency_ms"} ms; errors {field s "errors"}"
  if let .arr variants := get report "ablations" then
    for v in variants do
      IO.print s!"{text v "name"}: "
      metrics v
      let label := match get v "earns" with
        | .bool true => "EARNS"
        | .bool false => "does not earn"
        | _ => "inconclusive (degraded)"
      IO.println s!"  {label}: {field v "because"}"
  let s := get report "synthesis"
  if !isNull s then
    IO.println s!"ask: cited gold {field s "cited_gold_rate"}; unavailable {field s "unavailable"}; not in memory {field s "not_in_memory"}; abstained with evidence {field s "abstained_with_evidence"}; false abstain {field s "false_abstain"}; answer-correct {field s "answer_correct"}/{field s "judged"}"
  if let .arr calls := get report "provider_calls" then
    for c in calls do IO.println s!"  {text c "provider"}: {field c "latency_ms"} ms, reported cost {field c "reported_cost"}"

def run (invoke : BankCli.Invoke) (args : List String) (connected : Bool) : IO UInt32 := do
  if args.contains "--help" || args.contains "-h" then
    IO.println "Usage: prospecta-cli eval QUESTIONS.md [--depth standard|deep] [--ablate] [--synth] [--judge] [--json]"
    return 0
  let mut file := ""
  let mut depth := Value.null
  let mut pending := false
  for arg in args do
    if pending then
      if (RecallDepth.ofString? arg).isNone then IO.eprintln "invalid depth"; return 4
      depth := .str arg
      pending := false
    else if arg == "--depth" && isNull depth then pending := true
    else if ["--ablate","--synth","--judge","--json"].contains arg then continue
    else if arg.startsWith "-" || !file.isEmpty then IO.eprintln "invalid eval arguments"; return 2
    else file := arg
  if pending || file.isEmpty then IO.eprintln "missing eval argument"; return 2
  unless connected do IO.eprintln "DATABASE_URL required"; return 2
  let .ok input ← (IO.FS.readFile file).toBaseIO | IO.eprintln "cannot read questions file"; return 2
  let flags := ["ablate","synth","judge"].map fun k => (k, Value.bool (args.contains ("--" ++ k)))
  let (code,body) ← invoke "eval.run" (jsonText (.obj ([("questions_md",.str input),("depth",depth)] ++ flags)))
  if code != 200 then IO.eprintln s!"evaluation failed: {body}"; return BankCli.exitCode code
  let .ok report := parseFast body.toUTF8 | IO.eprintln "invalid evaluation report"; return 2
  if args.contains "--json" then IO.println body else showReport report
  return 0
end
end ProspectaSpec.EvalCli
