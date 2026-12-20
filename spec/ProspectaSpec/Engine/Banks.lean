module
public import ProspectaSpec.Engine.Program
public import ProspectaSpec.SourceContract.Index
public import ProspectaSpec.FFI.ProfilePolicy

namespace ProspectaSpec.Engine.Banks
open LeanJson.Compat (Json)
open ProspectaSpec.ProfilePolicy ProspectaSpec.SourceContract
open FFI.ProfilePolicy (profileConfigJson effectiveProfileConfigJson decodeStoredProfileConfig optStrJson)
@[expose] public section

structure Create where
  bank : String
  dim : Option Nat := none
  model : Cell := none
  mission : Cell := none
  retainMission : Cell := none
  profile : BankProfile := .taskDomain
  config : ProfileConfig := {}

structure Patch where
  bank : String
  profile : Option BankProfile
  config : Option ProfileConfig

inductive Command where
  | list
  | create (request : Create)
  | profile (bank : String)
  | update (request : Patch)
  | ensure (bank : String) (create : Bool)

structure Environment where
  dimension : Nat
  canEmbed : Bool

def selectBanks := r#"SELECT bank_id, embedding_dim, embedding_model_id, mission, retain_mission,
 to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"+00:00"'),
 to_char(updated_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"+00:00"'),
 COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') FROM banks"#

def bankJson (row : Row) : Option Json := do
  let #[some bank, some dim, model, mission, retain, created, updated, some profile, some cfg] := row | none
  let config ← (Json.parse cfg).toOption
  let .obj _ := config | none
  return Json.mkObj [("bank_id", .str bank), ("embedding_dim", .num ⟨← dim.toNat?, 0⟩),
    ("embedding_model_id", optStrJson model), ("mission", optStrJson mission),
    ("retain_mission", optStrJson retain), ("profile", .str profile), ("profile_config", config),
    ("created_at", optStrJson created), ("updated_at", optStrJson updated)]

def missing (bank : String) := failure ("no such bank: " ++ bank) 404

inductive Outcome where
  | created | existing | found | updated | unchanged
  deriving DecidableEq

def Outcome.code : Outcome → String
  | .created => "created"
  | .existing => "existing"
  | .found => "found"
  | .updated => "updated"
  | .unchanged => "unchanged"

inductive Refusal where
  | unknown (bank : String) | dimension | model | rejected (reason : String)
  | unconfirmed | unavailable | inconsistent | indexes
  deriving DecidableEq

def refuse (why : Refusal) : Program :=
  let (code,outcome,message) := match why with
    | .unknown bank => (404,"not_found",(missing bank).body)
    | .dimension => (409,"dimension_mismatch","bank embedding dimension differs")
    | .model => (409,"model_mismatch","bank embedding model does not match requested identity")
    | .rejected reason => (400,"rejected",reason)
    | .unconfirmed => (500,"commit_unconfirmed","failed to commit transaction")
    | .unavailable => (500,"unavailable","bank operation unavailable")
    | .indexes => (500,"indexes_unconfirmed","bank inserted; index setup not confirmed")
    | .inconsistent => (500,"inconsistent","bank receipt not confirmed")
  .structured code (Json.mkObj [("outcome",.str outcome),("error",.str message)]).compress

def success (outcome : Outcome) (fields : List (String × Json)) :=
  ok (Json.mkObj (("outcome",.str outcome.code) :: fields))

/-- Creation never changes an existing bank. A supplied model is a requirement,
    not permission to label an unknown embedding space or switch providers. -/
def compatible (width actual : Nat) (requested stored : Cell) : Except Refusal Unit :=
  if width != actual then .error .dimension
  else if requested.isSome && requested != stored then .error .model else .ok ()

theorem explicit_model_required (width actual : Nat) (model : String) (stored : Cell)
    (h : compatible width actual (some model) stored = .ok ()) :
    width = actual ∧ stored = some model := by
  unfold compatible at h
  split at h <;> simp_all

def readBack (c : Create) (dim : Nat) (outcome : Outcome) : Program :=
  .sql (selectBanks ++ " WHERE bank_id = $1") [c.bank] fun receipt => Id.run do
    let some rows := selectRows receipt | return refuse .unavailable
    let #[row] := rows | return refuse .inconsistent
    let some obj := bankJson row | return refuse .inconsistent
    if row[0]! != some c.bank then return refuse .inconsistent
    let some actual := row[1]!.bind String.toNat? | return refuse .inconsistent
    match compatible dim actual c.model row[2]! with
    | .error e => return refuse e
    | .ok () => return .done (success outcome [("bank",obj)])

def profileFields (p raw : String) : Option (List (String × Json)) := do
  let profile ← BankProfile.ofString? p
  let cfg ← (decodeStoredProfileConfig raw).toOption
  return [("profile", .str p),("profile_config", profileConfigJson cfg),
    ("effective_profile_config", effectiveProfileConfigJson (effectiveProfileConfig profile cfg))]

def getProfile (bank : String) : Program :=
  .sql "SELECT bank_id, COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') FROM banks WHERE bank_id = $1"
    [bank] fun receipt => Id.run do
      let some rows := selectRows receipt | return refuse .unavailable
      if rows.isEmpty then return refuse (.unknown bank)
      let #[#[some id, some p, some raw]] := rows | return refuse .inconsistent
      if id != bank then return refuse .inconsistent
      let some fields := profileFields p raw | return refuse .inconsistent
      return .done (success .found (("bank_id", .str id) :: fields))

/-- A partial change is checked against the locked value, never defaults. -/
def resolve (p : Patch) (old : BankProfile) (stored : ProfileConfig) : Except ValidationError (BankProfile × ProfileConfig) := do
  let profile := p.profile.getD old
  return (profile, ← validateProfileConfig (p.config.getD stored) (some profile))

def abort (why : Refusal) : Program := .sql "ROLLBACK" [] fun _ => refuse why

def publish (reply : Reply) (receipt : Option Result) : Program :=
  if receipt.any (fun r => r.tag == "COMMIT" && r.rows.isEmpty) then .done reply
  else refuse .unconfirmed

theorem publication_requires_commit (reply released : Reply) (receipt : Option Result)
    (h : publish reply receipt = .done released) : receipt = some ⟨"COMMIT",#[]⟩ ∧ released = reply := by
  obtain _ | ⟨tag,rows⟩ := receipt
  · contradiction
  unfold publish at h
  split at h <;> simp_all [refuse]

def verifyProfile (bank : String) (expected : BankProfile × ProfileConfig)
    (outcome : Outcome) (profileOnly : Bool) : Program :=
  .sql (selectBanks ++ " WHERE bank_id = $1") [bank] fun receipt => Id.run do
    let some rows := selectRows receipt | return abort .unavailable
    let #[row] := rows | return abort .inconsistent
    let some obj := bankJson row | return abort .inconsistent
    let some raw := row[8]! | return abort .inconsistent
    let .ok cfg := decodeStoredProfileConfig raw | return abort .inconsistent
    if row[0]! != some bank || row[7]! != some expected.1.toString || cfg != expected.2 then
      return abort .inconsistent
    let some fields := profileFields expected.1.toString raw | return abort .inconsistent
    let data := if profileOnly then ("bank_id",Json.str bank) :: fields else [("bank",obj)]
    return .sql "COMMIT" [] (publish (success outcome data))

def change (p : Patch) (profileOnly := false) : Program := beginChecked false fun _ =>
  .sql "SELECT COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') FROM banks WHERE bank_id = $1 FOR UPDATE"
    [p.bank] fun receipt => Id.run do
      let some rows := selectRows receipt | return abort .unavailable
      if rows.isEmpty then return abort (.unknown p.bank)
      let #[#[some name, some raw]] := rows | return abort .inconsistent
      let some old := BankProfile.ofString? name | return abort .inconsistent
      let .ok stored := decodeStoredProfileConfig raw | return abort .inconsistent
      match resolve p old stored with
      | .error e => return abort (.rejected e.toString)
      | .ok (profile, cfg) =>
        if profile == old && cfg == stored then return verifyProfile p.bank (profile,cfg) .unchanged profileOnly
        return .sql "UPDATE banks SET profile = $1, profile_config = $2::jsonb, updated_at = now() WHERE bank_id = $3"
          [profile.toString, (profileConfigJson cfg).compress, p.bank] fun update =>
            if update.any (fun r => r.tag == "UPDATE 1" && r.rows.isEmpty) then
              verifyProfile p.bank (profile,cfg) .updated profileOnly
            else abort .inconsistent

def checkSql := "SELECT embedding_dim FROM banks WHERE bank_id = $1"

def insertSql := "WITH inserted AS (INSERT INTO banks (bank_id, embedding_dim, embedding_model_id, mission, retain_mission, channel_config, recall_config, profile, profile_config) VALUES ($1, $2::int, $3, $4, $5, $6::jsonb, $7::jsonb, $8, $9::jsonb) ON CONFLICT (bank_id) DO NOTHING RETURNING bank_id, embedding_dim) SELECT bank_id, embedding_dim FROM inserted"

def install (bank : String) (dim : Nat) (suffix : String) (next : Program) : Program :=
  [IndexKind.embedding, .body, .exact].foldr (fun kind tail =>
    match kind.render bank suffix dim with
    | none => refuse .indexes
    | some sql => .sql sql [] fun r =>
      if r.any (fun cmd => cmd.tag == "CREATE INDEX" && cmd.rows.isEmpty) then tail else refuse .indexes) next

def indexes (bank : String) (dim : Nat) (next : Program) : Program :=
  if [IndexKind.embedding, .body, .exact].all (fun kind => (kind.name bank "").isSome) then
    install bank dim "" next
  else .sql "SELECT left(pg_catalog.md5($1::text), 8)" [bank] fun r =>
    match selectRows r with
    | some #[#[some suffix]] => install bank dim suffix next
    | _ => refuse .indexes

def checkDimension (bank : String) (expected actual : Nat) (next : Program) : Program :=
  if actual = expected then next else
    .done (failure s!"Bank '{bank}' exists with embedding_dim={actual}, refusing to recreate with embedding_dim={expected}" 409)

def checked (bank : String) (expected : Nat) (next : Program) (result : Result) : Program := Id.run do
  let bad := Program.done (failure "failed to verify bank")
  let #[#[some raw]] := result.rows | return bad
  let some actual := raw.toNat? | return bad
  return checkDimension bank expected actual next

def insert (c : Create) (dim : Nat) (next : Program) (existing : Option Program := none) : Program :=
  .sql insertSql [c.bank, toString dim, c.model, c.mission, c.retainMission,
    r#"[{"name":"hybrid_chunk","enabled":true,"weight":1,"params":{}}]"#,
    r#"{"rerank":{"enabled":true,"stage":"cross_encoder"}}"#, c.profile.toString,
    (profileConfigJson c.config).compress] fun receipt => match selectRows receipt with
    | some #[] => existing.getD (query checkSql [c.bank] "failed to verify bank" (checked c.bank dim next))
    | some #[#[some id,some width]] =>
      if id == c.bank && width == toString dim then indexes c.bank dim next else refuse .inconsistent
    | _ => refuse .unavailable

def withDimension (env : Environment) (explicit : Option Nat) (message : String) (next : Nat → Program) : Program :=
  let d := explicit.getD env.dimension
  if d > 0 then next d else if !env.canEmbed then .done (failure message 503) else
    .dimension "dimension probe" fun result => match result with
    | some n => if n > 0 && n ≤ 2147483647 then next n else .done (failure message 503)
    | none => .done (failure message 503)

def dimensionReply (dim : Nat) : Program := .done (ok (.num ⟨dim, 0⟩))

def ensure (env : Environment) (bank : String) (create : Bool) (next : Nat → Program := dimensionReply) : Program :=
  query checkSql [bank] "failed to check bank" fun r => Id.run do
    if r.rows.isEmpty && !create then return .done (missing bank)
    if !env.canEmbed then return .done (failure "no embedder available; configure PROSPECTA_EMBEDDER" 503)
    if r.rows.isEmpty then
      return withDimension env none "no embedder available to create a bank" fun d =>
        insert {bank} d (next d)
    let #[#[some raw]] := r.rows | return .done (failure "invalid bank dimension")
    let some d := raw.toNat? | return .done (failure "invalid bank dimension")
    if env.dimension > 0 && env.dimension != d then
      return .done (failure s!"bank {bank} has embedding_dim {d}; the service's embedder makes {env.dimension}" 409)
    if d == 0 || d > 2147483647 then return .done (failure "invalid bank dimension")
    return next d

def run (env : Environment) : Command → Program
  | .list => .sql (selectBanks ++ " ORDER BY bank_id") [] fun receipt =>
      match (selectRows receipt).bind (·.mapM bankJson) with
      | none => refuse .unavailable
      | some rows => .done (ok (Json.mkObj [("banks", .arr rows)]))
  | .profile bank => getProfile bank
  | .update patch => change patch
  | .ensure bank create => ensure env bank create
  | .create c => withDimension env c.dim "no embedder available to determine embedding_dim" fun d =>
      let existing := readBack c d .existing
      .sql checkSql [c.bank] fun receipt => match selectRows receipt with
        | some #[] => insert c d (readBack c d .created) (some existing)
        | some #[#[some _]] => existing
        | _ => refuse .unavailable

end
end ProspectaSpec.Engine.Banks
