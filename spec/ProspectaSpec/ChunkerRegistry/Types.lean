module

public import ProspectaSpec.Basic

@[expose] public section

namespace ProspectaSpec.ChunkerRegistry

open ProspectaSpec

/-! ## 1. Paragraph Chunker (`prospecta/_chunker.py:chunk_paragraphs`) -/

/-- Default max characters per chunk (`prospecta/source.py:CHUNK_MAX_CHARS`). -/
def defaultMaxChars : Nat := 1000

/-- Default overlap in characters (`prospecta/source.py:CHUNK_OVERLAP_CHARS`). -/
def defaultOverlap : Nat := 100

/-- A child chunk: `content == original_text[char_start:char_end]`.

    incubating: candidate vbm-chunk -/
structure ParagraphChunk where
  ordinal : Nat
  charStart : Nat
  charEnd : Nat
  content : String
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Errors raised by `chunkParagraphs`. -/
inductive ChunkerError where
  | nonPositiveMaxChars
  deriving Repr, DecidableEq, BEq, Inhabited

namespace ChunkerError

def toString : ChunkerError → String
  | .nonPositiveMaxChars => "max_chars must be positive"

end ChunkerError

/-- Slice `chars[s:e]` (character-indexed, matching Python `text[s:e]`). -/
def sliceChars (chars : Array Char) (s e : Nat) : String :=
  String.ofList ((chars.toList.drop s).take (e - s))

/-- Whitespace predicate matching Python `str.isspace()` on ASCII + common Unicode whitespace. -/
def isSpaceChar (c : Char) : Bool :=
  c.isWhitespace

/-- Advance `s` while `s < hi` and `chars[s]` is whitespace. -/
def skipLeadingWs (chars : Array Char) (s hi : Nat) : Nat :=
  if h : s < hi then
    if hbound : s < chars.size then
      if isSpaceChar chars[s] then skipLeadingWs chars (s + 1) hi
      else s
    else s
  else s
termination_by hi - s

/-- Retreat `e` while `lo < e` and `chars[e - 1]` is whitespace. -/
def skipTrailingWs (chars : Array Char) (lo e : Nat) : Nat :=
  if h : lo < e then
    if hbound : e - 1 < chars.size then
      if isSpaceChar chars[e - 1] then skipTrailingWs chars lo (e - 1)
      else e
    else e
  else e
termination_by e - lo

/-- Strip leading and trailing whitespace from `[lo, hi)`, returning `none` if empty. -/
def stripSpan (chars : Array Char) (lo hi : Nat) : Option (Nat × Nat) :=
  let s := skipLeadingWs chars lo hi
  let e := skipTrailingWs chars s hi
  if s < e then some (s, e) else none

/-- Advance `j` through `' '` and `'\t'` characters. -/
def skipSpacesAndTabs (chars : Array Char) (j : Nat) : Nat :=
  if h : j < chars.size then
    let c := chars[j]
    if c == ' ' || c == '\t' then skipSpacesAndTabs chars (j + 1)
    else j
  else j
termination_by chars.size - j

/-- Advance `j` through `'\n'` characters. -/
def skipNewlines (chars : Array Char) (j : Nat) : Nat :=
  if h : j < chars.size then
    if chars[j] == '\n' then skipNewlines chars (j + 1)
    else j
  else j
termination_by chars.size - j

/-- Match `_PARA_BREAK = r"\n[ \t]*\n+"` starting at `i`; returns `some endIdx` with `i < endIdx`
    if matched, else `none`. -/
def findParaBreakEnd (chars : Array Char) (i : Nat) : Option Nat :=
  if h : i < chars.size then
    if chars[i] == '\n' then
      let j1 := skipSpacesAndTabs chars (i + 1)
      if h2 : j1 < chars.size then
        if chars[j1] == '\n' then
          some (skipNewlines chars (j1 + 1))
        else none
      else none
    else none
  else none

/-- Tail-recursive scan for `_paragraph_spans`. -/
def paragraphSpansAux (chars : Array Char) (pos i : Nat) (acc : List (Nat × Nat)) :
    List (Nat × Nat) :=
  if _h : i < chars.size then
    match findParaBreakEnd chars i with
    | some nxt =>
      let acc' := match stripSpan chars pos i with
        | some sp => sp :: acc
        | none => acc
      if i < nxt then
        paragraphSpansAux chars nxt nxt acc'
      else
        paragraphSpansAux chars (i + 1) (i + 1) acc'
    | none =>
      paragraphSpansAux chars pos (i + 1) acc
  else
    let acc' := match stripSpan chars pos chars.size with
      | some sp => sp :: acc
      | none => acc
    acc'.reverse
termination_by chars.size - i

/-- Stripped `(start, end)` spans of the paragraphs of `text` (`_paragraph_spans`).

    incubating: candidate vbm-chunk -/
def paragraphSpans (text : String) : List (Nat × Nat) :=
  paragraphSpansAux text.toList.toArray 0 0 []

/-- Search backwards in `[lo, hi)` for `' '` or `'\n'`, matching
    `max(text.rfind(" ", lo, hi), text.rfind("\n", lo, hi))`. -/
def rfindSpaceOrNl (chars : Array Char) (lo hi : Nat) : Option Nat :=
  if h : lo < hi then
    let idx := hi - 1
    if hbound : idx < chars.size then
      let c := chars[idx]
      if c == ' ' || c == '\n' then some idx
      else rfindSpaceOrNl chars lo idx
    else rfindSpaceOrNl chars lo idx
  else none
termination_by hi - lo

/-- Advance `ns` forward while `ns < e` and `not text[ns - 1].isspace()`. -/
def advanceToWordStart (chars : Array Char) (ns e : Nat) : Nat :=
  if h : ns < e then
    if hpos : 0 < ns then
      if hbound : ns - 1 < chars.size then
        if !isSpaceChar chars[ns - 1] then advanceToWordStart chars (ns + 1) e
        else ns
      else ns
    else ns
  else ns
termination_by e - ns

/-- Tail-recursive `_split_long` splitting `[start, endIdx)` into `≤ maxChars` pieces. -/
def splitLongAux (chars : Array Char) (endIdx maxChars overlap s : Nat)
    (hmax : 0 < maxChars) (acc : List (Nat × Nat)) : List (Nat × Nat) :=
  if hs : s < endIdx then
    let e0 := min (s + maxChars) endIdx
    let e :=
      if e0 < endIdx then
        match rfindSpaceOrNl chars (s + 1) e0 with
        | some ws => if s < ws then ws else e0
        | none => e0
      else e0
    let acc' := match stripSpan chars s e with
      | some sp => sp :: acc
      | none => acc
    if he : e ≥ endIdx then
      acc'.reverse
    else
      let ns0 := max (e - overlap) (s + 1)
      let ns := advanceToWordStart chars ns0 e
      let s' := if ns < e then ns else e
      if hprog : s < s' then
        have hlt : endIdx - s' < endIdx - s := by exact Nat.sub_lt_sub_left hs hprog
        splitLongAux chars endIdx maxChars overlap s' hmax acc'
      else
        acc'.reverse
  else
    acc.reverse
termination_by endIdx - s

/-- Split one over-long paragraph `[start, endIdx)` at whitespace into `≤ maxChars` pieces.

    incubating: candidate vbm-chunk -/
def splitLong (chars : Array Char) (start endIdx maxChars overlap : Nat)
    (hmax : 0 < maxChars) : List (Nat × Nat) :=
  splitLongAux chars endIdx maxChars overlap start hmax []

/-- Build unit spans for `chunkParagraphs`. -/
def buildUnits (chars : Array Char) (spans : List (Nat × Nat)) (maxChars overlap : Nat)
    (hmax : 0 < maxChars) : List (Nat × Nat) :=
  spans.foldl (fun acc (s, e) =>
    if e - s ≤ maxChars then acc ++ [(s, e)]
    else acc ++ splitLong chars s e maxChars overlap hmax) []

/-- Greedily extend `j` while `j < uArr.size` and `uArr[j].2 - startChar ≤ maxChars`. -/
def extendChunk (uArr : Array (Nat × Nat)) (maxChars startChar j : Nat) : Nat :=
  if hj : j < uArr.size then
    if uArr[j].2 - startChar ≤ maxChars then
      extendChunk uArr maxChars startChar (j + 1)
    else j
  else j
termination_by uArr.size - j

/-- Rewind `k` from `j` while `k - 1 > i` and `endChar - uArr[k - 1].1 ≤ overlap`. -/
def rewindOverlap (uArr : Array (Nat × Nat)) (i endChar overlap k : Nat) : Nat :=
  if hk : i + 1 < k then
    if hbound : k - 1 < uArr.size then
      if endChar - uArr[k - 1].1 ≤ overlap then
        rewindOverlap uArr i endChar overlap (k - 1)
      else k
    else k
  else k
termination_by k - (i + 1)

/-- Tail-recursive greedy packing of units into `ParagraphChunk`s with overlap. -/
def packUnitsAux (chars : Array Char) (uArr : Array (Nat × Nat))
    (maxChars overlap i ordinal : Nat) (acc : List ParagraphChunk) : List ParagraphChunk :=
  if hi : i < uArr.size then
    let startChar := uArr[i].1
    let j := extendChunk uArr maxChars startChar (i + 1)
    let j1 := if i < j then j - 1 else i
    let endChar := if hjb : j1 < uArr.size then uArr[j1].2 else uArr[i].2
    let chunk : ParagraphChunk :=
      { ordinal := ordinal
        charStart := startChar
        charEnd := endChar
        content := sliceChars chars startChar endChar }
    let acc' := chunk :: acc
    if hj : j ≥ uArr.size then
      acc'.reverse
    else
      let k := rewindOverlap uArr i endChar overlap j
      if hprog : i < k then
        have hlt : uArr.size - k < uArr.size - i := by exact Nat.sub_lt_sub_left hi hprog
        packUnitsAux chars uArr maxChars overlap k (ordinal + 1) acc'
      else
        acc'.reverse
  else
    acc.reverse
termination_by uArr.size - i

/-- Clamp overlap to `[0, maxChars / 2]` (`max(0, min(overlap, max_chars // 2))`). -/
def clampOverlap (maxChars : Nat) (overlap : Int) : Nat :=
  if overlap ≤ 0 then 0
  else min overlap.toNat (maxChars / 2)

/-- Pure specification of `prospecta/_chunker.py:chunk_paragraphs`.
    Returns `.error .nonPositiveMaxChars` if `maxChars = 0`.

    incubating: candidate vbm-chunk -/
def chunkParagraphs (text : String) (maxChars : Nat := defaultMaxChars)
    (overlap : Int := Int.ofNat defaultOverlap) : Except ChunkerError (List ParagraphChunk) :=
  if hmax : maxChars = 0 then
    .error .nonPositiveMaxChars
  else
    have hpos : 0 < maxChars := Nat.pos_of_ne_zero hmax
    let effOverlap := clampOverlap maxChars overlap
    let chars := text.toList.toArray
    let spans := paragraphSpansAux chars 0 0 []
    let units := buildUnits chars spans maxChars effOverlap hpos
    .ok (packUnitsAux chars units.toArray maxChars effOverlap 0 0 [])

/-! ## 2. Channel Registry (`prospecta/channels/registry.py`) -/

/-- The one active Stage 1 channel (`HybridChunks.name`). -/
def hybridChunkName : String := "hybrid_chunk"

/-- Registry predicate: whether `name` is a known channel in `REGISTRY`. -/
def isKnownChannel (name : String) : Bool :=
  name == hybridChunkName

/-- Weight value in a channel config entry. -/
inductive ChannelWeight where
  | num (r : ExactRat)
  | invalid
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Typed representation of a channel config dict entry (`prospecta/channels/registry.py`). -/
structure ChannelEntry where
  name : Option String := none
  enabled : Bool := true
  weight : Option ChannelWeight := none
  params : List (String × String) := []
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Canonical default channel entry (`DEFAULT_CHANNEL_ENTRY`). -/
def defaultChannelEntry : ChannelEntry :=
  { name := some hybridChunkName
    enabled := true
    weight := some (.num ExactRat.one)
    params := [] }

/-- Errors raised by `validateChannelConfig`. -/
inductive ChannelConfigError where
  | notAList
  | unknownChannel (name : Option String)
  | duplicateChannel (name : String)
  | invalidWeight (name : String)
  deriving Repr, DecidableEq, BEq, Inhabited

namespace ChannelConfigError

def toString : ChannelConfigError → String
  | .notAList => "channel_config must be a list"
  | .unknownChannel (some n) => s!"unknown channel '{n}'; known: ['hybrid_chunk']"
  | .unknownChannel none => "unknown channel None; known: ['hybrid_chunk']"
  | .duplicateChannel n => s!"channel '{n}' configured twice"
  | .invalidWeight n => s!"channel '{n}': weight must be a number >= 0"

end ChannelConfigError

/-- Check whether an entry's weight is valid (omitted or a number `≥ 0`). -/
def checkChannelWeight : Option ChannelWeight → Bool
  | none => true
  | some (.num r) => ExactRat.le ExactRat.zero r
  | some .invalid => false

/-- Validate a new `channel_config` (`validate_channel_config`).
    Only `hybrid_chunk` may be named, at most once, with `weight ≥ 0`. `[]` is valid. -/
def validateChannelConfig (config : List ChannelEntry) : Except ChannelConfigError Unit :=
  go config []
where
  go : List ChannelEntry → List String → Except ChannelConfigError Unit
    | [], _ => .ok ()
    | e :: rest, seen =>
      match e.name with
      | none => .error (.unknownChannel none)
      | some n =>
        if !isKnownChannel n then
          .error (.unknownChannel (some n))
        else if seen.contains n then
          .error (.duplicateChannel n)
        else if !checkChannelWeight e.weight then
          .error (.invalidWeight n)
        else
          go rest (n :: seen)

/-- Whether an entry names a channel in `REGISTRY`. -/
def entryIsKnown (e : ChannelEntry) : Bool :=
  match e.name with
  | some n => isKnownChannel n
  | none => false

/-- Effective channel config (`effective_channel_config`):
    returns `stored` unchanged if any entry names a known channel;
    otherwise prepends `defaultChannelEntry` to `stored`. -/
def effectiveChannelConfig (stored : List ChannelEntry) : List ChannelEntry :=
  if stored.any entryIsKnown then stored
  else defaultChannelEntry :: stored

/-- Channel names in `config` not in `REGISTRY` (`ignored_channels`). -/
def ignoredChannels (config : List ChannelEntry) : List String :=
  config.filterMap fun e =>
    match e.name with
    | some n => if isKnownChannel n then none else some n
    | none => none

/-- Enabled known channels in config order (`build_channels`). -/
def buildChannels (config : List ChannelEntry) : List ChannelEntry :=
  config.filter fun e => entryIsKnown e && e.enabled

end ProspectaSpec.ChunkerRegistry

end
