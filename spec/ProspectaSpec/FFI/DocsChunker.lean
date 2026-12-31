module

public import LeanJson.Compat
public import ProspectaSpec.DocsStore.Types
public import ProspectaSpec.ChunkerRegistry.Types
import ProspectaSpec.FFI.Codec

namespace ProspectaSpec.FFI.DocsChunker

open LeanJson.Compat (Json)
open ProspectaSpec
open ProspectaSpec.DocsStore
open ProspectaSpec.ChunkerRegistry
open ProspectaSpec.FFI.Codec

/-! ## DocsStore Reverse-Delta JSON codecs & exports -/

private def deltaOpJson : DeltaOp → Json
  | .eq i1 i2 => Json.arr #[Json.str "eq", Json.num ⟨Int.ofNat i1, 0⟩, Json.num ⟨Int.ofNat i2, 0⟩]
  | .rep lines => Json.arr #[Json.str "rep", Json.arr (lines.map Json.str).toArray]
  | .ins lines => Json.arr #[Json.str "ins", Json.arr (lines.map Json.str).toArray]

public def reverseDeltaJson (d : ReverseDelta) : Json :=
  if d.noop then
    Json.mkObj [
      ("v", Json.num ⟨1, 0⟩),
      ("noop", Json.bool true),
      ("ops", Json.arr #[])
    ]
  else
    Json.mkObj [
      ("v", Json.num ⟨1, 0⟩),
      ("ops", Json.arr (d.ops.map deltaOpJson).toArray)
    ]

private def decodeDeltaOp (j : Json) : Except String DeltaOp := do
  let arr ← j.getArr?
  match arr.toList with
  | [kindJ, aJ, bJ] =>
    let kind ← kindJ.getStr?
    if kind == "eq" then
      let i1 ← aJ.getNat?
      let i2 ← bJ.getNat?
      .ok (.eq i1 i2)
    else
      .error s!"Unknown reverse_delta opcode: {kind}"
  | [kindJ, linesJ] =>
    let kind ← kindJ.getStr?
    let lines ← decodeStrList linesJ
    if kind == "rep" then .ok (.rep lines)
    else if kind == "ins" then .ok (.ins lines)
    else .error s!"Unknown reverse_delta opcode: {kind}"
  | _ => .error "Unsupported reverse_delta opcode shape"

public def decodeReverseDelta (j : Json) : Except String ReverseDelta := do
  match j with
  | .obj _ =>
    let v ← match j.getObjVal? "v" with
      | .ok vj => vj.getNat?
      | .error _ => .error "Unsupported reverse_delta format"
    if v != 1 then
      .error "Unsupported reverse_delta format"
    else
      let noop := match getOptField? j "noop" with
        | some (.bool b) => b
        | _ => false
      let opsJ ← match j.getObjVal? "ops" with
        | .ok oj => .ok oj
        | .error _ => .error "Unsupported reverse_delta format"
      let opsArr ← opsJ.getArr?
      let mut ops : List DeltaOp := []
      for opJ in opsArr do
        ops := ops ++ [← decodeDeltaOp opJ]
      .ok { noop := noop, ops := ops }
  | _ => .error "Unsupported reverse_delta format"

/-- Compute a lossless JSON reverse delta transforming `newText` -> `oldText`.
    Returns compact JSON `{"v":1,"noop":true,"ops":[]}` or `{"v":1,"ops":[...]}`. -/
@[export prospecta_lean_doc_compute_reverse_delta]
public def leanDocComputeReverseDelta (newText oldText : String) : String :=
  (reverseDeltaJson (computeReverseDelta newText oldText)).compress

/-- Apply a JSON reverse delta to `currentText`.
    Returns JSON `{"ok":true,"text":"..."}` on success or `{"ok":false,"error":"..."}` on invalid delta. -/
@[export prospecta_lean_doc_apply_reverse_delta]
public def leanDocApplyReverseDelta (currentText deltaJson : String) : String :=
  if deltaJson.isEmpty then
    (Json.mkObj [("ok", Json.bool true), ("text", Json.str currentText)]).compress
  else
    match Json.parse deltaJson with
    | .error err => errJson s!"Unsupported reverse_delta format: {err}"
    | .ok j =>
      match decodeReverseDelta j with
      | .error err => errJson err
      | .ok delta =>
        (Json.mkObj [("ok", Json.bool true), ("text", Json.str (applyReverseDelta currentText delta))]).compress

/-! ## ChunkerRegistry JSON codecs & exports -/

private def paragraphChunkJson (c : ParagraphChunk) : Json :=
  Json.mkObj [
    ("ordinal", Json.num ⟨Int.ofNat c.ordinal, 0⟩),
    ("char_start", Json.num ⟨Int.ofNat c.charStart, 0⟩),
    ("char_end", Json.num ⟨Int.ofNat c.charEnd, 0⟩),
    ("content", Json.str c.content)
  ]

/-- Chunk `text` into paragraphs of at most `maxChars` with character `overlap`.
    Returns JSON `{"ok":true,"chunks":[...]}` or `{"ok":false,"error":"max_chars must be positive"}`. -/
@[export prospecta_lean_chunk_paragraphs]
public def leanChunkParagraphs (text : String) (maxChars : UInt32) (overlap : Int32) : String :=
  match chunkParagraphs text maxChars.toNat (Int.ofNat (if overlap < 0 then 0 else overlap.toInt.toNat)) with
  | .ok chunks =>
    (Json.mkObj [
      ("ok", Json.bool true),
      ("chunks", Json.arr (chunks.map paragraphChunkJson).toArray)
    ]).compress
  | .error err =>
    (Json.mkObj [
      ("ok", Json.bool false),
      ("error", Json.str err.toString)
    ]).compress

private def decodeChannelWeight (j : Json) : Except String ChannelWeight := do
  match j with
  | .bool _ => .ok .invalid
  | .num n =>
    if n.exponent == 0 then .ok (.num (ExactRat.ofInt n.mantissa))
    else .ok (.num { num := n.mantissa, den := 10 ^ n.exponent, den_pos := Nat.pow_pos (by decide) })
  | .obj _ =>
    match decodeExactRatObj j with
    | .ok r => .ok (.num r)
    | .error _ => .ok .invalid
  | _ => .ok .invalid

private def decodeChannelEntry (j : Json) : Except String ChannelEntry := do
  match j with
  | .obj _ =>
    let name? ← decodeOptStr j "name"
    let enabled := match getOptField? j "enabled" with
      | none => true
      | some (.bool b) => b
      | some _ => true
    let weight? ← match j.getObjVal? "weight" with
      | .error _ => .ok none
      | .ok wJ => (decodeChannelWeight wJ).map some
    let params ← match getOptField? j "params" with
      | none => .ok []
      | some (.obj m) =>
        let mut ps : List (String × String) := []
        for (pk, pv) in m.toList do
          ps := ps ++ [(pk, pv.compress)]
        .ok ps
      | some _ => .ok []
    .ok { name := name?, enabled := enabled, weight := weight?, params := params }
  | _ => .ok { name := none }

private def decodeChannelEntries (j : Json) : Except String (List ChannelEntry) := do
  let arr ← j.getArr?
  let mut out : List ChannelEntry := []
  for ej in arr do
    out := out ++ [← decodeChannelEntry ej]
  .ok out

private def decodeChannelEntriesSkippingNonObj (j : Json) : Except String (List ChannelEntry) := do
  let arr ← j.getArr?
  let mut out : List ChannelEntry := []
  for ej in arr do
    match ej with
    | .obj _ => out := out ++ [← decodeChannelEntry ej]
    | _ => pure ()
  .ok out

private def channelWeightJson : ChannelWeight → Json
  | .num r => exactRatJson r
  | .invalid => Json.null

private def channelEntryJson (e : ChannelEntry) : Json :=
  let paramsJson := Json.mkObj (e.params.map fun (k, v) =>
    match Json.parse v with
    | .ok pv => (k, pv)
    | .error _ => (k, Json.str v))
  Json.mkObj [
    ("name", optStrJson e.name),
    ("enabled", Json.bool e.enabled),
    ("weight", match e.weight with
      | none => Json.null
      | some w => channelWeightJson w),
    ("params", paramsJson)
  ]

/-- Validate a new `channel_config` JSON array.
    Returns `{"valid":true}` or `{"valid":false,"error":"..."}`. -/
@[export prospecta_lean_validate_channel_config]
public def leanValidateChannelConfig (configJson : String) : String :=
  match Json.parse configJson with
  | .error err =>
    (Json.mkObj [("valid", Json.bool false), ("error", Json.str s!"json parse error: {err}")]).compress
  | .ok rawConfig =>
    match rawConfig with
    | .arr _ =>
      match decodeChannelEntries rawConfig with
      | .error err =>
        (Json.mkObj [("valid", Json.bool false), ("error", Json.str err)]).compress
      | .ok entries =>
        match validateChannelConfig entries with
        | .ok () => (Json.mkObj [("valid", Json.bool true)]).compress
        | .error err =>
          (Json.mkObj [("valid", Json.bool false), ("error", Json.str err.toString)]).compress
    | _ =>
      (Json.mkObj [
        ("valid", Json.bool false),
        ("error", Json.str ChannelConfigError.notAList.toString)
      ]).compress

/-- Compute `effective_channel_config`, `ignored_channels`, and enabled `build_channels`
    from a stored `channel_config` JSON array (or `"null"` / `""` for empty). -/
@[export prospecta_lean_effective_channel_config]
public def leanEffectiveChannelConfig (storedJson : String) : String :=
  if storedJson.isEmpty || storedJson == "null" then
    let eff := effectiveChannelConfig []
    let built := buildChannels eff
    (Json.mkObj [
      ("ok", Json.bool true),
      ("effective", Json.arr (eff.map channelEntryJson).toArray),
      ("ignored", Json.arr #[]),
      ("built", Json.arr (built.map channelEntryJson).toArray)
    ]).compress
  else
    match Json.parse storedJson with
    | .error err => errJson s!"json parse error: {err}"
    | .ok rawStored =>
      match rawStored with
      | .null =>
        let eff := effectiveChannelConfig []
        let built := buildChannels eff
        (Json.mkObj [
          ("ok", Json.bool true),
          ("effective", Json.arr (eff.map channelEntryJson).toArray),
          ("ignored", Json.arr #[]),
          ("built", Json.arr (built.map channelEntryJson).toArray)
        ]).compress
      | .arr _ =>
        match decodeChannelEntriesSkippingNonObj rawStored with
        | .error err => errJson err
        | .ok entries =>
          let eff := effectiveChannelConfig entries
          let ignored := ignoredChannels entries
          let built := buildChannels eff
          (Json.mkObj [
            ("ok", Json.bool true),
            ("effective", Json.arr (eff.map channelEntryJson).toArray),
            ("ignored", Json.arr (ignored.map Json.str).toArray),
            ("built", Json.arr (built.map channelEntryJson).toArray)
          ]).compress
      | _ => errJson ChannelConfigError.notAList.toString

end ProspectaSpec.FFI.DocsChunker
