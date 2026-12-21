module
public import ProspectaSpec.Eval.Questions
public import ProspectaSpec.Engine.Answer
public import LeanJson.Compat

namespace ProspectaSpec.Eval.Report
open LeanJson.Compat (Json)
@[expose] public section

def num (n : Nat) := Json.num ⟨n,0⟩
def strings (xs : List String) := Json.arr (xs.map Json.str).toArray

-- The margin and all scoring use exact rationals. Round only for display.
def decimal (r : ExactRat) : Json :=
  let digits := (r.num.natAbs * 1000000000 + r.den / 2) / r.den
  .num ⟨if r.num < 0 then -(digits : Int) else digits,9⟩

def rate (n d : Nat) : Json := if d == 0 then .null else decimal ((ExactRat.ofNat n).divNat d)

inductive Judgement where
  | skipped
  | unavailable
  | scored (correct : Bool) (elapsedMs : Nat)

structure Synthesis where
  outcome : Engine.Answer.Outcome
  semanticMissing : Bool
  fallback : Option Engine.Rerank.Fallback
  askMs : Nat
  judgement : Judgement := .skipped

/-- docs/eval.md: “An unavailable answer is counted separately, not as an
    abstention.” Do not classify a model response by comparing display text. -/
def abstention : Engine.Answer.Outcome → Option AbstentionRow
  | .unavailable _ => none
  | .noEvidence | .abstained => some ⟨true, some true⟩
  | .cited .. => some ⟨false, some true⟩

theorem unavailable_not_abstention (reason : Engine.Answer.Failure) :
    abstention (.unavailable reason) = none := rfl

example : (abstention .abstained).isSome = true := rfl

structure Trial where
  question : ParsedQuestion
  ranked : List String
  baseline : List String
  fallback : Option Engine.Rerank.Fallback
  degraded : Bool
  channelMs : Nat
  rerankMs : Nat
  synthesis : Option Synthesis

def score (s : MetricScore) : Json := .mkObj [("hit1",decimal s.hit1),("hit10",decimal s.hit10),
  ("mrr",decimal s.mrr),("cover10",decimal s.cover10),("first_rank",s.firstRank.elim .null num)]

def metrics (s : MetricSummary) : Json :=
  .mkObj (("n",num s.n) :: (metricPairs s).map fun (k,v) => (k,decimal v))

def abstentions (xs : List AbstentionRow) : Json :=
  let s := abstentionCounts xs
  .mkObj [("abstained",num s.abstained),("false_abstain",s.falseAbstain.elim .null num),("ground_truth",num s.groundTruth)]

def variant (xs : List Trial) (off : Bool) : EvalSummary × Json := Id.run do
  let ranked := fun t : Trial => if off then t.baseline else t.ranked
  let primary := fun t : Trial => scoreRanking (ranked t) t.question.gold
  let secondary := fun t : Trial => if t.question.gold2.isEmpty then none else some (scoreRanking (ranked t) t.question.gold2)
  let multi := (xs.filter fun t => (dedupNorm t.question.gold).length ≥ 2).map fun t => (primary t).cover10
  let s : EvalSummary := ⟨summarizeMetrics (xs.map primary),summarizeMetrics (xs.filterMap secondary),
    if multi.isEmpty then none else some (meanRat multi)⟩
  let classes := ((xs.map (·.question.cls)).filter (!·.isEmpty)).eraseDups
  let byClass := classes.map fun k => (k,metrics (summarizeMetrics ((xs.filter (·.question.cls == k)).map primary)))
  let rows := xs.map fun t => Json.mkObj [("id",.str t.question.id),("cls",.str t.question.cls),
    ("gold",score (primary t)),("gold2",(secondary t).elim .null score),("top",strings ((ranked t).take evalTop)),
    ("abstained",.bool (ranked t).isEmpty),("degraded",.bool t.degraded),
    ("fallback_reason",if off then .null else t.fallback.elim .null (fun f => Json.str f.code))]
  let abst := abstentions (xs.map fun t => ⟨(ranked t).isEmpty,some true⟩)
  let summary := Json.mkObj [("gold",metrics s.gold),("gold2",metrics s.gold2),("n",num xs.length),
    ("by_class",.mkObj byClass),("abstention",abst),("multinote_cover10",s.multinoteCover10.elim .null decimal)]
  let channel := (xs.map (·.channelMs)).sum
  let stage := if off then 0 else (xs.map (·.rerankMs)).sum
  let errors := (xs.filter (·.degraded)).length
  let failures := if off then 0 else (xs.filter (·.fallback.isSome)).length
  let timing := fun ms n => Json.mkObj [("latency_ms",num ms),("mean_latency_ms",rate ms xs.length),("errors",num n)]
  let stages := Json.mkObj [("channel:hybrid_chunk",timing channel errors),("stage:cross_encoder_rerank",timing stage failures),
    ("total",timing (channel+stage) (errors+failures))]
  return (s,.mkObj [("summary",summary),("questions",.arr rows.toArray),("stages",stages)])

def synthesis (xs : List Trial) : Json := Id.run do
  let mut rows := #[]
  let mut cited := 0
  let mut abst := []
  let mut noEvidence := 0
  let mut correct := 0
  let mut judged := 0
  let mut askMs := 0
  let mut judgeMs := 0
  let mut judgeFailures := 0
  for t in xs do
    let some s := t.synthesis | continue
    askMs := askMs + s.askMs
    let sources := s.outcome.claims.map (·.hit.source)
    let hit := (dedupNorm sources).any (dedupNorm t.question.gold).contains
    if hit then cited := cited+1
    if let some row := abstention s.outcome then abst := row :: abst
    if let .noEvidence := s.outcome then noEvidence := noEvidence + 1
    let issue := s.outcome.reason.map (·.code)
    let mut reason := issue
    let mut grade := Json.null
    match s.judgement with
    | .skipped => pure ()
    | .unavailable =>
      judgeFailures := judgeFailures + 1
      reason := some "judge_unavailable"
    | .scored verdict elapsed =>
      judgeMs := judgeMs + elapsed
      judged := judged+1
      grade := .bool verdict
      if verdict then correct := correct+1
    rows := rows.push (Json.mkObj [("id",.str t.question.id),("synthesis",s.outcome.text.elim .null Json.str),
      ("answer_outcome",.str s.outcome.code), ("citations",strings sources),("cited_gold",.bool hit),("correct",grade),
      ("latency_ms",num s.askMs),("reason",reason.elim .null Json.str),
      ("synthesis_reason",issue.elim .null Json.str), ("semantic_degraded",.bool s.semanticMissing),
      ("fallback_reason",s.fallback.elim .null (fun f => Json.str f.code))])
  let counts := abstentionCounts abst
  return .mkObj [("questions",.arr rows),("n",num rows.size),("unavailable",num (rows.size-abst.length)),
    ("not_in_memory",num noEvidence),("abstained_with_evidence",num (counts.abstained - noEvidence)),("false_abstain",counts.falseAbstain.elim .null num),
    ("cited_gold_rate",rate cited abst.length),("judged",num judged),("judge_unavailable",num judgeFailures),("answer_correct",num correct),
    ("answer_correct_rate",rate correct judged),("ask_ms",num askMs),("judge_ms",num judgeMs)]

-- A degraded run is not evidence for or against the reranker.
def conclusion (reliable earns : Bool) : Json := if reliable then .bool earns else .null

theorem degraded_no_conclusion (earns : Bool) : conclusion false earns = .null := rfl

def ablate (xs : List Trial) (full : EvalSummary) : Json :=
  let (base,report) := variant xs true
  let verdict := ablationVerdict ablationMargin full base
  let reliable := xs.all fun t => t.fallback.isNone && !t.degraded
  report.mergeObj (.mkObj [("name",.str "-rerank"),("kind",.str "stage_off"),("target",.str "rerank"),
    ("earns",conclusion reliable verdict.earns),("because",if reliable then strings verdict.because else .null),
    ("deltas",.mkObj (verdict.deltas.map fun (k,v) => (k,decimal v)))])
end
end ProspectaSpec.Eval.Report
