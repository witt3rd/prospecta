module

public import LeanJson.Compat
public import ProspectaSpec.Basic
public import ProspectaSpec.ProfilePolicy.Types
public import ProspectaSpec.Dream.Types
public import ProspectaSpec.Dream.Run
public import ProspectaSpec.Dream.Snapshot
import ProspectaSpec.Provenance.Types
import ProspectaSpec.FiltersIgnore.Types
import ProspectaSpec.FFI.ProfilePolicy
public import ProspectaSpec.DreamCluster.Types
import ProspectaSpec.FFI.Codec
import ProspectaSpec.FFI.Digest
public import Std.Data.HashMap

section

namespace ProspectaSpec.FFI.Dream

open LeanJson.Compat (Json)
open ProspectaSpec
open ProspectaSpec.ProfilePolicy
open ProspectaSpec.Dream
open ProspectaSpec.DreamCluster
open ProspectaSpec.FFI.Codec

/-- Promotion must establish a fresh target with its own origin metadata.
    A replacement or replay cannot justify superseding a staging note. -/
@[export prospecta_lean_dream_accept_target]
public def acceptTarget (status : String) : Bool := status == "created"

public theorem accepted_is_fresh (s : String) (h : acceptTarget s = true) : s = "created" :=
  by simpa [acceptTarget] using h

private def promotedMetadata :=
  "(COALESCE(d.document_metadata, '{}'::jsonb) ||
      jsonb_build_object('promoted_from_bank', d.bank_id, 'promoted_from_document_id', d.id,
        'promoted_from_source', COALESCE(d.source, d.id::text)))"

/-- Promotion, after the target source and digest locks. Bind fresh
    metadata and tags to the qualifying source, not the callback's copy.
    An occupied target, changed evidence or changed bank fails closed. -/
@[export prospecta_lean_dream_promotion_sql]
public def promotionSql (driver : String) : String :=
  let tags := if driver == "psycopg" then "d.tags" else "array_to_json(d.tags)::text"
  let sql := "SELECT " ++ promotedMetadata ++ ", " ++ tags ++ ", t.embedding_dim
   FROM documents d JOIN banks b ON b.bank_id=d.bank_id
   JOIN note_accounting a ON a.document_id=d.id AND a.bank_id=d.bank_id
   JOIN banks t ON t.bank_id=%(bank)s
   WHERE d.bank_id=%(origin)s AND d.id=%(id)s::uuid AND NOT d.versioned
     AND " ++ Provenance.activeNoteSql ++ "
     AND b.profile='staging' AND t.profile<>'staging'
     AND b.embedding_model_id IS NOT DISTINCT FROM t.embedding_model_id
     AND b.embedding_dim=t.embedding_dim
     AND COALESCE(d.source,d.id::text)=%(source)s AND d.original_text=%(content)s
     AND a.used=%(used)s AND a.harmful=%(harmful)s AND a.verification_status=%(status)s
     AND NOT EXISTS (SELECT 1 FROM documents x WHERE x.bank_id=t.bank_id AND NOT x.versioned
       AND (x.source=%(source)s OR x.content_hash=%(digest)s))
   FOR SHARE OF b,t,d FOR UPDATE OF a"
  if driver == "psycopg" then sql else
    let slots := ["bank", "source", "digest", "origin", "id", "content", "used", "harmful", "status"]
    slots.zipIdx.foldl (fun q (name, i) => q.replace ("%(" ++ name ++ ")s") ("$" ++ toString (i+1))) sql

/-- Both clients scan ordinary notes, never versioned document heads. The lateral
    join takes one representative chunk, not one row per chunk. Only the driver
    bindings and the native text wire format differ. -/
@[export prospecta_lean_dream_snapshot_sql]
public def snapshotSql (driver : String) : String :=
  let python := driver == "psycopg"
  let columns := if python then "d.id, d.source, d.original_text, d.document_metadata, d.tags, mi.embedding"
    else "d.id::text, d.source, d.original_text, " ++ promotedMetadata ++
      "::text, COALESCE(array_to_json(d.tags)::text, '[]'), mi.embedding::text"
  let dates := if python then "d.created_on, d.created_at"
    else "to_char(d.created_on, 'YYYY-MM-DD'), to_char(d.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD')"
  let lexemes := if python then "mi.exact_tsv::text" else "array_to_json(tsvector_to_array(mi.exact_tsv))::text"
  let bank := if python then "%(bank_id)s" else "$1"
  let count := if python then "%(limit)s" else "$2::int"
  "SELECT " ++ columns ++ ", " ++ lexemes ++ ", COALESCE(na.considered, 0),
    COALESCE(na.recalled, 0), COALESCE(na.used, 0), COALESCE(na.harmful, 0),
    COALESCE(na.verification_status, 'unverified'), " ++ dates ++ "
  FROM documents d
  LEFT JOIN LATERAL (
    SELECT embedding, exact_tsv FROM memory_items m
    WHERE m.bank_id = d.bank_id AND m.document_id = d.id AND m.kind = 'chunk'
    ORDER BY m.ordinal ASC NULLS LAST, m.id ASC LIMIT 1
  ) mi ON true
  LEFT JOIN note_accounting na ON na.bank_id = d.bank_id AND na.document_id = d.id
  WHERE NOT d.versioned AND NOT EXISTS (SELECT FROM source_refs sr WHERE sr.document_id=d.id) AND d.bank_id = " ++ bank ++ "
    AND " ++ Provenance.activeNoteSql ++ "
  ORDER BY d.created_at ASC, d.id ASC LIMIT " ++ count

/-- Keyset continuation snapshot query for native previews after an active, same-bank anchor. -/
public def snapshotAfterSql : String :=
  let columns := "d.id::text, d.source, d.original_text, " ++ promotedMetadata ++
    "::text, COALESCE(array_to_json(d.tags)::text, '[]'), mi.embedding::text"
  let dates := "to_char(d.created_on, 'YYYY-MM-DD'), to_char(d.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD')"
  let lexemes := "array_to_json(tsvector_to_array(mi.exact_tsv))::text"
  "SELECT " ++ columns ++ ", " ++ lexemes ++ ", COALESCE(na.considered, 0),
    COALESCE(na.recalled, 0), COALESCE(na.used, 0), COALESCE(na.harmful, 0),
    COALESCE(na.verification_status, 'unverified'), " ++ dates ++ "
  FROM documents d
  LEFT JOIN LATERAL (
    SELECT embedding, exact_tsv FROM memory_items m
    WHERE m.bank_id = d.bank_id AND m.document_id = d.id AND m.kind = 'chunk'
    ORDER BY m.ordinal ASC NULLS LAST, m.id ASC LIMIT 1
  ) mi ON true
  LEFT JOIN note_accounting na ON na.bank_id = d.bank_id AND na.document_id = d.id
  JOIN documents anchor ON NOT anchor.versioned
    AND NOT EXISTS (SELECT FROM source_refs sr WHERE sr.document_id=anchor.id)
    AND anchor.bank_id = $1 AND anchor.id = $3::uuid
    AND " ++ (Provenance.activeNoteSql.replace "d." "anchor.") ++ "
  WHERE NOT d.versioned AND NOT EXISTS (SELECT FROM source_refs sr WHERE sr.document_id=d.id) AND d.bank_id = $1
    AND " ++ Provenance.activeNoteSql ++ "
    AND (d.created_at, d.id) > (anchor.created_at, anchor.id)
  ORDER BY d.created_at ASC, d.id ASC LIMIT $2::int"

/-! ## JSON decoding helpers -/

private def decodeBankProfile (s : String) : Except String BankProfile :=
  match BankProfile.ofString? s with
  | some p => .ok p
  | none => .error s!"invalid BankProfile: {s}"

private def decodeVerificationStatus : String → Except String VerificationStatus
  | "unverified" => .ok .unverified
  | "verified" => .ok .verified
  | "harmful" => .ok .harmful
  | "superseded" => .ok .superseded
  | other => .error s!"invalid verification_status: {other}"

private def decodeProposalKind (s : String) : Except String ProposalKind :=
  match ProposalKind.ofString? s with
  | some k => .ok k
  | none => .error s!"invalid ProposalKind: {s}"

private def decodeRetireReason : String → Except String RetireReason
  | "harmful_feedback" => .ok .harmfulFeedback
  | "recalled_without_use" => .ok .recalledWithoutUse
  | "retention_expired" => .ok .retentionExpired
  | other => .error s!"invalid RetireReason: {other}"

private def decodePromoteReason : String → Except String PromoteReason
  | "verified_in_staging" => .ok .verifiedInStaging
  | "used_in_staging" => .ok .usedInStaging
  | other => .error s!"invalid PromoteReason: {other}"

private def decodeDreamBlockReason : String → Except String DreamBlockReason
  | "lived_experience_protected" => .ok .livedExperienceProtected
  | "auto_retire_disabled" => .ok .autoRetireDisabled
  | "missing_target_bank" => .ok .missingTargetBank
  | other => .error s!"invalid DreamBlockReason: {other}"

private def decodeProfileConfig (j : Json) : Except String ProfileConfig := do
  let recallAllowed ← decodeOptBool j "recall_allowed"
  let autoRetire ← decodeOptBool j "auto_retire"
  let promoteTo ← decodeOptStr j "promote_to"
  let retentionDays ← decodeOptInt j "retention_days"
  let window ← decodeOptInt j "window"
  .ok {
    recallAllowed := recallAllowed
    autoRetire := autoRetire
    promoteTo := promoteTo
    retentionDays := retentionDays
    window := window
  }

private def decodeNoteView (j : Json) : Except String NoteView := do
  let documentId ← (← getRequiredField j "document_id").getStr?
  let source := (← decodeOptStr j "source").getD ""
  let considered := (← decodeOptNat j "considered").getD 0
  let recalled := (← decodeOptNat j "recalled").getD 0
  let used := (← decodeOptNat j "used").getD 0
  let harmful := (← decodeOptNat j "harmful").getD 0
  let vsStr := (← decodeOptStr j "verification_status").getD "unverified"
  let vs ← decodeVerificationStatus vsStr
  let createdOnDays? ← decodeOptInt j "created_on_days"
  .ok {
    documentId := documentId
    source := source
    considered := considered
    recalled := recalled
    used := used
    harmful := harmful
    verificationStatus := vs
    createdOnDays? := createdOnDays?
  }

private def decodeClusterNoteView (j : Json) : Except String ClusterNoteView := do
  let note ← decodeNoteView j
  let embedding? ← match getOptField? j "raw_embedding" with
    | some raw => do
      let values ← (← raw.getArr?).mapM Json.getNum?
      -- Python's shortest finite binary64 decimal representation.
      if values.any (·.exponent > 340) then throw "invalid binary64 exponent"
      pure (some (Snapshot.scale values))
    | none => match getOptField? j "embedding" with
      | none => .ok none
      | some v => (decodeIntList v).map some
  let exactTokens ← match getOptField? j "exact_tokens" with
    | none => .ok []
    | some v => decodeStrList v
  .ok {
    note := note
    embedding? := embedding?
    exactTokens := exactTokens
  }

private def decodeDreamProposal (j : Json) : Except String DreamProposal := do
  let kind ← decodeProposalKind (← (← getRequiredField j "kind").getStr?)
  let bankId ← (← getRequiredField j "bank_id").getStr?
  let targetBankId? ← decodeOptStr j "target_bank_id"
  let dryRun := (← decodeOptBool j "dry_run").getD true
  let applied := (← decodeOptBool j "applied").getD false
  let autoApplyAllowed := (← decodeOptBool j "auto_apply_allowed").getD false
  let blockedReason? ← match ← decodeOptStr j "blocked_reason" with
    | none => .ok none
    | some s => (decodeDreamBlockReason s).map some
  let retireReason? ← match ← decodeOptStr j "retire_reason" with
    | none => .ok none
    | some s => (decodeRetireReason s).map some
  let promoteReason? ← match ← decodeOptStr j "promote_reason" with
    | none => .ok none
    | some s => (decodePromoteReason s).map some
  .ok {
    kind := kind
    bankId := bankId
    targetBankId? := targetBankId?
    dryRun := dryRun
    applied := applied
    autoApplyAllowed := autoApplyAllowed
    blockedReason? := blockedReason?
    retireReason? := retireReason?
    promoteReason? := promoteReason?
  }

/-! ## JSON encoding helpers -/

private def retireReasonToString : RetireReason → String
  | .harmfulFeedback => "harmful_feedback"
  | .recalledWithoutUse => "recalled_without_use"
  | .retentionExpired => "retention_expired"

private def promoteReasonToString : PromoteReason → String
  | .verifiedInStaging => "verified_in_staging"
  | .usedInStaging => "used_in_staging"

private def dreamProposalJson (p : DreamProposal) : Json :=
  Json.mkObj [
    ("kind", Json.str p.kind.toString),
    ("bank_id", Json.str p.bankId),
    ("target_bank_id", optStrJson p.targetBankId?),
    ("dry_run", Json.bool p.dryRun),
    ("applied", Json.bool p.applied),
    ("auto_apply_allowed", Json.bool p.autoApplyAllowed),
    ("blocked_reason", optStrJson (p.blockedReason?.map DreamBlockReason.toString)),
    ("retire_reason", optStrJson (p.retireReason?.map retireReasonToString)),
    ("promote_reason", optStrJson (p.promoteReason?.map promoteReasonToString))
  ]

private def dreamClusterJson (cosine jaccard : ExactRat) (c : DreamClusterSpec) : Json :=
  let (cos, jac) := Run.peakScores cosine jaccard c.notes
  Json.mkObj [
    ("max_cosine", .num ⟨cos, 6⟩), ("max_exact_jaccard", .num ⟨jac, 6⟩),
    ("note_ids", Json.arr (c.notes.map (fun n => Json.str n.documentId)).toArray),
    ("canonical_id", Json.str c.canonical.documentId),
    ("duplicate_ids", Json.arr (c.duplicates.map (fun n => Json.str n.documentId)).toArray),
    ("match_signals", Json.arr (c.matchSignals.map (fun s => Json.str s.toString)).toArray)
  ]

private def errJson (msg : String) : String :=
  (Json.mkObj [("status", Json.str "error"), ("error", Json.str msg)]).compress

/-! ## Pure JSON entry points and C23 ABI exports -/

/-- Pure JSON entry point for `planNoteProposals` + windowing.
    Request: `{"bank_id": str, "profile": str, "stored": obj?, "target_bank_id": str?, "dry_run": bool?, "promote_used_min": nat?, "as_of": int?, "notes": [...]}`.
    Response: `{"status": "ok", "effective_window": int|null, "windowed_doc_ids": [...], "proposals": [...]}` or `{"status": "error", "error": str}`. -/
public def planNoteProposalsJson (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let bankId ← (← getRequiredField req "bank_id").getStr?
      let profile ← decodeBankProfile (← (← getRequiredField req "profile").getStr?)
      let stored ← match getOptField? req "stored" with
        | none => .ok ({} : ProfileConfig)
        | some j => decodeProfileConfig j
      let targetBankId? ← decodeOptStr req "target_bank_id"
      let dryRun := (← decodeOptBool req "dry_run").getD true
      let promoteUsedMin := (← decodeOptNat req "promote_used_min").getD defaultPromoteUsedMin
      let asOf := (← decodeOptInt req "as_of").getD 0
      let notesArr ← (← getRequiredField req "notes").getArr?
      let mut notes : List NoteView := []
      for nj in notesArr do
        notes := notes ++ [← decodeNoteView nj]
      let eff := effectiveProfileConfig profile stored
      let win? := effectiveWindow eff
      let windowed := filterByWindow win? asOf notes
      let proposals := planNoteProposals bankId profile stored targetBankId? dryRun promoteUsedMin asOf notes
      .ok (Json.mkObj [
        ("status", Json.str "ok"),
        ("effective_window", optIntJson win?),
        ("windowed_doc_ids", Json.arr (windowed.map (fun n => Json.str n.documentId)).toArray),
        ("proposals", Json.arr (proposals.map dreamProposalJson).toArray)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Pure JSON entry point for `applyProposals` + `appliedCount`.
    Request: `{"dry_run": bool, "profile": str, "stored": obj?, "proposals": [...]}`.
    Response: `{"status": "ok", "applied_count": nat, "proposals": [...]}` or `{"status": "error", "error": str}`. -/
public def applyProposalsJson (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let dryRun ← (← getRequiredField req "dry_run").getBool?
      let profile ← decodeBankProfile (← (← getRequiredField req "profile").getStr?)
      let stored ← match getOptField? req "stored" with
        | none => .ok ({} : ProfileConfig)
        | some j => decodeProfileConfig j
      let propsArr ← (← getRequiredField req "proposals").getArr?
      let mut props : List DreamProposal := []
      for pj in propsArr do
        props := props ++ [← decodeDreamProposal pj]
      let out := applyProposals dryRun profile stored props
      .ok (Json.mkObj [
        ("status", Json.str "ok"),
        ("applied_count", Json.num ⟨Int.ofNat (appliedCount out), 0⟩),
        ("proposals", Json.arr (out.map dreamProposalJson).toArray)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

/-- Pure JSON entry point for `DreamCluster.clusterNearDuplicates`.
    Request: `{"cosine_threshold": rat|num?, "jaccard_threshold": rat|num?, "include_superseded": bool?, "include_harmful": bool?, "notes": [...]}`.
    Response: `{"status": "ok", "clusters": [...]}` or `{"status": "error", "error": str}`. -/
public def clusterNearDuplicatesJson (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let cosineThreshold := (← decodeOptExactRat req "cosine_threshold").getD defaultCosineThreshold
      let jaccardThreshold := (← decodeOptExactRat req "jaccard_threshold").getD defaultJaccardThreshold
      let includeSuperseded := (← decodeOptBool req "include_superseded").getD false
      let includeHarmful := (← decodeOptBool req "include_harmful").getD true
      let notesArr ← (← getRequiredField req "notes").getArr?
      let mut notes : List ClusterNoteView := []
      for nj in notesArr do
        notes := notes ++ [← decodeClusterNoteView nj]
      let clusters := clusterNearDuplicates notes cosineThreshold jaccardThreshold includeSuperseded includeHarmful
      .ok (Json.mkObj [
        ("status", Json.str "ok"),
        ("clusters", Json.arr (clusters.map (dreamClusterJson cosineThreshold jaccardThreshold)).toArray)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

@[export prospecta_lean_dream_plan_note_proposals_json]
public def leanDreamPlanNoteProposalsJson (reqJson : String) : String :=
  planNoteProposalsJson reqJson

@[export prospecta_lean_dream_apply_proposals_json]
public def leanDreamApplyProposalsJson (reqJson : String) : String :=
  applyProposalsJson reqJson

@[export prospecta_lean_dream_cluster_near_duplicates_json]
public def leanDreamClusterNearDuplicatesJson (reqJson : String) : String :=
  clusterNearDuplicatesJson reqJson

@[export prospecta_lean_dream_review_harmful_min]
public def leanDreamReviewHarmfulMin (_ : Unit) : UInt32 :=
  UInt32.ofNat reviewHarmfulMin

@[export prospecta_lean_dream_review_recalled_without_use_min]
public def leanDreamReviewRecalledWithoutUseMin (_ : Unit) : UInt32 :=
  UInt32.ofNat reviewRecalledWithoutUseMin

@[export prospecta_lean_dream_default_promote_used_min]
public def leanDreamDefaultPromoteUsedMin (_ : Unit) : UInt32 :=
  UInt32.ofNat defaultPromoteUsedMin

open ProspectaSpec.Dream.Run

private def countJson (n : Nat) : Json := .num ⟨n, 0⟩
private def strings (xs : List String) : Json := .arr (xs.map Json.str).toArray

private def accounting (n : NoteView) : Json :=
  let status := match n.verificationStatus with
    | .unverified => "unverified" | .verified => "verified"
    | .harmful => "harmful" | .superseded => "superseded"
  Json.mkObj [("considered", countJson n.considered), ("recalled", countJson n.recalled),
    ("used", countJson n.used), ("harmful", countJson n.harmful), ("verification_status", .str status)]

private def actionReason (p : DreamProposal) : String × String :=
  match p.kind with
  | .merge => ("merge_cluster", "near_duplicate_cluster")
  | .retire => ("retire_note", (p.retireReason?.map retireReasonToString).getD "")
  | .promoteFromStaging => ("promote_note", (p.promoteReason?.map promoteReasonToString).getD "")

private def evidence (r : Request) (i : Item) (dates : Std.HashMap String String) : Json :=
  match i.cluster with
  | some c =>
    let (cos, jac) := peakScores r.cosine r.jaccard c.notes
    Json.mkObj [("cluster_size", countJson c.notes.length), ("max_cosine", .num ⟨cos, 6⟩),
      ("max_exact_jaccard", .num ⟨jac, 6⟩), ("match_signals", strings (c.matchSignals.map (·.toString))),
      ("canonical_accounting", accounting i.note)]
  | none =>
    if i.decision.retireReason? == some .retentionExpired then
      (accounting i.note).mergeObj (Json.mkObj [
        ("retention_days", optIntJson (effectiveRetentionDays (effectiveProfileConfig r.profile r.stored))),
        ("age_days", optIntJson (noteAgeDays i.note r.asOf)), ("note_date", optStrJson dates[i.note.documentId]?)])
    else accounting i.note

private def provenance (i : Item) (profile : String) : Json :=
  let common := [("source_document_ids", strings (i.sources.map (·.documentId))),
    ("sources", strings (i.sources.map (·.source))), ("preserved", Json.bool true)]
  let origin := [("origin_bank_id", Json.str i.decision.bankId), ("origin_profile", Json.str profile)]
  Json.mkObj (common ++ match i.decision.kind with
    | .merge => [("canonical_document_id", .str i.note.documentId), ("canonical_source", .str i.note.source),
        ("merged_document_ids", strings (i.duplicates.map (·.documentId))),
        ("merged_sources", strings (i.duplicates.map (·.source)))]
    | .retire => origin
    | .promoteFromStaging => origin ++ [("origin_document_id", .str i.note.documentId),
        ("origin_source", .str i.note.source), ("target_bank_id", optStrJson i.decision.targetBankId?)])

private def identifier (i : Item) : String :=
  Digest.proposalId i.decision.kind.toString i.decision.bankId (i.sources.map (·.documentId)).toArray

private def render (r : Request) (profile : String) (dates : Std.HashMap String String) (i : Item) : Json :=
  let p := i.decision
  let (action, reason) := actionReason p
  Json.mkObj [("proposal_id", .str (identifier i)), ("kind", .str p.kind.toString),
    ("bank_id", .str p.bankId), ("target_bank_id", optStrJson p.targetBankId?),
    ("action", .str action), ("reason", .str reason), ("dry_run", .bool p.dryRun),
    ("applied", .bool p.applied), ("auto_apply_allowed", .bool p.autoApplyAllowed),
    ("blocked_reason", optStrJson (p.blockedReason?.map DreamBlockReason.toString)),
    ("evidence", evidence r i dates), ("provenance", provenance i profile)]

public def annotationSql (python : Bool) : String :=
  let slot := fun (n : Nat) => if python then "%s" else "$" ++ toString n
  "UPDATE documents SET document_metadata = COALESCE(document_metadata, '{}'::jsonb) || " ++
    slot 1 ++ "::jsonb, updated_at = now() WHERE bank_id = " ++ slot 2 ++ " AND id = " ++
    slot 3 ++ "::uuid AND NOT versioned"

public def mergeMetadata (ds : List NoteView) : Json :=
  Json.mkObj [("merged_from_ids", strings (ds.map (·.documentId))),
    ("merged_from_sources", strings (ds.map (·.source)))]

public def feedbackContext (python : Bool) (profile : String) (r : Request) (i : Item) : Json :=
  let id := identifier i
  let context := Json.mkObj [("dream_action", .str i.decision.kind.toString), ("proposal_id", .str id)]
  let context := if python then context.setObjVal! "provenance" (provenance i profile) else context
  match i.decision.kind with
    | .merge => context.mergeObj (Json.mkObj [("canonical_document_id", .str i.note.documentId),
        ("canonical_source", .str i.note.source)])
    | .retire => context.setObjVal! "reason" (.str (actionReason i.decision).2)
    | .promoteFromStaging => context.setObjVal! "target_bank_id" (optStrJson r.target)

private def steps (python : Bool) (profile : String) (r : Request) (i : Item) : List Json :=
  let payload := feedbackContext python profile r i
  (effects r.dry i).map fun e => match e with
    | .annotate n ds =>
      let patch := mergeMetadata ds
      Json.mkObj [("op", .str "annotate"), ("document_id", .str n.documentId), ("metadata", .str patch.compress),
        ("sql", .str (annotationSql python))]
    | .promote n target => Json.mkObj [("op", .str "promote"), ("document_id", .str n.documentId),
        ("target", .str target)]
    | .supersede n =>
      let command := Json.mkObj [("document_id", .str n.documentId), ("signal", .str "superseded"),
                                 ("context", payload)]
      Json.mkObj [("op", .str "feedback"), ("document_id", .str n.documentId),
        ("signal", .str "superseded"), ("context", .str payload.compress)] |>.mergeObj
        (if python then Json.mkObj [] else Json.mkObj [("command", .str command.compress)])

private def proposalCounts (ps : List DreamProposal) : Json :=
  let applied := ps.filter (·.applied)
  let count := fun (xs : List DreamProposal) k => countJson (xs.countP (fun p => p.kind == k))
  Json.mkObj [("total_proposals", countJson ps.length),
    ("merge", count ps .merge), ("retire", count ps .retire), ("promote_from_staging", count ps .promoteFromStaging),
    ("applied_total", countJson applied.length), ("applied_merge", count applied .merge),
    ("applied_retire", count applied .retire), ("applied_promote_from_staging", count applied .promoteFromStaging),
    ("blocked", countJson (ps.countP fun p => p.blockedReason?.isSome))]

/-- DreamReport is mutable in Python. Recompute from its current decisions. -/
@[export prospecta_lean_dream_counts]
public def countsJson (raw : String) : String :=
  let result : Except String Json := do
    let ps ← (← (← Json.parse raw).getArr?).toList.mapM decodeDreamProposal
    return proposalCounts ps
  match result with
  | .ok j => j.compress
  | .error e => errJson e

/-- `prospecta/dream.py:plan_dream`: "Return proposals, never applied, even
    when previewing an apply request." The wire plan must expose no effects
    even if a caller passes an already authorized decision to the renderer. -/
private def wireEffects (preview python : Bool) (profile : String) (r : Request) (items : List Item) : Array Json :=
  if preview then #[] else (items.flatMap (steps python profile r)).toArray

private theorem preview_no_effects (profile : String) (r : Request) (items : List Item) :
    wireEffects true true profile r items = #[] := rfl

public def decodeRun (req : Json) : Except String Request := do
  let profile ← (← getRequiredField req "profile").getStr?
  let r : Request := {
    bank := ← (← getRequiredField req "bank_id").getStr?
    profile := ← decodeBankProfile profile
    stored := ← decodeProfileConfig (← getRequiredField req "stored")
    target := ← decodeOptStr req "target_bank_id"
    dry := ← (← getRequiredField req "dry_run").getBool?
    promoteMin := (← decodeOptNat req "promote_used_min").getD defaultPromoteUsedMin
    asOf := ← (← getRequiredField req "as_of").getInt?
    superseded := ← (← getRequiredField req "include_superseded").getBool?
    harmful := ← (← getRequiredField req "include_harmful").getBool?
    cosine := ← decodeExactRat (← getRequiredField req "cosine_threshold")
    jaccard := ← decodeExactRat (← getRequiredField req "jaccard_threshold") }
  return r

public def report (r : Request) (notes : List ClusterNoteView) (dates : Std.HashMap String String)
    (items : List Item) : Json :=
  let profile := r.profile.toString
  let ps := items.map (·.decision)
  let counts := proposalCounts ps
  let sup := notes.countP (·.isSuperseded)
  let harm := notes.countP (fun n => !n.isSuperseded && n.isHarmful)
  let base := [("notes_scanned", countJson notes.length), ("clusters_found", counts.getObjValD "merge")]
  let summary := Json.mkObj (base ++ [
    ("notes_active", countJson (notes.length - sup)), ("notes_superseded", countJson sup),
    ("notes_harmful", countJson harm), ("superseded_excluded", countJson (if r.superseded then 0 else sup)),
    ("harmful_excluded", countJson (if r.harmful then 0 else harm))])
  let summary := summary.mergeObj counts
  Json.mkObj (base ++ [("status", .str "ok"), ("bank_id", .str r.bank), ("profile", .str profile),
    ("target_bank_id", optStrJson r.target), ("dry_run", .bool r.dry), ("include_superseded", .bool r.superseded),
    ("include_harmful", .bool r.harmful), ("summary", summary),
    ("proposals", .arr (items.map (render r profile dates)).toArray)])

private def runPlan (req : Json) (notes : List ClusterNoteView) (dates : Std.HashMap String String)
    (python := false) (preview := false) : Except String Json := do
  let r ← decodeRun req
  let profile := r.profile.toString
  let items := if preview then propose r notes else plan r notes
  let report := report r notes dates items
  return Json.mkObj [("status", .str "ok"), ("report", .str report.compress),
    ("steps", .arr (wireEffects preview python profile r items))]

@[export prospecta_lean_dream_target_allowed]
public def targetAllowed (profile : String) : Bool :=
  (BankProfile.ofString? profile).any (· != .staging)

@[export prospecta_lean_dream_request]
public def request (body : NativeJson.View) (fallback today : String) : NativeJson.View :=
  let reject := fun msg => NativeJson.View.node (.str msg) msg #[]
  match Input.normalize body.value fallback today with
  | .error msg => reject msg
  | .ok v => (NativeJson.project 129 v).getD (reject "invalid dream request")

/-- Bind the request to the source bank before acquiring the target. Invalid
    stored policy is an error; never discard a malformed auto_retire override. -/
public def bindConfig (req : Json) (profile config : String) : Except String Json := do
  let p ← decodeBankProfile profile
  let .ok cfg := FFI.ProfilePolicy.decodeStoredProfileConfig config | throw "invalid bank profile config"
  let target := (← decodeOptStr req "target_bank_id").or (effectiveProfileConfig p cfg).promoteTo
  if let some t := target then
    unless SourceContract.isValidBankId t do throw "invalid target_bank_id"
    if t == (← (req.getObjValD "bank_id").getStr?) then throw "target_bank_id must differ from bank_id"
  return req.mergeObj (Json.mkObj [("profile", .str profile), ("stored", FFI.ProfilePolicy.profileConfigJson cfg),
    ("target_bank_id", optStrJson target)])

@[export prospecta_lean_dream_bind]
public def bindProfile (raw profile config : String) : String :=
  let result : Except String Json := do
    let req ← Json.parse raw
    bindConfig req profile config
  match result with
  | .error e => errJson e
  | .ok obj => obj.compress

private abbrev Row := Array (Option String)
private def cell (r : Row) (i : Nat) : Except String String :=
  match r[i]?.join with
  | some v => .ok v
  | none => .error "missing dream column"

private def counter (r : Row) (i : Nat) : Except String Nat := do
  let some n := (← cell r i).toNat? | throw "invalid dream counter"
  return n

public def readRow (r : Array (Option String)) : Except String (ClusterNoteView × Option String) := do
  let id ← cell r 0
  let date := r[12]?.join.or r[13]?.join
  let day ← match date with
    | none => pure none
    | some s => do
      let some d := Input.day s | throw "invalid dream date"
      pure (some (Int.ofNat d))
  let note : NoteView := {
    documentId := id, source := (r[1]?.join).getD id
    considered := ← counter r 7, recalled := ← counter r 8
    used := ← counter r 9, harmful := ← counter r 10
    verificationStatus := ← decodeVerificationStatus (← cell r 11)
    createdOnDays? := day }
  let embedding ← Snapshot.embedding r[5]?.join
  let terms ← Snapshot.tokens r[6]?.join (← cell r 2)
  return (⟨note, embedding, terms⟩, date)

@[export prospecta_lean_dream_rows]
public def runRows (raw : String) (rows : Array (Array (Option String))) : String :=
  let result : Except String Json := do
    let req ← Json.parse raw
    let mut dates : Std.HashMap String String := {}
    let mut notes := #[]
    for row in rows do
      let (n, date) ← readRow row
      if let some d := date then dates := dates.insert n.documentId d
      notes := notes.push n
    runPlan req notes.toList dates
  match result with
  | .ok obj => obj.compress
  | .error _ => errJson "invalid dream snapshot"

private def runNotes (python : Bool) (req : Json) : Except String Json := do
  let rows ← (← getRequiredField req "notes").getArr?
  let notes ← rows.toList.mapM decodeClusterNoteView
  let mut dates : Std.HashMap String String := {}
  for j in rows do
    if let some d ← decodeOptStr j "date" then dates := dates.insert (← (j.getObjValD "document_id").getStr?) d
  let preview := python && (← decodeOptBool req "preview").getD false
  runPlan req notes dates python preview

@[export prospecta_lean_dream_python]
public def pythonJson (raw : String) : String :=
  match Json.parse raw >>= runNotes true with
  | .ok j => j.compress
  | .error e => errJson e

@[export prospecta_lean_dream_run]
public def runJson (raw : String) : String :=
  match Json.parse raw >>= runNotes false with
  | .ok j => j.compress
  | .error e => errJson e

public def withReceipt (j : Json) (id : String) := j.setObjVal! "promoted_document_id" (.str id)

/-- Canonical lowercase hyphenated UUID parser for keyset cursor `after_document_id`. -/
@[expose] public def uuid (raw : String) : Option String := do
  let cs := (FiltersIgnore.asciiLower (FiltersIgnore.stripWS raw)).toList
  let digits := cs.filter (· != '-')
  guard (digits.length == 32 && digits.all fun c => c.isDigit || ('a' ≤ c && c ≤ 'f'))
  let seg := fun (i j : Nat) => (digits.drop i).take (j - i)
  let canonical := seg 0 8 ++ ['-'] ++ seg 8 12 ++ ['-'] ++ seg 12 16 ++ ['-'] ++ seg 16 20 ++ ['-'] ++ seg 20 32
  guard (cs == digits || cs == canonical)
  return String.ofList canonical

public theorem uuid_sample :
    uuid "00000000-0000-0000-0000-000000000001" =
      some "00000000-0000-0000-0000-000000000001" := by decide

/-- Anchor lookup for validating an active, same-bank keyset cursor before scanning. -/
public def anchorSql : String :=
  "SELECT d.id::text FROM documents d WHERE NOT d.versioned
    AND NOT EXISTS (SELECT FROM source_refs sr WHERE sr.document_id=d.id)
    AND d.bank_id = $1 AND d.id = $2::uuid
    AND " ++ Provenance.activeNoteSql

@[export prospecta_lean_dream_context]
public def contextJson (raw id : String) : String :=
  match Json.parse raw with
  | .ok (.obj o) =>
    let obj := Json.obj o
    match obj.getObjValD "context" with
    | .obj ctx => (obj.setObjVal! "context" (withReceipt (.obj ctx) id)).compress
    | _ =>
      let ctx := withReceipt obj id
      match ctx.getObjValD "provenance" with
      | .obj fields => (ctx.setObjVal! "provenance" (withReceipt (.obj fields) id)).compress
      | _ => ctx.compress
  | _ => ""

/-- Finalize before COMMIT. Every applied promotion needs exactly one receipt,
    in plan order. Never return a partial success after a missing receipt. -/
public def finish (report : Json) (ids : List String) : Except String Json := do
  let mut rest := ids
  let mut out := #[]
  for p in ← (report.getObjValD "proposals").getArr? do
    if (← (p.getObjValD "applied").getBool?) && (← (p.getObjValD "kind").getStr?) == "promote_from_staging" then
      let id :: tail := rest | throw "missing receipt"
      rest := tail
      out := out.push (p.setObjVal! "provenance" (withReceipt (p.getObjValD "provenance") id))
    else out := out.push p
  unless rest.isEmpty do throw "unused receipt"
  return report.setObjVal! "proposals" (.arr out)

@[export prospecta_lean_dream_finish]
public def finishJson (raw receipts : String) : String :=
  let result : Except String Json := do
    finish (← Json.parse raw) (← decodeStrList (← Json.parse receipts))
  match result with
  | .ok j => j.compress
  | .error _ => ""

end ProspectaSpec.FFI.Dream
