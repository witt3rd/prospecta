module
public import ProspectaSpec.Engine.Banks
public import ProspectaSpec.Engine.ServiceSettings
public import ProspectaSpec.Engine.Procedure
public import ProspectaSpec.Engine.Sources
public import ProspectaSpec.Engine.Sweep
public import ProspectaSpec.Engine.Migrations
public import ProspectaSpec.Engine.Stats
public import ProspectaSpec.Engine.Health
public import ProspectaSpec.Engine.Hindsight
public import ProspectaSpec.Engine.Reembed
public import ProspectaSpec.Engine.Evaluate
public import ProspectaSpec.Engine.Recall
public import ProspectaSpec.Engine.Probe
public import ProspectaSpec.Engine.DocIndex
public import ProspectaSpec.Engine.Dreaming
public import ProspectaSpec.Engine.Configuration
public import VbmLlm.Wire
public import LeanJson.Parse
public import LeanJson.PrintBytes

namespace ProspectaSpec.Engine
open LeanJson VbmLlm ProfilePolicy
@[expose] public section

inductive Command where
  | requireZdr (inner : Command)
  | archive (key : Archive.Key) (body : Compat.Json) (write : Bool)
  | probe (request : Probe.Request)
  | dream (bank : String) (body : Value)
  | docs (request : Documents.Request)
  | indexStatus (bank source : String)
  | docTick
  | retain (note : Notes.Note)
  | captureMembers (bank field : String) (values : List String)
  | capture (request : Notes.Capture)
  | revise (request : Notes.Capture) (prior : String)
  | withdraw (request : Notes.Withdrawal)
  | lookup (request : Search.Request)
  | expand (input : Expansion.Input)
  | builder (p : Program)
  | localReply (reply : Reply)
  | file (snapshot : Files.Snapshot)
  | remove (bank : String) (sources : List String) (onlyFiles : Bool)
  | sources (request : Sources.Request)
  | banks (operation : Banks.Command)
  | ledger (operation : Ledger.Command)

def denied : Program := .structured 403 "{\"outcome\":\"denied\",\"error\":\"access denied\"}"

def execute (env : Banks.Environment) (cfg : Configuration.Inputs) : Command → Program
  | .archive key body false => Archive.read key body cfg.ceiling
  | .archive key body true => match Archive.put key body cfg.ceiling with
    | .ok p => p
    | .error e => .done (failure e 400)
  | .probe r => Probe.run r cfg
  | .dream bank body => Dreaming.run bank body cfg.grants
  | .docs request => Documents.run request cfg.documents
  | .indexStatus bank source => DocIndex.status bank source
  | .docTick => Documents.withSettings cfg.documents false fun settings =>
    match settings.mode with
    | .ok .async => DocIndex.work none
    | _ => .done ⟨204,""⟩
  | .retain note => Notes.run env note
  | .capture c => Notes.capture env c
  | .captureMembers .. | .revise .. | .withdraw _ => denied  -- only mediated dispatch can enter the transaction
  | .lookup request => Search.run request
  | .expand input => Expansion.run input
  | .builder p => p
  | .requireZdr _ => .done (failure "require_zdr needs service enforcement" 400)
  | .localReply reply => .done reply
  | .file snapshot => Files.index snapshot
  | .remove bank sources onlyFiles => Files.remove bank sources onlyFiles
  | .sources request => match cfg.sources with
    | .process inputs => Sources.run request inputs
    | .stepped => .sources fun schema views concurrency =>
      Sources.run request (Configuration.sourceInputs schema views concurrency)
  | .banks operation => Banks.run env operation
  | .ledger operation => Ledger.run operation

def validateBank (s : String) : Except String String := do
  if s.isEmpty then throw "bank must be a non-empty string"
  unless SourceContract.isValidBankId s do throw "Invalid bank_id"
  return s

def optionalText (v : Value) (key : String) : Except String Cell := do
  let field := get v key
  if isNull field then return none
  let some s := str? field | throw (key ++ " must be a string")
  if s.contains '\x00' then throw (key ++ " contains a null byte")
  return some s

def decodeProfile (v : Value) : Except String BankProfile := do
  let some name := str? v | throw "profile must be a string"
  let some profile := BankProfile.ofString? name | throw "Invalid bank profile"
  return profile

def raw : Value → RawValue
  | .bool b => .boolVal b
  | .str s => .strVal s
  | v => match nat? v with
    | some n => .intVal n
    | none => .otherVal

def config (value : Value) (p : Option BankProfile) : Except String (Option ProfileConfig) := do
  if isNull value then return none
  let .obj fields := value | throw "profile_config must be a JSON object"
  let entries := fields.map (fun (k,v) => (k, raw v))
  match parseRawProfileConfig entries p with
  | .error e => throw e.toString
  | .ok c => return some c

def create (body : Value) : Except String Banks.Command := do
  let .obj fields := body | throw "request body must be a JSON object"
  let bank := (str? (get body "bank_id")).getD ""
  if bank.isEmpty then throw "bank_id is required"
  let id ← validateBank bank
  let p ← if fields.any (·.1 == "profile") then decodeProfile (get body "profile") else pure .taskDomain
  let cfg ← config (get body "profile_config") (some p)
  let model ← optionalText body "embedding_model_id"
  let mission ← optionalText body "mission"
  let retain ← optionalText body "retain_mission"
  let d := get body "embedding_dim"
  let dim := nat? d
  unless isNull d || dim.any (fun n => n > 0 && n ≤ 2147483647) do
    throw "embedding_dim must be a positive integer"
  return .create ⟨id, dim, model, mission, retain, p, cfg.getD {}⟩

def update (body : Value) (fallback : String) : Except String Banks.Command := do
  let .obj fields := body | throw "request body must be a JSON object"
  let a := get body "bank_id"
  let b := get body "bank"
  if fields.any (·.1 == "bank_id") && fields.any (·.1 == "bank") && printBytes a != printBytes b then
    throw "bank and bank_id cannot differ"
  let field := if isNull a then b else a
  let id ← validateBank (if isNull field then fallback else (str? field).getD "")
  let name := get body "profile"
  let value := get body "profile_config"
  if isNull name && isNull value then throw "profile or profile_config is required"
  let profile ← if isNull name then pure none else some <$> decodeProfile name
  let cfg ← config value profile
  return .update ⟨id, profile, cfg⟩

def documentAddress (body : Value) (bank : String) : Except String (String × String) := do
  let b ← validateBank ((← optionalText body "bank").getD bank)
  let some source ← optionalText body "source" | throw "source required"
  if source.trimAscii.isEmpty then throw "source required"
  return (b, source)

def payload (bytes : ByteArray) := (parseFast bytes).toOption.getD .null

-- VBM preserves ordered members, including duplicates. Reject ambiguous
-- public input before any first/last lookup or conversion to a sorted map.
-- Each object has its own namespace; repeated array elements remain valid.
mutual
def unambiguous : Value → Bool
  | .obj fields => (Std.HashSet.ofList (fields.map Prod.fst)).size == fields.length && uniqueMembers fields
  | .arr xs => uniqueElements xs
  | _ => true
def uniqueMembers : List (String × Value) → Bool
  | [] => true
  | (_,v) :: rest => unambiguous v && uniqueMembers rest
def uniqueElements : List Value → Bool
  | [] => true
  | v :: rest => unambiguous v && uniqueElements rest
end

/-- All public requests enter through this exhaustive decoder. HTTP does not
    re-dispatch the selected operation by its string name through local commands. -/
def decodeBody (route : Routes.Route) (bank : String) (body : Value) : Except String Command := do
  match route with
  | .banks => return .banks .list
  | .createBank => return .banks (← create body)
  | .profile => return .banks (.profile (← validateBank bank))
  | .changeProfile => return .banks (← update body bank)
  | .retain =>
    let .obj fields := body | throw "request body must be a JSON object"
    if (fields.lookup "action").isNone then return .retain (← Notes.decode body bank false)
    if get body "action" == .str "capture_members" then
      unless fields.all (fun f => ["action","bank","field","values"].contains f.1) do throw "invalid membership fields"
      let some b := str? (get body "bank") | throw "missing bank"
      let some field ← optionalText body "field" | throw "missing field"
      let .arr vs := get body "values" | throw "missing values"
      let some values := vs.mapM str? | throw "invalid membership value"
      if field.isEmpty || values.isEmpty || values.any (fun v => v.isEmpty || v.contains '\x00') then
        throw "empty membership selector"
      return .captureMembers (← validateBank b) field values
    if get body "action" == .str "capture" || get body "action" == .str "preview_capture" then
      return .capture (← Notes.captureRequest body)
    if get body "action" == .str "revise_capture" || get body "action" == .str "preview_revision" then
      let some id := (str? (get body "revises")).bind FFI.Dream.uuid | throw "invalid predecessor"
      unless (fields.filter (·.1 == "revises")).length == 1 do throw "ambiguous predecessor"
      let c ← Notes.captureRequest (.obj (fields.filter (·.1 != "revises")))
      if c.checkOnly || c.attributeTo.isSome then throw "invalid revision"
      return .revise c id
    unless get body "action" == .str "withdraw" && fields.all (fun f =>
        ["bank","action","source","document_id","expected_state","expected_rev"].contains f.1) do
      throw "invalid withdrawal request"
    let (b, source) ← documentAddress body ""
    let some id := (str? (get body "document_id")).bind FFI.Dream.uuid | throw "invalid document_id"
    if let some v := fields.lookup "expected_rev" then
      let some rev := nat? v | throw "invalid withdrawal revision"
      unless rev > 0 && (fields.lookup "expected_state").isNone do throw "invalid withdrawal revision"
      return .withdraw ⟨b,source,id,.head rev⟩
    return .withdraw ⟨b,source,id,.ordinary (← Notes.expectedState fields)⟩
  | .lookup => return .lookup (← Search.decode body bank)
  | .search | .recall => return .lookup (← Search.decode (← Search.alias body false) bank)
  | .ask => return .lookup (← Search.decode (← Search.alias body true) bank true)
  | .expand => return .expand (← Expansion.decode body bank)
  | .document op => return .docs (← Documents.decode op bank body)
  | .indexStatus =>
    let (b,source) ← documentAddress body bank
    return .indexStatus b source
  | .source action => return .sources (← Sources.decode (some action) bank body)
  | .feedback => return .ledger (← Ledger.record bank body)
  | .accounting => return .ledger (← Ledger.summary body)
  | .dream => return .dream bank body
  | .probe => return .probe (← Probe.decode (← Compat.Json.parse (jsonText body)) bank)
  | .putEpoch | .getEpoch =>
    let obj ← Compat.Json.parse (jsonText body)
    return .archive (← Archive.keyOf obj bank) obj (decide (route = .putEpoch))

/-- A requirement can restrict processing, never attest it. Validate before
    removing the transport field from the application payload. -/
def decodePublic (route : Routes.Route) (bank : String) (bytes : ByteArray) : Except String Command := do
  let body := payload bytes
  unless unambiguous body do throw "duplicate request field"
  if let .obj fields := body then
    if let some flag := fields.lookup "require_zdr" then
      let .bool strict := flag | throw "require_zdr must be a boolean"
      match route with
      | .retain | .lookup | .source .index | .source .reconcile | .source .remove => pure ()
      | _ => throw "require_zdr is unsupported for this operation"
      let cmd ← decodeBody route bank (.obj (fields.filter (·.1 != "require_zdr")))
      return if strict then .requireZdr cmd else cmd
  decodeBody route bank body

theorem ambiguous_request_refused (route : Routes.Route) (bank : String) (bytes : ByteArray)
    (h : unambiguous (payload bytes) = false) :
    decodePublic route bank bytes = .error "duplicate request field" := by
  simp [decodePublic, h]
  rfl

def decode (op bank : String) (bytes : ByteArray) : Except String Command := do
  if let some route := Routes.ofCommand op then return ← decodePublic route bank bytes
  let body := fun _ => payload bytes
  match op with
  | "import.hindsight" => return .builder (Hindsight.run (← Hindsight.decode (← validateBank bank) (body ())))
  | "eval.run" => return .builder (Evaluate.run (← Evaluate.decode (← validateBank bank) (body ())))
  | "health" =>
    let schema ← optionalText (body ()) "schema"
    return .builder (Health.run (← validateBank bank) (schema.filter (!·.isEmpty)))
  | "docs.work" => return .builder (DocIndex.work (some (← validateBank bank)))
  | "docs.tick" => return .docTick
  | "docs.reindex" =>
    let (b,source) ← documentAddress (body ()) bank
    let some rev := nat? (get (body ()) "expected_rev") | throw "expected_rev required"
    if rev == 0 then throw "invalid revision"
    return .builder (DocIndex.process ⟨b,source,toString rev,none⟩)
  | "docs.sync" =>
    let obj := body ()
    let .bool preview := get obj "dry_run" | throw "dry_run required"
    let .obj _ := get obj "metadata" | throw "metadata required"
    let .arr _ := get obj "tags" | throw "tags required"
    unless isNull (get obj "expected_rev") do throw "sync determines expected_rev"
    let req ← Documents.decode .put bank obj
    let _ ← validateBank req.bank
    return .builder (Documents.sync req preview)
  | "schema.discover" => return .builder Migrations.discover
  | "schema.validate" =>
    unless Schema.valid bank do throw "invalid schema"
    return .localReply (ok (.str bank))
  | "schema.version" => return .builder (Schema.version bank)
  | "schema.check" => return .builder (Schema.prepare bank false
      (get (body ()) "vector" != .bool false) (.done (ok .null)))
  | "schema.migrate" =>
    let n := (nat? (get (body ()) "batch")).getD 0
    return .builder (Migrations.run bank (if n == 0 then 5000 else n) (get (body ()) "skip" == .bool true))
  | "schema.render" =>
    let some sql := String.fromUTF8? bytes | throw "invalid script encoding"
    return .localReply ⟨200,Migrations.render sql⟩
  | "build.chunks" | "build.filters" =>
    let some n := nat? (get (body ()) "batch") | throw "invalid batch size"
    let size := if n == 0 then 5000 else n
    return .builder (Builders.locked (if op == "build.chunks" then Builders.chunks size 0
      else Builders.documents size 0 none))
  | "build.lexical" => return .builder Builders.lexical
  | "build.exact" => return .builder (Builders.exact (get (body ()) "rebuild" == .bool true))
  | "files.select" => return .localReply (← Files.selectFile (body ()))
  | "files.sweep" => return .builder (← Sweep.run (← validateBank bank) (body ()))
  | "files.summary" => return .localReply (← Files.summary (body ()))
  | "files.index" => return .file (← Files.decode bank (body ()))
  | "files.remove" | "notes.remove" =>
    let .arr xs := get (body ()) "sources" | throw "sources required"
    let some sources := xs.mapM Files.string | throw "invalid sources"
    return .remove (← validateBank bank) sources (op == "files.remove")
  | "source.check" => return .sources (← Sources.decode none bank (body ()))
  | "banks.stats" =>
    let .bool bankOnly := get (body ()) "bank_only" | throw "bank_only must be a boolean"
    let .bool accounting := get (body ()) "accounting" | throw "accounting must be a boolean"
    return .builder (Stats.run (← validateBank bank) bankOnly accounting)
  | "banks.set" =>
    let .update p ← update (body ()) bank | throw "invalid profile update"
    return .builder (Banks.change p true)
  | "banks.migrate" => return .builder (Reembed.start (← Reembed.decode (body ())))
  | "banks.ensure" => return .banks (.ensure (← validateBank bank) true)
  | "banks.require" => return .banks (.ensure (← validateBank bank) false)
  | _ => throw "unknown command"

/-- Selected by the trusted ABI entry point, never by a command or body field. -/
inductive Host where
  | process
  | service
  | stepped

def settingsFor (host : Host) : Command → BaseIO Configuration.Inputs
  | .docs _ => match host with
    | .service => do return {documents := some (← Configuration.readServiceDocuments)}
    | .process | .stepped => pure {}
  | .docTick => match host with
    | .service => do return {documents := some ⟨← Configuration.reindex.read, false⟩}
    | .process | .stepped => pure {}
  | .sources _ => match host with
    | .stepped => pure {sources := .stepped}
    | .service | .process => do return {sources := .process (← Configuration.readSources)}
  | .dream _ body => do
    if Dreaming.previewOnly body then return {}
    return { grants := ← Configuration.dream.read }
  | .archive key _ _ => do return { ceiling := ← (Configuration.archiveAcl key.bank).read }
  | .probe r => do
    unless ← Configuration.queryable.read do return {}
    return { probes := true, ceiling := ← (Configuration.archiveAcl r.bank).read }
  | _ => pure {}

/-- `native/engine.h`: “Trusted service attestation is supplied by the host,
    never command data.” Neither non-service binding reads service settings
    for document requests. Assumes the intended entry symbol was linked. -/
theorem clients_do_not_inherit (request : Documents.Request) :
    settingsFor .process (.docs request) = pure {} ∧
    settingsFor .stepped (.docs request) = pure {} := ⟨rfl, rfl⟩

/-- `docs/source-contract.md`: only async mode consumes durable jobs.
    Invalid, disabled and synchronous worker ticks terminate without an effect. -/
theorem idle_tick (env : Banks.Environment) (doc : Configuration.DocumentSettings)
    (h : doc.mode ≠ .ok .async) :
    execute env {documents := some doc} .docTick = .done ⟨204,""⟩ := by
  simp only [execute, Documents.withSettings]

example : (Configuration.DocumentSettings.mk (.ok .sync) false).mode ≠ .ok .async := by
  intro h; cases h

/-- Mediate decoded addresses, never client-supplied attribution. A readable
archive receipt is itself a read. No exact grant opens a bulk or indirect path. -/
def permits (b : Authority.Binding) : Command → Bool
  | .docs r => match r.op with
    | .list => b.permits r.bank .collection .read
    | .get | .history => b.permits r.bank (.document r.source) .read
    | .put => b.permits r.bank (.document r.source) .write
  | .archive k _ writing =>
    let target := Authority.Target.epoch k.agent k.session k.seq
    b.permits k.bank target .read && (!writing || b.permits k.bank target .write)
  | .indexStatus bank _ => b.ownerOp bank .indexStatus
  | .captureMembers bank .. => b.ownerOp bank .captureMembers
  | .capture c => b.ownerOp c.item.bank .retain
  | .revise c _ => b.ownerOp c.item.bank .retain && b.ownerOp c.item.bank .reviseCapture
  | .retain n => !n.create && !n.promotion && b.ownerOp n.bank .retain
  | .banks (.profile bank) => b.ownerOp bank .profile
  | .ledger (.summary (some bank) _) => b.ownerOp bank .accounting
  | .withdraw w => match w.guard with
    | .ordinary _ => b.permits w.bank (.withdrawal w.id) .write
    | .head _ => b.ownerOp w.bank .withdrawHead
  | .lookup r => b.permits r.bank .collection .read
  | .expand r => b.permits r.base.bank .collection .read
  | .probe r => b.permits r.bank .collection .read
  -- Internal host operations, not representable by public routes.
  | .docTick | .sources ⟨_, _, .check⟩ => true
  | _ => false

/-- docs/deployment.md: “Retention cannot create a bank or promote a note.”
The same decoded bank and note go to Notes.run on the admitted path. -/
theorem retain_permitted (b : Authority.Binding) (n : Notes.Note) :
    permits b (.retain n) = true ↔ (n.create = false ∧ n.promotion = false) ∧
      (b.skill = none ∧ .retain ∈ b.enabled) ∧ b.rules.owner (n.bank, .collection) = some b.actor := by
  simp [permits, Authority.ownerOp_iff]

/-- docs/deployment.md: index status requires explicit owner opt-in for the
addressed bank. Unlike a generic builder, the command retains that address. -/
theorem index_status_scoped (b : Authority.Binding) (bank source : String) :
    permits b (.indexStatus bank source) = true ↔
      (b.skill = none ∧ .indexStatus ∈ b.enabled) ∧ b.rules.owner (bank, .collection) = some b.actor :=
  Authority.ownerOp_iff b bank .indexStatus

/-- docs/deployment.md: ordinary grants do not authorize versioned withdrawal. -/
theorem head_withdrawal_scoped (b : Authority.Binding) (bank source id : String) (rev : Nat) :
    permits b (.withdraw ⟨bank,source,id,.head rev⟩) = true ↔
      (b.skill = none ∧ .withdrawHead ∈ b.enabled) ∧ b.rules.owner (bank, .collection) = some b.actor :=
  Authority.ownerOp_iff b bank .withdrawHead

/-- docs/deployment.md: discovery is independent of write permission. -/
theorem capture_members_scoped (b : Authority.Binding) (bank field : String) (values : List String) :
    permits b (.captureMembers bank field values) = true ↔
      (b.skill = none ∧ .captureMembers ∈ b.enabled) ∧ b.rules.owner (bank, .collection) = some b.actor :=
  Authority.ownerOp_iff b bank .captureMembers

theorem author_independent (b : Authority.Binding) (bank source : String) (x y : Value) :
    permits b (.docs ⟨.put,bank,source,x⟩) = permits b (.docs ⟨.put,bank,source,y⟩) := rfl

def mediated (env : Banks.Environment) (cfg : Configuration.Inputs)
    (actor : Authority.Binding) (cmd : Command) : Program :=
  if permits actor cmd then
    match actor.skill, cmd with
    | none, .withdraw w => Notes.withdraw w
    | none, .captureMembers bank field values => Notes.captureMembers bank field values
    | none, .revise c id => Notes.capture env c (some id)
    | some s, .docs r => Procedure.run actor s r cfg.documents
    | some _, .sources ⟨_, _, .check⟩ | some _, .docTick | none, _ => execute env cfg cmd
    | some _, _ => denied
  else denied

/-- docs/deployment.md: “All-bank accounting is always denied on a bound listener.” -/
theorem unscoped_accounting_denied (env : Banks.Environment) (cfg : Configuration.Inputs)
    (b : Authority.Binding) (limit : Nat) :
    mediated env cfg b (.ledger (.summary none limit)) = denied := rfl

/-- Spire v1 §3: no unbound caller, including a service bearer, can withdraw. -/
theorem unbound_withdrawal_denied (env : Banks.Environment) (cfg : Configuration.Inputs)
    (w : Notes.Withdrawal) : execute env cfg (.withdraw w) = denied := rfl

theorem denied_before_effect (env : Banks.Environment) (cfg : Configuration.Inputs)
    (actor : Authority.Binding) (cmd : Command) (h : permits actor cmd = false) :
    mediated env cfg actor cmd = denied := by simp [mediated, h]

example : permits ⟨.agent 1, ⟨fun _ => some (.agent 1), []⟩, none, [.profile]⟩
    (.banks (.profile "b")) = true := by decide

example : permits ⟨.plugin 1, ⟨fun _ => some (.agent 1), []⟩,none,[]⟩
    (.docs ⟨.put,"b","d",.null⟩) = false := by decide

/-- The native HTTP host checks the credential chosen at startup. Process
settings are immutable for the life of that host. Local callers own their DB. -/
def launch (env : Banks.Environment) (host : Host) (request : Except String Command) : BaseIO Program :=
  match request with
  | .error msg => pure (.done (failure msg 400))
  | .ok cmd => do
    let cfg ← settingsFor host cmd
    if let .service := host then
      let binding := Authority.resolve (ServiceSettings.token.decode (← IO.getEnv ServiceSettings.token.name))
        (← IO.getEnv Authority.credentialName) (← IO.getEnv Authority.policyName)
      match binding with
      | .error _ => return denied
      | .ok (_, some b) => return mediated env cfg b cmd
      | .ok (_, none) => pure ()
    -- Direct archive quotation requires the bound collection reader above.
    if let .probe r := cmd then
      if r.engine == "B" then return denied
    return execute env cfg cmd

def start (env : Banks.Environment) (op bank : String) (bytes : ByteArray)
    (host : Host) : BaseIO Program := launch env host (decode op bank bytes)

/-- A07: a recognized direct name selects exactly the public decoder used
    after HTTP input translation. This is not a claim about socket parsing. -/
theorem shared_decoder (r : Routes.Route) (bank : String) (bytes : ByteArray) :
    decode r.command bank bytes = decodePublic r bank bytes := by
  unfold decode
  rw [Routes.command_round_trip]

/-- `prospecta/source.py:SourceIndexer._call` supplies “self.config.schema” and
    “self.config.views” on every invocation. A decoded stepped command uses
    exactly its receipt and cannot consult process settings. This assumes the
    embedding host delivers its own receipt, not that its database is isolated. -/
theorem instance_uses_receipt (env : Banks.Environment) (request : Sources.Request) :
    settingsFor .stepped (.sources request) = pure {sources := .stepped} ∧
    execute env {sources := .stepped} (.sources request) =
      .sources (fun schema views workers =>
        Sources.run request (Configuration.sourceInputs schema views workers)) := by
  exact ⟨rfl, rfl⟩

/-- Rejected input must terminate before the host receives any effects. -/
theorem rejected_has_no_effect (env : Banks.Environment) (op bank : String) (b : ByteArray) (msg : String)
    (host : Host) (h : decode op bank b = .error msg) :
    start env op bank b host = pure (.done (failure msg 400)) := by
  simp [start, launch, h]

end
end ProspectaSpec.Engine
