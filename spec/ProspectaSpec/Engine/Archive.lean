module
public import ProspectaSpec.Engine.Notes
public import ProspectaSpec.Engine.Configuration
public import ProspectaSpec.FFI.EpochSkeletal
public import ProspectaSpec.FFI.GhostProbe
public import ProspectaSpec.FFI.DocWrite
public import VbmLlm.OpenAI.Request

namespace ProspectaSpec.Engine.Archive
open LeanJson.Compat (Json)
open AclPolicy GhostProbe EpochSkeletal FFI.Codec FFI.Extensions
@[expose] public section

structure Key where
  bank : String
  agent : String
  session : String
  seq : Nat

def Key.fields (k : Key) : List (String × Json) :=
  [("bank_id", .str k.bank), ("agent_id", .str k.agent), ("session_id", .str k.session), ("epoch_seq", .num k.seq)]

def Key.label (k : Key) := (Json.arr #[.str k.bank, .str k.agent, .str k.session, .num k.seq]).compress
def Key.params (k : Key) : List Cell := [k.bank,k.agent,k.session,toString k.seq]

def safe (s : String) := !s.isEmpty && !s.trimAscii.isEmpty && !s.contains '\x00'

def bankOf (obj : Json) (fallback : String) : Except String String := do
  let _ ← obj.getObj?
  let a ← decodeOptStr obj "bank"
  let b ← decodeOptStr obj "bank_id"
  if a.isSome && b.isSome && a != b then throw "bank and bank_id cannot differ"
  let bank := (a.or b).getD fallback
  unless SourceContract.isValidBankId bank do throw "invalid bank_id"
  return bank

def keyOf (obj : Json) (fallback : String) : Except String Key := do
  let bank ← bankOf obj fallback
  let agent ← (obj.getObjValD "agent_id").getStr?
  let session ← (obj.getObjValD "session_id").getStr?
  let seq ← (obj.getObjValD "epoch_seq").getNat?
  unless safe agent && safe session && seq ≤ 2147483647 do throw "invalid epoch coordinates"
  return ⟨bank,agent,session,seq⟩

def field (j : Json) (key : String) (fallback : Json) := (j.getObjVal? key).toOption.getD fallback

def access (obj : Json) : Except String EpochAccessRecord := do
  let kind := field obj "visibility_scope" (.str "shared")
  let ps := field obj "acl_principals" (.arr #[])
  let sid := obj.getObjValD "scope_id"
  let scope ← decodeScope (Json.mkObj [("kind",kind),("principals",ps),("scope_id",sid)])
  let standing ← decodeStanding (← (field obj "standing" (.str "active")).getStr?)
  let refs ← decodeProvenanceList (field obj "provenance_refs" (.arr #[]))
  unless refs.all (fun r => safe r.sourceKey) do throw "invalid provenance"
  return ⟨"epoch",scope,⟨"epoch",standing,refs⟩⟩

structure Reader where
  bank : String
  acl : AclFilter
  withdrawn : List String

def narrow (requested limit : AclFilter) : AclFilter :=
  let same := safe requested.principal && requested.principal == limit.principal
  let principal := if same then requested.principal else ""
  let scopes := if same then requested.authorizedScopes.filter (fun s => safe s && limit.authorizedScopes.contains s) else []
  ⟨principal, scopes, requested.allowShared && limit.allowShared⟩

/-- HTTP callers can narrow, not invent, the principal and grants configured
    by the operator for this bank. Empty principal is a non-matching sentinel. -/
def reader (bank : String) (obj : Json) (ceiling : Configuration.Ceiling) : Except String Reader := do
  let limit ← ceiling
  let requested ← match (obj.getObjVal? "acl").toOption with
    | none => pure (⟨"",[],true⟩ : AclFilter)
    | some v => decodeAclFilter v
  let withdrawn ← decodeStrList (field obj "retracted_sources" (.arr #[]))
  return ⟨bank, narrow requested limit, withdrawn⟩

def allowed (r : Reader) (a : EpochAccessRecord) : Bool :=
  let identified := match a.scope with | .shared => true | _ => safe r.acl.principal
  identified && canGhostSeeEpoch r.acl r.withdrawn a

-- PRINCIPLES.md P24: "soft-retracting a source immediately hides every
-- derived item that references it". This lemma covers the Lean gate given
-- the retraction list; the bank-local database anti-join is tested separately.
theorem denied_not_allowed (r : Reader) (a : EpochAccessRecord)
    (h : canGhostSeeEpoch r.acl r.withdrawn a = false) : allowed r a = false := by simp [allowed, h]

structure Entry where
  key : Key
  body : String
  digest : String
  uri : Json
  wire : Json
  version : String

def line (t : SkeletalTurn) := s!"[{t.role.toString}#{t.turnIndex}] {t.content}"

/-- LungSpec.QueryableMemory.epochsOfJournal sends the whole growing epoch.
    Only a complete turn boundary qualifies for extension. Include the pointer
    count there so a replay cannot replace an old truncated turn's pointer. -/
def boundaries (ts : List SkeletalTurn) : String := Id.run do
  let mut size : Nat := 0
  let mut pointers : Nat := 0
  let mut out := []
  for t in ts do
    out := (toString size, LeanJson.Value.num (VbmLlm.OpenAI.natNumber pointers)) :: out
    size := size + (if size == 0 then 0 else 1) + (line t).length
    if t.escapePointer.isSome then pointers := pointers + 1
  return jsonText (.obj out)

def insertSql := "INSERT INTO skeletal_epochs AS e (bank_id,agent_id,session_id,epoch_seq,skeletal_text,token_estimate,escape_pointers,raw_wire_uri,content_sha256,visibility_scope,acl_principals,scope_id,standing,provenance_refs)
 VALUES ($1,$2,$3,$4::int,$5,$6::int,$7::jsonb,$8,$9,$10,$11::text[],$12,$13,$14::jsonb)
 ON CONFLICT (bank_id,agent_id,session_id,epoch_seq) DO NOTHING"

/-- An upsert reports INSERT for both operations. Instead, only a confirmed
    no-op proceeds to this guarded update. No pre-read or xmax heuristic:
    competing writers must still satisfy the prefix guard on the locked row. -/
def appendSql := "UPDATE skeletal_epochs AS e SET
   skeletal_text=excluded.skeletal_text, token_estimate=excluded.token_estimate,
   escape_pointers=excluded.escape_pointers, content_sha256=excluded.content_sha256
 FROM (VALUES ($5::text,$6::int,$7::jsonb,$8::text,$9::text,$10::text,$11::text[],$12::text,$13::text,$14::jsonb))
 AS excluded(skeletal_text,token_estimate,escape_pointers,raw_wire_uri,content_sha256,visibility_scope,acl_principals,scope_id,standing,provenance_refs)
 WHERE e.bank_id=$1 AND e.agent_id=$2 AND e.session_id=$3 AND e.epoch_seq=$4::int AND e.standing='active' AND
   (e.raw_wire_uri,e.visibility_scope,e.acl_principals,e.scope_id,e.standing,e.provenance_refs)
   IS NOT DISTINCT FROM (excluded.raw_wire_uri,excluded.visibility_scope,excluded.acl_principals,
                        excluded.scope_id,excluded.standing,excluded.provenance_refs)
   AND e.content_sha256=encode(sha256(convert_to(e.skeletal_text,'UTF8')),'hex')
   AND starts_with(excluded.skeletal_text,e.skeletal_text)
   AND length(excluded.skeletal_text)>length(e.skeletal_text)
   AND ($15::jsonb->>length(e.skeletal_text)::text)::int=jsonb_array_length(e.escape_pointers)
   AND e.escape_pointers=COALESCE((SELECT jsonb_agg(ptr ORDER BY ord)
     FROM jsonb_array_elements(excluded.escape_pointers) WITH ORDINALITY AS a(ptr,ord)
     WHERE ord<=jsonb_array_length(e.escape_pointers)),'[]'::jsonb)
   AND NOT EXISTS (SELECT FROM retracted_sources x WHERE x.bank_id=e.bank_id
     AND e.provenance_refs @> jsonb_build_array(jsonb_build_object('source_key',x.source_key)))"

/-- Migration 0025: append-only. An exact replay must not issue an UPDATE
    (which would also invalidate an in-flight probe's version witness). -/
def replaySql := "SELECT 1 FROM skeletal_epochs WHERE bank_id=$1 AND agent_id=$2 AND session_id=$3 AND epoch_seq=$4::int
 AND (skeletal_text,token_estimate,escape_pointers,raw_wire_uri,content_sha256,visibility_scope,acl_principals,scope_id,standing,provenance_refs)
 IS NOT DISTINCT FROM ($5::text,$6::int,$7::jsonb,$8::text,$9::text,$10::text,$11::text[],$12::text,$13::text,$14::jsonb)"

inductive Change where
  | created | appended | replayed
  deriving DecidableEq

def Change.code : Change → String
  | .created => "created"
  | .appended => "appended"
  | .replayed => "replayed"

inductive Outcome where
  | saved (change : Change) (projection : Json)
  | found (entry : Entry)
  | hidden | conflict | corrupt | unavailable

def refusal (status : Nat) (code message : String) : Program :=
  .structured status (Json.mkObj [("outcome",.str code),("error",.str message)]).compress

def respond : Outcome → Program
  | .saved change projection => .done (ok (projection.setObjVal! "outcome" (.str change.code)))
  | .found ep => .done (ok (Json.mkObj [("outcome",.str "found"),("epoch",ep.wire)]))
  | .hidden => refusal 404 "not_found" "epoch not found"
  | .conflict => refusal 409 "conflict" "epoch identity already bound"
  | .corrupt => refusal 503 "corrupt" "epoch projection invalid"
  | .unavailable => refusal 503 "unavailable" "epoch storage unavailable"

def replayReceipt (projection : Json) : Option Result → Outcome
  | some result =>
    if result.tag = "SELECT 1" ∧ result.rows = #[#[some "1"]] then .saved .replayed projection
    else if result.tag = "SELECT 0" ∧ result.rows = #[] then .conflict else .unavailable
  | none => .unavailable

theorem replay_requires_match (projection : Json) (receipt : Option Result) (change : Change) (data : Json)
    (h : replayReceipt projection receipt = .saved change data) :
    receipt = some ⟨"SELECT 1", #[#[some "1"]]⟩ ∧ change = .replayed ∧ data = projection := by
  obtain _ | ⟨tag, rows⟩ := receipt
  · contradiction
  simp only [replayReceipt] at h
  split at h
  · rename_i eq
    obtain ⟨rfl, rfl⟩ := eq
    simp_all
  · split at h <;> contradiction

def write (args : List Cell) (limits : String) (finish : Change → Program) : Program :=
  .connect fun ready => if !ready then respond .unavailable else
  .sql insertSql args fun inserted => match inserted with
  | some ⟨"INSERT 0 1", #[]⟩ => finish .created
  | some ⟨"INSERT 0 0", #[]⟩ =>
    .sql appendSql (args ++ [some limits]) fun appended => match appended with
    | some ⟨"UPDATE 1", #[]⟩ => finish .appended
    | some ⟨"UPDATE 0", #[]⟩ => .sql replaySql args fun replay =>
      match replayReceipt .null replay with
      | .saved change _ => finish change
      | other => respond other
    | _ => respond .unavailable
  | _ => respond .unavailable

def preparePut (r : Reader) (key : Key) (obj : Json)
    (finish : String → Change → Program) : Except String Program := do
  let turns ← (← (obj.getObjValD "turns").getArr?).toList.mapM FFI.EpochSkeletal.decodeRawTurn
  let maxTool ← FFI.EpochSkeletal.decodeNatField obj "max_tool_chars" 2000
  let uri := (← decodeOptStr obj "raw_wire_uri").filter (!·.isEmpty)
  let acl ← access obj
  let principals ← decodeStrList (field obj "acl_principals" (.arr #[]))
  let sid ← decodeOptStr obj "scope_id"
  let vis ← (field obj "visibility_scope" (.str "shared")).getStr?
  unless principals.all safe && (vis != "scoped" || sid.any safe) && !sid.any (·.contains '\x00') && !uri.any (·.contains '\x00') do
    throw "invalid archive scope or pointer"
  let epoch := skeletonizeEpoch maxTool ⟨key.agent,key.session,key.seq⟩ (uri.getD "") turns
  let body := String.intercalate "\n" (epoch.turns.map line)
  if body.contains '\x00' then throw "invalid epoch text"
  let digest := FFI.DocWrite.hashText body
  let tokens := (body.utf8ByteSize + 3) / 4
  let pointers := Json.arr (epoch.escapePointers.map FFI.EpochSkeletal.encodeEscapePointer).toArray
  let standing := acl.item.standing.toString
  let refs := field obj "provenance_refs" (.arr #[])
  let args := key.params ++ [some body,some (toString tokens),some pointers.compress,uri,some digest,
    some vis,some (pgArray principals),sid,some standing,some refs.compress]
  -- A caller requesting readback must be eligible *before* any mutation.
  -- Depositing evidence on behalf of others is not a read entitlement.
  if !allowed r acl then
    if (obj.getObjVal? "acl").isOk then return refusal 403 "denied" "archive access denied"
    return write args (boundaries epoch.turns) fun _ =>
      .done (ok (Json.mkObj [("outcome",.str "stored_only")]))
  return write args (boundaries epoch.turns) (finish body)

def selectSql := "SELECT bank_id,agent_id,session_id,epoch_seq,skeletal_text,token_estimate,escape_pointers::text,raw_wire_uri,content_sha256,visibility_scope,to_json(acl_principals)::text,scope_id,standing,provenance_refs::text,e.xmin::text
 FROM skeletal_epochs e WHERE e.bank_id=$1 AND standing='active'
 AND NOT EXISTS (SELECT FROM retracted_sources r WHERE r.bank_id=e.bank_id AND e.provenance_refs @> jsonb_build_array(jsonb_build_object('source_key',r.source_key)))"

def byKey := selectSql ++ " AND agent_id=$2 AND session_id=$3 AND epoch_seq=$4::int"

def decodeEntry (r : Reader) (row : Row) : Option (Entry × EpochAccessRecord) := do
  let #[some bank,some agent,some session,some seq,some body,some tokens,some pointers,uri,
    some digest,some vis,some ps,sid,some standing,some refs,some version] := row | none
  guard (bank == r.bank)
  let key : Key := ⟨bank,agent,session,← seq.toNat?⟩
  let wire := Json.mkObj (key.fields ++ [("skeletal_text", .str body),("token_estimate", .num (← tokens.toNat?)),
    ("escape_pointers", ← (Json.parse pointers).toOption),("raw_wire_uri", optStrJson uri),
    ("content_sha256", .str digest),("visibility_scope", .str vis),("acl_principals", ← (Json.parse ps).toOption),
    ("scope_id", optStrJson sid),("standing", .str standing),("provenance_refs", ← (Json.parse refs).toOption)])
  let a ← (access wire).toOption
  return (⟨key,body,digest,optStrJson uri,wire,version⟩,a)

/-- Check authorization before reporting corruption. A digest mismatch in
    somebody else's archive must not distinguish it from an absent key. -/
def inspectEntry (r : Reader) (ep : Entry) (a : EpochAccessRecord) : Outcome :=
  if !allowed r a then .hidden
  else if FFI.DocWrite.hashText ep.body != ep.digest || !(ep.wire.getObjValD "escape_pointers").getArr?.isOk then .corrupt
  else .found ep

def visible (r : Reader) (row : Row) : Option Entry := do
  let (ep,a) ← decodeEntry r row
  let .found checked := inspectEntry r ep a | none
  return checked

def readReceipt (r : Reader) (key : Key) : Option Result → Outcome
  | some ⟨"SELECT 0", #[]⟩ => .hidden
  | some ⟨"SELECT 1", #[row]⟩ =>
    match decodeEntry r row with
    | none => .unavailable
    | some (ep,a) => if ep.key.label == key.label then inspectEntry r ep a else .unavailable
  | _ => .unavailable

theorem denial_hides_digest (r : Reader) (ep : Entry) (a : EpochAccessRecord)
    (denied : allowed r a = false) : inspectEntry r ep a = .hidden := by
  simp [inspectEntry, denied]

theorem found_requires_integrity (r : Reader) (ep released : Entry) (a : EpochAccessRecord)
    (h : inspectEntry r ep a = .found released) :
    allowed r a = true ∧ FFI.DocWrite.hashText released.body = released.digest ∧ released = ep := by
  unfold inspectEntry at h
  split at h <;> simp_all
  split at h <;> simp_all

/-- docs/queryable-memory.md, Epoch receipts: a readable write must have
passed the same key, standing, provenance, ACL and integrity checks as GET.
The observation is at readback, not a promise against later changes. -/
def checkedWrite (r : Reader) (key : Key) (body : String) (change : Change)
    (rows : Option Result) : Outcome :=
  match readReceipt r key rows with
  | .found ep => if ep.body = body then .saved change (ep.wire.setObjVal! "readback" (.bool true)) else .unavailable
  | _ => .unavailable

theorem read_after_write (r : Reader) (key : Key) (body : String) (change : Change)
    (rows : Option Result)
    (receipt : Json) (h : checkedWrite r key body change rows = .saved change receipt) :
    ∃ ep, readReceipt r key rows = .found ep ∧ ep.body = body ∧
      receipt = ep.wire.setObjVal! "readback" (.bool true) := by
  unfold checkedWrite at h
  cases he : readReceipt r key rows <;> simp [he] at h
  split at h
  · exact ⟨_,rfl,by assumption,(Outcome.saved.inj h).2.symm⟩
  · contradiction

def put (key : Key) (obj : Json) (ceiling : Configuration.Ceiling) : Except String Program := do
  let r ← reader key.bank obj ceiling
  preparePut r key obj fun body change => .sql byKey key.params fun rows =>
    respond (checkedWrite r key body change rows)

def read (key : Key) (obj : Json) (ceiling : Configuration.Ceiling) : Program :=
  match reader key.bank obj ceiling with
  | .error _ => .done (failure "invalid archive access" 400)
  | .ok r => .connect fun ready => if !ready then respond .unavailable else
    .sql byKey key.params fun result => respond (readReceipt r key result)

end
end ProspectaSpec.Engine.Archive
