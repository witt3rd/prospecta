module

public import LeanJson.Compat
public import ProspectaSpec.EpochSkeletal.Types
public import ProspectaSpec.FFI.Codec

@[expose] public section

namespace ProspectaSpec.FFI.EpochSkeletal

open LeanJson.Compat (Json)
open ProspectaSpec.EpochSkeletal
open ProspectaSpec.FFI.Codec

def decodeNatField (j : Json) (k : String) (default : Nat) : Except String Nat := do
  match getOptField? j k with
  | none => .ok default
  | some v =>
    if v.isNull then .ok default
    else v.getNat?

def decodeStrField (j : Json) (k : String) (default : String) : Except String String := do
  match getOptField? j k with
  | none => .ok default
  | some v =>
    if v.isNull then .ok default
    else v.getStr?

def decodeBoolField (j : Json) (k : String) (default : Bool) : Except String Bool := do
  match getOptField? j k with
  | none => .ok default
  | some v =>
    if v.isNull then .ok default
    else v.getBool?

def decodeRawTurn (j : Json) : Except String RawTurn := do
  let turnIndex ← decodeNatField j "turn_index" 0
  let roleStr ← (← getRequiredField j "role").getStr?
  let role ← match TurnRole.ofString? roleStr with
    | some r => .ok r
    | none => .error s!"invalid turn role: {roleStr}"
  let content ← decodeStrField j "content" ""
  let hasToolSchemas ← decodeBoolField j "has_tool_schemas" false
  let wireUri ← decodeStrField j "wire_uri" ""
  let byteStart ← decodeNatField j "byte_start" 0
  let byteEnd ← decodeNatField j "byte_end" 0
  let sha256 ← decodeStrField j "sha256" ""
  .ok {
    turnIndex := turnIndex
    role := role
    content := content
    hasToolSchemas := hasToolSchemas
    wireUri := wireUri
    byteStart := byteStart
    byteEnd := byteEnd
    sha256 := sha256
  }

def encodeEscapePointer (p : EscapePointer) : Json :=
  Json.mkObj [
    ("wire_uri", Json.str p.wireUri),
    ("byte_start", Json.num p.byteStart),
    ("byte_end", Json.num p.byteEnd),
    ("sha256", Json.str p.sha256)
  ]

end ProspectaSpec.FFI.EpochSkeletal

end
