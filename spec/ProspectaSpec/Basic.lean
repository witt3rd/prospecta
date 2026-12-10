module

@[expose] public section

namespace ProspectaSpec

/-- Supported bank profiles (`prospecta/bank_defaults.py:BANK_PROFILES`). -/
inductive BankProfile where
  | taskDomain
  | livedExperience
  | staging
  deriving Repr, DecidableEq, BEq, Inhabited

namespace BankProfile

/-- Canonical Python string identifier for a `BankProfile`. -/
def toString : BankProfile → String
  | .taskDomain => "task_domain"
  | .livedExperience => "lived_experience"
  | .staging => "staging"

/-- Parse a Python profile string into `BankProfile`. -/
def ofString? : String → Option BankProfile
  | "task_domain" => some .taskDomain
  | "lived_experience" => some .livedExperience
  | "staging" => some .staging
  | _ => none

/-- Default profile (`prospecta/bank_defaults.py:DEFAULT_BANK_PROFILE`). -/
def default : BankProfile := .taskDomain

theorem ofString?_toString (p : BankProfile) : ofString? (toString p) = some p := by
  cases p <;> rfl

theorem toString_ofString? {s : String} {p : BankProfile}
    (h : ofString? s = some p) : toString p = s := by
  dsimp [ofString?] at h
  split at h <;> cases h <;> rfl

end BankProfile

/-- Recall depth presets (`prospecta/_scorecut.py:DEPTHS`). -/
inductive RecallDepth where
  | standard
  | deep
  deriving Repr, DecidableEq, BEq, Inhabited

namespace RecallDepth

def toString : RecallDepth → String
  | .standard => "standard"
  | .deep => "deep"

def ofString? : String → Option RecallDepth
  | "standard" => some .standard
  | "deep" => some .deep
  | _ => none

def default : RecallDepth := .standard

theorem ofString?_toString (d : RecallDepth) : ofString? (toString d) = some d := by
  cases d <;> rfl

end RecallDepth

/-- Consolidation proposal kinds (`prospecta/dream.py:PROPOSAL_TYPES`). -/
inductive ProposalKind where
  | merge
  | retire
  | promoteFromStaging
  deriving Repr, DecidableEq, BEq, Inhabited

namespace ProposalKind

def toString : ProposalKind → String
  | .merge => "merge"
  | .retire => "retire"
  | .promoteFromStaging => "promote_from_staging"

def ofString? : String → Option ProposalKind
  | "merge" => some .merge
  | "retire" => some .retire
  | "promote_from_staging" => some .promoteFromStaging
  | _ => none

theorem ofString?_toString (k : ProposalKind) : ofString? (toString k) = some k := by
  cases k <;> rfl

end ProposalKind

/-- Exact non-negative rational score represented as `num / den` (`den > 0`).
    Avoids floating-point rounding drift in pure specification proofs. -/
structure ExactRat where
  num : Int
  den : Nat
  den_pos : den > 0
  deriving Repr, DecidableEq, BEq

namespace ExactRat

def ofNat (n : Nat) : ExactRat :=
  { num := Int.ofNat n, den := 1, den_pos := Nat.zero_lt_succ 0 }

def ofInt (n : Int) : ExactRat :=
  { num := n, den := 1, den_pos := Nat.zero_lt_succ 0 }

def zero : ExactRat := ofNat 0
def one : ExactRat := ofNat 1

instance : Inhabited ExactRat := ⟨zero⟩

/-- Exact comparison `a ≤ b` via cross-multiplication (`a.num * b.den ≤ b.num * a.den`). -/
def le (a b : ExactRat) : Bool :=
  decide (a.num * Int.ofNat b.den ≤ b.num * Int.ofNat a.den)

/-- Exact strict comparison `a < b`. -/
def lt (a b : ExactRat) : Bool :=
  decide (a.num * Int.ofNat b.den < b.num * Int.ofNat a.den)

/-- Exact multiplication `a * b`. -/
def mul (a b : ExactRat) : ExactRat :=
  { num := a.num * b.num
    den := a.den * b.den
    den_pos := Nat.mul_pos a.den_pos b.den_pos }

/-- Non-negativity predicate. -/
def isNonNeg (a : ExactRat) : Bool :=
  decide (0 ≤ a.num)

/-- Positivity predicate. -/
def isPos (a : ExactRat) : Bool :=
  decide (0 < a.num)

end ExactRat

end ProspectaSpec

end
