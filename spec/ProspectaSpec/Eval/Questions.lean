module
public import ProspectaSpec.Eval.Types

namespace ProspectaSpec.Eval
public section

structure ParsedQuestion where
  id : String
  text : String
  gold : List String
  gold2 : List String
  cls : String
  answer : Option String
  deriving Repr, DecidableEq, BEq

private def trimStr (s : String) : String :=
  SortText.trimString s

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
      | '-' :: rest => rest.dropWhile SortText.isAsciiSpace
      | '*' :: rest => rest.dropWhile SortText.isAsciiSpace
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
  let cs := s.toList.dropWhile SortText.isAsciiSpace
  String.ofList (cs.takeWhile (fun c => !SortText.isAsciiSpace c))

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

def parseQuestionsPure (text : String) : Except String (List ParsedQuestion) := do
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

end
end ProspectaSpec.Eval
