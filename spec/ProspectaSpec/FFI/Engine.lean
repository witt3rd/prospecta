module
public import ProspectaSpec.Engine.Commands
public import ProspectaSpec.FFI.NativeJson
import VbmLlm.OpenAI.Request

namespace ProspectaSpec.FFI.Engine
open ProspectaSpec.Engine NativeJson LeanJson

/-- The ABI is independent of the number of application commands. The program
    is opaque and owned: inspect borrows; advance consumes it exactly once. -/
@[export prospecta_lean_engine_start]
public def beginCommand (op bank : String) (payload : ByteArray) (dim : UInt32) (embed : Bool) : Program :=
  start ⟨dim.toNat, embed⟩ op bank payload

private def instruction : Program → Value
  | .done r => .obj [("op", .str "reply"), ("status", .num (VbmLlm.OpenAI.natNumber r.status)),
                     ("body", .str r.body)]
  | .sql s params _ => .obj [("op", .str "sql"), ("text", .str s),
      ("params", .arr (params.map fun v => (v.map Value.str).getD .null))]
  | .structured code body => .obj [("op", .str "reply"), ("status", .num (VbmLlm.OpenAI.natNumber code)),
                                    ("json", .bool true), ("body", .str body)]
  | .settings _ => .obj [("op", .str "settings")]
  | .connect _ => .obj [("op", .str "connect")]
  | .utc _ => .obj [("op", .str "utc")]
  | .today _ => .obj [("op", .str "today")]
  | .embed texts width _ => .obj [("op", .str "embed"), ("texts", .arr (texts.map Value.str)),
      ("width", .num (VbmLlm.OpenAI.natNumber width))]
  | .model service _ => .obj [("op", .str "model"), ("service", .str service.name)]
  | .post service body timeout _ => .obj [("op", .str "post"), ("service", .str service.name),
      ("text", .str body), ("timeout", .num (VbmLlm.OpenAI.natNumber timeout))]
  | .dimension s _ => .obj [("op", .str "dimension"), ("text", .str s)]

@[export prospecta_lean_engine_inspect]
public def inspectCommand (p : Program) : View :=
  (project 4 (instruction p)).getD (.node .null "" #[])

@[export prospecta_lean_engine_advance]
public def advance (p : Program) (tag : String) (rows : Array Row) (success : Bool) (dim : UInt32) : Program :=
  match p with
  | .sql _ _ next => next (if success then some ⟨tag, rows⟩ else none)
  | .structured code body => .structured code body
  | .settings next => next tag success
  | .connect next => next success
  | .utc next => next (if success then some tag else none)
  | .today next => next (if success then some tag else none)
  | .embed texts width next =>
    next (batch texts.length width dim.toNat success rows)
  | .model _ next => next (if success then some tag else none)
  | .post _ _ timeout next =>
    let elapsed := ((rows[0]?.bind fun r => r[0]?.join).bind String.toNat?).getD timeout
    next ⟨dim.toNat, elapsed, if success then some tag else none⟩
  | .dimension _ next => next (if success then some dim.toNat else none)
  | .done r => .done r

end ProspectaSpec.FFI.Engine
