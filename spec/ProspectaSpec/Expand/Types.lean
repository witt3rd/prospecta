module

public import ProspectaSpec.Basic
public import ProspectaSpec.Stages.Types
public import ProspectaSpec.DreamCluster.Types

@[expose] public section

namespace ProspectaSpec.Expand

open ProspectaSpec
open ProspectaSpec.Stages
open ProspectaSpec.DreamCluster

/-! ## 1. `clean_window`: Date Parsing, Bounds & Ordering (`prospecta/_expand.py`) -/

/-- Calendar date `(year, month, day)`. -/
structure SimpleDate where
  year : Nat
  month : Nat
  day : Nat
  deriving Repr, DecidableEq, BEq, Inhabited

namespace SimpleDate

/-- Minimum allowed date (`prospecta/_expand.py:MIN_DATE = date(1990, 1, 1)`). -/
def minDate : SimpleDate :=
  { year := 1990, month := 1, day := 1 }

/-- Gregorian leap year predicate. -/
def isLeapYear (y : Nat) : Bool :=
  (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0)

/-- Number of days in month `m` (`1..12`) of year `y`. -/
def daysInMonth (y m : Nat) : Nat :=
  match m with
  | 1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
  | 4 | 6 | 9 | 11 => 30
  | 2 => if isLeapYear y then 29 else 28
  | _ => 0

/-- Valid calendar date predicate (`1 ≤ year ≤ 9999`, `1 ≤ month ≤ 12`, `1 ≤ day ≤ daysInMonth`). -/
def isValid (d : SimpleDate) : Bool :=
  1 ≤ d.year && d.year ≤ 9999 &&
  1 ≤ d.month && d.month ≤ 12 &&
  1 ≤ d.day && d.day ≤ daysInMonth d.year d.month

/-- Lexicographical date comparison `a ≤ b`. -/
def le (a b : SimpleDate) : Bool :=
  a.year < b.year ||
  (a.year == b.year && (a.month < b.month || (a.month == b.month && a.day ≤ b.day)))

/-- Advance a valid `SimpleDate` by 1 calendar day. -/
def nextDay (d : SimpleDate) : SimpleDate :=
  if d.day < daysInMonth d.year d.month then
    { d with day := d.day + 1 }
  else if d.month < 12 then
    { year := d.year, month := d.month + 1, day := 1 }
  else
    { year := d.year + 1, month := 1, day := 1 }

/-- Advance a `SimpleDate` by `n` calendar days (`today + timedelta(days=n)`). -/
def addDays (d : SimpleDate) : Nat → SimpleDate
  | 0 => d
  | n + 1 => addDays (nextDay d) n

def pad2 (n : Nat) : String :=
  if n < 10 then s!"0{n}" else toString n

def pad4 (n : Nat) : String :=
  if n < 10 then s!"000{n}"
  else if n < 100 then s!"00{n}"
  else if n < 1000 then s!"0{n}"
  else toString n

/-- Format `SimpleDate` as `YYYY-MM-DD`. -/
def toIso (d : SimpleDate) : String :=
  s!"{pad4 d.year}-{pad2 d.month}-{pad2 d.day}"

end SimpleDate

def isAsciiDigit (c : Char) : Bool :=
  '0' ≤ c && c ≤ '9'

def parseDigitsNat? (cs : List Char) : Option Nat :=
  if cs.isEmpty || !cs.all isAsciiDigit then
    none
  else
    some (cs.foldl (fun acc c => acc * 10 + (c.toNat - '0'.toNat)) 0)

def isSpaceChar (c : Char) : Bool :=
  c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\x0b' || c == '\x0c'

def stripTrailingWS (cs : List Char) : List Char :=
  (cs.reverse.dropWhile isSpaceChar).reverse

/-- Parse `YYYY`, `YYYY-MM`, or `YYYY-MM-DD` (with optional leading/trailing whitespace and
    `[T ].*` timestamp suffix), matching `prospecta/_expand.py:_parse_day`. -/
def parseDay (raw : String) (isEnd : Bool) : Option SimpleDate :=
  let cs := stripTrailingWS (raw.toList.dropWhile isSpaceChar)
  -- Split off optional `[T ].*` suffix
  let datePart := cs.takeWhile (fun c => c != 'T' && c != ' ')
  match datePart with
  | [y1, y2, y3, y4] => do
    let y ← parseDigitsNat? [y1, y2, y3, y4]
    let d : SimpleDate := if isEnd then { year := y, month := 12, day := 31 }
                          else { year := y, month := 1, day := 1 }
    if d.isValid then some d else none
  | [y1, y2, y3, y4, '-', m1, m2] => do
    let y ← parseDigitsNat? [y1, y2, y3, y4]
    let m ← parseDigitsNat? [m1, m2]
    let first : SimpleDate := { year := y, month := m, day := 1 }
    if !first.isValid then none
    else if isEnd then
      some { year := y, month := m, day := SimpleDate.daysInMonth y m }
    else
      some first
  | [y1, y2, y3, y4, '-', m1, m2, '-', d1, d2] => do
    let y ← parseDigitsNat? [y1, y2, y3, y4]
    let m ← parseDigitsNat? [m1, m2]
    let day ← parseDigitsNat? [d1, d2]
    let d : SimpleDate := { year := y, month := m, day := day }
    if d.isValid then some d else none
  | _ => none

/-- Core window validation on parsed `Option SimpleDate` bounds:
    each present bound must satisfy `minDate ≤ d ≤ limit`, and if both are present `lo ≤ hi`.
    Any violation drops the whole window to `(none, none)`. -/
def cleanWindowDates (lo? hi? : Option SimpleDate) (limit : SimpleDate) :
    Option SimpleDate × Option SimpleDate :=
  let inRange (d : SimpleDate) : Bool :=
    SimpleDate.le SimpleDate.minDate d && SimpleDate.le d limit
  let loOk := match lo? with | none => true | some lo => inRange lo
  let hiOk := match hi? with | none => true | some hi => inRange hi
  if !loOk || !hiOk then
    (none, none)
  else
    match lo?, hi? with
    | some lo, some hi =>
      if SimpleDate.le lo hi then (some lo, some hi) else (none, none)
    | _, _ => (lo?, hi?)

/-- Pure specification of `prospecta/_expand.py:clean_window`. -/
def cleanWindow (dateFrom dateTo : Option String) (today : SimpleDate) :
    Option String × Option String :=
  let lo? := dateFrom.bind (fun s => parseDay s false)
  let hi? := dateTo.bind (fun s => parseDay s true)
  let limit := SimpleDate.addDays today 366
  let (lo'?, hi'?) := cleanWindowDates lo? hi? limit
  (lo'?.map SimpleDate.toIso, hi'?.map SimpleDate.toIso)

/-! ## 2. Verbatim `guard_terms` (`prospecta/_expand.py:guard_terms`) -/

/-- One structured search of a query expansion (`prospecta/_types.py:SearchSpec`). -/
structure SearchSpec where
  query : String
  terms : List String := []
  dateFrom : Option String := none
  dateTo : Option String := none
  deriving Repr, DecidableEq, BEq, Inhabited

def collapseSpacesChars : Bool → List Char → List Char
  | _, [] => []
  | prevSpace, c :: cs =>
    if isSpaceChar c then
      if prevSpace then collapseSpacesChars true cs
      else ' ' :: collapseSpacesChars true cs
    else
      c :: collapseSpacesChars false cs

def stripQuotesAndSpaces (cs : List Char) : List Char :=
  let pred := fun c => isSpaceChar c || c == '"'
  (cs.dropWhile pred).reverse.dropWhile pred |>.reverse

/-- Normalize a term for verbatim comparison: strip spaces/`"`, collapse internal whitespace,
    and lowercase ASCII (`prospecta/_expand.py:_norm`). -/
def normTerm (t : String) : String :=
  let stripped := stripQuotesAndSpaces t.toList
  let collapsed := stripTrailingWS ((collapseSpacesChars false stripped).dropWhile isSpaceChar)
  String.ofList (collapsed.map (fun c =>
    if 'A' ≤ c && c ≤ 'Z' then Char.ofNat (c.toNat + 32) else c))

/-- List-prefix check `p` is a prefix of `s`. -/
def isPrefixChars : List Char → List Char → Bool
  | [], _ => true
  | _ :: _, [] => false
  | x :: xs, y :: ys => x == y && isPrefixChars xs ys

/-- List-infix check `needle` is a contiguous sublist of `haystack`. -/
def isInfixChars (needle : List Char) : List Char → Bool
  | [] => needle.isEmpty
  | c :: cs => isPrefixChars needle (c :: cs) || isInfixChars needle cs

/-- Substring check `needle ∈ haystack` (`needle in haystack`). -/
def containsSubstr (haystack needle : String) : Bool :=
  isInfixChars needle.toList haystack.toList

/-- Combined normalized-terms string across all searches, matching
    `" | ".join(_norm(t) for s in searches for t in s.terms)`. -/
def haveTermsString (searches : List SearchSpec) : String :=
  String.intercalate " | " (searches.flatMap (fun s => s.terms.map normTerm))

/-- Pure specification of `prospecta/_expand.py:guard_terms` given pre-extracted `verbatimTerms`:
    every term `t ∈ verbatimTerms` whose `normTerm t` is not a substring of `haveTermsString searches`
    is appended to the first search's `terms`. Returns `(searches', putBack)`. -/
def guardTerms (searches : List SearchSpec) (verbatimTerms : List String) :
    List SearchSpec × List String :=
  match searches with
  | [] => ([], [])
  | s0 :: rest =>
    let haveStr := haveTermsString (s0 :: rest)
    let back := verbatimTerms.filter (fun t => !containsSubstr haveStr (normTerm t))
    if back.isEmpty then
      (s0 :: rest, [])
    else
      ({ s0 with terms := s0.terms ++ back } :: rest, back)

/-! ## 3. `normalize_decision` (`prospecta/_expand.py:normalize_decision`) -/

/-- Stage 0 gate decision (`prospecta/_types.py:GateDecision`). -/
structure GateDecision where
  needsMemory : ExactRat
  skip : Bool := false
  reason : Option String := none
  model : Option String := none
  tokensIn : Option Int := none
  tokensOut : Option Int := none
  costUsd : Option ExactRat := none
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Typed representation of the dynamic Python inputs accepted by `normalize_decision`. -/
inductive RawDecisionInput where
  | decision (d : GateDecision)
  | boolVal (b : Bool)
  | numVal (r : ExactRat) (isFinite : Bool := true)
  | mappingVal (needsMemory? : Option ExactRat) (isNum : Bool := true)
      (skip : Bool := false) (reason : Option String := none)
      (model : Option String := none) (tokensIn : Option Int := none)
      (tokensOut : Option Int := none) (costUsd : Option ExactRat := none)
  | invalid (kind : String)
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Pure specification of `prospecta/_expand.py:normalize_decision`. -/
def normalizeDecision (out : RawDecisionInput) : Except String GateDecision :=
  match out with
  | .decision d => .ok d
  | .boolVal b =>
    .ok { needsMemory := if b then ExactRat.one else ExactRat.zero }
  | .numVal r isFinite =>
    if isFinite && inUnitInterval r then
      .ok { needsMemory := r }
    else
      .error "a gate decision must be a GateDecision, a number in 0..1, a bool or a mapping with needs_memory"
  | .mappingVal (some nm) true skip reason model tokensIn tokensOut costUsd =>
    .ok {
      needsMemory := nm
      skip := skip
      reason := reason
      model := model
      tokensIn := tokensIn
      tokensOut := tokensOut
      costUsd := costUsd
    }
  | _ =>
    .error "a gate decision must be a GateDecision, a number in 0..1, a bool or a mapping with needs_memory"

/-! ## 4. `merge_records` & `deduplicate_by_meaning` (`prospecta/_expand.py`, `prospecta/stages.py`) -/

/-- Input record to `merge_records` (`prospecta/_types.py:RecalledMemory` fields used by merge). -/
structure MergeRecordInput where
  documentId : String
  itemId : Option String := none
  source : String
  originalChunk : String
  score : ExactRat
  relevanceScore : Option ExactRat := none
  hasExactSnippet : Bool := false
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Output record of `merge_records`. -/
structure MergedOutput where
  documentId : String
  source : String
  relevanceScore : ExactRat
  foundBy : List Nat
  collapsedIds : List String := []
  collapsedSources : List String := []
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Effective score of a record: `relevance_score` if present, else `score`. -/
def effectiveScore (it : MergeRecordInput) : ExactRat :=
  it.relevanceScore.getD it.score

/-- Internal merge accumulator (`prospecta/_expand.py:_Merged`). -/
structure MergedAcc where
  item : MergeRecordInput
  score : ExactRat
  foundBy : List Nat
  collapsed : List (String × String) := []
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Insert a `Nat` into a sorted deduplicated `List Nat`. -/
def insertSortedNat (n : Nat) : List Nat → List Nat
  | [] => [n]
  | x :: xs =>
    if n < x then n :: x :: xs
    else if n == x then x :: xs
    else x :: insertSortedNat n xs

/-- Union of two sorted deduplicated `List Nat`s. -/
def unionSortedNat (a b : List Nat) : List Nat :=
  b.foldl (fun acc n => insertSortedNat n acc) a

/-- Absorb a near-copy `other` into `self` (`prospecta/_expand.py:_Merged.absorb`). -/
def MergedAcc.absorb (self other : MergedAcc) : MergedAcc :=
  { self with
    foundBy := unionSortedNat self.foundBy other.foundBy
    collapsed := self.collapsed ++ [(other.item.documentId, other.item.source)] ++ other.collapsed }

def upsertMerged (n : Nat) (it : MergeRecordInput) : List MergedAcc → List MergedAcc
  | [] => [{ item := it, score := effectiveScore it, foundBy := [n], collapsed := [] }]
  | m :: rest =>
    if m.item.documentId == it.documentId then
      let s := effectiveScore it
      let found' := insertSortedNat n m.foundBy
      let better := ExactRat.lt m.score s ||
        (m.score.num * Int.ofNat s.den == s.num * Int.ofNat m.score.den &&
         it.hasExactSnippet && !m.item.hasExactSnippet)
      let m' :=
        if better then { m with item := it, score := s, foundBy := found' }
        else { m with foundBy := found' }
      m' :: rest
    else
      m :: upsertMerged n it rest

/-- Sort comparator for `MergedAcc`: `(-score, -foundBy.length, source, documentId)`. -/
def mergedAccLt (a b : MergedAcc) : Bool :=
  if ExactRat.lt b.score a.score then true
  else if a.score.num * Int.ofNat b.score.den == b.score.num * Int.ofNat a.score.den then
    if b.foundBy.length < a.foundBy.length then true
    else if a.foundBy.length == b.foundBy.length then
      if a.item.source < b.item.source then true
      else if a.item.source == b.item.source then decide (a.item.documentId < b.item.documentId)
      else false
    else false
  else false

/-- Majority vector dimension in `vectors` over `order` (tie-broken by larger dimension),
    matching `prospecta/stages.py:deduplicate_by_meaning`. -/
def majorityVectorDim (vectors : List (Option (List Int))) (order : List Nat) : Nat :=
  let counts : List (Nat × Nat) :=
    order.foldl (fun acc i =>
      match (vectors[i]?).join with
      | none => acc
      | some v =>
        let len := v.length
        match acc.find? (fun p => p.1 == len) with
        | some _ => acc.map (fun p => if p.1 == len then (p.1, p.2 + 1) else p)
        | none => acc ++ [(len, 1)]) []
  let best := counts.foldl (fun best p =>
    if p.2 > best.2 || (p.2 == best.2 && p.1 > best.1) then p else best) (0, 0)
  best.1

/-- Usable vector at index `i`: `some v` iff `v` has length `dim > 0` and `intNormSq v > 0`. -/
def usableVectorAt (vectors : List (Option (List Int))) (dim i : Nat) : Option (List Int) :=
  if dim == 0 then none
  else match (vectors[i]?).join with
  | none => none
  | some v =>
    if v.length == dim && intNormSq v > 0 then some v else none

/-- One greedy step of `deduplicateByMeaning`. -/
def meaningDedupStep (vectors : List (Option (List Int))) (dim : Nat) (threshold : ExactRat)
    (state : List Nat × List (Nat × Nat) × List Nat) (i : Nat) :
    List Nat × List (Nat × Nat) × List Nat :=
  let (survivors, collapsed, kept) := state
  match usableVectorAt vectors dim i with
  | none => (survivors ++ [i], collapsed, kept)
  | some u =>
    match kept.find? (fun k =>
      match usableVectorAt vectors dim k with
      | some ku => cosineMeetsThreshold ku u threshold
      | none => false) with
    | some twin => (survivors, collapsed ++ [(i, twin)], kept)
    | none => (survivors ++ [i], collapsed, kept ++ [i])

/-- Pure specification of `prospecta/stages.py:deduplicate_by_meaning` on exact integer vectors. -/
def deduplicateByMeaning (vectors : List (Option (List Int))) (order : List Nat)
    (threshold : ExactRat := defaultNearCopyCosine) : List Nat × List (Nat × Nat) :=
  let dim := majorityVectorDim vectors order
  let (surv, coll, _) := order.foldl (meaningDedupStep vectors dim threshold) ([], [], [])
  (surv, coll)

def setAt {α : Type} (xs : List α) (idx : Nat) (val : α) : List α :=
  xs.mapIdx (fun i x => if i == idx then val else x)

def applyCollapses (ordered : List MergedAcc) (collapses : List (Nat × Nat)) :
    List MergedAcc :=
  collapses.foldl (fun (acc : List MergedAcc) (p : Nat × Nat) =>
    match acc[p.1]?, acc[p.2]? with
    | some mi, some mj => setAt acc p.2 (mj.absorb mi)
    | _, _ => acc) ordered

/-- Pure specification of `prospecta/_expand.py:merge_records`. -/
def mergeWinners (perSearch : List (Nat × List MergeRecordInput))
    (nearCopyJaccard : ExactRat := defaultNearCopyJaccard)
    (vectors : Option (List (String × List Int)) := none)
    (nearCopyCosine : ExactRat := defaultNearCopyCosine) : List MergedAcc :=
  let sortedSearches := SortText.sortBy (fun a b => a.1 < b.1) perSearch
  let best := sortedSearches.foldl (fun acc (n, items) =>
    items.foldl (fun acc' it => upsertMerged n it acc') acc) []
  let ordered0 := SortText.sortBy mergedAccLt best
  let chunks := ordered0.map (fun m => m.item.originalChunk)
  let (survivors0, jaccardColl) :=
    deduplicateNearCopies chunks (List.range ordered0.length) nearCopyJaccard
  let ordered1 : List MergedAcc := applyCollapses ordered0 jaccardColl
  let (survivors, ordered2) : List Nat × List MergedAcc :=
    match vectors with
    | some (vecMap : List (String × List Int)) =>
      if survivors0.length ≥ 2 then
        let byPos : List (Option (List Int)) := survivors0.map (fun idx =>
          match (ordered1[idx]? : Option MergedAcc) with
          | none => none
          | some (m : MergedAcc) =>
            match m.item.itemId with
            | none => none
            | some iid => (vecMap.find? (fun (p : String × List Int) => p.1 == iid)).map Prod.snd)
        let (kept, meaningColl) :=
          deduplicateByMeaning byPos (List.range survivors0.length) nearCopyCosine
        let mappedColl := meaningColl.filterMap (fun (pos, twin) =>
          match survivors0[pos]?, survivors0[twin]? with
          | some i, some j => some (i, j)
          | _, _ => none)
        let ordered' := applyCollapses ordered1 mappedColl
        let surv' := kept.filterMap (fun p => survivors0[p]?)
        (surv', ordered')
      else
        (survivors0, ordered1)
    | none => (survivors0, ordered1)
  survivors.filterMap (fun idx => ordered2[idx]?)

def mergeRecords (perSearch : List (Nat × List MergeRecordInput))
    (nearCopyJaccard : ExactRat := defaultNearCopyJaccard)
    (vectors : Option (List (String × List Int)) := none)
    (nearCopyCosine : ExactRat := defaultNearCopyCosine) : List MergedOutput :=
  (mergeWinners perSearch nearCopyJaccard vectors nearCopyCosine).map fun m =>
      {
        documentId := m.item.documentId
        source := m.item.source
        relevanceScore := m.score
        foundBy := m.foundBy
        collapsedIds := m.collapsed.map Prod.fst
        collapsedSources := (m.collapsed.map Prod.snd).eraseDups
      }

end ProspectaSpec.Expand

end
