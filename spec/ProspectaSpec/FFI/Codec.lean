module

public import LeanJson.Compat
public import ProspectaSpec.Basic

@[expose] public section

namespace ProspectaSpec.FFI.Codec

open LeanJson.Compat (Json)
open ProspectaSpec

namespace Persistence
/-- Shared libpq parameter slots. Append only. SQL is constant; external values are bound. -/
inductive Param where
  | bank | source | content | digest | tags | «meta» | docId | size | rev | author | message | prev | delta
  | createdOn | today | person | sourceKind | providerModel

def statement (sql : String) (args : List Param) (op := "one") : Json :=
  let slots := args.map fun a => Json.num ⟨Int.ofNat a.ctorIdx, 0⟩
  Json.mkObj [("op", .str op), ("sql", .str sql), ("args", .arr slots.toArray)]
end Persistence

/-! ## Field accessors -/

def getRequiredField (j : Json) (k : String) : Except String Json :=
  j.getObjVal? k

def getOptField? (j : Json) (k : String) : Option Json :=
  match j.getObjVal? k with
  | .ok v => if v.isNull then none else some v
  | .error _ => none

/-! ## Optional-field decoders -/

def decodeOptStr (j : Json) (k : String) : Except String (Option String) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getStr?.map some

def decodeOptBool (j : Json) (k : String) : Except String (Option Bool) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getBool?.map some

def decodeOptInt (j : Json) (k : String) : Except String (Option Int) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getInt?.map some

def decodeOptNat (j : Json) (k : String) : Except String (Option Nat) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getNat?.map some

/-! ## List decoders -/

def decodeStrList (j : Json) : Except String (List String) := do
  let arr ← j.getArr?
  let mut out : List String := []
  for v in arr do
    out := out ++ [← v.getStr?]
  .ok out

def decodeNatList (j : Json) : Except String (List Nat) := do
  let arr ← j.getArr?
  let mut out : List Nat := []
  for v in arr do
    out := out ++ [← v.getNat?]
  .ok out

def decodeIntList (j : Json) : Except String (List Int) := do
  let arr ← j.getArr?
  let mut out : List Int := []
  for v in arr do
    out := out ++ [← v.getInt?]
  .ok out

/-! ## ExactRat codecs (GCD-normalized) -/

def normalizeExactRat (r : ExactRat) : ExactRat :=
  let g := Nat.gcd r.num.natAbs r.den
  if hg : g > 1 then
    { num := r.num / Int.ofNat g
      den := r.den / g
      den_pos := Nat.div_pos
        (Nat.le_of_dvd r.den_pos (Nat.gcd_dvd_right r.num.natAbs r.den))
        (Nat.lt_trans Nat.zero_lt_one hg) }
  else
    r

def decodeExactRat (j : Json) : Except String ExactRat := do
  match j with
  | .obj _ =>
    let num ← (← getRequiredField j "num").getInt?
    let den ← (← getRequiredField j "den").getNat?
    if h : den > 0 then
      .ok (normalizeExactRat { num := num, den := den, den_pos := h })
    else
      .error s!"ExactRat denominator must be > 0, got {den}"
  | .num n =>
    if n.exponent == 0 then
      .ok (ExactRat.ofInt n.mantissa)
    else
      .ok (normalizeExactRat {
        num := n.mantissa
        den := 10 ^ n.exponent
        den_pos := Nat.pow_pos (by decide)
      })
  | _ => .error "expected ExactRat object or JSON number"

def decodeExactRatObj (j : Json) : Except String ExactRat := do
  let num ← (← j.getObjVal? "num").getInt?
  let den ← (← j.getObjVal? "den").getNat?
  if h : den > 0 then
    .ok (normalizeExactRat { num := num, den := den, den_pos := h })
  else
    .error s!"ExactRat denominator must be > 0, got {den}"

def decodeOptExactRat (j : Json) (k : String) : Except String (Option ExactRat) :=
  match getOptField? j k with
  | none => .ok none
  | some v => (decodeExactRat v).map some

def decodeOptExactRatObj (j : Json) (k : String) : Except String (Option ExactRat) :=
  match getOptField? j k with
  | none => .ok none
  | some v => (decodeExactRatObj v).map some

def exactRatJson (r : ExactRat) : Json :=
  let nr := normalizeExactRat r
  Json.mkObj [
    ("num", Json.num ⟨nr.num, 0⟩),
    ("den", Json.num ⟨Int.ofNat nr.den, 0⟩)
  ]

def optExactRatJson : Option ExactRat → Json
  | none => Json.null
  | some r => exactRatJson r

/-! ## Optional-field & error encoders -/

def optStrJson : Option String → Json
  | none => Json.null
  | some s => Json.str s

def optIntJson : Option Int → Json
  | none => Json.null
  | some n => Json.num ⟨n, 0⟩

def optNatJson : Option Nat → Json
  | none => Json.null
  | some n => Json.num ⟨Int.ofNat n, 0⟩

def errJson (msg : String) : String :=
  (Json.mkObj [("ok", Json.bool false), ("error", Json.str msg)]).compress

/-! ## Witnesses -/

example : normalizeExactRat { num := -6, den := 4, den_pos := by decide } =
    { num := -3, den := 2, den_pos := by decide } := by decide

example : normalizeExactRat { num := 0, den := 5, den_pos := by decide } =
    ExactRat.zero := by decide

example : decodeExactRat (Json.num ⟨5, 1⟩) =
    .ok { num := 1, den := 2, den_pos := by decide } := rfl

example : (exactRatJson { num := 2, den := 4, den_pos := by decide }).getObjVal? "num" =
    .ok (Json.num ⟨1, 0⟩) := rfl

example : (exactRatJson { num := 2, den := 4, den_pos := by decide }).getObjVal? "den" =
    .ok (Json.num ⟨2, 0⟩) := rfl

end ProspectaSpec.FFI.Codec

end
