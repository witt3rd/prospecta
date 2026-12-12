module

public import LeanJson.Compat
public import ProspectaSpec.EpochSkeletal.Types
public import ProspectaSpec.FFI.Codec

@[expose] public section

namespace ProspectaSpec.FFI.EpochSkeletal

open LeanJson.Compat (Json)
open ProspectaSpec.EpochSkeletal
open ProspectaSpec.FFI.Codec

def errJson (e : String) : String :=
  (Json.mkObj [("status", Json.str "error"), ("error", Json.str e)]).compress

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

def encodeSkeletalTurn (t : SkeletalTurn) : Json :=
  Json.mkObj [
    ("turn_index", Json.num t.turnIndex),
    ("role", Json.str t.role.toString),
    ("content", Json.str t.content),
    ("trimmed", Json.bool t.trimmed),
    ("escape_pointer", match t.escapePointer with
      | none => Json.null
      | some p => encodeEscapePointer p)
  ]

def encodeSkeletalEpoch (ep : SkeletalEpoch) : Json :=
  Json.mkObj [
    ("status", Json.str "ok"),
    ("epoch_id", Json.mkObj [
      ("agent_id", Json.str ep.epochId.agentId),
      ("session_id", Json.str ep.epochId.sessionId),
      ("epoch_seq", Json.num ep.epochId.epochSeq)
    ]),
    ("raw_wire_uri", Json.str ep.rawWireUri),
    ("turns", Json.arr (ep.turns.map encodeSkeletalTurn).toArray),
    ("escape_pointers", Json.arr (ep.escapePointers.map encodeEscapePointer).toArray)
  ]

@[export prospecta_lean_epoch_skeletonize_json]
def epochSkeletonizeJson (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error e => errJson s!"json parse error: {e}"
  | .ok j =>
    let res : Except String Json := do
      let maxToolChars ← decodeNatField j "max_tool_chars" 2000
      let agentId ← (← getRequiredField j "agent_id").getStr?
      let sessionId ← (← getRequiredField j "session_id").getStr?
      let epochSeq ← decodeNatField j "epoch_seq" 0
      let rawWireUri ← decodeStrField j "raw_wire_uri" ""
      let turnsArr ← (← getRequiredField j "turns").getArr?
      let turns ← turnsArr.toList.mapM decodeRawTurn
      let ep := skeletonizeEpoch maxToolChars
        { agentId := agentId, sessionId := sessionId, epochSeq := epochSeq }
        rawWireUri turns
      .ok (encodeSkeletalEpoch ep)
    match res with
    | .ok out => out.compress
    | .error e => errJson e

end ProspectaSpec.FFI.EpochSkeletal

end
