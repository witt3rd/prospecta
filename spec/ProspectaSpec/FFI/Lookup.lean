module
public import LeanJson.Value
public import ProspectaSpec.Lookup.Types
import ProspectaSpec.Lookup.Postgres
import VbmLlm.OpenAI.Request
import LeanJson.Parse
import LeanJson.PrintBytes

namespace ProspectaSpec.FFI.Lookup
open LeanJson ProspectaSpec.Lookup
private abbrev Row := Array (Option String)
private def number (n : Nat) := Value.num (VbmLlm.OpenAI.natNumber n)
private def opt (s : Option String) := (s.map Value.str).getD Value.null
private def optional (s : String) := if s.isEmpty then Value.null else Value.str s

private def revision (v : Value) : Option (Int ⊕ String) := do
  if let .str s := v then return .inr s
  let .num n := v | none
  let mag ← VbmLlm.natOf { n with neg := false }
  let i := if n.neg then -(Int.ofNat mag) else Int.ofNat mag
  guard (-9223372036854775808 ≤ i && i ≤ 9223372036854775807)
  return .inl i

private def revJson : Option (Int ⊕ String) → Value
  | none => .null
  | some (.inr s) => .str s
  | some (.inl i) => .num { VbmLlm.OpenAI.natNumber i.natAbs with neg := decide (i < 0) }

/-- Engine rows append the matched span to the legacy 13-column projection. -/
private def hit (r : Row) : Option Hit := do
  let .ok (.num score) := parseFast (← r[10]!).toUTF8 | none
  let .ok md := parseFast (r[5]!.getD "{}").toUTF8 | none
  let field := fun k => VbmLlm.str? (VbmLlm.get md k)
  let content ← r[4]!
  let coord := fun (i : Nat) => r[i]?.join.bind String.toNat?
  return {
    itemId := ← r[0]!, document := ← r[1]!, source := r[2]!.getD "", content, date := r[6]!,
    span := checkedSpan content (coord 13) (coord 14),
    person := field "person", kind := field "kind", recordId := field "record_id", project := field "project",
    revision := revision (VbmLlm.get md "revision"), score, snippet := r[11]!,
    why := Cited.matchKind r[9]!.isSome r[8]!.isSome r[7]!.isSome r[12]!.isSome }

public def common (h : Hit) : List (String × Value) :=
  [("created_on", opt h.date), ("match_kind", opt (h.why.map Cited.MatchKind.toString)),
   ("exact_snippet", opt h.snippet), ("relevance_score", .num (h.relevance.getD h.score))] ++
  match h.key, h.span with
  | .chunk _, some (a,b) => [("char_start", number a), ("char_end", number b)]
  | _, _ => []

private def ranked (h : Hit) (rank : Nat) (explain : Bool) : Value :=
  let identity : List (String × Value) := match h.key with
    | .chunk id => [("kind", .str "chunk"), ("record_id", .null), ("revision", .null),
        ("source", .str h.source), ("document_id", .str id), ("content", .str h.content)]
    | .record kind id rev => [("kind", .str kind), ("record_id", .str id), ("revision", revJson rev)]
  let trace := if !explain then [] else [("channels", Value.arr [.obj [
    ("channel", .str "hybrid_chunk"), ("rank", number rank), ("score", .num h.score), ("weight", number 1)]])]
  .obj (identity ++ [("score", .num h.score)] ++ common h ++ trace)

public def question (q : String) (hits : List Hit) (limit : Nat) (explain : Bool) (ran := true) : Value :=
  let results := (select hits limit).zipIdx.map fun (h,i) => ranked h (i+1) explain
  let trace := if !explain then [] else [("channels_run", Value.arr (if ran then [.str "hybrid_chunk"] else [])),
                                         ("channels_failed", Value.arr [])]
  .obj ([("question", .str q)] ++ trace ++ [("results", .arr results)])

public def task (q project lo hi : String) (hits : List Hit) (fallbacks : List String := []) : Value :=
  let results := hits.map fun h => Value.obj ([("source", .str h.source), ("kind", .str h.kindLabel),
    ("record_id", opt h.recordId), ("revision", revJson h.revision), ("project", opt h.project),
    ("found_by", .arr [number 1])] ++ common h)
  .obj [("task", .obj [("queries", .arr [.str q]), ("context", .str (context hits project q)),
    ("searches", .arr [.obj [("query", .str q), ("terms", .arr []), ("date_from", optional lo),
      ("date_to", optional hi)]]), ("results", .arr results), ("fallbacks", .arr (fallbacks.map Value.str)), ("error", .null)])]

public def hits (rows : Array (Array (Option String))) : Option (List Hit) := do
  guard (rows.all (·.size == 15))
  rows.toList.mapM hit

public def renderValue (rows : Array (Array (Option String))) (fields : Array String)
    (limit : Nat) (explain : Bool) : Option Value := do
  guard (fields.size == 4 && rows.all (·.size == 13))
  let hits ← rows.toList.mapM hit
  return if limit == 0 then task fields[0]! fields[1]! fields[2]! fields[3]! hits
         else question fields[0]! hits limit explain

@[export prospecta_lean_lookup_reply]
public def reply (rows : Array (Array (Option String))) (fields : Array String)
    (limit : UInt32) (explain : Bool) : String :=
  match renderValue rows fields limit.toNat explain with
  | none => ""
  | some output => String.fromUTF8! (printBytes output)

@[export prospecta_lean_lookup_mode]
public def mode (noStem noSimple window : Bool) : UInt8 :=
  match classify noStem noSimple window with
  | .skip => 0
  | .window => 1
  | .text => 2

@[export prospecta_lean_lookup_pool]
public def pool (limit : UInt32) : UInt32 := (candidatePool limit.toNat).toUInt32

@[export prospecta_lean_lookup_sql]
public def sql (query : String) (window : Bool) (width : UInt32) : String :=
  -- prospecta_lookup_reply in the legacy shim consumes exactly 13 columns.
  Postgres.renderWithExact (makePlan window query width.toNat) "$2" false
end ProspectaSpec.FFI.Lookup
