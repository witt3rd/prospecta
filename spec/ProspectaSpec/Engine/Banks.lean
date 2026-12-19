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

def readBack (bank : String) (finish : Finish := .done) : Program :=
  query (selectBanks ++ " WHERE bank_id = $1") [bank] "failed to read bank" (fun r =>
    if r.rows.isEmpty then finish (missing bank) else
    match r.rows[0]?.bind bankJson with
    | none => finish (failure "invalid bank row")
    | some obj => finish (ok (Json.mkObj [("bank", obj)]))) finish

def profileFields (p raw : String) : Option (List (String × Json)) := do
  let profile ← BankProfile.ofString? p
  let cfg ← (decodeStoredProfileConfig raw).toOption
  return [("profile", .str p),("profile_config", profileConfigJson cfg),
    ("effective_profile_config", effectiveProfileConfigJson (effectiveProfileConfig profile cfg))]

def getProfile (bank : String) (finish : Finish := .done) : Program :=
  query "SELECT bank_id, COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') FROM banks WHERE bank_id = $1"
    [bank] "failed to read bank profile" (fun r => Id.run do
      if r.rows.isEmpty then return finish (missing bank)
      let bad := finish (failure "invalid stored bank profile")
      let #[#[some id, some p, some raw]] := r.rows | return bad
      let some fields := profileFields p raw | return bad
      return finish (ok (Json.mkObj (("bank_id", .str id) :: fields)))) finish

/-- A partial change is checked against the locked value, never defaults. -/
def resolve (p : Patch) (old : BankProfile) (stored : ProfileConfig) : Except ValidationError (BankProfile × ProfileConfig) := do
  let profile := p.profile.getD old
  return (profile, ← validateProfileConfig (p.config.getD stored) (some profile))

def change (p : Patch) (profileOnly := false) : Program := transaction fun finish =>
  query "SELECT COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') FROM banks WHERE bank_id = $1 FOR UPDATE"
    [p.bank] "failed to read bank" (fun r => Id.run do
      if r.rows.isEmpty then return finish (missing p.bank)
      let bad := finish (failure "invalid stored bank profile")
      let #[#[some name, some raw]] := r.rows | return bad
      let some old := BankProfile.ofString? name | return bad
      let .ok stored := decodeStoredProfileConfig raw | return bad
      match resolve p old stored with
      | .error e => return finish (failure e.toString 400)
      | .ok (profile, cfg) =>
        return query "UPDATE banks SET profile = $1, profile_config = $2::jsonb, updated_at = now() WHERE bank_id = $3"
          [profile.toString, (profileConfigJson cfg).compress, p.bank] "failed to update bank profile" (fun u =>
            if u.tag == "UPDATE 1" then (if profileOnly then getProfile p.bank finish else readBack p.bank finish) else finish (failure "bank profile update not confirmed")) finish) finish

def checkSql := "SELECT embedding_dim FROM banks WHERE bank_id = $1"

def insertSql := "INSERT INTO banks (bank_id, embedding_dim, embedding_model_id, mission, retain_mission, channel_config, recall_config, profile, profile_config) VALUES ($1, $2::int, $3, $4, $5, $6::jsonb, $7::jsonb, $8, $9::jsonb) ON CONFLICT (bank_id) DO NOTHING RETURNING bank_id, embedding_dim"

def install (bank : String) (dim : Nat) (suffix : String) (next : Program) : Program :=
  [IndexKind.embedding, .body, .exact].foldr (fun kind tail =>
    match kind.render bank suffix dim with
    | none => .done (failure "invalid bank index")
    | some sql => query sql [] "failed to create bank indexes" (fun _ => tail)) next

def indexes (bank : String) (dim : Nat) (next : Program) : Program :=
  if [IndexKind.embedding, .body, .exact].all (fun kind => (kind.name bank "").isSome) then
    install bank dim "" next
  else query "SELECT left(pg_catalog.md5($1::text), 8)" [bank] "failed to name bank indexes" fun r =>
    match r.rows with
    | #[#[some suffix]] => install bank dim suffix next
    | _ => .done (failure "failed to name bank indexes")

def checkDimension (bank : String) (expected actual : Nat) (next : Program) : Program :=
  if actual = expected then next else
    .done (failure s!"Bank '{bank}' exists with embedding_dim={actual}, refusing to recreate with embedding_dim={expected}" 409)

def checked (bank : String) (expected : Nat) (next : Program) (result : Result) : Program := Id.run do
  let bad := Program.done (failure "failed to verify bank")
  let #[#[some raw]] := result.rows | return bad
  let some actual := raw.toNat? | return bad
  return checkDimension bank expected actual next

def insert (c : Create) (dim : Nat) (next : Program) : Program :=
  query insertSql [c.bank, toString dim, c.model, c.mission, c.retainMission,
    r#"[{"name":"hybrid_chunk","enabled":true,"weight":1,"params":{}}]"#,
    r#"{"rerank":{"enabled":true,"stage":"cross_encoder"}}"#, c.profile.toString,
    (profileConfigJson c.config).compress] "failed to create bank" fun r =>
      if r.rows.isEmpty then query checkSql [c.bank] "failed to verify bank" (checked c.bank dim next)
      else indexes c.bank dim next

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
  | .list => query (selectBanks ++ " ORDER BY bank_id") [] "failed to list banks" fun r =>
      match r.rows.mapM bankJson with
      | none => .done (failure "invalid bank row")
      | some rows => .done (ok (Json.mkObj [("banks", .arr rows)]))
  | .profile bank => getProfile bank
  | .update patch => change patch
  | .ensure bank create => ensure env bank create
  | .create c => withDimension env c.dim "no embedder available to determine embedding_dim" fun d =>
      let next := readBack c.bank
      query checkSql [c.bank] "failed to check bank" fun r =>
        if r.rows.isEmpty then insert c d next else checked c.bank d next r

end
end ProspectaSpec.Engine.Banks
