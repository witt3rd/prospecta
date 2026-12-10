module

public import Lean.Data.Json
public import ProspectaSpec.Basic
public import ProspectaSpec.Eval.Types

namespace ProspectaSpec.FFI.Eval

open Lean (Json)
open ProspectaSpec
open ProspectaSpec.Eval

/-! ## JSON helpers -/

private def getRequiredField (j : Json) (k : String) : Except String Json :=
  j.getObjVal? k

private def getOptField? (j : Json) (k : String) : Option Json :=
  match j.getObjVal? k with
  | .ok v => if v.isNull then none else some v
  | .error _ => none

private def decodeOptBool (j : Json) (k : String) : Except String (Option Bool) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getBool?.map some

private def decodeStrList (j : Json) : Except String (List String) := do
  let arr ← j.getArr?
  let mut out : List String := []
  for v in arr do
    out := out ++ [← v.getStr?]
  .ok out

private def pow10 (n : Nat) : Nat :=
  10 ^ n

private theorem pow10_pos (n : Nat) : pow10 n > 0 :=
  Nat.pow_pos (by decide)

private def decodeExactRat (j : Json) : Except String ExactRat := do
  match j with
  | .obj _ =>
    let num ← (← getRequiredField j "num").getInt?
    let den ← (← getRequiredField j "den").getNat?
    if h : den > 0 then
      .ok { num := num, den := den, den_pos := h }
    else
      .error s!"ExactRat denominator must be > 0, got {den}"
  | .num n =>
    if n.exponent == 0 then
      .ok (ExactRat.ofInt n.mantissa)
    else
      .ok {
        num := n.mantissa
        den := pow10 n.exponent
        den_pos := pow10_pos n.exponent
      }
  | _ => .error "expected ExactRat object or JSON number"

private def decodeOptExactRat (j : Json) (k : String) : Except String (Option ExactRat) :=
  match getOptField? j k with
  | none => .ok none
  | some v => (decodeExactRat v).map some

private def exactRatJson (r : ExactRat) : Json :=
  Json.mkObj [
    ("num", Json.num ⟨r.num, 0⟩),
    ("den", Json.num ⟨Int.ofNat r.den, 0⟩)
  ]

private def optNatJson : Option Nat → Json
  | none => Json.null
  | some n => Json.num ⟨Int.ofNat n, 0⟩

private def optStrJson : Option String → Json
  | none => Json.null
  | some s => Json.str s

private def optExactRatJson : Option ExactRat → Json
  | none => Json.null
  | some r => exactRatJson r

private def errJson (msg : String) : String :=
  (Json.mkObj [("ok", Json.bool false), ("error", Json.str msg)]).compress

/-! ## MetricScore / MetricSummary / EvalSummary codecs -/

private def decodeMetricScore (j : Json) : Except String MetricScore := do
  let hit1 ← decodeExactRat (← getRequiredField j "hit1")
  let hit10 ← decodeExactRat (← getRequiredField j "hit10")
  let mrr ← decodeExactRat (← getRequiredField j "mrr")
  let cover10 ← decodeExactRat (← getRequiredField j "cover10")
  let firstRank? ← match getOptField? j "first_rank" with
    | none => .ok none
    | some v => v.getNat?.map some
  .ok { hit1 := hit1, hit10 := hit10, mrr := mrr, cover10 := cover10, firstRank := firstRank? }

private def metricSummaryJson (s : MetricSummary) : Json :=
  Json.mkObj [
    ("hit1", exactRatJson s.hit1),
    ("hit10", exactRatJson s.hit10),
    ("mrr", exactRatJson s.mrr),
    ("cover10", exactRatJson s.cover10),
    ("n", Json.num ⟨Int.ofNat s.n, 0⟩)
  ]

private def decodeMetricSummary (j : Json) : Except String MetricSummary := do
  let hit1 ← decodeExactRat (← getRequiredField j "hit1")
  let hit10 ← decodeExactRat (← getRequiredField j "hit10")
  let mrr ← decodeExactRat (← getRequiredField j "mrr")
  let cover10 ← decodeExactRat (← getRequiredField j "cover10")
  let n ← (← getRequiredField j "n").getNat?
  .ok { hit1 := hit1, hit10 := hit10, mrr := mrr, cover10 := cover10, n := n }

private def decodeEvalSummary (j : Json) : Except String EvalSummary := do
  let gold ← decodeMetricSummary (← getRequiredField j "gold")
  let gold2 ← match getOptField? j "gold2" with
    | none => .ok MetricSummary.empty
    | some v => decodeMetricSummary v
  let multi? ← decodeOptExactRat j "multinote_cover10"
  .ok { gold := gold, gold2 := gold2, multinoteCover10 := multi? }

/-! ## Question parser (`prospecta/evaluation.py:parse_questions`) -/

private structure ParsedQuestion where
  id : String
  text : String
  gold : List String
  gold2 : List String
  cls : String
  answer : Option String
  deriving Repr, DecidableEq, BEq

private def questionJson (q : ParsedQuestion) : Json :=
  Json.mkObj [
    ("id", Json.str q.id),
    ("text", Json.str q.text),
    ("gold", Json.arr (q.gold.map Json.str).toArray),
    ("gold2", Json.arr (q.gold2.map Json.str).toArray),
    ("cls", Json.str q.cls),
    ("answer", optStrJson q.answer)
  ]

private def trimStr (s : String) : String :=
  String.ofList (trimChars s.toList)

private def isHWS (c : Char) : Bool :=
  c == ' ' || c == '\t'

private def splitLines (s : String) : List String :=
  let rec go (cur : List Char) (acc : List String) : List Char → List String
    | [] => (acc ++ [String.ofList cur])
    | '\r' :: '\n' :: rest => go [] (acc ++ [String.ofList cur]) rest
    | '\n' :: rest => go [] (acc ++ [String.ofList cur]) rest
    | '\r' :: rest => go [] (acc ++ [String.ofList cur]) rest
    | c :: rest => go (cur ++ [c]) acc rest
  if s.isEmpty then [] else
    let lines := go [] [] s.toList
    -- Python str.splitlines() drops a single trailing empty line after a final newline
    match s.toList.reverse with
    | '\n' :: _ => lines.dropLast
    | '\r' :: _ => lines.dropLast
    | _ => lines

private def splitHeaderPrefix? (pfx : List Char) (line : String) : Option String :=
  let cs := line.toList
  if cs.take pfx.length == pfx then
    let rest := cs.drop pfx.length
    let afterWs := rest.dropWhile isHWS
    if afterWs.length < rest.length then
      some (String.ofList afterWs)
    else
      none
  else
    none

private def hasH3QLine (lines : List String) : Bool :=
  lines.any fun line =>
    match splitHeaderPrefix? ['#', '#', '#'] line with
    | some rest => rest.startsWith "Q"
    | none => false

private def hasH2NonHashLine (lines : List String) : Bool :=
  lines.any fun line =>
    match splitHeaderPrefix? ['#', '#'] line with
    | some rest =>
      match rest.toList with
      | c :: _ => c != '#'
      | [] => true  -- in Python, [^#] matches '\n' at end of line
    | none => false

private def splitBlocksByPrefix (pfx : List Char) (text : String) : List String :=
  let lines := splitLines text
  let rec go (seenFirst : Bool) (curLines : List String) (acc : List String) : List String → List String
    | [] =>
      if seenFirst then acc ++ [String.intercalate "\n" curLines]
      else acc
    | line :: rest =>
      match splitHeaderPrefix? pfx line with
      | some after =>
        let acc' := if seenFirst then acc ++ [String.intercalate "\n" curLines] else acc
        go true [after] acc' rest
      | none =>
        if seenFirst then go true (curLines ++ [line]) acc rest
        else go false [] acc rest
  go false [] [] lines

private def partitionChar (sep : Char) (s : String) : String × Bool × String :=
  let rec go (before : List Char) : List Char → String × Bool × String
    | [] => (String.ofList before, false, "")
    | c :: rest =>
      if c == sep then (String.ofList before, true, String.ofList rest)
      else go (before ++ [c]) rest
  go [] s.toList

private def splitNames (value : String) : List String :=
  let rec go (cur : List Char) (acc : List String) : List Char → List String
    | [] =>
      let part := trimStr (String.ofList cur)
      if part.isEmpty then acc else acc ++ [part]
    | c :: rest =>
      if c == ',' || c == ';' then
        let part := trimStr (String.ofList cur)
        let acc' := if part.isEmpty then acc else acc ++ [part]
        go [] acc' rest
      else
        go (cur ++ [c]) acc rest
  go [] [] value.toList

private def matchFieldLine (allowBullet : Bool) (allowedKeys : List String) (stripped : String) : Option (String × String) :=
  let cs0 := stripped.toList
  let cs1 :=
    if allowBullet then
      match cs0 with
      | '-' :: rest => rest.dropWhile isAsciiSpace
      | '*' :: rest => rest.dropWhile isAsciiSpace
      | _ => cs0
    else cs0
  let s1 := String.ofList cs1
  let (lhs, hasColon, rhs) := partitionChar ':' s1
  if !hasColon then none
  else
    let keyLower := String.ofList (lhs.toList.map Char.toLower)
    if allowedKeys.contains keyLower then
      let val := trimStr (String.ofList (rhs.toList.dropWhile isHWS))
      some (keyLower, val)
    else
      none

private def lookupField (fields : List (String × String)) (k : String) : Option String :=
  fields.reverse.findSome? fun (fk, fv) => if fk == k then some fv else none

private def setField (fields : List (String × String)) (k v : String) : List (String × String) :=
  fields ++ [(k, v)]

private def firstToken (s : String) : String :=
  let cs := s.toList.dropWhile isAsciiSpace
  String.ofList (cs.takeWhile (fun c => !isAsciiSpace c))

private def joinSpace (parts : List String) : String :=
  String.intercalate " " parts

private def parseQBlocks (text : String) : Except String (List ParsedQuestion) := do
  let blocks := splitBlocksByPrefix ['#', '#', '#'] text
  let mut out : List ParsedQuestion := []
  for block in blocks do
    let (head, _, body) := partitionChar '\n' block
    let qid := firstToken (trimStr head)
    if qid.isEmpty then
      throw "a question block has an empty id after '###'"
    let mut fields : List (String × String) := []
    let mut lastKey : Option String := none
    for line in splitLines body do
      let s := trimStr line
      match matchFieldLine true ["gold2", "gold", "answer", "class", "question"] s with
      | some (k, v) =>
        lastKey := some k
        fields := setField fields k v
      | none =>
        if !s.isEmpty && lastKey == some "question" then
          let prev := (lookupField fields "question").getD ""
          fields := setField fields "question" (prev ++ " " ++ s)
    let qtext := (lookupField fields "question").getD ""
    if qtext.isEmpty then
      throw s!"question {qid}: no `question:` line"
    let gold := splitNames ((lookupField fields "gold").getD "")
    if gold.isEmpty then
      throw s!"question {qid}: no `gold:` line"
    let gold2 := splitNames ((lookupField fields "gold2").getD "")
    let cls := (lookupField fields "class").getD ""
    let ansRaw := (lookupField fields "answer").getD ""
    let ans := if ansRaw.isEmpty then none else some ansRaw
    out := out ++ [{ id := qid, text := qtext, gold := gold, gold2 := gold2, cls := cls, answer := ans }]
  .ok out

private def checkDuplicateIds (qs : List ParsedQuestion) : Except String Unit := do
  let ids := qs.map (·.id)
  let dups := ids.foldl (fun acc i =>
    if (ids.filter (· == i)).length > 1 && !acc.contains i then acc ++ [i] else acc) []
  if !dups.isEmpty then
    let sorted := dups.toArray.qsort (· < ·) |>.toList
    throw s!"duplicate question ids: {sorted}"

private def parseQuestionsPure (text : String) : Except String (List ParsedQuestion) := do
  let lines := splitLines text
  if hasH3QLine lines && !hasH2NonHashLine lines then
    let out ← parseQBlocks text
    checkDuplicateIds out
    if !out.isEmpty then
      return out
  let blocks := splitBlocksByPrefix ['#', '#'] text
  let mut out : List ParsedQuestion := []
  for block in blocks do
    let (head, _, body) := partitionChar '\n' block
    let (qidRaw, _, clsRaw) := partitionChar '|' head
    let qid := trimStr qidRaw
    let clsHead := trimStr clsRaw
    if qid.isEmpty then
      throw "a question block has an empty id after '##'"
    let mut fields : List (String × String) := []
    let mut qLines : List String := []
    for line in splitLines body do
      let s := trimStr line
      match matchFieldLine false ["gold2", "gold", "answer", "class"] s with
      | some (k, v) =>
        fields := setField fields k v
      | none =>
        if !s.isEmpty then
          qLines := qLines ++ [s]
    let qtext := joinSpace qLines
    if qtext.isEmpty then
      throw s!"question {qid}: no question text"
    let gold := splitNames ((lookupField fields "gold").getD "")
    if gold.isEmpty then
      throw s!"question {qid}: no `gold:` line"
    let gold2 := splitNames ((lookupField fields "gold2").getD "")
    let cls := match lookupField fields "class" with
      | some c => c
      | none => clsHead
    let ansRaw := (lookupField fields "answer").getD ""
    let ans := if ansRaw.isEmpty then none else some ansRaw
    out := out ++ [{ id := qid, text := qtext, gold := gold, gold2 := gold2, cls := cls, answer := ans }]
  if out.isEmpty then
    throw "no questions found (expected '## <id>' or '### Qnnn' blocks)"
  checkDuplicateIds out
  .ok out

/-! ## Exported C23 ABI entry points -/

/-- Normalize a note name (`prospecta/evaluation.py:_norm`).
    Response: `{"ok": true, "norm": "..."}`. -/
@[export prospecta_lean_eval_norm_note_name]
public def leanEvalNormNoteName (name : String) : String :=
  (Json.mkObj [
    ("ok", Json.bool true),
    ("norm", Json.str (normNoteName name))
  ]).compress

/-- Compute per-question ranking metrics (`prospecta/evaluation.py:score_ranking`).
    Request: `{"ranked": [str, ...], "gold": [str, ...]}`
    Response: `{"ok": true, "hit1": ExactRat, "hit10": ExactRat, "mrr": ExactRat, "cover10": ExactRat, "first_rank": nat|null}`
    or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_eval_score_ranking]
public def leanEvalScoreRanking (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let ranked ← decodeStrList (← getRequiredField req "ranked")
      let gold ← decodeStrList (← getRequiredField req "gold")
      let sc := scoreRanking ranked gold
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("hit1", exactRatJson sc.hit1),
        ("hit10", exactRatJson sc.hit10),
        ("mrr", exactRatJson sc.mrr),
        ("cover10", exactRatJson sc.cover10),
        ("first_rank", optNatJson sc.firstRank)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Compute abstention counts (`prospecta/evaluation.py:abstention_counts`).
    Request: `{"rows": [{"abstained": bool, "has_gold": bool|null}, ...]}`
    Response: `{"ok": true, "abstained": nat, "false_abstain": nat|null, "ground_truth": nat}`
    or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_eval_abstention_counts]
public def leanEvalAbstentionCounts (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let arr ← (← getRequiredField req "rows").getArr?
      let mut rows : List AbstentionRow := []
      for rj in arr do
        let abstained ← (← getRequiredField rj "abstained").getBool?
        let hasGold ← decodeOptBool rj "has_gold"
        rows := rows ++ [{ abstained := abstained, hasGold := hasGold }]
      let c := abstentionCounts rows
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("abstained", Json.num ⟨Int.ofNat c.abstained, 0⟩),
        ("false_abstain", optNatJson c.falseAbstain),
        ("ground_truth", Json.num ⟨Int.ofNat c.groundTruth, 0⟩)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

private structure PerQuestionRow where
  gold : MetricScore
  gold2 : Option MetricScore
  nGold : Nat
  cls : String
  abstained : Bool
  hasGold : Option Bool

/-- Aggregate per-question score rows (`prospecta/evaluation.py:summarize`).
    Request: `{"per_question": [{"gold": MetricScore, "gold2": MetricScore|null, "n_gold": nat, "cls": str, "abstained": bool, "has_gold": bool|null}, ...]}`
    Response: `{"ok": true, "n": nat, "abstention": {...}, "gold": MetricSummary, "gold2": MetricSummary, "multinote_cover10": ExactRat|null, "by_class": {cls: MetricSummary, ...}}`
    or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_eval_summarize]
public def leanEvalSummarize (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let arr ← (← getRequiredField req "per_question").getArr?
      let mut rows : List PerQuestionRow := []
      for rj in arr do
        let gold ← decodeMetricScore (← getRequiredField rj "gold")
        let gold2 ← match getOptField? rj "gold2" with
          | none => .ok none
          | some v => (decodeMetricScore v).map some
        let nGold ← (← getRequiredField rj "n_gold").getNat?
        let cls ← match getOptField? rj "cls" with
          | none => .ok ""
          | some v => v.getStr?
        let abstained ← match getOptField? rj "abstained" with
          | none => .ok false
          | some v => v.getBool?
        let hasGold ← decodeOptBool rj "has_gold"
        rows := rows ++ [{
          gold := gold
          gold2 := gold2
          nGold := nGold
          cls := cls
          abstained := abstained
          hasGold := hasGold
        }]
      let abst := abstentionCounts (rows.map fun r => { abstained := r.abstained, hasGold := r.hasGold })
      let goldSummary := summarizeMetrics (rows.map (·.gold))
      let gold2Summary := summarizeMetrics (rows.filterMap (·.gold2))
      let multiScores := rows.filter (fun r => r.nGold ≥ 2) |>.map (·.gold.cover10)
      let multiCover10? := if multiScores.isEmpty then none else some (meanRat multiScores)
      let clsNames := rows.foldl (fun acc r =>
        if !r.cls.isEmpty && !acc.contains r.cls then acc ++ [r.cls] else acc) []
      let sortedCls := clsNames.toArray.qsort (· < ·) |>.toList
      let byClassFields := sortedCls.map fun c =>
        let cScores := rows.filter (fun r => r.cls == c) |>.map (·.gold)
        (c, metricSummaryJson (summarizeMetrics cScores))
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("n", Json.num ⟨Int.ofNat rows.length, 0⟩),
        ("abstention", Json.mkObj [
          ("abstained", Json.num ⟨Int.ofNat abst.abstained, 0⟩),
          ("false_abstain", optNatJson abst.falseAbstain),
          ("ground_truth", Json.num ⟨Int.ofNat abst.groundTruth, 0⟩)
        ]),
        ("gold", metricSummaryJson goldSummary),
        ("gold2", metricSummaryJson gold2Summary),
        ("multinote_cover10", optExactRatJson multiCover10?),
        ("by_class", Json.mkObj byClassFields)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Parse evaluation questions from markdown (`prospecta/evaluation.py:parse_questions`).
    Response: `{"ok": true, "questions": [{"id": str, "text": str, "gold": [str, ...], "gold2": [str, ...], "cls": str, "answer": str|null}, ...]}`
    or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_eval_parse_questions]
public def leanEvalParseQuestions (text : String) : String :=
  match parseQuestionsPure text with
  | .ok qs =>
    (Json.mkObj [
      ("ok", Json.bool true),
      ("questions", Json.arr (qs.map questionJson).toArray)
    ]).compress
  | .error err => errJson err

/-- Compute ablation verdict (`prospecta/evaluation.py:verdict`).
    Request: `{"margin": ExactRat|null, "full": EvalSummary, "variant": EvalSummary}`
    Response: `{"ok": true, "deltas": {k: ExactRat, ...}, "earns": bool, "because": [str, ...]}`
    or `{"ok": false, "error": "..."}`. -/
@[export prospecta_lean_eval_ablation_verdict]
public def leanEvalAblationVerdict (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let margin := (← decodeOptExactRat req "margin").getD ablationMargin
      let full ← decodeEvalSummary (← getRequiredField req "full")
      let variant ← decodeEvalSummary (← getRequiredField req "variant")
      let vd := ablationVerdict margin full variant
      let deltasObj := Json.mkObj (vd.deltas.map fun (k, v) => (k, exactRatJson v))
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("deltas", deltasObj),
        ("earns", Json.bool vd.earns),
        ("because", Json.arr (vd.because.map Json.str).toArray)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

end ProspectaSpec.FFI.Eval
