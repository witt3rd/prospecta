module
public import ProspectaSpec.FiltersIgnore.Types

/-! Prospecta's legacy Markdown filter projection, not a general YAML decoder.
    Never feed the projected body back into the original-text or digest columns. -/
namespace ProspectaSpec.Retain.Frontmatter
open ProspectaSpec.FiltersIgnore ProspectaSpec.Expand
@[expose] public section

def quoted (c : Char) := c == '"' || c == '\''

def unquote (s : String) : Option String := do
  let c :: cs := s.toList | none
  guard (quoted c && cs.getLast? == some c)
  return String.ofList cs.dropLast

/-- Split inline lists only at commas outside quotes. -/
def parts (s : String) : List String := Id.run do
  let mut q : Option Char := none
  let mut escape := false
  let mut item := ""
  let mut out := []
  for c in s.toList do
    if q.isNone && c == ',' then
      if !(stripWS item).isEmpty then out := stripWS item :: out
      item := ""
    else
      if q.isNone && quoted c then q := some c
      else if q == some c && !escape then q := none
      item := item.push c
    escape := c == '\\'
  if !(stripWS item).isEmpty then out := stripWS item :: out
  return out.reverse

def scalar (s : String) : Option ScalarValue := do
  if let some t := unquote s then return .str t
  if ["", "~", "null"].contains s then return .null
  if ["yes", "true", "True"].contains s then return .bool true
  if ["no", "false", "False"].contains s then return .bool false
  let digits := if s.startsWith "-" || s.startsWith "+" then (s.drop 1).toString else s
  if !digits.isEmpty && digits.toList.all isAsciiDigit then
    -- The old projection discarded the mapping on non-JSON integer spellings.
    guard (!s.startsWith "+" && !(digits.length > 1 && digits.startsWith "0"))
    return .int (← s.toInt?)
  return .str s

def value (s : String) : Option FilterValue := do
  if s.startsWith "[" && s.endsWith "]" then
    return .list (← (parts ((s.drop 1).dropEnd 1).toString).mapM scalar)
  return .scalar (← scalar s)

def uncomment (s : String) : String := Id.run do
  if s.startsWith "'" || s.startsWith "\"" then return s
  let mut acc := ""
  let mut space := false
  for c in s.toList do
    if c == '#' && space then return stripWS acc
    acc := acc.push c
    space := isSpaceChar c
  return s

def mapping (lines : List String) : Option FilterSource := do
  let mut fields : FilterSource := []
  let mut pending := false
  for line in lines do
    let clean := stripWS line
    if clean.isEmpty || clean.startsWith "#" then continue
    if !line.startsWith clean then
      let rest := (clean.drop 1).toString
      if pending && clean.startsWith "-" && (rest.isEmpty || rest.toList.head?.any isSpaceChar) then
        let (k, previous) :: tail := fields | none
        let xs := match previous with | .list items => items | _ => []
        let x ← scalar (stripWS rest)
        -- Files preserve all tags, while filter fields use the first element.
        if k == "tags" || xs.isEmpty then fields := (k, .list (xs ++ [x])) :: tail
      else pending := false
      continue
    let k :: v :: vs := clean.splitOn ":" | none
    let key := stripWS k
    guard (!key.isEmpty)
    let raw := stripWS (String.intercalate ":" (v :: vs))
    pending := raw.isEmpty
    fields := ((unquote key).getD key, ← value (uncomment raw)) :: fields
  return fields

def split (content : String) : FilterSource × String := Id.run do
  let trimmed := stripWS content
  if !trimmed.startsWith "---" then return ([], trimmed)
  let first :: lines := (trimmed.drop 3).toString.splitOn "\n" | return ([], trimmed)
  let close := fun (s : String) => s.startsWith "---" && stripWS s == "---"
  let _ :: after := lines.dropWhile (fun s => !close s) | return ([], trimmed)
  let before := first :: lines.takeWhile (fun s => !close s)
  let body := String.intercalate "\n" (after.dropWhile String.isEmpty)
  return ((mapping before).getD [], body)

structure Projection where
  body : String
  offset : Nat
  metadata : FilterSource
  fields : FilterFields

/-- `split` returns a suffix of the trimmed source. Anchor at the right
    edge: the same passage may already occur in the frontmatter. -/
def bodyProjection (content parsed : String) : String × Nat :=
  if (stripWS parsed).isEmpty then (content, 0)
  else (parsed, (stripTrailingWS content.toList).length - parsed.length)

def project (content : String) (caller : FilterSource) : Projection :=
  let (fm, parsed) := split content
  let (body, offset) := bodyProjection content parsed
  ⟨body, offset, docMetadata caller fm, filterFields [caller, fm]⟩

end
end ProspectaSpec.Retain.Frontmatter
