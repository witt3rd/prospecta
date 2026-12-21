module
public import ProspectaSpec.Cited.Types
public import LeanJson.Value

namespace ProspectaSpec.Lookup
@[expose] public section

/-- Identity namespaces are disjoint even if an external id looks like a document UUID. -/
inductive Key where
  | chunk (doc : String)
  | record (kind id : String) (revision : Option (Int ⊕ String))
  deriving DecidableEq, Repr

/-- Original document character indices, not UTF-8 bytes or snippet positions.
    Missing or inconsistent legacy coordinates are not evidence of a location. -/
def checkedSpan (content : String) (start stop : Option Nat) : Option (Nat × Nat) :=
  match start, stop with
  | some a, some b => if b = a + content.length then some (a,b) else none
  | _, _ => none

structure Hit where
  document : String
  source : String
  content : String
  date : Option String
  kind : Option String
  recordId : Option String
  revision : Option (Int ⊕ String)
  project : Option String
  why : Option Cited.MatchKind
  snippet : Option String
  score : LeanJson.Number
  relevance : Option LeanJson.Number := none
  person : Option String := none
  itemId : String := ""
  span : Option (Nat × Nat) := none

def Hit.key (h : Hit) : Key :=
  match h.kind, h.recordId with
  | some k, some i => .record k i h.revision
  | _, _ => .chunk h.document

/-- Stage 1 supplies descending score, then item id (or date rank). Keep the first
    row for each key in that order. No floating point conversion or second sort. -/
def distinctFrom (seen : List Key) : List Hit → List Hit
  | [] => []
  | h :: rest => if h.key ∈ seen then distinctFrom seen rest
                 else h :: distinctFrom (h.key :: seen) rest

def select (hits : List Hit) (limit : Nat) : List Hit := (distinctFrom [] hits).take limit

def Hit.kindLabel (h : Hit) : String :=
  match h.kind with | some k => if k.isEmpty then "chunk" else k | none => "chunk"

def header (s : String) := (s.replace "\r" " ").replace "\n" " "

def indent (s : String) : String := "    " ++ s.replace "\n" "\n    "

def evidence (h : Hit) (own : String) (n : Nat) (found := "1") (similar := 0) : String := Id.run do
  let mut line := s!"[{n}] source={header h.source} | date={h.date.getD "unknown"} | kind={header h.kindLabel}"
  if let some m := h.why then line := line ++ " | match=" ++ m.toString
  line := line ++ " | found_by=" ++ found
  if similar > 0 then line := line ++ s!" | similar={similar}"
  if let some project := h.project then
    if !own.isEmpty && project != own then line := line ++ s!" | project={header project} (another project)"
  if let some snippet := h.snippet then
    if !snippet.isEmpty then line := line ++ "\n" ++ indent s!"Exact match snippet: \"{snippet}\""
  return line ++ "\n" ++ indent h.content

/-- Task recall deliberately keeps every returned chunk, unlike question lookup. -/
def context (hits : List Hit) (own query : String) : String :=
  if hits.isEmpty then "" else
  "## Recalled Project Context\n\nSearches run (an item's header names the searches that found it):\n" ++
  "(1) " ++ query ++ "\n\nWhen you use an item below in your response, cite it as [n], its number." ++
  String.join (hits.zipIdx.map fun (h,i) => "\n\n" ++ evidence h own (i+1))

end
end ProspectaSpec.Lookup
