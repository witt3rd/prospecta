module

public import ProspectaSpec.Basic
public import ProspectaSpec.Expand.Types

@[expose] public section

namespace ProspectaSpec.FiltersIgnore

open ProspectaSpec
open ProspectaSpec.Expand

/-! ## 1. Common ASCII String Helpers -/

/-- Strip leading and trailing ASCII whitespace (`SimpleDate`/Python `str.strip()`). -/
def stripWS (s : String) : String :=
  String.ofList (stripTrailingWS (s.toList.dropWhile isSpaceChar))

/-- Lowercase ASCII characters in a string. -/
def asciiLower (s : String) : String :=
  String.ofList (s.toList.map (fun c =>
    if 'A' ≤ c && c ≤ 'Z' then Char.ofNat (c.toNat + 32) else c))

/-- Character-slice `text[s:e]`, matching Python `text[s:e]`. -/
def sliceChars (text : String) (s e : Nat) : String :=
  String.ofList ((text.toList.drop s).take (e - s))

/-- Find the first index `i` where `needle` is a prefix of `haystack` starting at `i`. -/
def findSubstrAux (needle : List Char) : List Char → Nat → Option Nat
  | [], idx => if needle.isEmpty then some idx else none
  | c :: cs, idx =>
    if isPrefixChars needle (c :: cs) then some idx
    else findSubstrAux needle cs (idx + 1)

/-- Find the first character offset of `needle` in `haystack` (`haystack.find(needle)`). -/
def findSubstr (haystack needle : String) : Option Nat :=
  findSubstrAux needle.toList haystack.toList 0

/-! ## 2. `coerce_date` & `filter_fields` (`prospecta/_filters.py`) -/

/-- Date keys checked in priority order (`prospecta/_filters.py:_DATE_KEYS`). -/
def dateKeys : List String := ["created_on", "created", "date"]

/-- Kind keys checked in priority order (`prospecta/_filters.py:_KIND_KEYS`). -/
def kindKeys : List String := ["source_kind", "type"]

/-- Scalar metadata value in frontmatter or caller metadata. -/
inductive ScalarValue where
  | null
  | bool (b : Bool)
  | int (n : Int)
  | str (s : String)
  | date (d : SimpleDate)
  | mapping
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Typed representation of a metadata value (`prospecta/_filters.py`). -/
inductive FilterValue where
  | scalar (v : ScalarValue)
  | list (xs : List ScalarValue)
  deriving Repr, DecidableEq, BEq, Inhabited

/-- A single metadata source mapping (association list; first matching key wins). -/
abbrev FilterSource := List (String × FilterValue)

/-- Look up `key` in a `FilterSource`. -/
def lookupKey (src : FilterSource) (key : String) : Option FilterValue :=
  (src.find? (fun p => p.1 == key)).map Prod.snd

/-- Parse a `YYYY-MM-DD[...]` prefix (after stripping whitespace) into a valid `SimpleDate`. -/
def parseIsoDatePrefix (raw : String) : Option SimpleDate :=
  let cs := (stripWS raw).toList
  match cs with
  | y1 :: y2 :: y3 :: y4 :: '-' :: m1 :: m2 :: '-' :: d1 :: d2 :: _ => do
    let y ← parseDigitsNat? [y1, y2, y3, y4]
    let m ← parseDigitsNat? [m1, m2]
    let day ← parseDigitsNat? [d1, d2]
    let d : SimpleDate := { year := y, month := m, day := day }
    if d.isValid then some d else none
  | _ => none

/-- Pure specification of `prospecta/_filters.py:coerce_date`. -/
def coerceDate : FilterValue → Option SimpleDate
  | .scalar (.date d) => if d.isValid then some d else none
  | .scalar (.str s) => parseIsoDatePrefix s
  | _ => none

/-- Extract non-empty trimmed text from a scalar value (`prospecta/_filters.py:_text`). -/
def scalarText : ScalarValue → Option String
  | .null | .bool _ | .mapping => none
  | .int n => some (toString n)
  | .date d => if d.isValid then some d.toIso else none
  | .str s =>
    let t := stripWS s
    if t.isEmpty then none else some t

/-- Pure specification of `prospecta/_filters.py:_text`. -/
def extractText : FilterValue → Option String
  | .scalar v => scalarText v
  | .list [] => none
  | .list (x :: _) => scalarText x

/-- Extracted filter fields (`created_on`, `person`, `source_kind`). -/
structure FilterFields where
  createdOn : Option SimpleDate := none
  person : Option String := none
  sourceKind : Option String := none
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Extract `created_on` from a single source using `dateKeys` precedence. -/
def extractDate (src : FilterSource) : Option SimpleDate :=
  dateKeys.findSome? (fun k => (lookupKey src k).bind coerceDate)

/-- Extract `person` from a single source. -/
def extractPerson (src : FilterSource) : Option String :=
  (lookupKey src "person").bind extractText

/-- Extract `source_kind` from a single source using `kindKeys` precedence. -/
def extractKind (src : FilterSource) : Option String :=
  kindKeys.findSome? (fun k => (lookupKey src k).bind extractText)

/-- Extract all three filter fields from a single source. -/
def extractFromSource (src : FilterSource) : FilterFields :=
  { createdOn := extractDate src
    person := extractPerson src
    sourceKind := extractKind src }

/-- First-non-none merge of two `FilterFields` (`acc` wins over `next`). -/
def mergeFilterFields (acc next : FilterFields) : FilterFields :=
  { createdOn := acc.createdOn.orElse (fun _ => next.createdOn)
    person := acc.person.orElse (fun _ => next.person)
    sourceKind := acc.sourceKind.orElse (fun _ => next.sourceKind) }

/-- Pure specification of `prospecta/_filters.py:filter_fields`:
    first source that carries a non-empty/valid field wins. -/
def filterFields (sources : List FilterSource) : FilterFields :=
  sources.foldl (fun acc src => mergeFilterFields acc (extractFromSource src)) {}

/-! ## 3. `_doc_metadata` & `_body_and_offset` (`prospecta/_retain.py`) -/

/-- Merge two `FilterSource` maps with `overlay` keys winning over `base` keys
    (`{**base, **overlay}`). -/
def dictMerge (base overlay : FilterSource) : FilterSource :=
  overlay ++ base.filter (fun p => !(overlay.any (fun q => q.1 == p.1)))

/-- Pure specification of `prospecta/_retain.py:_doc_metadata`:
    derives `created`, `created_on`, and `person` from `filterFields [metadata, frontmatter]`
    and merges `metadata` on top so caller keys always win. -/
def docMetadata (metadata frontmatter : FilterSource) : FilterSource :=
  let fields := filterFields [metadata, frontmatter]
  let dateEntries : FilterSource :=
    match fields.createdOn with
    | some d =>
      let iso := FilterValue.scalar (.str d.toIso)
      [("created", iso), ("created_on", iso)]
    | none => []
  let personEntries : FilterSource :=
    match fields.person with
    | some p => [("person", FilterValue.scalar (.str p))]
    | none => []
  let derived := dateEntries ++ personEntries
  dictMerge derived metadata

/-- Pure specification of `prospecta/_retain.py:_body_and_offset`:
    given `content` and `parsedBody`, returns `(content, 0)` if `parsedBody` is blank,
    otherwise `(parsedBody, off)` where `off` is the first offset of `parsedBody` in `content`
    (or `0` if not found). -/
def bodyAndOffset (content parsedBody : String) : String × Nat :=
  if (stripWS parsedBody).isEmpty then
    (content, 0)
  else
    match findSubstr content parsedBody with
    | some off => (parsedBody, off)
    | none => (parsedBody, 0)

/-! ## 4. `should_ignore` (`prospecta/_ignore.py`) -/

/-- Directories always excluded (`prospecta/_ignore.py:DEFAULT_IGNORE_DIRS`). -/
def defaultIgnoreDirs : List String :=
  [".git", "__pycache__", ".venv", "venv", "node_modules",
   ".mypy_cache", ".pytest_cache", ".claude", "site-packages"]

/-- Default ignore patterns (`prospecta/_ignore.py:DEFAULT_IGNORE_PATTERNS`). -/
def defaultIgnorePatterns : List String :=
  ["*.pyc", "*.pyo", "*.egg-info"]

/-- Parse `.memoryignore` text into patterns, prepending `defaultIgnorePatterns`,
    stripping whitespace, and skipping blank lines and `#` comments. -/
def parseIgnorePatterns (content : String) : List String :=
  let extra := (content.splitOn "\n").filterMap fun line =>
    let t := stripWS line
    if t.isEmpty || t.toList.head? == some '#' then none else some t
  defaultIgnorePatterns ++ extra

/-- Glob matcher supporting `*` and `?` (matching `fnmatch.fnmatch` on POSIX). -/
def globMatchChars : List Char → List Char → Bool
  | [], [] => true
  | '*' :: ps, [] => globMatchChars ps []
  | '*' :: ps, s@(_ :: ss) => globMatchChars ps s || globMatchChars ('*' :: ps) ss
  | '?' :: ps, _ :: ss => globMatchChars ps ss
  | p :: ps, c :: ss => p == c && globMatchChars ps ss
  | _, _ => false

/-- Glob match `pattern` against `text`. -/
def globMatch (pattern text : String) : Bool :=
  globMatchChars pattern.toList text.toList

/-- Strip all trailing `'/'` characters (`pattern.rstrip("/")`). -/
def stripTrailingSlashes (s : String) : String :=
  String.ofList (s.toList.reverse.dropWhile (· == '/') |>.reverse)

/-- Compute relative path parts if `rootParts` is a prefix of `pathParts`, else `pathParts`. -/
def relativeParts (pathParts rootParts : List String) : List String :=
  if rootParts.isPrefixOf pathParts then
    pathParts.drop rootParts.length
  else
    pathParts

/-- Evaluate a single `.memoryignore` pattern against `(relParts, relStr, basename)`. -/
def stepIgnorePattern (relParts : List String) (relStr basename : String)
    (ignored : Bool) (pattern : String) : Bool :=
  let pcs := pattern.toList
  if pcs.head? == some '!' then
    let patCs := pcs.drop 1
    if globMatchChars patCs relStr.toList || globMatchChars patCs basename.toList then false
    else ignored
  else if pcs.getLast? == some '/' then
    let dirPat := stripTrailingSlashes pattern
    if isPrefixChars (dirPat.toList ++ ['/']) relStr.toList || relStr == dirPat ||
       relParts.dropLast.any (· == dirPat) then
      true
    else
      ignored
  else
    if globMatch pattern relStr || globMatch pattern basename then true
    else ignored

/-- Pure specification of `prospecta/_ignore.py:should_ignore`. -/
def shouldIgnore (pathParts rootParts patterns : List String) : Bool :=
  if pathParts.any (fun part => defaultIgnoreDirs.contains part) then
    true
  else
    let relParts := relativeParts pathParts rootParts
    let relStr := String.intercalate "/" relParts
    let basename := pathParts.getLast?.getD ""
    patterns.foldl (stepIgnorePattern relParts relStr basename) false

/-! ## 5. `resolve_reindex_mode` (`prospecta/docs_reindex.py`) -/

/-- Docs re-index modes (`prospecta/docs_reindex.py:ReindexMode`). -/
inductive ReindexMode where
  | sync
  | async
  | none
  deriving Repr, DecidableEq, BEq, Inhabited

namespace ReindexMode

def toString : ReindexMode → String
  | .sync => "sync"
  | .async => "async"
  | .none => "none"

def ofString? : String → Option ReindexMode
  | "sync" => some .sync
  | "async" => some .async
  | "none" => some .none
  | _ => Option.none

def default : ReindexMode := .sync

end ReindexMode

/-- Pure specification of `prospecta/docs_reindex.py:resolve_reindex_mode`. -/
def resolveReindexMode (mode envMode : Option String) : Except String ReindexMode :=
  let raw := match mode with | some m => some m | none => envMode
  match raw with
  | Option.none => .ok ReindexMode.default
  | some s =>
    let norm := asciiLower (stripWS s)
    if norm.isEmpty then
      .ok ReindexMode.default
    else
      match ReindexMode.ofString? norm with
      | some m => .ok m
      | Option.none =>
        .error s!"Invalid reindex mode '{s}'; expected one of ('sync', 'async', 'none')"

/-- Native writes have no background worker: even async requests must finish
    before commit. Explicitly disabled indexing only removes stale chunks. -/
inductive IndexAction where
  | reject | keep | clear | replace
  deriving DecidableEq

def indexAction (mode : Except String ReindexMode) (changed : Bool) : IndexAction :=
  match mode, changed with
  | .error _, _ => .reject
  | .ok _, false => .keep
  | .ok .none, true => .clear
  | .ok _, true => .replace

end ProspectaSpec.FiltersIgnore

end
