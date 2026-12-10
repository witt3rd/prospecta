module

@[expose] public section

namespace ProspectaSpec.Cited

/-! ## 1. `match_kind` priority (`prospecta/cited.py:match_kind`) -/

/-- Canonical `match_kind` variants (`prospecta/_types.py`, `prospecta/cited.py:match_kind`). -/
inductive MatchKind where
  | exactSemantic
  | exact
  | lexical
  | semantic
  | date
  deriving Repr, DecidableEq, BEq, Inhabited

namespace MatchKind

def toString : MatchKind → String
  | .exactSemantic => "exact+semantic"
  | .exact => "exact"
  | .lexical => "lexical"
  | .semantic => "semantic"
  | .date => "date"

def ofString? : String → Option MatchKind
  | "exact+semantic" => some .exactSemantic
  | "exact" => some .exact
  | "lexical" => some .lexical
  | "semantic" => some .semantic
  | "date" => some .date
  | _ => none

end MatchKind

/-- Pure specification of `prospecta/cited.py:match_kind`:
    1. `exact`: `"exact+semantic"` if `semantic` else `"exact"` (dominates `lexical` and `date`)
    2. `lexical`: `"lexical"` (dominates `semantic` and `date`)
    3. `semantic`: `"semantic"` (dominates `date`)
    4. `date`: `"date"`
    5. otherwise `none` (e.g. graph-only hit). -/
def matchKind (exact lexical semantic : Bool) (date : Bool := false) : Option MatchKind :=
  if exact then
    some (if semantic then .exactSemantic else .exact)
  else if lexical then
    some .lexical
  else if semantic then
    some .semantic
  else if date then
    some .date
  else
    none

/-! ## 2. Sentence splitting, word tokenization & `supporting_snippet` -/

/-- Characters that terminate a sentence in `_SENTENCE = re.compile(r"[^.!?\n]+[.!?]?")`. -/
def isSentenceEnd (c : Char) : Bool :=
  c == '.' || c == '!' || c == '?'

/-- ASCII/Unicode whitespace check matching Python `str.strip()`. -/
def isWhitespace (c : Char) : Bool :=
  c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\x0b' || c == '\x0c'

/-- Word character matching Python's `\w` on ASCII + Latin letters/digits/underscore.
    (Note: in Python `\w` matches `[a-zA-Z0-9_]` + Unicode letters/digits; we mirror
    `c.isAlphanum || c == '_'` which agrees on all ASCII and standard Unicode letters/digits.) -/
def isWordChar (c : Char) : Bool :=
  c.isAlphanum || c == '_'

/-- Trim leading and trailing whitespace characters from a `List Char`. -/
def trimChars (cs : List Char) : List Char :=
  let dropLeft := cs.dropWhile isWhitespace
  (dropLeft.reverse.dropWhile isWhitespace).reverse

def trimString (s : String) : String :=
  String.ofList (trimChars s.toList)

/-- Sentence scanner matching `re.compile(r"[^.!?\n]+[.!?]?")` followed by
    `if m.group().strip()`, returning trimmed non-empty sentence strings in order. -/
def splitSentencesAux (curRev : List Char) (accRev : List String) : List Char → List String
  | [] =>
    let trimmed := trimChars curRev.reverse
    let acc' := if trimmed.isEmpty then accRev else String.ofList trimmed :: accRev
    acc'.reverse
  | c :: cs =>
    if c == '\n' then
      let trimmed := trimChars curRev.reverse
      let acc' := if trimmed.isEmpty then accRev else String.ofList trimmed :: accRev
      splitSentencesAux [] acc' cs
    else if isSentenceEnd c then
      let trimmed := trimChars (c :: curRev).reverse
      let acc' := if trimmed.isEmpty then accRev else String.ofList trimmed :: accRev
      splitSentencesAux [] acc' cs
    else
      splitSentencesAux (c :: curRev) accRev cs

/-- Non-empty trimmed sentences of `chunk`, in appearance order. -/
def splitSentences (chunk : String) : List String :=
  splitSentencesAux [] [] chunk.toList

/-- Lowercase ASCII letters; leaves non-ASCII characters unchanged. -/
def toLowerAscii (c : Char) : Char :=
  if 'A' ≤ c && c ≤ 'Z' then Char.ofNat (c.toNat + 32) else c

/-- Extract all maximal `\w{3,}` tokens lowercased, matching `_WORD.findall(s.lower())`. -/
def extractWordsAux (curRev : List Char) (accRev : List String) : List Char → List String
  | [] =>
    let acc' :=
      if curRev.length ≥ 3 then
        String.ofList (curRev.reverse.map toLowerAscii) :: accRev
      else
        accRev
    acc'.reverse
  | c :: cs =>
    if isWordChar c then
      extractWordsAux (c :: curRev) accRev cs
    else
      let acc' :=
        if curRev.length ≥ 3 then
          String.ofList (curRev.reverse.map toLowerAscii) :: accRev
        else
          accRev
      extractWordsAux [] acc' cs

/-- Deduplicated lowercased `\w{3,}` word list (preserving first-seen order). -/
def uniqueWords (s : String) : List String :=
  (extractWordsAux [] [] s.toList).eraseDups

/-- Count of unique words in `sentence` that also appear in `claimWords`. -/
def wordOverlap (claimWords : List String) (sentence : String) : Nat :=
  (uniqueWords sentence).foldl (fun acc w => if claimWords.contains w then acc + 1 else acc) 0

/-- Pick the first element of `xs` maximizing `score` (ties broken in favour of earlier element,
    matching Python's `max(spans, key=...)`). -/
def maxFirstBy {α : Type} (score : α → Nat) : α → List α → α
  | best, [] => best
  | best, x :: xs =>
    if score x > score best then
      maxFirstBy score x xs
    else
      maxFirstBy score best xs

/-- Pure specification of `prospecta/cited.py:supporting_snippet`:
    the verbatim sentence of `chunk` sharing the most `\w{3,}` words with `claim`
    (first sentence on tie or zero overlap; `chunk.strip()` if `chunk` has no non-empty sentences). -/
def supportingSnippet (chunk claim : String) : String :=
  match splitSentences chunk with
  | [] => trimString chunk
  | s0 :: rest =>
    let claimWords := uniqueWords claim
    maxFirstBy (wordOverlap claimWords) s0 rest

/-! ## 3. `[n]` Marker Parsing, Citation Dedup & Bounds (`build_citations`, `render_answer`) -/

/-- A recalled evidence item passed into `buildCitations`. -/
structure RecalledItem where
  source : String
  createdOn : Option String := none
  originalChunk : String
  exactSnippet : Option String := none
  deriving Repr, DecidableEq, BEq, Inhabited

/-- A parsed `[n1, n2, ...]` marker with its immediately preceding claim text
    (from after the last `.` or `\n` before `[` up to `[`). -/
structure MarkerSpan where
  claim : String
  nums : List Nat
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Citation record produced by `buildCitations` (`prospecta/cited.py:build_citations`). -/
structure Citation where
  n : Nat
  known : Bool
  source : Option String := none
  createdOn : Option String := none
  snippet : Option String := none
  exactSnippet : Option String := none
  deriving Repr, DecidableEq, BEq, Inhabited

def isDigitChar (c : Char) : Bool :=
  '0' ≤ c && c ≤ '9'

def isCommaOrSpace (c : Char) : Bool :=
  c == ',' || isWhitespace c

/-- Parse `\d+` at the start of `cs`, returning `some (n, rest)` if at least one digit is present. -/
def parseNatAux (acc : Nat) (hasDigit : Bool) : List Char → Option (Nat × List Char)
  | c :: rest =>
    if isDigitChar c then
      parseNatAux (acc * 10 + (c.toNat - '0'.toNat)) true rest
    else if hasDigit then
      some (acc, c :: rest)
    else
      none
  | [] => none

/-- Parse zero or more `, \d+` followed by `']'`. -/
def parseMarkerRest (fuel : Nat) (accRev : List Nat) (rest : List Char) : Option (List Nat × List Char) :=
  match fuel with
  | 0 => none
  | fuel' + 1 =>
    match rest.dropWhile isWhitespace with
    | ']' :: after => some (accRev.reverse, after)
    | ',' :: afterComma =>
      match parseNatAux 0 false (afterComma.dropWhile isWhitespace) with
      | some (n, rem) => parseMarkerRest fuel' (n :: accRev) rem
      | none => none
    | _ => none

/-- Parse `\d+(?:\s*,\s*\d+)*` followed by `']'`.
    Returns `some (nums, rest)` if matched, or `none` otherwise. -/
def parseMarkerBody (cs : List Char) : Option (List Nat × List Char) :=
  match parseNatAux 0 false cs with
  | some (n0, rem) => parseMarkerRest (rem.length + 1) [n0] rem
  | none => none



/-- Scan `answer` left-to-right for `_MARKER = re.compile(r"\[(\d+(?:\s*,\s*\d+)*)\]")`,
    capturing each marker's `claim` (text since the last `.` or `\n`) and parsed `nums`.
    Uses fuel `cs.length + 1` for structural termination without `partial`. -/
def scanMarkersAux (fuel : Nat) (claimRev : List Char) (accRev : List MarkerSpan) :
    List Char → List MarkerSpan
  | [] => accRev.reverse
  | c :: cs =>
    match fuel with
    | 0 => accRev.reverse
    | fuel' + 1 =>
      if c == '[' then
        match parseMarkerBody cs with
        | some (nums, after) =>
          let span : MarkerSpan := { claim := String.ofList claimRev.reverse, nums := nums }
          -- Note: Python's regex advances past `]`, and `claim` for any subsequent marker
          -- starts after the last `.` or `\n` in the full answer; since `[...]` contains
          -- neither `.` nor `\n`, appending `[...]` (or keeping claimRev) preserves `.`/`\n`
          -- boundaries, except non-boundary chars inside `[...]` are part of `answer[start:m.start()]`.
          -- To match `answer[start:m2.start()]` literally, we include the consumed bracket chars in claimRev.
          let consumedLen := cs.length - after.length
          let bracketChars := '[' :: cs.take consumedLen
          scanMarkersAux fuel' (bracketChars.reverse ++ claimRev) (span :: accRev) after
        | none =>
          scanMarkersAux fuel' (c :: claimRev) accRev cs
      else if c == '.' || c == '\n' then
        scanMarkersAux fuel' [] accRev cs
      else
        scanMarkersAux fuel' (c :: claimRev) accRev cs

/-- Extract all `[n]` / `[n1, n2]` marker spans from `answer` in left-to-right order. -/
def scanMarkers (answer : String) : List MarkerSpan :=
  let cs := answer.toList
  scanMarkersAux (cs.length + 1) [] [] cs

/-- 1-based lookup into `items`: `items[n - 1]` when `1 ≤ n ≤ items.length`, else `none`. -/
def lookupItem? (items : List RecalledItem) (n : Nat) : Option RecalledItem :=
  if 1 ≤ n ∧ n ≤ items.length then
    items[n - 1]?
  else
    none

/-- Build a single `Citation` for marker number `n` and `claim` against `items`. -/
def mkCitation (items : List RecalledItem) (claim : String) (n : Nat) : Citation :=
  match lookupItem? items n with
  | none => { n := n, known := false }
  | some it =>
    { n := n
      known := true
      source := some it.source
      createdOn := it.createdOn
      snippet := some (supportingSnippet it.originalChunk claim)
      exactSnippet := it.exactSnippet }

/-- Process a list of `(claim, n)` pairs in order, deduplicating `n` by first appearance. -/
def buildCitationsFromPairsAux (items : List RecalledItem) (seen : List Nat) (accRev : List Citation) :
    List (String × Nat) → List Citation
  | [] => accRev.reverse
  | (claim, n) :: rest =>
    if seen.contains n then
      buildCitationsFromPairsAux items seen accRev rest
    else
      let cit := mkCitation items claim n
      buildCitationsFromPairsAux items (n :: seen) (cit :: accRev) rest

/-- Flatten `MarkerSpan` list into `(claim, n)` pairs in marker-then-number order. -/
def flattenMarkerSpans (spans : List MarkerSpan) : List (String × Nat) :=
  spans.foldr (fun sp acc => sp.nums.map (fun n => (sp.claim, n)) ++ acc) []

/-- Pure specification of `prospecta/cited.py:build_citations`. -/
def buildCitations (answer : String) (items : List RecalledItem) : List Citation :=
  buildCitationsFromPairsAux items [] [] (flattenMarkerSpans (scanMarkers answer))

/-- Format a single known citation line `[n] [source | date] "snippet"`. -/
def formatCitationLine (c : Citation) : String :=
  let src := c.source.getD ""
  let dt := c.createdOn.getD "unknown"
  let snip := c.snippet.getD ""
  s!"[{c.n}] [{src} | {dt}] \"{snip}\""

/-- Pure specification of `prospecta/cited.py:render_answer`:
    if no citations have `known = true`, returns `answer` verbatim;
    otherwise appends `\n\nSources:\n` followed by formatted known citation lines. -/
def renderAnswer (answer : String) (citations : List Citation) : String :=
  let known := citations.filter (fun c => c.known)
  if known.isEmpty then
    answer
  else
    let lines := known.map formatCitationLine
    answer ++ "\n\nSources:\n" ++ String.intercalate "\n" lines

end ProspectaSpec.Cited

end
