module

public import ProspectaSpec.Dream.Input
public import LeanJson.Compat

namespace ProspectaSpec.Dream.Snapshot
open LeanJson.Compat
@[expose] public section

/-- pgvector emits finite decimal float4 values. Put them over a common
    power of ten before scaling the largest magnitude to 10^9. This avoids
    platform-dependent double rounding; small integral vectors stay intact. -/
def scale (values : Array JsonNumber) : List Int := Id.run do
  let places := values.foldl (fun p n => max p n.exponent) 0
  let unit := 10 ^ places
  let xs := values.toList.map fun n => n.mantissa * Int.ofNat (10 ^ (places - n.exponent))
  let peak := xs.foldl (fun a n => max a n.natAbs) 0
  if peak ≤ 1000000000000 * unit && xs.all (fun n => n.natAbs % unit == 0) then
    return xs.map (· / Int.ofNat unit)
  return xs.map fun x =>
    let magnitude := (2000000000 * x.natAbs / peak + 1) / 2
    if x < 0 then -Int.ofNat magnitude else Int.ofNat magnitude

/-- SQL NULL (no indexed chunk) is not a malformed vector. A malformed
    non-null vector must abort planning, not silently change cluster edges. -/
def embedding (raw : Option String) : Except String (Option (List Int)) := do
  let some s := raw | return none
  let arr ← (← Json.parse s).getArr?
  if arr.isEmpty then throw "empty embedding"
  let nums ← arr.mapM fun j => do
    let .num n := j | throw "invalid embedding component"
    -- PostgreSQL vector elements are float4: even subnormals need fewer
    -- than 54 decimal places in the shortest round-trip representation.
    if n.exponent > 54 then throw "invalid float4 exponent"
    return n
  return some (scale nums)

/-- The old native fallback accepts ASCII word characters plus path punctuation.
    For indexed notes PostgreSQL itself unescapes lexemes via tsvector_to_array. -/
def tokens (raw : Option String) (body : String) : Except String (List String) := do
  let terms ← match raw with
    | none => pure []
    | some s => do ((← Json.parse s).getArr?).bind fun a => a.toList.mapM Json.getStr?
  let words := if !terms.isEmpty then terms else
    let clean := body.map fun c => if c.isAlphanum || ['_', '.', '/', '-'].contains c then c else ' '
    (clean.splitOn " ").filter (!·.isEmpty)
  return (words.map FiltersIgnore.asciiLower).eraseDups.mergeSort

end
end ProspectaSpec.Dream.Snapshot
