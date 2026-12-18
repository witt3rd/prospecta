module
public import ProspectaSpec.Expand.Types
public import Std.Data.HashSet

namespace ProspectaSpec.Expand.Terms
@[expose] public section

def words (s : String) : List String := (s.splitToList isSpaceChar).filter (!·.isEmpty)
def clean (s : String) := String.intercalate " " (words s)
def strip (chars s : String) :=
  let remove := fun (c : Char) => chars.contains c
  String.ofList (((s.toList.dropWhile remove).reverse.dropWhile remove).reverse)

def common : Std.HashSet String := Std.HashSet.ofList (words (include_str "common_words.txt"))
def suffixes := [("ies","y"),("es",""),("s",""),("ed",""),("ed","e"),("d",""),("ing",""),
  ("ing","e"),("ly",""),("er",""),("ers",""),("ness",""),("ment",""),("ments","")]

def plain (s : String) : Bool := Id.run do
  let head :: tail := (s.toLower.replace "’" "'").splitOn "'" | return false
  unless tail.all (["s","t","ll","re","ve","d","m"].contains ·) do return false
  let base := (head.dropEnd 1).toString
  let w := if head.endsWith "n" && tail == ["t"] && common.contains base then base else head
  return common.contains w || suffixes.any fun (ending, substitute) =>
    w.endsWith ending && w.length ≥ ending.length + 3 && common.contains ((w.dropEnd ending.length).toString ++ substitute)

def capsSkip := words "i i'm i'll i've i'd the a an and but or so if when what where why how who which that this these those there then now do does did can could would should will please also is are was were it its we you he she they my our your yes no ok okay thanks thank hi hello hey january february march april may june july august september october november december monday tuesday wednesday thursday friday saturday sunday am pm"
def slashWords := words "and/or either/or yes/no he/she his/her him/her w/o n/a i/o"
def ordinal (s : String) : Bool :=
  let tail := s.toList.dropWhile Char.isDigit
  tail.length < s.length && (words "st nd rd th am pm s k x ms h d w m").contains (String.ofList tail).toLower

def identifier (s : String) : Bool := Id.run do
  let cs := s.toList
  if s.length < 2 || ordinal s || !cs.any Char.isAlpha || slashWords.contains s.toLower then return false
  if cs.any Char.isDigit || s.contains '_' || s.startsWith "--" then return true
  if cs.all Char.isAlphanum && (cs.zip (cs.drop 1)).any (fun (a,b) => a.isLower && b.isUpper) then return true
  let parts := s.splitToList (fun c => "/\\.".contains c)
  return parts.length > 1 && parts.any (fun x => x.length ≥ 2)

structure Context where
  quoted : List String
  ids : List String
  names : List String

def once (xs : List String) : List String := Id.run do
  let mut seen : Std.HashSet String := {}
  let mut out := #[]
  for x in xs do
    let k := normTerm x
    if !k.isEmpty && !seen.contains k then
      seen := seen.insert k
      out := out.push x
  return out.toList

def quoted (text : String) : List String × String := Id.run do
  let mut q := #[]
  let mut inside := false
  let mut buf := ""
  let mut rest := ""
  for c in text.toList do
    if inside then
      if c == '"' || c == '”' then
        if !buf.trimAscii.isEmpty then q := q.push buf.trimAscii.toString
        rest := rest.push ' '
        inside := false
      else if c == '\n' || buf.length ≥ 200 then
        rest := (rest ++ buf).push c
        inside := false
      else buf := buf.push c
    else if c == '"' || c == '“' then
      inside := true
      buf := ""
    else rest := rest.push c
  return (once q.toList, if inside then rest ++ buf else rest)

def flush (names run : List String) (start : Bool) (lower : Std.HashSet String) :=
  let ordinary := run.all fun w =>
    let k := (w.toLower.dropSuffix "'s").toString
    plain k && (lower.contains k || lower.contains (k ++ "s") || lower.contains (k ++ "es") ||
      (k.endsWith "s" && lower.contains (k.dropEnd 1).toString))
  if !ordinary && (run.length ≥ 2 || (!start && !run.isEmpty)) then
    String.intercalate " " run.reverse :: names else names

def scan (text : String) : Context := Id.run do
  let (quotes, rest) := quoted text
  let lower := Std.HashSet.ofList ((rest.splitToList (!·.isAlpha)).filter (fun w => w.toLower == w))
  let mut names := []
  let mut ids := []
  for line in rest.splitOn "\n" do
    let mut run := []
    let mut start := true
    let mut first := true
    for raw in words line do
      if first && (raw.toList.all ("#-*+>•".contains ·) ||
          (raw.length ≤ 4 && (raw.endsWith "." || raw.endsWith ")") && (raw.dropEnd 1).toString.toNat?.isSome)) then continue
      let t := strip ".,;:!?()[]{}<>'\"“”‘’`*" raw
      let ident := identifier t
      if ident then ids := t :: ids
      let name := t.length ≥ 2 && t.toList.head?.any Char.isUpper && !ident && !capsSkip.contains t.toLower &&
        t.toList.all (fun c => c.isAlpha || c == '\'' || c == '-') && !(t.toUpper == t && plain t)
      if !name || first then
        names := flush names run start lower
        run := []
      if name then
        if run.isEmpty then start := first
        run := t :: run
      first := raw.toList.getLast?.any (".!?:".contains ·)
      if raw.toList.getLast?.any (".,;:!?)".contains ·) then
        names := flush names run start lower
        run := []
    names := flush names run start lower
  return ⟨quotes, once ids.reverse, once names.reverse⟩

def Context.verbatim (c : Context) := once (c.quoted.map (fun t => "\"" ++ t ++ "\"") ++ c.ids ++ c.names)

def keep (ctx : Context) (term : String) : Bool :=
  let inner := clean (strip "\"“”" term.trimAscii.toString)
  let names := ctx.names.flatMap fun s => (words s).map (fun w => (w.toLower.dropSuffix "'s").toString)
  !inner.isEmpty && (ctx.quoted.any (fun q => normTerm q == normTerm inner) || (words inner).any fun raw =>
    let t := ((strip "()[]{}<>'\"“”‘’`*,;:!?" raw).dropSuffix ".").toString
    if t.toList.any Char.isDigit then !ordinal t && !(t.length ≤ 2 && t.toNat?.isSome)
    else if slashWords.contains t.toLower then false
    else identifier t || names.contains t.toLower || (t.length ≥ 2 && !plain t))

def exact (terms : List String) : Option String := do
  let parts := terms.filterMap fun t => Id.run do
    let s := clean (String.ofList ((clean (t.replace "\"" " ")).toList.dropWhile (· == '-')))
    if s.isEmpty || s.toLower == "or" then return none
    return some (if s.contains ' ' then "\"" ++ s ++ "\"" else s)
  guard (!parts.isEmpty)
  return String.intercalate " OR " parts

end
end ProspectaSpec.Expand.Terms
