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

private def reverseDeltaJson (d : ReverseDelta) : Json :=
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

private def decodeReverseDelta (j : Json) : Except String ReverseDelta := do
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

/-! ## DocsStore CAS State Machine JSON codecs & exports -/

private def decodeDocPayload (j : Json) : Except String DocPayload := do
  let contentHash ← (← j.getObjVal? "content_hash").getStr?
  let metadataKey := (← decodeOptStr j "metadata_key").getD ""
  let tagsKey ← match getOptField? j "tags_key" with
    | none => .ok []
    | some v => decodeStrList v
  .ok {
    contentHash := contentHash
    metadataKey := metadataKey
    tagsKey := tagsKey
  }

private def decodeRevRecord (j : Json) : Except String (RevRecord ReverseDelta) := do
  let rev ← (← j.getObjVal? "rev").getNat?
  let content ← (← j.getObjVal? "content").getStr?
  let contentHash ← (← j.getObjVal? "content_hash").getStr?
  let reverseDelta ← match getOptField? j "reverse_delta" with
    | none => .ok none
    | some v => (decodeReverseDelta v).map some
  .ok {
    rev := rev
    content := content
    contentHash := contentHash
    reverseDelta := reverseDelta
  }

private def decodeDocState (j : Json) : Except String DocState := do
  let headRev ← match getOptField? j "head_rev" with
    | none => .ok 0
    | some v => v.getNat?
  let headText? ← decodeOptStr j "head_text"
  let headPayload? ← match getOptField? j "head_payload" with
    | none => .ok none
    | some v => (decodeDocPayload v).map some
  let revisions ← match getOptField? j "revisions" with
    | none => .ok []
    | some v => do
      let arr ← v.getArr?
      let mut out : List (RevRecord ReverseDelta) := []
      for rj in arr do
        out := out ++ [← decodeRevRecord rj]
      .ok out
  .ok {
    headRev := headRev
    headText? := headText?
    headPayload? := headPayload?
    revisions := revisions
  }

private def docPayloadJson (p : DocPayload) : Json :=
  Json.mkObj [
    ("content_hash", Json.str p.contentHash),
    ("metadata_key", Json.str p.metadataKey),
    ("tags_key", Json.arr (p.tagsKey.map Json.str).toArray)
  ]

private def revRecordJson (r : RevRecord ReverseDelta) : Json :=
  Json.mkObj [
    ("rev", Json.num ⟨Int.ofNat r.rev, 0⟩),
    ("content", Json.str r.content),
    ("content_hash", Json.str r.contentHash),
    ("reverse_delta", match r.reverseDelta with
      | none => Json.null
      | some d => reverseDeltaJson d)
  ]

private def docStateJson (s : DocState) : Json :=
  Json.mkObj [
    ("head_rev", Json.num ⟨Int.ofNat s.headRev, 0⟩),
    ("head_text", optStrJson s.headText?),
    ("head_payload", match s.headPayload? with
      | none => Json.null
      | some p => docPayloadJson p),
    ("revisions", Json.arr (s.revisions.map revRecordJson).toArray)
  ]

private def docErrorJson : DocError → Json
  | .invalidSource => Json.mkObj [("kind", Json.str "invalid_source")]
  | .invalidExpectedRev => Json.mkObj [("kind", Json.str "invalid_expected_rev")]
  | .revisionConflict expected actual =>
    Json.mkObj [
      ("kind", Json.str "revision_conflict"),
      ("expected_rev", Json.num ⟨Int.ofNat expected, 0⟩),
      ("actual_rev", Json.num ⟨Int.ofNat actual, 0⟩)
    ]
  | .documentNotFound rev? =>
    Json.mkObj [
      ("kind", Json.str "document_not_found"),
      ("rev", match rev? with
        | none => Json.null
        | some r => Json.num ⟨Int.ofNat r, 0⟩)
    ]
  | .integrityMismatch rev =>
    Json.mkObj [
      ("kind", Json.str "integrity_mismatch"),
      ("rev", Json.num ⟨Int.ofNat rev, 0⟩)
    ]

/-- Pure `docPut` CAS transition over JSON.
    `reqJson` contains `{"state": DocState?, "content": str, "payload": DocPayload, "expected_rev": nat?, "valid_source": bool?}`.
    Returns `{"ok":true,"rev":n,"put_status":"created"|"updated"|"unchanged","state":...}` or `{"ok":false,"error":...}`. -/
@[export prospecta_lean_doc_put]
public def leanDocPut (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let state ← match getOptField? req "state" with
        | none => .ok DocState.empty
        | some j => decodeDocState j
      let content ← (← req.getObjVal? "content").getStr?
      let payload ← decodeDocPayload (← req.getObjVal? "payload")
      let expectedRev? ← match getOptField? req "expected_rev" with
        | none => .ok none
        | some v => v.getNat?.map some
      let validSource ← match getOptField? req "valid_source" with
        | none => .ok true
        | some v => v.getBool?
      match docPut state content payload expectedRev? validSource with
      | .ok out =>
        .ok (Json.mkObj [
          ("ok", Json.bool true),
          ("rev", Json.num ⟨Int.ofNat out.rev, 0⟩),
          ("put_status", Json.str out.status.toString),
          ("state", docStateJson out.state)
        ])
      | .error err =>
        .ok (Json.mkObj [
          ("ok", Json.bool false),
          ("error", docErrorJson err)
        ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Pure `docGet` read over JSON.
    `reqJson` contains `{"state": DocState, "rev": nat?}`.
    Returns `{"ok":true,"rev":n,"content":"..."}` or `{"ok":false,"error":...}`. -/
@[export prospecta_lean_doc_get]
public def leanDocGet (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let state ← decodeDocState (← req.getObjVal? "state")
      let rev? ← match getOptField? req "rev" with
        | none => .ok none
        | some v => v.getNat?.map some
      match docGet state rev? with
      | .ok (rev, content) =>
        .ok (Json.mkObj [
          ("ok", Json.bool true),
          ("rev", Json.num ⟨Int.ofNat rev, 0⟩),
          ("content", Json.str content)
        ])
      | .error err =>
        .ok (Json.mkObj [
          ("ok", Json.bool false),
          ("error", docErrorJson err)
        ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Slice document text by 1-indexed line `offset` (optional, default 1) and `limit` (optional).
    `reqJson` contains `{"text": "...", "offset": nat?, "limit": nat?}`.
    Returns `{"ok":true,"content":"...","total_lines":N,"line_offset":M,"lines_returned":K,"truncated":bool}`
    or `{"ok":false,"error":"..."}`. -/
@[export prospecta_lean_doc_slice_lines]
public def leanDocSliceLines (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let text ← (← req.getObjVal? "text").getStr?
      let offset? ← match getOptField? req "offset" with
        | none => .ok none
        | some v => v.getNat?.map some
      let limit? ← match getOptField? req "limit" with
        | none => .ok none
        | some v => v.getNat?.map some
      match sliceDocLines text offset? limit? with
      | .ok out =>
        .ok (Json.mkObj [
          ("ok", Json.bool true),
          ("content", Json.str out.content),
          ("total_lines", Json.num ⟨Int.ofNat out.totalLines, 0⟩),
          ("line_offset", Json.num ⟨Int.ofNat out.lineOffset, 0⟩),
          ("lines_returned", Json.num ⟨Int.ofNat out.linesReturned, 0⟩),
          ("truncated", Json.bool out.truncated)
        ])
      | .error err =>
        .ok (Json.mkObj [
          ("ok", Json.bool false),
          ("error", Json.str err)
        ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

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
