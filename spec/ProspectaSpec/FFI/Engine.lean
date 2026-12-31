module
public import ProspectaSpec.Engine.Commands
public import ProspectaSpec.Engine.Retention
public import ProspectaSpec.Engine.ServiceOptions
public import ProspectaSpec.Engine.Routes
import ProspectaSpec.Engine.Http
public import ProspectaSpec.FFI.NativeJson
-- The host initializes this root. Keep the remaining compatibility exports
-- in the compiler's initialization graph even when commands don't call them.
import ProspectaSpec.FFI.Embeddings
import ProspectaSpec.FFI.Expand
import ProspectaSpec.FFI.Fusion
import ProspectaSpec.FFI.Scorecut
import ProspectaSpec.FFI.SourceContract
import VbmLlm.OpenAI.Request

namespace ProspectaSpec.FFI.Engine
open ProspectaSpec.Engine NativeJson LeanJson

/-- The ABI is independent of the number of application commands. The program
    is opaque and owned: inspect borrows; advance consumes it exactly once. -/
@[export prospecta_lean_engine_start]
public def beginCommand (op bank : String) (payload : ByteArray) (dim : UInt32) (embed : Bool) : BaseIO Program :=
  start ⟨dim.toNat, embed⟩ op bank payload .stepped

@[export prospecta_lean_engine_start_hosted]
public def beginHosted (op bank : String) (payload : ByteArray) (dim : UInt32) (embed : Bool) : BaseIO Program :=
  start ⟨dim.toNat, embed⟩ op bank payload .process

public def serviceProgram (op : String) (program : Program) (strict := false) : BaseIO Program := do
  if !strict && op == "source.check" then return program
  let label := ["notes.retain", "notes.lookup", "docs.get", "docs.put", "docs.list", "docs.history"].contains op
  return Retention.admit (← Retention.policy) label program strict

/-- Only the service can discharge the requirement. Launch constructs the
    normal actor-mediated effect tree; no host effect runs until admission. -/
public def dispatch (env : Banks.Environment) (op : String) (request : Except String Command) : BaseIO Program := do
  match request with
  | .ok (.requireZdr cmd) => serviceProgram op (← launch env .service (.ok cmd)) true
  | _ => serviceProgram op (← launch env .service request)

/-- Apply deployment routing to HTTP commands and background indexing alike. -/
@[export prospecta_lean_engine_start_service]
public def beginService (op bank : String) (payload : ByteArray) (dim : UInt32) (embed : Bool) : BaseIO Program :=
  -- Registered callbacks pass a constant /METHOD/path key. Internal startup
  -- and worker commands use trusted names and are never derived from HTTP.
  if op.startsWith "/" then
    match Routes.resolve op bank payload with
    | .error message => pure (.done (failure message 400))
    | .ok call => dispatch ⟨dim.toNat, embed⟩ call.command (decodePublic call.route call.bank call.body)
  -- The migration runner is the database operator, not the HTTP actor.
  -- These bootstrap calls have no public route or service-only settings.
  else if op == "schema.discover" || op == "schema.migrate" then
    start ⟨dim.toNat, embed⟩ op bank payload .process
  else do serviceProgram op (← start ⟨dim.toNat, embed⟩ op bank payload .service)

/-- After a successful HTTP translation the service runs exactly the public
    command on those bytes and bank with the same host capabilities. This
    does not equate the privileges of distinct deployments or transports. -/
public theorem service_dispatch (key bank : String) (body : ByteArray) (dim : UInt32) (embed : Bool)
    (call : Routes.Call) (wire : key.startsWith "/" = true)
    (bound : Routes.resolve key bank body = .ok call) :
    beginService key bank body dim embed =
      dispatch ⟨dim.toNat, embed⟩ call.command (decode call.command call.bank call.body) := by
  simp [beginService, wire, bound, Routes.Call.command, shared_decoder]

/-- The service owns one immutable snapshot until its host loop returns.
    Names drive build-time binding generation; values are runtime only. -/
public abbrev Startup := ServiceSettings.Options × Option String
public abbrev HostFields := Array (Option String) × Array UInt32

@[expose] public def textFields : List (String × (Startup → Option String)) :=
  [("database_url", fun x => some x.1.database), ("schema", fun x => x.1.schema),
   ("default_bank", fun x => some x.1.bank), ("host", fun x => some x.1.host),
   ("token", fun x => x.1.token), ("migrations_dir", Prod.snd)]

@[expose] public def scalarFields : List (String × (Startup → UInt32)) :=
  [("port_u32", fun x => x.1.port.toUInt32), ("pool_max", fun x => x.1.poolMax.toUInt32),
   ("pool_idle_sec", fun x => x.1.idle.toUInt32), ("req_timeout_sec", fun x => x.1.timeout.toUInt32),
   ("embedding_dim", fun x => x.1.dimension.toUInt32), ("background", fun x => if x.1.background then 1 else 0)]

@[export prospecta_lean_engine_service_entry]
public def serviceEntry (args : Array String) (version : String) : BaseIO (Except UInt32 HostFields) := do
  if let some arg := args[0]? then
    let (status, message) := ServiceOptions.response arg version
    let out := if status == 0 then IO.println message else IO.eprintln message
    let .ok _ ← out.toBaseIO | return .error 1
    return .error status
  match ← ServiceSettings.load with
  | .error message =>
    let _ ← (IO.eprintln message).toBaseIO
    return .error 2
  | .ok cfg => return .ok ((textFields.map (·.2 cfg)).toArray, (scalarFields.map (·.2 cfg)).toArray)

private def instruction : Program → Value
  | .done r => .obj [("op", .str "reply"), ("status", .num (VbmLlm.OpenAI.natNumber r.status)),
                     ("body", .str r.body)]
  | .inputSql s params _ => .obj [("op", .str "input_sql"), ("text", .str s),
      ("params", .arr (params.map fun v => (v.map Value.str).getD .null))]
  | .sql s params _ => .obj [("op", .str "sql"), ("text", .str s),
      ("params", .arr (params.map fun v => (v.map Value.str).getD .null))]
  | .structured code body => .obj [("op", .str "reply"), ("status", .num (VbmLlm.OpenAI.natNumber code)),
                                    ("json", .bool true), ("body", .str body)]
  | .migrations _ => .obj [("op",.str "migrations")]
  | .sources _ => .obj [("op", .str "sources")]
  | .embeddingModel _ => .obj [("op", .str "embedding_model")]
  | .settings _ => .obj [("op", .str "settings")]
  | .connect _ => .obj [("op", .str "connect")]
  | .utc _ => .obj [("op", .str "utc")]
  | .today _ => .obj [("op", .str "today")]
  | .embed texts width _ => .obj [("op", .str "embed"), ("texts", .arr (texts.map Value.str)),
      ("width", .num (VbmLlm.OpenAI.natNumber width))]
  | .model service _ => .obj [("op", .str "model"), ("service", .str service.name)]
  | .post service body timeout _ => .obj [("op", .str "post"), ("service", .str service.name),
      ("text", .str body), ("timeout", .num (VbmLlm.OpenAI.natNumber timeout))]
  | .sleep ms _ => .obj [("op",.str "sleep"),("ms",.num (VbmLlm.OpenAI.natNumber ms))]
  | .elapsed _ => .obj [("op", .str "elapsed")]
  | .parallel jobs workers ms _ => .obj [("op", .str "parallel"),
      ("count", .num (VbmLlm.OpenAI.natNumber jobs.size)), ("workers", .num (VbmLlm.OpenAI.natNumber workers)),
      ("timeout", .num (VbmLlm.OpenAI.natNumber ms))]
  | .dimension s _ => .obj [("op", .str "dimension"), ("text", .str s)]

@[export prospecta_lean_engine_child]
public def child (p : Program) (i : USize) : Program :=
  match p with
  | .parallel jobs _ _ _ => jobs[i.toNat]?.getD (.done (failure "missing job"))
  | _ => .done (failure "not a parallel job")

/-- Host binding projection. Only deployment setting names cross this ABI;
    the stepped instruction still carries just the public role name. -/
@[expose] public def providerFields : List (String × (Provider → String)) :=
  [("url", Provider.urlName), ("key", Provider.keyName)]

@[export prospecta_lean_engine_provider_names]
public def providerNames (p : Program) : Array String :=
  match p with
  | .model role _ | .post role _ _ _ => (providerFields.map (·.2 role)).toArray
  | _ => #[]

/-- `native/engine.c:provider_step` at 567081c: “No URLs or keys in the
    command ABI.” Discovery and POST must select the same role-specific
    settings regardless of payload. Assumes the host reads those names from
    the same immutable environment used by Retention.policy. -/
public theorem provider_binding (r : Provider) (body : String) (ms : Nat)
    (model : Cell → Program) (post : Response → Program) :
    providerNames (.model r model) = #[r.urlName, r.keyName] ∧
    providerNames (.post r body ms post) = #[r.urlName, r.keyName] := by
  exact ⟨rfl, rfl⟩

@[export prospecta_lean_engine_inspect]
public def inspectCommand (p : Program) : View :=
  (project 4 (instruction p)).getD (.node .null "" #[])

@[export prospecta_lean_engine_advance]
public def advance (p : Program) (tag : String) (rows : Array Row) (success : Bool) (dim : UInt32) : Program :=
  match p with
  | .migrations next => next (if success then some rows else none)
  | .inputSql _ _ next | .sql _ _ next => next (if success then some ⟨tag, rows⟩ else none)
  | .structured code body => .structured code body
  | .sources next =>
    match success, rows with
    | true, #[#[some views, some workers]] => next tag views workers
    | _, _ => .done (failure "missing source configuration receipt" 503)
  | .embeddingModel next => next (if success then some tag else none)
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
  | .sleep _ next => next ()
  | .elapsed next => next dim.toNat
  | .parallel _ _ _ next => next (if success then rows else #[])
  | .dimension _ next => next (if success then some dim.toNat else none)
  | .done r => .done r

/-- Process and service receive only availability for model discovery. The
    stepped ABI above deliberately consumes its embedding host's own label. -/
@[export prospecta_lean_engine_advance_hosted]
public def advanceHosted (p : Program) (tag : String) (rows : Array Row) (success : Bool)
    (dim : UInt32) : BaseIO Program := do
  match p with
  | .model role next => return next (← role.hostedModel success)
  | _ => return advance p tag rows success dim

@[export prospecta_lean_engine_http_error]
public def httpError (message : String) := printBytes (.obj [("error", .str message), ("retention", .str "unattested")])

@[export prospecta_lean_engine_http_reply]
public def httpReply (code : UInt32) (mime : String) (size : USize) (keep head : Bool) :=
  Http.reply code mime size keep head

@[export prospecta_lean_engine_http_head]
public def httpHead (bytes : ByteArray) := Http.receive bytes

@[export prospecta_lean_engine_http_param]
public def httpParam (raw key : String) := Http.parameter raw key

@[export prospecta_lean_engine_http_encode]
public def httpEncode (value : String) := Http.encode value

end ProspectaSpec.FFI.Engine
