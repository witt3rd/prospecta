module

public import ProspectaSpec.Basic

@[expose] public section

namespace ProspectaSpec.Eval

open ProspectaSpec

/-! ## Constants (`prospecta/evaluation.py`) -/

/-- Default ablation margin `0.03 = 3 / 100` (`prospecta/evaluation.py:MARGIN`). -/
def ablationMargin : ExactRat :=
  { num := 3, den := 100, den_pos := by decide }

/-- Top-k cutoff `10` for `hit@10` and `cover@10` (`prospecta/evaluation.py:TOP`). -/
def evalTop : Nat := 10

/-! ## ExactRat arithmetic helpers -/

/-- Exact addition `a + b`. -/
def ratAdd (a b : ExactRat) : ExactRat :=
  { num := a.num * Int.ofNat b.den + b.num * Int.ofNat a.den
    den := a.den * b.den
    den_pos := Nat.mul_pos a.den_pos b.den_pos }

/-- Exact subtraction `a - b`. -/
def ratSub (a b : ExactRat) : ExactRat :=
  { num := a.num * Int.ofNat b.den - b.num * Int.ofNat a.den
    den := a.den * b.den
    den_pos := Nat.mul_pos a.den_pos b.den_pos }

/-- Exact rational equality `a.num * b.den = b.num * a.den`. -/
def ratEqv (a b : ExactRat) : Bool :=
  decide (a.num * Int.ofNat b.den = b.num * Int.ofNat a.den)

/-- Exact rational division by a positive natural number `a / n`. -/
def ratDivNat (a : ExactRat) (n : Nat) : ExactRat :=
  if h : n > 0 then
    { num := a.num
      den := a.den * n
      den_pos := Nat.mul_pos a.den_pos h }
  else
    ExactRat.zero

/-- Sum of a list of `ExactRat` values. -/
def sumRat : List ExactRat → ExactRat
  | [] => ExactRat.zero
  | x :: xs => ratAdd x (sumRat xs)

/-- Arithmetic mean of a list of `ExactRat` values (`0` when empty, matching `_mean`). -/
def meanRat (xs : List ExactRat) : ExactRat :=
  match xs with
  | [] => ExactRat.zero
  | _ :: _ => ratDivNat (sumRat xs) xs.length

/-! ## Note-name normalization (`prospecta/evaluation.py:_norm`) -/

def isAsciiSpace (c : Char) : Bool :=
  c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\x0b' || c == '\x0c'

def trimChars (cs : List Char) : List Char :=
  let dropLeft := cs.dropWhile isAsciiSpace
  (dropLeft.reverse.dropWhile isAsciiSpace).reverse

def lastSegmentAfterSlash (cs : List Char) : List Char :=
  let rec go (cur : List Char) : List Char → List Char
    | [] => cur
    | c :: rest => if c == '/' then go [] rest else go (cur ++ [c]) rest
  go [] cs

def stripMdSuffix (cs : List Char) : List Char :=
  match cs.reverse with
  | 'd' :: 'm' :: '.' :: rest => rest.reverse
  | _ => cs

/-- Normalize a note name (`prospecta/evaluation.py:_norm`):
    strip whitespace, normalize `\` to `/`, take basename, lowercase, strip trailing `.md`. -/
def normNoteName (name : String) : String :=
  let trimmed := trimChars name.toList
  let slashed := trimmed.map (fun c => if c == '\\' then '/' else c)
  let base := lastSegmentAfterSlash slashed
  let lowered := base.map Char.toLower
  String.ofList (stripMdSuffix lowered)

/-- Deduplicate normalized note names preserving first-appearance order. -/
def dedupNormAux (seenRev : List String) : List String → List String
  | [] => seenRev.reverse
  | r :: rest =>
    let n := normNoteName r
    if seenRev.contains n then
      dedupNormAux seenRev rest
    else
      dedupNormAux (n :: seenRev) rest

/-- Deduplicated normalized note names in best-position order. -/
def dedupNorm (xs : List String) : List String :=
  dedupNormAux [] xs

/-! ## Per-question ranking metrics (`prospecta/evaluation.py:score_ranking`) -/

/-- 1-based rank of the first element of `seen` belonging to `goldSet`, or `none`. -/
def firstRankAux (idx : Nat) (goldSet : List String) : List String → Option Nat
  | [] => none
  | n :: rest =>
    if goldSet.contains n then some idx else firstRankAux (idx + 1) goldSet rest

/-- 1-based rank of the first gold note in `seen`, or `none`. -/
def firstRank? (seen goldSet : List String) : Option Nat :=
  firstRankAux 1 goldSet seen

/-- Ground-truth retrieval metrics for a single question and gold set
    (`prospecta/evaluation.py:score_ranking`). -/
structure MetricScore where
  hit1 : ExactRat
  hit10 : ExactRat
  mrr : ExactRat
  cover10 : ExactRat
  firstRank : Option Nat
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Compute `hit@1`, `hit@10`, `MRR`, `cover@10`, and `first_rank`
    (`prospecta/evaluation.py:score_ranking`). -/
def scoreRanking (ranked gold : List String) : MetricScore :=
  let g := dedupNorm gold
  let seen := dedupNorm ranked
  let first := firstRank? seen g
  let hit1 := if first == some 1 then ExactRat.one else ExactRat.zero
  let hit10 := match first with
    | some r => if r ≤ evalTop then ExactRat.one else ExactRat.zero
    | none => ExactRat.zero
  let mrr := match first with
    | some r =>
      if h : r > 0 then
        { num := 1, den := r, den_pos := h }
      else
        ExactRat.zero
    | none => ExactRat.zero
  let cover10 :=
    if h : g.length > 0 then
      let topSeen := seen.take evalTop
      let hits := (g.filter (fun x => topSeen.contains x)).length
      { num := Int.ofNat hits, den := g.length, den_pos := h }
    else
      ExactRat.zero
  { hit1 := hit1, hit10 := hit10, mrr := mrr, cover10 := cover10, firstRank := first }

/-! ## Abstention counts (`prospecta/evaluation.py:abstention_counts`) -/

/-- Per-question abstention observation (`prospecta/evaluation.py:abstention_counts`). -/
structure AbstentionRow where
  abstained : Bool
  hasGold : Option Bool
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Aggregated abstention counts (`prospecta/evaluation.py:abstention_counts`). -/
structure AbstentionCounts where
  abstained : Nat
  falseAbstain : Option Nat
  groundTruth : Nat
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Count total abstentions, false abstentions (on rows with ground truth),
    and ground-truth rows (`prospecta/evaluation.py:abstention_counts`). -/
def abstentionCounts (rows : List AbstentionRow) : AbstentionCounts :=
  let abst := rows.filter (fun r => r.abstained)
  let judged := rows.filter (fun r => r.hasGold.isSome)
  let fa :=
    if judged.isEmpty then
      none
    else
      some (judged.filter (fun r => r.abstained && r.hasGold == some true)).length
  { abstained := abst.length
    falseAbstain := fa
    groundTruth := judged.length }

/-! ## Summary & Ablation Verdict (`prospecta/evaluation.py:summarize`, `verdict`) -/

/-- Mean metrics over a set of questions (`n` is the question count). -/
structure MetricSummary where
  hit1 : ExactRat
  hit10 : ExactRat
  mrr : ExactRat
  cover10 : ExactRat
  n : Nat
  deriving Repr, DecidableEq, BEq, Inhabited

namespace MetricSummary

def empty : MetricSummary :=
  { hit1 := ExactRat.zero, hit10 := ExactRat.zero, mrr := ExactRat.zero, cover10 := ExactRat.zero, n := 0 }

end MetricSummary

/-- Summarize a list of per-question `MetricScore`s into a `MetricSummary`. -/
def summarizeMetrics (scores : List MetricScore) : MetricSummary :=
  { hit1 := meanRat (scores.map (·.hit1))
    hit10 := meanRat (scores.map (·.hit10))
    mrr := meanRat (scores.map (·.mrr))
    cover10 := meanRat (scores.map (·.cover10))
    n := scores.length }

/-- Full evaluation summary across `gold`, optional `gold2`, and optional `multinote_cover10`. -/
structure EvalSummary where
  gold : MetricSummary
  gold2 : MetricSummary
  multinoteCover10 : Option ExactRat
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Result of `verdict(full, variant)` (`prospecta/evaluation.py:verdict`). -/
structure AblationVerdict where
  deltas : List (String × ExactRat)
  earns : Bool
  because : List String
  deriving Repr, DecidableEq, BEq, Inhabited

def metricPairs (s : MetricSummary) : List (String × ExactRat) :=
  [("hit10", s.hit10), ("hit1", s.hit1), ("mrr", s.mrr), ("cover10", s.cover10)]

/-- Compute the ablation verdict comparing `variant` against `full` with threshold `margin`
    (`prospecta/evaluation.py:verdict`).
    `deltas` records `variant - full` for all active metrics; a metric earns its place when
    `full - variant ≥ margin`, excluding `gold.cover10` and `gold2.cover10`
    (`cover@10` counts only on `multinote.cover10`). -/
def ablationVerdict (margin : ExactRat) (full variant : EvalSummary) : AblationVerdict :=
  let goldDeltas :=
    if full.gold.n == 0 then []
    else
      (metricPairs full.gold).zip (metricPairs variant.gold) |>.map fun ((m, fv), (_, vv)) =>
        ("gold." ++ m, ratSub vv fv)
  let gold2Deltas :=
    if full.gold2.n == 0 then []
    else
      (metricPairs full.gold2).zip (metricPairs variant.gold2) |>.map fun ((m, fv), (_, vv)) =>
        ("gold2." ++ m, ratSub vv fv)
  let multiDeltas :=
    match full.multinoteCover10 with
    | none => []
    | some fv =>
      let vv := variant.multinoteCover10.getD ExactRat.zero
      [("multinote.cover10", ratSub vv fv)]
  let deltas := goldDeltas ++ gold2Deltas ++ multiDeltas
  let qualifying (k : String) (d : ExactRat) : Bool :=
    !((k.toList.reverse.take 8 == ".cover10".toList.reverse) &&
      !(k.toList.take 10 == "multinote.".toList)) &&
      ExactRat.le margin (ratSub ExactRat.zero d)
  let because := deltas.filterMap fun (k, d) =>
    if qualifying k d then some k else none
  { deltas := deltas, earns := !because.isEmpty, because := because }

end ProspectaSpec.Eval

end
