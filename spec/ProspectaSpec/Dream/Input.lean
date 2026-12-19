module

public import Std.Data.HashSet
public import ProspectaSpec.FFI.NativeJson
public import ProspectaSpec.Dream.Types
public import ProspectaSpec.SourceContract.Types
public import ProspectaSpec.FiltersIgnore.Types
public import ProspectaSpec.Expand.Types
public import VbmLlm.OpenAI.Request

namespace ProspectaSpec.Dream.Input
open LeanJson VbmLlm Expand
@[expose] public section

/-- Python `date.toordinal`: day 1 is 0001-01-01, not the Unix epoch. -/
def ordinal (d : SimpleDate) : Nat :=
  let y := d.year - 1
  let prior := (List.range (d.month - 1)).map fun i => SimpleDate.daysInMonth d.year (i+1)
  365*y + y/4 - y/100 + y/400 + prior.sum + d.day

def day (s : String) : Option Nat := do
  guard (s.length == 10)
  let d ← FiltersIgnore.parseIsoDatePrefix s
  return ordinal d

example : day "2000-02-29" = some 730179 := by decide
example : day "1900-02-29" = none := by decide
example : day "2026-01-01T00:00" = none := by decide

/-- native/ep_dream_feedback.c at 50669b0: "must be a number in (0, 1]".
    Keep the legacy millionth resolution but never round an accepted cutoff to
    zero: otherwise even disjoint sets satisfy `jaccardMeetsThreshold`.
    Scope: raw positive decimals from the VBM number lexer, not binary floats. -/
def quantize (m scale : Nat) : Nat := max 1 ((2000000 * m / scale + 1) / 2)

theorem positive_cutoff (m scale : Nat) : 0 < quantize m scale := by unfold quantize; omega
example : quantize 1 10000000 = 1 := by decide
example : quantize 85 100 = 850000 := by decide

def ratio (n : Number) : Option (Nat × Nat) := do
  guard (!n.neg)
  let (whole, places) := match n.int with
    | .zero => (0, 0)
    | .nz lead rest => (digitsVal rest (lead.val + 1), rest.length + 1)
  let (m, frac) := match n.frac with
    | none => (whole, 0)
    | some (d, ds) => (digitsVal (d :: ds) whole, ds.length + 1)
  guard (m > 0)
  let exp : Int := match n.exp with
    | none => 0
    | some (neg, d, ds) => if neg then -Int.ofNat (digitsVal ds d.val) else Int.ofNat (digitsVal ds d.val)
  guard (exp ≤ Int.ofNat frac)
  let power := (Int.ofNat frac - exp).toNat
  -- Bound exponentiation by input size, even for 1e-999999999.
  if power > places + frac + 6 then return (1, 10000000)
  let den := 10 ^ power
  guard (m ≤ den)
  return (m, den)

def millionths (n : Number) : Option Nat := (ratio n).map fun (m, d) => quantize m d

def num (n : Nat) := Value.num (OpenAI.natNumber n)

/-- The positive-cutoff property above also holds after decoding an entire
    numeric lexeme, including exponent notation and the tiny-value shortcut. -/
theorem accepted_positive (n : Number) (q : Nat) (h : millionths n = some q) : 0 < q := by
  obtain ⟨⟨m, d⟩, _, rfl⟩ := Option.map_eq_some_iff.mp h
  exact positive_cutoff m d

example : millionths ⟨false, .nz 0 [], none, none⟩ = some 1000000 := by decide +kernel

def cutoff (v : Value) (k : String) (fallback : Nat) : Except String Value := do
  let n ← match get v k with
    | .null => pure fallback
    | .num n => match millionths n with
      | some x => pure x
      | none => throw (k ++ " must be a number in (0, 1]")
    | _ => throw (k ++ " must be a number in (0, 1]")
  return .obj [("num", num n), ("den", num 1000000)]

def flag (v : Value) (k : String) (fallback : Bool) : Except String Bool :=
  match get v k with
  | .null => .ok fallback
  | .bool b => .ok b
  | _ => .error (k ++ " must be true or false")

/-- POST /dream (native/ep_dream_feedback.h): dry_run defaults to true.
    A malformed flag cannot authorize execution. -/
theorem apply_requires_false (v : Value) (h : flag v "dry_run" true = .ok false) :
    get v "dry_run" = .bool false := by
  unfold flag at h
  cases hv : get v "dry_run" <;> simp_all

example : flag (.obj [("dry_run", .bool false)]) "dry_run" true = .ok false := by rfl

def positive (v : Value) (k : String) (fallback upper : Nat) (err : String) : Except String Nat := do
  let field := get v k
  if isNull field then return fallback
  let some n := nat? field | throw err
  unless n > 0 && n ≤ upper do throw err
  return n

def normalize (v : Value) (fallback today : String) : Except String Value := do
  let .obj fields := v | throw "request body must be a JSON object"
  -- VBM JSON preserves duplicate keys. Never choose between two intents or scopes.
  unless (Std.HashSet.ofList (fields.map Prod.fst)).size == fields.length do
    throw "duplicate dream request field"
  let b := get v "bank"
  let bank := if isNull b then fallback else (str? b).getD ""
  if bank.isEmpty then throw "bank must be a non-empty string"
  unless SourceContract.isValidBankId bank do throw "invalid bank_id"
  let dry ← flag v "dry_run" true
  let sup ← flag v "include_superseded" false
  let harm ← flag v "include_harmful" true
  let target := get v "target_bank"
  unless isNull target do
    let t := (str? target).getD ""
    if t.isEmpty then throw "target_bank must be a non-empty string"
    unless SourceContract.isValidBankId t do throw "invalid target_bank"
    if t == bank then throw "target_bank_id must differ from bank_id"
  let cos ← cutoff v "cosine_threshold" 900000
  let jac ← cutoff v "jaccard_threshold" 850000
  let minUsed ← positive v "promote_used_min" defaultPromoteUsedMin 9223372036854775807
    "promote_used_min must be an integer >= 1"
  let limit ← positive v "limit" 500 5000 "limit must be an integer 1..5000"
  let date := get v "as_of_date"
  let some asOf := day (if isNull date then today else (str? date).getD "")
    | throw "as_of_date must be a YYYY-MM-DD date"
  return .obj [("bank_id", .str bank), ("target_bank_id", target), ("dry_run", .bool dry),
    ("include_superseded", .bool sup), ("include_harmful", .bool harm), ("as_of", num asOf),
    ("promote_used_min", num minUsed), ("limit", num limit), ("cosine_threshold", cos),
    ("jaccard_threshold", jac)]

end
end ProspectaSpec.Dream.Input
