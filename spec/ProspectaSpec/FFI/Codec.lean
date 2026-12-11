module

public import Lean.Data.Json
public import ProspectaSpec.Basic

@[expose] public section

namespace ProspectaSpec.FFI.Codec

open Lean (Json)
open ProspectaSpec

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

/-! ## ExactRat codecs -/

def decodeExactRat (j : Json) : Except String ExactRat := do
  match j with
  | .obj _ =>
    let num ← (← getRequiredField j "num").getInt?
    let den ← (← getRequiredField j "den").getNat?
    if h : den > 0 then
      .ok { num := num, den := den, den_pos := h }
    else
      .error s!"ExactRat denominator must be > 0, got {den}"
  | .num n =>
    if n.exponent == 0 then
      .ok (ExactRat.ofInt n.mantissa)
    else
      .ok {
        num := n.mantissa
        den := 10 ^ n.exponent
        den_pos := Nat.pow_pos (by decide)
      }
  | _ => .error "expected ExactRat object or JSON number"

def decodeExactRatObj (j : Json) : Except String ExactRat := do
  let num ← (← j.getObjVal? "num").getInt?
  let den ← (← j.getObjVal? "den").getNat?
  if h : den > 0 then
    .ok { num := num, den := den, den_pos := h }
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
  Json.mkObj [
    ("num", Json.num ⟨r.num, 0⟩),
    ("den", Json.num ⟨Int.ofNat r.den, 0⟩)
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

end ProspectaSpec.FFI.Codec
