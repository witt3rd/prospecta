module
public import ProspectaSpec.Expand.Types
public import ProspectaSpec.SourceContract.Types

namespace ProspectaSpec.Lookup
@[expose] public section

inductive Mode where
  | skip | window | text
  deriving DecidableEq, Repr

/-- Native behavior: an empty English query with a date window lists by date,
    even if the simple dictionary retained a stop word. -/
def classify (noStem noSimple hasWindow : Bool) : Mode :=
  if !noStem then .text else if hasWindow then .window else if noSimple then .skip else .text

theorem window_iff (a b c : Bool) : classify a b c = .window ↔ a ∧ c := by
  cases a <;> cases b <;> cases c <;> decide

theorem skip_iff (a b c : Bool) : classify a b c = .skip ↔ a ∧ b ∧ c = false := by
  cases a <;> cases b <;> cases c <;> decide

/-- A request limit of zero denotes task mode at this boundary only. -/
def candidatePool (limit : Nat) := if limit == 0 then 25 else 3 * limit

def operators : Bool → List Char → Bool
  | _, [] => false
  | boundary, c :: cs =>
    let special := match c, cs with
      | '"', _ => true
      | '-', x :: _ => boundary && SourceContract.isIdentCont x
      | 'O', 'R' :: rest => boundary && (rest.isEmpty || rest.head?.any Expand.isSpaceChar)
      | _, _ => false
    if special then true else operators (Expand.isSpaceChar c) cs

example : operators true "red OR blue".toList = true := by decide
example : operators true "well-known".toList = false := by decide
example : operators true "red -blue".toList = true := by decide

/-- The only SQL variants are selected by an operator bit, a window bit and a
    numeric vector width. All external strings stay in libpq bind parameters. -/
structure Plan where
  window : Bool
  web : Bool
  width : Nat
  deriving DecidableEq

def makePlan (window : Bool) (query : String) (width : Nat) : Plan :=
  if window then ⟨true, false, 0⟩ else ⟨false, operators true query.toList, width⟩

theorem window_no_embedding (q : String) (width : Nat) : (makePlan true q width).width = 0 := rfl

theorem same_operators_same_plan (q q' : String) (window : Bool) (width : Nat)
    (h : operators true q.toList = operators true q'.toList) :
    makePlan window q width = makePlan window q' width := by simp [makePlan, h]

example : makePlan false "amber" 3 = makePlan false "blue" 3 := by decide
end
end ProspectaSpec.Lookup
