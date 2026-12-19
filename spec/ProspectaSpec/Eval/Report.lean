module
public import ProspectaSpec.Eval.Questions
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

structure Synthesis where
  answer : Option String
  citations : List String
  reason : Option String
  correct : Option Bool
  askMs : Nat
  judgeMs : Nat

structure Trial where
  question : ParsedQuestion
  ranked : List String
  baseline : List String
  fallback : Option String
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
    ("fallback_reason",if off then .null else t.fallback.elim .null Json.str)]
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
  let mut correct := 0
  let mut judged := 0
  let mut askMs := 0
  let mut judgeMs := 0
  for t in xs do
    let some s := t.synthesis | continue
    askMs := askMs + s.askMs
    judgeMs := judgeMs + s.judgeMs
    let hit := (dedupNorm s.citations).any (dedupNorm t.question.gold).contains
    if hit then cited := cited+1
    if let some text := s.answer then abst := (⟨text == "not in memory",some true⟩ : AbstentionRow) :: abst
    if let some verdict := s.correct then
      judged := judged+1
      if verdict then correct := correct+1
    rows := rows.push (Json.mkObj [("id",.str t.question.id),("synthesis",s.answer.elim .null Json.str),
      ("citations",strings s.citations),("cited_gold",.bool hit),("correct",s.correct.elim .null Json.bool),
      ("latency_ms",num s.askMs),("reason",s.reason.elim .null Json.str)])
  let counts := abstentionCounts abst
  let judgeFailures := (xs.filter fun t => t.synthesis.any (·.reason == some "judge_unavailable")).length
  return .mkObj [("questions",.arr rows),("n",num rows.size),("unavailable",num (rows.size-abst.length)),
    ("not_in_memory",num counts.abstained),("false_abstain",counts.falseAbstain.elim .null num),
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
