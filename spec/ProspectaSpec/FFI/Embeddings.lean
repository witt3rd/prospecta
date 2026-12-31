module
public import ProspectaSpec.Engine.Retention
import VbmLlm.OpenAI.Embeddings
import LeanJson.Parse
import LeanJson.PrintBytes

namespace ProspectaSpec.FFI.Embeddings
open VbmLlm.OpenAI.Embeddings LeanJson
open Engine.EmbeddingSettings

/-- Named borrowed C string fields of the existing config constructor.
    Share their order with the binding generator. Unspecified numeric fields
    are zero: the constructor's documented defaults (64, 30000, 10000). -/
@[expose] public def fields : List (String × (Connection → String)) :=
  [("base_url", Connection.url), ("api_key", Connection.key), ("model", Connection.label)]

@[export prospecta_lean_embed_config]
public def config (_ : Unit) : BaseIO (Option (Array String)) := do
  return (← read).map fun c => (fields.map (fun f => f.2 c)).toArray

/-- Zero width is reserved for discovering the provider default before bank creation. -/
@[export prospecta_lean_embed_request]
public def encode (endpoint model : String) (texts : Array String) (width : UInt32) : String :=
  let routed := endpoint == routerBase ++ "/embeddings"
  match request model texts.toList (max 1 width.toNat) routed with
  | .error _ => ""
  | .ok r =>
    let body := match r.encode with
      | .obj fields =>
        let fs := if width == 0 then fields.filter (·.1 != "dimensions") else fields
        if routed then Engine.Retention.routed fs else .obj fs
      | _ => r.encode
    String.fromUTF8! (printBytes body)

/-- Return validated row-major number lexemes. Only the final float conversion is native.
    Error codes distinguish malformed JSON (7) from incompatible batches (8). -/
@[export prospecta_lean_embed_response]
public def response (bytes : ByteArray) (model : String) (texts : Array String) (width : UInt32) :
    Except Nat (Array String) := do
  let .ok value := parseFast bytes | throw 7
  let .ok items := rows value | throw 8
  let first :: _ := items | throw 8
  let dims := if width == 0 then first.2.length else width.toNat
  let .ok r := request model texts.toList dims | throw 8
  let .ok batch := validate r (ordered items) | throw 8
  let mut out := #[]
  for (_, coords) in batch do
    for n in coords do
      out := out.push (String.fromUTF8! (printBytes (.num n)))
  return out
end ProspectaSpec.FFI.Embeddings
