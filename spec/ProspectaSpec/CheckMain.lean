module

public import Lean.Data.Json
public import ProspectaSpec

open Lean (Json)
open ProspectaSpec
open ProspectaSpec.Scorecut
open ProspectaSpec.ProfilePolicy
open ProspectaSpec.Dream
open ProspectaSpec.DreamCluster
open ProspectaSpec.DocsStore
open ProspectaSpec.Fusion
open ProspectaSpec.Cited
open ProspectaSpec.Eval
open ProspectaSpec.Stages
open ProspectaSpec.Expand
open ProspectaSpec.ChunkerRegistry
open ProspectaSpec.FiltersIgnore
open ProspectaSpec.SourceContract

namespace ProspectaSpec.CheckMain

/-! ## JSON decoding helpers -/

private def getRequiredField (j : Json) (k : String) : Except String Json :=
  j.getObjVal? k

private def getOptField? (j : Json) (k : String) : Option Json :=
  match j.getObjVal? k with
  | .ok v => if v.isNull then none else some v
  | .error _ => none

private def decodeOptStr (j : Json) (k : String) : Except String (Option String) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getStr?.map some

private def decodeOptBool (j : Json) (k : String) : Except String (Option Bool) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getBool?.map some

private def decodeOptInt (j : Json) (k : String) : Except String (Option Int) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getInt?.map some

private def decodeOptNat (j : Json) (k : String) : Except String (Option Nat) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getNat?.map some

private def decodeExactRat (j : Json) : Except String ExactRat := do
  let num ← (← getRequiredField j "num").getInt?
  let den ← (← getRequiredField j "den").getNat?
  if h : den > 0 then
    .ok { num := num, den := den, den_pos := h }
  else
    .error s!"ExactRat denominator must be > 0, got {den}"

private def decodeOptExactRat (j : Json) (k : String) : Except String (Option ExactRat) :=
  match getOptField? j k with
  | none => .ok none
  | some v => (decodeExactRat v).map some

private def decodeRecallDepth (s : String) : Except String RecallDepth :=
  match RecallDepth.ofString? s with
  | some d => .ok d
  | none => .error s!"invalid RecallDepth: {s}"

private def decodeOptRecallDepth (j : Json) (k : String) : Except String (Option RecallDepth) :=
  match getOptField? j k with
  | none => .ok none
  | some v => do
    let s ← v.getStr?
    (decodeRecallDepth s).map some

private def decodeBankProfile (s : String) : Except String BankProfile :=
  match BankProfile.ofString? s with
  | some p => .ok p
  | none => .error s!"invalid BankProfile: {s}"

private def decodeOptBankProfile (j : Json) (k : String) : Except String (Option BankProfile) :=
  match getOptField? j k with
  | none => .ok none
  | some v => do
    let s ← v.getStr?
    (decodeBankProfile s).map some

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

private def jsonToRawValue : Json → RawValue
  | .bool b => .boolVal b
  | .num n =>
    if n.exponent == 0 then .intVal n.mantissa else .otherVal
  | .str s => .strVal s
  | _ => .otherVal

private def decodeRawEntries (j : Json) : Except String (List (String × RawValue)) := do
  let obj ← j.getObj?
  .ok (obj.toList.map fun (k, v) => (k, jsonToRawValue v))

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

private def decodeIntList (j : Json) : Except String (List Int) := do
  let arr ← j.getArr?
  let mut out : List Int := []
  for v in arr do
    out := out ++ [← v.getInt?]
  .ok out

private def decodeStrList (j : Json) : Except String (List String) := do
  let arr ← j.getArr?
  let mut out : List String := []
  for v in arr do
    out := out ++ [← v.getStr?]
  .ok out

private def decodeClusterNoteView (j : Json) : Except String ClusterNoteView := do
  let note ← decodeNoteView j
  let embedding? ← match getOptField? j "embedding" with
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

private def decodeDocPayload (j : Json) : Except String DocPayload := do
  let contentHash ← (← getRequiredField j "content_hash").getStr?
  let metadataKey := (← decodeOptStr j "metadata_key").getD ""
  let tagsKey ← match getOptField? j "tags_key" with
    | none => .ok []
    | some v => decodeStrList v
  .ok {
    contentHash := contentHash
    metadataKey := metadataKey
    tagsKey := tagsKey
  }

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
      .error s!"invalid 3-arg DeltaOp kind: {kind}"
  | [kindJ, linesJ] =>
    let kind ← kindJ.getStr?
    let lines ← decodeStrList linesJ
    if kind == "rep" then .ok (.rep lines)
    else if kind == "ins" then .ok (.ins lines)
    else .error s!"invalid 2-arg DeltaOp kind: {kind}"
  | _ => .error "invalid DeltaOp array shape"

private def decodeReverseDelta (j : Json) : Except String ReverseDelta := do
  let noop := (← decodeOptBool j "noop").getD false
  let opsArr ← (← getRequiredField j "ops").getArr?
  let mut ops : List DeltaOp := []
  for opJ in opsArr do
    ops := ops ++ [← decodeDeltaOp opJ]
  .ok { noop := noop, ops := ops }

private def decodeRevRecord (j : Json) : Except String (RevRecord ReverseDelta) := do
  let rev ← (← getRequiredField j "rev").getNat?
  let content ← (← getRequiredField j "content").getStr?
  let contentHash ← (← getRequiredField j "content_hash").getStr?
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
  let headRev := (← decodeOptNat j "head_rev").getD 0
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

private def decodeCandidate (j : Json) : Except String ProspectaSpec.Fusion.Candidate := do
  let documentId ← (← getRequiredField j "document_id").getStr?
  let itemId? ← decodeOptStr j "item_id"
  let source ← (← getRequiredField j "source").getStr?
  let channel ← (← getRequiredField j "channel").getStr?
  let rank ← (← getRequiredField j "rank").getNat?
  let score := (← decodeOptExactRat j "score").getD ExactRat.zero
  let evidence? ← decodeOptStr j "evidence"
  .ok {
    documentId := documentId
    itemId := itemId?
    source := source
    channel := channel
    rank := rank
    score := score
    evidence := evidence?
  }

private def decodeChannelLists (j : Json) : Except String (List (String × List ProspectaSpec.Fusion.Candidate)) := do
  let obj ← j.getObj?
  let mut out : List (String × List ProspectaSpec.Fusion.Candidate) := []
  for (channel, arrJ) in obj.toList do
    let arr ← arrJ.getArr?
    let mut cands : List ProspectaSpec.Fusion.Candidate := []
    for cj in arr do
      cands := cands ++ [← decodeCandidate cj]
    out := out ++ [(channel, cands)]
  .ok out

private def decodeWeights (j : Json) : Except String (List (String × ExactRat)) := do
  let obj ← j.getObj?
  let mut out : List (String × ExactRat) := []
  for (channel, wJ) in obj.toList do
    out := out ++ [(channel, ← decodeExactRat wJ)]
  .ok out

private def decodeRecalledItem (j : Json) : Except String ProspectaSpec.Cited.RecalledItem := do
  let source ← (← getRequiredField j "source").getStr?
  let createdOn? ← decodeOptStr j "created_on"
  let originalChunk ← (← getRequiredField j "original_chunk").getStr?
  let exactSnippet? ← decodeOptStr j "exact_snippet"
  .ok {
    source := source
    createdOn := createdOn?
    originalChunk := originalChunk
    exactSnippet := exactSnippet?
  }

private def decodeCitation (j : Json) : Except String ProspectaSpec.Cited.Citation := do
  let n ← (← getRequiredField j "n").getNat?
  let known ← (← getRequiredField j "known").getBool?
  let source? ← decodeOptStr j "source"
  let createdOn? ← decodeOptStr j "created_on"
  let snippet? ← decodeOptStr j "snippet"
  let exactSnippet? ← decodeOptStr j "exact_snippet"
  .ok {
    n := n
    known := known
    source := source?
    createdOn := createdOn?
    snippet := snippet?
    exactSnippet := exactSnippet?
  }


private def decodeAbstentionRow (j : Json) : Except String ProspectaSpec.Eval.AbstentionRow := do
  let abstained ← (← getRequiredField j "abstained").getBool?
  let hasGold? ← decodeOptBool j "has_gold"
  .ok { abstained := abstained, hasGold := hasGold? }

private def decodeMetricSummary (j : Json) : Except String ProspectaSpec.Eval.MetricSummary := do
  let hit1 ← decodeExactRat (← getRequiredField j "hit1")
  let hit10 ← decodeExactRat (← getRequiredField j "hit10")
  let mrr ← decodeExactRat (← getRequiredField j "mrr")
  let cover10 ← decodeExactRat (← getRequiredField j "cover10")
  let n ← (← getRequiredField j "n").getNat?
  .ok { hit1 := hit1, hit10 := hit10, mrr := mrr, cover10 := cover10, n := n }

private def decodeEvalSummary (j : Json) : Except String ProspectaSpec.Eval.EvalSummary := do
  let gold ← decodeMetricSummary (← getRequiredField j "gold")
  let gold2 ← match getOptField? j "gold2" with
    | none => .ok MetricSummary.empty
    | some g2 => decodeMetricSummary g2
  let multi? ← decodeOptExactRat j "multinote_cover10"
  .ok { gold := gold, gold2 := gold2, multinoteCover10 := multi? }

private def decodeExactRatOrJsonNum (j : Json) : Except String ExactRat :=
  match j with
  | .obj _ => decodeExactRat j
  | .num n =>
    if n.exponent == 0 then
      .ok (ExactRat.ofInt n.mantissa)
    else
      .ok {
        num := n.mantissa
        den := 10 ^ n.exponent
        den_pos := Nat.pow_pos (by decide)
      }
  | _ => .error "expected ExactRat object or JSON number"

private def decodeOptExactRatOrNum (j : Json) (k : String) : Except String (Option ExactRat) :=
  match getOptField? j k with
  | none => .ok none
  | some v => (decodeExactRatOrJsonNum v).map some

private def decodeRankFlags (j : Json) : Except String ProspectaSpec.Stages.RankFlags := do
  let exact := (← decodeOptBool j "exact").getD false
  let lexical := (← decodeOptBool j "lexical").getD false
  let semantic := (← decodeOptBool j "semantic").getD false
  let date := (← decodeOptBool j "date").getD false
  .ok { exact := exact, lexical := lexical, semantic := semantic, date := date }

private def decodeStageItem (j : Json) : Except String ProspectaSpec.Stages.StageItem := do
  let documentId ← (← getRequiredField j "document_id").getStr?
  let header := (← decodeOptStr j "header").getD ""
  let evidence := (← decodeOptStr j "evidence").getD ""
  let flags ← match getOptField? j "flags" with
    | none => .ok ({} : ProspectaSpec.Stages.RankFlags)
    | some fj => decodeRankFlags fj
  .ok { documentId := documentId, header := header, evidence := evidence, flags := flags }

private def decodeNatPairList (j : Json) : Except String (List (Nat × ExactRat)) := do
  let arr ← j.getArr?
  let mut out : List (Nat × ExactRat) := []
  for elem in arr do
    let idx ← (← getRequiredField elem "idx").getNat?
    let score ← decodeExactRatOrJsonNum (← getRequiredField elem "score")
    out := out ++ [(idx, score)]
  .ok out

private def decodeNatList (j : Json) : Except String (List Nat) := do
  let arr ← j.getArr?
  let mut out : List Nat := []
  for v in arr do
    out := out ++ [← v.getNat?]
  .ok out

private def decodeRerankCallResult (j : Json) : Except String ProspectaSpec.Stages.RerankCallResult := do
  let kind ← (← getRequiredField j "kind").getStr?
  match kind with
  | "ok" =>
    let order ← decodeNatList (← getRequiredField j "order")
    .ok (.ok order)
  | "failed" =>
    let err ← (← getRequiredField j "error").getStr?
    .ok (.failed err)
  | other => .error s!"invalid RerankCallResult kind: {other}"

private def decodeSimpleDate (j : Json) : Except String SimpleDate := do
  let year ← (← getRequiredField j "year").getNat?
  let month ← (← getRequiredField j "month").getNat?
  let day ← (← getRequiredField j "day").getNat?
  .ok { year := year, month := month, day := day }

private def decodeSearchSpec (j : Json) : Except String SearchSpec := do
  let query ← (← getRequiredField j "query").getStr?
  let terms ← match getOptField? j "terms" with
    | none => .ok []
    | some v => decodeStrList v
  let dateFrom? ← decodeOptStr j "date_from"
  let dateTo? ← decodeOptStr j "date_to"
  .ok { query := query, terms := terms, dateFrom := dateFrom?, dateTo := dateTo? }

private def decodeRawDecisionInput (j : Json) : Except String RawDecisionInput := do
  let kind ← (← getRequiredField j "kind").getStr?
  match kind with
  | "decision" =>
    let nm ← decodeExactRatOrJsonNum (← getRequiredField j "needs_memory")
    let skip := (← decodeOptBool j "skip").getD false
    let reason? ← decodeOptStr j "reason"
    let model? ← decodeOptStr j "model"
    let ti? ← decodeOptInt j "tokens_in"
    let to_? ← decodeOptInt j "tokens_out"
    let cost? ← decodeOptExactRatOrNum j "cost_usd"
    .ok (.decision {
      needsMemory := nm
      skip := skip
      reason := reason?
      model := model?
      tokensIn := ti?
      tokensOut := to_?
      costUsd := cost?
    })
  | "bool" =>
    let b ← (← getRequiredField j "value").getBool?
    .ok (.boolVal b)
  | "num" =>
    let r ← decodeExactRatOrJsonNum (← getRequiredField j "value")
    let isFinite := (← decodeOptBool j "is_finite").getD true
    .ok (.numVal r isFinite)
  | "mapping" =>
    let nm? ← decodeOptExactRatOrNum j "needs_memory"
    let isNum := (← decodeOptBool j "is_num").getD true
    let skip := (← decodeOptBool j "skip").getD false
    let reason? ← decodeOptStr j "reason"
    let model? ← decodeOptStr j "model"
    let ti? ← decodeOptInt j "tokens_in"
    let to_? ← decodeOptInt j "tokens_out"
    let cost? ← decodeOptExactRatOrNum j "cost_usd"
    .ok (.mappingVal nm? isNum skip reason? model? ti? to_? cost?)
  | "invalid" =>
    let k := (← decodeOptStr j "label").getD "invalid"
    .ok (.invalid k)
  | other => .error s!"invalid RawDecisionInput kind: {other}"

private def decodeMergeRecordInput (j : Json) : Except String MergeRecordInput := do
  let documentId ← (← getRequiredField j "document_id").getStr?
  let itemId? ← decodeOptStr j "item_id"
  let source ← (← getRequiredField j "source").getStr?
  let originalChunk ← (← getRequiredField j "original_chunk").getStr?
  let score ← decodeExactRatOrJsonNum (← getRequiredField j "score")
  let relevanceScore? ← decodeOptExactRatOrNum j "relevance_score"
  let hasExactSnippet := (← decodeOptBool j "has_exact_snippet").getD false
  .ok {
    documentId := documentId
    itemId := itemId?
    source := source
    originalChunk := originalChunk
    score := score
    relevanceScore := relevanceScore?
    hasExactSnippet := hasExactSnippet
  }

private def decodePerSearch (j : Json) : Except String (List (Nat × List MergeRecordInput)) := do
  let obj ← j.getObj?
  let mut out : List (Nat × List MergeRecordInput) := []
  for (kStr, arrJ) in obj.toList do
    let n ← match kStr.toNat? with
      | some n => .ok n
      | none => .error s!"per_search key must be Nat, got {kStr}"
    let arr ← arrJ.getArr?
    let mut items : List MergeRecordInput := []
    for itJ in arr do
      items := items ++ [← decodeMergeRecordInput itJ]
    out := out ++ [(n, items)]
  .ok out

private def decodeVectorMap (j : Json) : Except String (List (String × List Int)) := do
  let obj ← j.getObj?
  let mut out : List (String × List Int) := []
  for (k, arrJ) in obj.toList do
    out := out ++ [(k, ← decodeIntList arrJ)]
  .ok out

private def decodeChannelWeight (j : Json) : Except String ChannelWeight := do
  match j with
  | .num n =>
    if n.exponent == 0 then .ok (.num (ExactRat.ofInt n.mantissa))
    else .ok (.num { num := n.mantissa, den := 10 ^ n.exponent, den_pos := Nat.pow_pos (by decide) })
  | .obj _ =>
    match decodeExactRat j with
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



private def decodeScalarValue (j : Json) : Except String ScalarValue := do
  match j with
  | .null => .ok .null
  | .bool b => .ok (.bool b)
  | .num n =>
    if n.exponent == 0 then .ok (.int n.mantissa)
    else .error "non-integer number in ScalarValue"
  | .str s => .ok (.str s)
  | .obj _ =>
    let kind? ← decodeOptStr j "__kind"
    match kind? with
    | some "date" =>
      let d ← decodeSimpleDate j
      .ok (.date d)
    | _ => .ok .mapping
  | .arr _ => .error "nested array in ScalarValue"

private def decodeFilterValue (j : Json) : Except String FilterValue := do
  match j with
  | .arr a =>
    let mut xs : List ScalarValue := []
    for elem in a do
      xs := xs ++ [← decodeScalarValue elem]
    .ok (.list xs)
  | _ => .ok (.scalar (← decodeScalarValue j))

private def decodeFilterSource (j : Json) : Except String FilterSource := do
  let obj ← j.getObj?
  let mut out : FilterSource := []
  for (k, v) in obj.toList do
    out := out ++ [(k, ← decodeFilterValue v)]
  .ok out

private def decodeHostRow (j : Json) : Except String HostRow := do
  let kind ← (← getRequiredField j "kind").getStr?
  let project? ← decodeOptStr j "project"
  let recordId ← (← getRequiredField j "record_id").getStr?
  let revision ← (← getRequiredField j "revision").getStr?
  let deleted := (← decodeOptBool j "deleted").getD false
  .ok {
    kind := kind
    project := project?
    recordId := recordId
    revision := revision
    deleted := deleted
  }

private def decodeHostEntries (j : Json) : Except String (List (HostRow × Option String)) := do
  let arr ← j.getArr?
  let mut out : List (HostRow × Option String) := []
  for elem in arr do
    let row ← decodeHostRow (← getRequiredField elem "row")
    let haveRev? ← decodeOptStr elem "have_rev"
    out := out ++ [(row, haveRev?)]
  .ok out

private def decodeUnmatchedDerived (j : Json) : Except String (List (String × String × Option String)) := do
  let arr ← j.getArr?
  let mut out : List (String × String × Option String) := []
  for elem in arr do
    let rid ← (← getRequiredField elem "record_id").getStr?
    let haveRev ← (← getRequiredField elem "have_rev").getStr?
    let docRev? ← decodeOptStr elem "doc_rev"
    out := out ++ [(rid, haveRev, docRev?)]
  .ok out

private def decodeMigrationDoc (j : Json) : Except String MigrationDoc := do
  let docId ← (← getRequiredField j "doc_id").getStr?
  let contentHash := (← decodeOptStr j "content_hash").getD ""
  let chunkCount ← (← getRequiredField j "chunk_count").getNat?
  .ok { docId := docId, contentHash := contentHash, chunkCount := chunkCount }

private def checkAllowedKeys (sectionName : String) (allowed : List String) (obj : List (String × Json)) :
    Except RecallConfigError Unit := do
  for (k, _) in obj do
    if !allowed.contains k then
      if sectionName == "" then
        throw (.unknownKey k)
      else
        throw (.invalidSection sectionName)

private def jsonToOptBool (field : String) (j : Json) : Except RecallConfigError (Option Bool) :=
  match j with
  | .null => .ok none
  | .bool b => .ok (some b)
  | _ => .error (.invalidBool field)

private def jsonToBoolWithDefault (field : String) (defaultVal : Bool) (j : Json) : Except RecallConfigError Bool :=
  match j with
  | .null => .ok defaultVal
  | .bool b => .ok b
  | _ => .error (.invalidBool field)

private def jsonToOptInt (field : String) (floor : Int) (j : Json) : Except RecallConfigError (Option Int) :=
  match j with
  | .null => .ok none
  | .num n =>
    if n.exponent == 0 then .ok (some n.mantissa)
    else .error (.invalidIntFloor field floor)
  | _ => .error (.invalidIntFloor field floor)

private def jsonToOptRat (err : RecallConfigError) (j : Json) : Except RecallConfigError (Option ExactRat) :=
  match j with
  | .null => .ok none
  | .num n =>
    if n.exponent == 0 then .ok (some (ExactRat.ofInt n.mantissa))
    else .ok (some { num := n.mantissa, den := 10 ^ n.exponent, den_pos := Nat.pow_pos (by decide) })
  | .obj _ =>
    match decodeExactRat j with
    | .ok r => .ok (some r)
    | .error _ => .error err
  | _ => .error err

private def jsonToOptStr (field : String) (j : Json) : Except RecallConfigError (Option String) :=
  match j with
  | .null => .ok none
  | .str s => .ok (some s)
  | _ => .error (.emptyModelString field)

private def parseModelsSection (j : Json) : Except RecallConfigError ModelsConfig := do
  match j with
  | .null => .ok {}
  | .obj m =>
    let entries := m.toList
    checkAllowedKeys "models" ["decision_model", "query_writer_model"] entries
    let dm ← match entries.find? (·.1 == "decision_model") with
      | none => .ok none
      | some (_, v) => jsonToOptStr "decision_model" v
    let qwm ← match entries.find? (·.1 == "query_writer_model") with
      | none => .ok none
      | some (_, v) => jsonToOptStr "query_writer_model" v
    .ok { decisionModel := dm, queryWriterModel := qwm }
  | _ => .error (.invalidSection "models")

private def parseStage3Section (j : Json) : Except RecallConfigError Stage3Config := do
  match j with
  | .null => .ok {}
  | .obj m =>
    let entries := m.toList
    checkAllowedKeys "stage3_sufficiency" ["enabled", "threshold"] entries
    let en ← match entries.find? (·.1 == "enabled") with
      | none => .ok false
      | some (_, v) => jsonToBoolWithDefault "stage3_sufficiency.enabled" false v
    let thr ← match entries.find? (·.1 == "threshold") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidUnitInterval "stage3_sufficiency.threshold") v
    .ok { enabled := en, threshold := thr }
  | _ => .error (.invalidSection "stage3_sufficiency")

private def parseStage0Section (j : Json) : Except RecallConfigError Stage0Config := do
  match j with
  | .null => .ok {}
  | .obj m =>
    let entries := m.toList
    checkAllowedKeys "stage0_gate" ["enabled", "needs_memory_threshold"] entries
    let en ← match entries.find? (·.1 == "enabled") with
      | none => .ok true
      | some (_, v) => jsonToBoolWithDefault "stage0_gate.enabled" true v
    let thr ← match entries.find? (·.1 == "needs_memory_threshold") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidUnitInterval "stage0_gate.needs_memory_threshold") v
    .ok { enabled := en, needsMemoryThreshold := thr }
  | _ => .error (.invalidSection "stage0_gate")

private def parseExpansionSection (j : Json) : Except RecallConfigError ExpansionConfig := do
  match j with
  | .null => .ok {}
  | .obj m =>
    let entries := m.toList
    checkAllowedKeys "expansion"
      ["max_searches", "max_concurrency", "deadline_s", "max_tokens", "fallback_min_rel", "near_copy_cosine"]
      entries
    let ms ← match entries.find? (·.1 == "max_searches") with
      | none => .ok none
      | some (_, v) => jsonToOptInt "expansion.max_searches" 1 v
    let mc ← match entries.find? (·.1 == "max_concurrency") with
      | none => .ok none
      | some (_, v) => jsonToOptInt "expansion.max_concurrency" 1 v
    let dl ← match entries.find? (·.1 == "deadline_s") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidPositiveNum "expansion.deadline_s") v
    let mt ← match entries.find? (·.1 == "max_tokens") with
      | none => .ok none
      | some (_, v) => jsonToOptInt "expansion.max_tokens" 0 v
    let fmr ← match entries.find? (·.1 == "fallback_min_rel") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidUnitInterval "expansion.fallback_min_rel") v
    let ncc ← match entries.find? (·.1 == "near_copy_cosine") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidHalfOpenUnitInterval "expansion.near_copy_cosine") v
    .ok {
      maxSearches := ms
      maxConcurrency := mc
      deadlineS := dl
      maxTokens := mt
      fallbackMinRel := fmr
      nearCopyCosine := ncc
    }
  | _ => .error (.invalidSection "expansion")

private def parseRerankSection (j : Json) : Except RecallConfigError RerankConfig := do
  match j with
  | .null => .ok {}
  | .obj m =>
    let entries := m.toList
    checkAllowedKeys "rerank" rerankKeys entries
    let en ← match entries.find? (·.1 == "enabled") with
      | none => .ok false
      | some (_, v) => jsonToBoolWithDefault "rerank.enabled" false v
    let st ← match entries.find? (·.1 == "stage") with
      | none => .ok none
      | some (_, .null) => .ok none
      | some (_, .str s) => .ok (some s)
      | some (_, _) => .error (.invalidStage "<non-string>")
    let mdl ← match entries.find? (·.1 == "model") with
      | none => .ok none
      | some (_, v) => jsonToOptStr "model" v
    let topN ← match entries.find? (·.1 == "top_n") with
      | none => .ok none
      | some (_, v) => jsonToOptInt "rerank.top_n" 1 v
    let timeoutS ← match entries.find? (·.1 == "timeout_s") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidPositiveNum "rerank.timeout_s") v
    let retries ← match entries.find? (·.1 == "retries") with
      | none => .ok none
      | some (_, v) => jsonToOptInt "rerank.retries" 0 v
    let dedup ← match entries.find? (·.1 == "deduplicate_near_copies") with
      | none => .ok true
      | some (_, v) => jsonToBoolWithDefault "rerank.deduplicate_near_copies" true v
    let minScore ← match entries.find? (·.1 == "min_score") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidUnitInterval "min_score") v
    let minRelScore ← match entries.find? (·.1 == "min_rel_score") with
      | none => .ok none
      | some (_, v) => jsonToOptRat (.invalidUnitInterval "min_rel_score") v
    .ok {
      enabled := en
      stage := st
      model := mdl
      topN := topN
      timeoutS := timeoutS
      retries := retries
      deduplicateNearCopies := dedup
      minScore := minScore
      minRelScore := minRelScore
    }
  | _ => .error (.invalidSection "rerank")

private def parseRawRecallConfig (j : Json) : Except RecallConfigError RecallConfig := do
  match j with
  | .obj m =>
    let entries := m.toList
    checkAllowedKeys "" recallConfigKeys entries
    let depth ← match entries.find? (·.1 == "depth") with
      | none => .ok none
      | some (_, .null) => .ok none
      | some (_, .str d) => .ok (some d)
      | some (_, _) => .error (.invalidDepth "<non-string>")
    let models ← match entries.find? (·.1 == "models") with
      | none => .ok {}
      | some (_, v) => parseModelsSection v
    let s3 ← match entries.find? (·.1 == "stage3_sufficiency") with
      | none => .ok {}
      | some (_, v) => parseStage3Section v
    let g0 ← match entries.find? (·.1 == "stage0_gate") with
      | none => .ok {}
      | some (_, v) => parseStage0Section v
    let exp ← match entries.find? (·.1 == "expansion") with
      | none => .ok {}
      | some (_, v) => parseExpansionSection v
    let rr ← match entries.find? (·.1 == "rerank") with
      | none => .ok {}
      | some (_, v) => parseRerankSection v
    validateRecallConfig {
      depth := depth
      models := models
      stage3Sufficiency := s3
      stage0Gate := g0
      expansion := exp
      rerank := rr
    }
  | _ => .error .notAnObject

/-! ## JSON encoding helpers -/

private def optStrJson : Option String → Json
  | none => Json.null
  | some s => Json.str s

private def optIntJson : Option Int → Json
  | none => Json.null
  | some n => Json.num ⟨n, 0⟩

private def exactRatJson (r : ExactRat) : Json :=
  Json.mkObj [
    ("num", Json.num ⟨r.num, 0⟩),
    ("den", Json.num ⟨Int.ofNat r.den, 0⟩)
  ]

private def profileConfigJson (cfg : ProfileConfig) : Json :=
  let fields : List (String × Json) := []
  let fields := match cfg.recallAllowed with
    | some b => fields ++ [("recall_allowed", Json.bool b)]
    | none => fields
  let fields := match cfg.autoRetire with
    | some b => fields ++ [("auto_retire", Json.bool b)]
    | none => fields
  let fields := match cfg.promoteTo with
    | some p => fields ++ [("promote_to", Json.str p)]
    | none => fields
  let fields := match cfg.retentionDays with
    | some r => fields ++ [("retention_days", Json.num ⟨r, 0⟩)]
    | none => fields
  let fields := match cfg.window with
    | some w => fields ++ [("window", Json.num ⟨w, 0⟩)]
    | none => fields
  Json.mkObj fields

private def effectiveProfileConfigJson (eff : EffectiveProfileConfig) : Json :=
  let fields : List (String × Json) := [
    ("recall_allowed", Json.bool eff.recallAllowed),
    ("auto_retire", Json.bool eff.autoRetire)
  ]
  let fields := match eff.promoteTo with
    | some p => fields ++ [("promote_to", Json.str p)]
    | none => fields
  let fields := match eff.retentionDays with
    | some r => fields ++ [("retention_days", Json.num ⟨r, 0⟩)]
    | none => fields
  let fields := match eff.window with
    | some w => fields ++ [("window", Json.num ⟨w, 0⟩)]
    | none => fields
  Json.mkObj fields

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

private def dreamClusterJson (c : DreamClusterSpec) : Json :=
  Json.mkObj [
    ("note_ids", Json.arr (c.notes.map (fun n => Json.str n.documentId)).toArray),
    ("canonical_id", Json.str c.canonical.documentId),
    ("duplicate_ids", Json.arr (c.duplicates.map (fun n => Json.str n.documentId)).toArray),
    ("match_signals", Json.arr (c.matchSignals.map (fun s => Json.str s.toString)).toArray)
  ]

private def deltaOpJson : DeltaOp → Json
  | .eq i1 i2 => Json.arr #[Json.str "eq", Json.num ⟨Int.ofNat i1, 0⟩, Json.num ⟨Int.ofNat i2, 0⟩]
  | .rep lines => Json.arr #[Json.str "rep", Json.arr (lines.map Json.str).toArray]
  | .ins lines => Json.arr #[Json.str "ins", Json.arr (lines.map Json.str).toArray]

private def reverseDeltaJson (d : ReverseDelta) : Json :=
  Json.mkObj [
    ("v", Json.num ⟨1, 0⟩),
    ("noop", Json.bool d.noop),
    ("ops", Json.arr (d.ops.map deltaOpJson).toArray)
  ]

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

private def candidateJson (c : ProspectaSpec.Fusion.Candidate) : Json :=
  Json.mkObj [
    ("document_id", Json.str c.documentId),
    ("item_id", optStrJson c.itemId),
    ("source", Json.str c.source),
    ("channel", Json.str c.channel),
    ("rank", Json.num ⟨Int.ofNat c.rank, 0⟩),
    ("score", exactRatJson c.score),
    ("evidence", optStrJson c.evidence)
  ]

private def fusedDocJson (f : ProspectaSpec.Fusion.FusedDoc) : Json :=
  Json.mkObj [
    ("document_id", Json.str f.documentId),
    ("source", Json.str f.source),
    ("score", exactRatJson f.score),
    ("best", candidateJson f.best),
    ("ranks", Json.mkObj (f.ranks.map fun (ch, r) => (ch, Json.num ⟨Int.ofNat r, 0⟩))),
    ("scores", Json.mkObj (f.scores.map fun (ch, s) => (ch, exactRatJson s)))
  ]

private def citationJson (c : ProspectaSpec.Cited.Citation) : Json :=
  if c.known then
    Json.mkObj [
      ("n", Json.num ⟨Int.ofNat c.n, 0⟩),
      ("known", Json.bool true),
      ("source", optStrJson c.source),
      ("created_on", optStrJson c.createdOn),
      ("snippet", optStrJson c.snippet),
      ("exact_snippet", optStrJson c.exactSnippet)
    ]
  else
    Json.mkObj [
      ("n", Json.num ⟨Int.ofNat c.n, 0⟩),
      ("known", Json.bool false)
    ]

private def searchSpecJson (s : SearchSpec) : Json :=
  Json.mkObj [
    ("query", Json.str s.query),
    ("terms", Json.arr (s.terms.map Json.str).toArray),
    ("date_from", optStrJson s.dateFrom),
    ("date_to", optStrJson s.dateTo)
  ]

private def gateDecisionJson (d : GateDecision) : Json :=
  Json.mkObj [
    ("needs_memory", exactRatJson d.needsMemory),
    ("skip", Json.bool d.skip),
    ("reason", optStrJson d.reason),
    ("model", optStrJson d.model),
    ("tokens_in", optIntJson d.tokensIn),
    ("tokens_out", optIntJson d.tokensOut),
    ("cost_usd", match d.costUsd with
      | none => Json.null
      | some c => exactRatJson c)
  ]

private def mergedOutputJson (m : MergedOutput) : Json :=
  Json.mkObj [
    ("document_id", Json.str m.documentId),
    ("source", Json.str m.source),
    ("relevance_score", exactRatJson m.relevanceScore),
    ("found_by", Json.arr (m.foundBy.map (fun n => Json.num ⟨Int.ofNat n, 0⟩)).toArray),
    ("collapsed_ids", Json.arr (m.collapsedIds.map Json.str).toArray),
    ("collapsed_sources", Json.arr (m.collapsedSources.map Json.str).toArray)
  ]

private def paragraphChunkJson (c : ParagraphChunk) : Json :=
  Json.mkObj [
    ("ordinal", Json.num ⟨Int.ofNat c.ordinal, 0⟩),
    ("char_start", Json.num ⟨Int.ofNat c.charStart, 0⟩),
    ("char_end", Json.num ⟨Int.ofNat c.charEnd, 0⟩),
    ("content", Json.str c.content)
  ]

private def channelWeightJson : ChannelWeight → Json
  | .num r => exactRatJson r
  | .invalid => Json.null

private def channelEntryJson (e : ChannelEntry) : Json :=
  Json.mkObj [
    ("name", optStrJson e.name),
    ("enabled", Json.bool e.enabled),
    ("weight", match e.weight with
      | none => Json.null
      | some w => channelWeightJson w)
  ]


private def scalarValueJson : ScalarValue → Json
  | .null => Json.null
  | .bool b => Json.bool b
  | .int n => Json.num ⟨n, 0⟩
  | .str s => Json.str s
  | .date d => Json.str d.toIso
  | .mapping => Json.mkObj []

private def filterValueJson : FilterValue → Json
  | .scalar v => scalarValueJson v
  | .list xs => Json.arr (xs.map scalarValueJson).toArray

private def filterSourceJson (src : FilterSource) : Json :=
  Json.mkObj (src.map fun (k, v) => (k, filterValueJson v))

private def coverageSummaryJson (c : CoverageSummary) : Json :=
  Json.mkObj [
    ("kind", Json.str c.kind),
    ("project", optStrJson c.project),
    ("live", Json.num ⟨Int.ofNat c.live, 0⟩),
    ("indexed", Json.num ⟨Int.ofNat c.indexed, 0⟩),
    ("missing", Json.arr (c.missing.map Json.str).toArray),
    ("stale", Json.arr (c.stale.map Json.str).toArray),
    ("orphaned", Json.arr (c.orphaned.map Json.str).toArray)
  ]

/-! ## Command dispatch -/

private def runRelCut (req : Json) : Except String Json := do
  let rel ← decodeExactRat (← getRequiredField req "rel")
  let itemsArr ← (← getRequiredField req "items").getArr?
  let mut items : List (String × ExactRat) := []
  for item in itemsArr do
    let id ← (← getRequiredField item "id").getStr?
    let score ← decodeExactRat (← getRequiredField item "score")
    items := items ++ [(id, score)]
  let kept := relCut Prod.snd rel items
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("kept_ids", Json.arr (kept.map (fun (id, _) => Json.str id)).toArray)
  ])

private def runSplitBatches (req : Json) : Except String Json := do
  let budget ← (← getRequiredField req "budget_tokens").getNat?
  let itemsArr ← (← getRequiredField req "items").getArr?
  let mut items : List (String × Nat) := []
  for item in itemsArr do
    let id ← (← getRequiredField item "id").getStr?
    let charLen ← (← getRequiredField item "char_len").getNat?
    items := items ++ [(id, charLen)]
  let batches := splitBatches (fun (_, len) => estimateTokensFromLen len) budget items
  let batchesJson := batches.map fun batch =>
    Json.arr (batch.map (fun (id, _) => Json.str id)).toArray
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("batches", Json.arr batchesJson.toArray)
  ])

private def runPoolMinRel (req : Json) : Except String Json := do
  let depth? ← decodeOptRecallDepth req "depth"
  let cfgExplicit? ← decodeOptExactRat req "cfg_explicit"
  let cfgDepth? ← decodeOptRecallDepth req "cfg_depth"
  let res := poolMinRel depth? cfgExplicit? cfgDepth?
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("pool_min_rel", exactRatJson res)
  ])

private def runValidateProfileConfig (req : Json) : Except String Json := do
  let profile? ← decodeOptBankProfile req "profile"
  let rawConfig ← getRequiredField req "config"
  match rawConfig with
  | .obj _ =>
    let entries ← decodeRawEntries rawConfig
    match parseRawProfileConfig entries profile? with
    | .ok cfg =>
      .ok (Json.mkObj [
        ("status", Json.str "ok"),
        ("valid", Json.bool true),
        ("config", profileConfigJson cfg)
      ])
    | .error err =>
      .ok (Json.mkObj [
        ("status", Json.str "ok"),
        ("valid", Json.bool false),
        ("error", Json.str err.toString)
      ])
  | _ =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("valid", Json.bool false),
      ("error", Json.str ValidationError.notAnObject.toString)
    ])

private def runEffectiveProfileConfig (req : Json) : Except String Json := do
  let profile ← decodeBankProfile (← (← getRequiredField req "profile").getStr?)
  let stored ← match getOptField? req "stored" with
    | none => .ok ({} : ProfileConfig)
    | some j => decodeProfileConfig j
  let eff := effectiveProfileConfig profile stored
  let blocked := (retireBlockReason profile stored).map (fun r => (DreamBlockReason.ofRetireBlockReason r).toString)
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("effective", effectiveProfileConfigJson eff),
    ("retire_blocked_reason", optStrJson blocked)
  ])

private def runPlanNoteProposals (req : Json) : Except String Json := do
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

private def runApplyProposals (req : Json) : Except String Json := do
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

private def runClusterNearDuplicates (req : Json) : Except String Json := do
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
    ("clusters", Json.arr (clusters.map dreamClusterJson).toArray)
  ])

private def runDocReverseDelta (req : Json) : Except String Json := do
  let newText ← (← getRequiredField req "new_text").getStr?
  let oldText ← (← getRequiredField req "old_text").getStr?
  let delta := computeReverseDelta newText oldText
  let reconstructed := applyReverseDelta newText delta
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("delta", reverseDeltaJson delta),
    ("reconstructed", Json.str reconstructed)
  ])

private def runDocApplyReverseDelta (req : Json) : Except String Json := do
  let currentText ← (← getRequiredField req "current_text").getStr?
  let delta ← decodeReverseDelta (← getRequiredField req "delta")
  let reconstructed := applyReverseDelta currentText delta
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("reconstructed", Json.str reconstructed)
  ])

private def runDocPut (req : Json) : Except String Json := do
  let state ← match getOptField? req "state" with
    | none => .ok DocState.empty
    | some j => decodeDocState j
  let content ← (← getRequiredField req "content").getStr?
  let payload ← decodeDocPayload (← getRequiredField req "payload")
  let expectedRev? ← decodeOptNat req "expected_rev"
  let validSource := (← decodeOptBool req "valid_source").getD true
  match docPut state content payload expectedRev? validSource with
  | .ok out =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("ok", Json.bool true),
      ("rev", Json.num ⟨Int.ofNat out.rev, 0⟩),
      ("put_status", Json.str out.status.toString),
      ("state", docStateJson out.state)
    ])
  | .error err =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("ok", Json.bool false),
      ("error", docErrorJson err)
    ])

private def runDocGet (req : Json) : Except String Json := do
  let state ← decodeDocState (← getRequiredField req "state")
  let rev? ← decodeOptNat req "rev"
  match docGet state rev? with
  | .ok (rev, content) =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("ok", Json.bool true),
      ("rev", Json.num ⟨Int.ofNat rev, 0⟩),
      ("content", Json.str content)
    ])
  | .error err =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("ok", Json.bool false),
      ("error", docErrorJson err)
    ])

private def runFuse (req : Json) : Except String Json := do
  let lists ← decodeChannelLists (← getRequiredField req "lists")
  let weights ← decodeWeights (← getRequiredField req "weights")
  let k := (← decodeOptNat req "k").getD defaultRrfK
  let pool? ← decodeOptNat req "pool"
  let fused := fuse lists weights k pool?
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("fused", Json.arr (fused.map fusedDocJson).toArray)
  ])

private def runCitedMatchKind (req : Json) : Except String Json := do
  let exact ← (← getRequiredField req "exact").getBool?
  let lexical ← (← getRequiredField req "lexical").getBool?
  let semantic ← (← getRequiredField req "semantic").getBool?
  let date := (← decodeOptBool req "date").getD false
  let mk := matchKind exact lexical semantic date
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("match_kind", optStrJson (mk.map MatchKind.toString))
  ])

private def runCitedSupportingSnippet (req : Json) : Except String Json := do
  let chunk ← (← getRequiredField req "chunk").getStr?
  let claim ← (← getRequiredField req "claim").getStr?
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("snippet", Json.str (supportingSnippet chunk claim))
  ])

private def runCitedBuildCitations (req : Json) : Except String Json := do
  let answer ← (← getRequiredField req "answer").getStr?
  let itemsArr ← (← getRequiredField req "items").getArr?
  let mut items : List RecalledItem := []
  for itJ in itemsArr do
    items := items ++ [← decodeRecalledItem itJ]
  let citations := buildCitations answer items
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("citations", Json.arr (citations.map citationJson).toArray)
  ])

private def runCitedRenderAnswer (req : Json) : Except String Json := do
  let answer ← (← getRequiredField req "answer").getStr?
  let citesArr ← (← getRequiredField req "citations").getArr?
  let mut citations : List Citation := []
  for cj in citesArr do
    citations := citations ++ [← decodeCitation cj]
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("rendered", Json.str (renderAnswer answer citations))
  ])


private def runEvalScoreRanking (req : Json) : Except String Json := do
  let ranked ← decodeStrList (← getRequiredField req "ranked")
  let gold ← decodeStrList (← getRequiredField req "gold")
  let sc := scoreRanking ranked gold
  let firstJson := match sc.firstRank with
    | none => Json.null
    | some r => Json.num ⟨Int.ofNat r, 0⟩
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("hit1", exactRatJson sc.hit1),
    ("hit10", exactRatJson sc.hit10),
    ("mrr", exactRatJson sc.mrr),
    ("cover10", exactRatJson sc.cover10),
    ("first_rank", firstJson)
  ])

private def runEvalAbstentionCounts (req : Json) : Except String Json := do
  let rowsArr ← (← getRequiredField req "rows").getArr?
  let mut rows : List AbstentionRow := []
  for rj in rowsArr do
    rows := rows ++ [← decodeAbstentionRow rj]
  let c := abstentionCounts rows
  let faJson := match c.falseAbstain with
    | none => Json.null
    | some fa => Json.num ⟨Int.ofNat fa, 0⟩
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("abstained", Json.num ⟨Int.ofNat c.abstained, 0⟩),
    ("false_abstain", faJson),
    ("ground_truth", Json.num ⟨Int.ofNat c.groundTruth, 0⟩)
  ])

private def runEvalVerdict (req : Json) : Except String Json := do
  let margin := (← decodeOptExactRatOrNum req "margin").getD ablationMargin
  let full ← decodeEvalSummary (← getRequiredField req "full")
  let variant ← decodeEvalSummary (← getRequiredField req "variant")
  let v := ablationVerdict margin full variant
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("deltas", Json.mkObj (v.deltas.map fun (k, d) => (k, exactRatJson d))),
    ("earns", Json.bool v.earns),
    ("because", Json.arr (v.because.map Json.str).toArray)
  ])

private def runStagesValidateRecallConfig (req : Json) : Except String Json := do
  let rawConfig ← getRequiredField req "config"
  match parseRawRecallConfig rawConfig with
  | .ok _ =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("valid", Json.bool true)
    ])
  | .error err =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("valid", Json.bool false),
      ("error", Json.str err.toString)
    ])

private def runStagesDeduplicateNearCopies (req : Json) : Except String Json := do
  let texts ← decodeStrList (← getRequiredField req "texts")
  let order ← decodeNatList (← getRequiredField req "order")
  let threshold := (← decodeOptExactRatOrNum req "threshold").getD defaultNearCopyJaccard
  let (survivors, collapsed) := deduplicateNearCopies texts order threshold
  let collapsedJson := Json.mkObj (collapsed.map fun (k, v) => (ToString.toString k, Json.num ⟨Int.ofNat v, 0⟩))
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("survivors", Json.arr (survivors.map fun n => Json.num ⟨Int.ofNat n, 0⟩).toArray),
    ("collapsed", collapsedJson)
  ])

private def runStagesRerankCut (req : Json) : Except String Json := do
  let itemsArr ← (← getRequiredField req "items").getArr?
  let mut items : List StageItem := []
  for itJ in itemsArr do
    items := items ++ [← decodeStageItem itJ]
  let scores ← decodeNatPairList (← getRequiredField req "scores")
  let minScore := (← decodeOptExactRatOrNum req "min_score").getD defaultRerankMinScore
  let topN := (← decodeOptNat req "top_n").getD defaultRerankTopN
  let deduplicate := (← decodeOptBool req "deduplicate").getD true
  let threshold := (← decodeOptExactRatOrNum req "jaccard_threshold").getD defaultNearCopyJaccard
  let out := rerankCut items scores minScore topN deduplicate threshold
  let collapsedJson := Json.mkObj (out.collapsed.map fun (k, v) => (ToString.toString k, Json.num ⟨Int.ofNat v, 0⟩))
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("order", Json.arr (out.order.map fun n => Json.num ⟨Int.ofNat n, 0⟩).toArray),
    ("n_below_min_score", Json.num ⟨Int.ofNat out.nBelowMinScore, 0⟩),
    ("collapsed", collapsedJson),
    ("n_over_top_n", Json.num ⟨Int.ofNat out.nOverTopN, 0⟩)
  ])

private def runStagesIsDateOnly (req : Json) : Except String Json := do
  let itemsArr ← (← getRequiredField req "items").getArr?
  let mut items : List StageItem := []
  for itJ in itemsArr do
    items := items ++ [← decodeStageItem itJ]
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("is_date_only", Json.bool (isDateOnly items))
  ])

private def runStagesRunReranker (req : Json) : Except String Json := do
  let itemsArr ← (← getRequiredField req "items").getArr?
  let mut items : List StageItem := []
  for itJ in itemsArr do
    items := items ++ [← decodeStageItem itJ]
  let callResult ← decodeRerankCallResult (← getRequiredField req "call_result")
  let res := runReranker items callResult
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("ordered_ids", Json.arr (res.ordered.map (fun it => Json.str it.documentId)).toArray),
    ("applied", Json.bool res.applied),
    ("skipped", Json.bool res.skipped),
    ("fallback_reason", optStrJson res.fallbackReason)
  ])


private def runExpandCleanWindow (req : Json) : Except String Json := do
  let dateFrom? ← decodeOptStr req "date_from"
  let dateTo? ← decodeOptStr req "date_to"
  let today ← decodeSimpleDate (← getRequiredField req "today")
  let (lo?, hi?) := cleanWindow dateFrom? dateTo? today
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("date_from", optStrJson lo?),
    ("date_to", optStrJson hi?)
  ])

private def runExpandGuardTerms (req : Json) : Except String Json := do
  let searchesArr ← (← getRequiredField req "searches").getArr?
  let mut searches : List SearchSpec := []
  for sj in searchesArr do
    searches := searches ++ [← decodeSearchSpec sj]
  let verbatim ← decodeStrList (← getRequiredField req "verbatim_terms")
  let (outSearches, putBack) := guardTerms searches verbatim
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("searches", Json.arr (outSearches.map searchSpecJson).toArray),
    ("put_back", Json.arr (putBack.map Json.str).toArray)
  ])

private def runExpandNormalizeDecision (req : Json) : Except String Json := do
  let raw ← decodeRawDecisionInput (← getRequiredField req "input")
  match normalizeDecision raw with
  | .ok d =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("ok", Json.bool true),
      ("decision", gateDecisionJson d)
    ])
  | .error err =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("ok", Json.bool false),
      ("error", Json.str err)
    ])

private def runExpandMergeRecords (req : Json) : Except String Json := do
  let perSearch ← decodePerSearch (← getRequiredField req "per_search")
  let nearCopyJaccard := (← decodeOptExactRatOrNum req "near_copy_jaccard").getD defaultNearCopyJaccard
  let vectors? ← match getOptField? req "vectors" with
    | none => .ok none
    | some vJ => (decodeVectorMap vJ).map some
  let nearCopyCosine := (← decodeOptExactRatOrNum req "near_copy_cosine").getD defaultNearCopyCosine
  let out := mergeRecords perSearch nearCopyJaccard vectors? nearCopyCosine
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("merged", Json.arr (out.map mergedOutputJson).toArray)
  ])

private def runChunkerChunkParagraphs (req : Json) : Except String Json := do
  let text ← (← getRequiredField req "text").getStr?
  let maxChars := (← decodeOptNat req "max_chars").getD defaultMaxChars
  let overlap := (← decodeOptInt req "overlap").getD (Int.ofNat defaultOverlap)
  match chunkParagraphs text maxChars overlap with
  | .ok chunks =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("ok", Json.bool true),
      ("chunks", Json.arr (chunks.map paragraphChunkJson).toArray)
    ])
  | .error err =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("ok", Json.bool false),
      ("error", Json.str err.toString)
    ])

private def runRegistryValidateChannelConfig (req : Json) : Except String Json := do
  let rawConfig ← getRequiredField req "config"
  match rawConfig with
  | .arr _ =>
    let entries ← decodeChannelEntries rawConfig
    match validateChannelConfig entries with
    | .ok () =>
      .ok (Json.mkObj [
        ("status", Json.str "ok"),
        ("valid", Json.bool true)
      ])
    | .error err =>
      .ok (Json.mkObj [
        ("status", Json.str "ok"),
        ("valid", Json.bool false),
        ("error", Json.str err.toString)
      ])
  | _ =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("valid", Json.bool false),
      ("error", Json.str ChannelConfigError.notAList.toString)
    ])

private def runRegistryEffectiveChannelConfig (req : Json) : Except String Json := do
  let entries ← decodeChannelEntries (← getRequiredField req "stored")
  let eff := effectiveChannelConfig entries
  let ignored := ignoredChannels entries
  let built := buildChannels eff
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("effective", Json.arr (eff.map channelEntryJson).toArray),
    ("ignored", Json.arr (ignored.map Json.str).toArray),
    ("built_names", Json.arr (built.filterMap (fun e => e.name.map Json.str)).toArray)
  ])


private def runFiltersFilterFields (req : Json) : Except String Json := do
  let srcsArr ← (← getRequiredField req "sources").getArr?
  let mut srcs : List FilterSource := []
  for sj in srcsArr do
    match sj with
    | .null => pure ()
    | _ => srcs := srcs ++ [← decodeFilterSource sj]
  let res := filterFields srcs
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("created_on", optStrJson (res.createdOn.map SimpleDate.toIso)),
    ("person", optStrJson res.person),
    ("source_kind", optStrJson res.sourceKind)
  ])

private def runFiltersDocMetadata (req : Json) : Except String Json := do
  let meta_ ← match getOptField? req "metadata" with
    | none => .ok []
    | some j => decodeFilterSource j
  let fm ← match getOptField? req "frontmatter" with
    | none => .ok []
    | some j => decodeFilterSource j
  let out := docMetadata meta_ fm
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("metadata", filterSourceJson out)
  ])

private def runFiltersBodyAndOffset (req : Json) : Except String Json := do
  let content ← (← getRequiredField req "content").getStr?
  let parsedBody ← (← getRequiredField req "parsed_body").getStr?
  let (body, off) := bodyAndOffset content parsedBody
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("body", Json.str body),
    ("offset", Json.num ⟨Int.ofNat off, 0⟩)
  ])

private def runIgnoreShouldIgnore (req : Json) : Except String Json := do
  let pathParts ← decodeStrList (← getRequiredField req "path_parts")
  let rootParts ← decodeStrList (← getRequiredField req "root_parts")
  let ignoreText := (← decodeOptStr req "ignore_text").getD ""
  let patterns := parseIgnorePatterns ignoreText
  let ignored := shouldIgnore pathParts rootParts patterns
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("ignored", Json.bool ignored),
    ("patterns", Json.arr (patterns.map Json.str).toArray)
  ])

private def runReindexResolveMode (req : Json) : Except String Json := do
  let mode? ← decodeOptStr req "mode"
  let envMode? ← decodeOptStr req "env_mode"
  match resolveReindexMode mode? envMode? with
  | .ok m =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("ok", Json.bool true),
      ("mode", Json.str m.toString)
    ])
  | .error err =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("ok", Json.bool false),
      ("error", Json.str err)
    ])

private def runSourceClampConcurrency (req : Json) : Except String Json := do
  let n ← (← getRequiredField req "n").getInt?
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("concurrency", Json.num ⟨Int.ofNat (clampConcurrency n), 0⟩)
  ])

private def runSourceValidateConfig (req : Json) : Except String Json := do
  let schemaRaw? ← decodeOptStr req "schema"
  let viewsRaw ← match getOptField? req "views" with
    | none => .ok []
    | some j => decodeStrList j
  match sourceConfigFromEnv schemaRaw? viewsRaw with
  | none =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("present", Json.bool false),
      ("valid", Json.bool true)
    ])
  | some (.ok cfg) =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("present", Json.bool true),
      ("valid", Json.bool true),
      ("schema", Json.str cfg.schema),
      ("views", Json.arr (cfg.views.map Json.str).toArray)
    ])
  | some (.error err) =>
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("present", Json.bool true),
      ("valid", Json.bool false),
      ("error", Json.str err.toString)
    ])

private def runSourceValidateIds (req : Json) : Except String Json := do
  let ident ← (← getRequiredField req "ident").getStr?
  let bankId ← (← getRequiredField req "bank_id").getStr?
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("valid_ident", Json.bool (isValidIdent ident)),
    ("valid_bank_id", Json.bool (isValidBankId bankId))
  ])

private def runSourceDocumentRecordId (req : Json) : Except String Json := do
  let project ← (← getRequiredField req "project").getStr?
  let title ← (← getRequiredField req "title").getStr?
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("record_id", Json.str (documentRecordId project title))
  ])

private def runSourceRefMetadata (req : Json) : Except String Json := do
  let kind ← (← getRequiredField req "kind").getStr?
  let recordId ← (← getRequiredField req "record_id").getStr?
  let revision ← (← getRequiredField req "revision").getStr?
  let person? ← decodeOptStr req "person"
  let project? ← decodeOptStr req "project"
  let audienceKey? ← decodeOptStr req "audience_key"
  let createdDate? ← decodeOptStr req "created_date"
  let pairs := refMetadata kind recordId revision person? project? audienceKey? createdDate?
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("metadata", Json.mkObj (pairs.map fun (k, v) => (k, Json.str v)))
  ])

private def runSourceTallyCoverage (req : Json) : Except String Json := do
  let kind ← (← getRequiredField req "kind").getStr?
  let project? ← decodeOptStr req "project"
  let hostEntries ← decodeHostEntries (← getRequiredField req "host_entries")
  let unmatched ← match getOptField? req "unmatched_derived" with
    | none => .ok []
    | some j => decodeUnmatchedDerived j
  let cov := tallyCoverage kind project? hostEntries unmatched
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("coverage", coverageSummaryJson cov)
  ])

private def runSourceEmbedPlan (req : Json) : Except String Json := do
  let batchSize ← (← getRequiredField req "batch_size").getNat?
  let docsArr ← (← getRequiredField req "source_docs").getArr?
  let mut sourceDocs : List MigrationDoc := []
  for dj in docsArr do
    sourceDocs := sourceDocs ++ [← decodeMigrationDoc dj]
  let migratedIds ← decodeStrList (← getRequiredField req "migrated_ids")
  let maxDocs? ← decodeOptNat req "max_docs"
  let baseDelay := (← decodeOptExactRatOrNum req "base_delay").getD (ExactRat.ofNat 1)
  let retries := (← decodeOptNat req "retries").getD 6
  let pending := pendingDocs sourceDocs migratedIds
  let budgeted := budgetedDocs pending maxDocs?
  let groups := planMigrationGroups batchSize budgeted
  let schedule := retrySchedule baseDelay retries
  .ok (Json.mkObj [
    ("status", Json.str "ok"),
    ("pending_ids", Json.arr (pending.map (fun d => Json.str d.docId)).toArray),
    ("budgeted_ids", Json.arr (budgeted.map (fun d => Json.str d.docId)).toArray),
    ("groups", Json.arr (groups.map fun g => Json.arr (g.map (fun d => Json.str d.docId)).toArray).toArray),
    ("retry_schedule", Json.arr (schedule.map exactRatJson).toArray)
  ])

private def dispatch (req : Json) : Except String Json := do
  let op ← (← getRequiredField req "op").getStr?
  match op with
  | "rel_cut" => runRelCut req
  | "split_batches" => runSplitBatches req
  | "pool_min_rel" => runPoolMinRel req
  | "validate_profile_config" => runValidateProfileConfig req
  | "effective_profile_config" => runEffectiveProfileConfig req
  | "plan_note_proposals" => runPlanNoteProposals req
  | "apply_proposals" => runApplyProposals req
  | "cluster_near_duplicates" => runClusterNearDuplicates req
  | "doc_reverse_delta" => runDocReverseDelta req
  | "doc_apply_reverse_delta" => runDocApplyReverseDelta req
  | "doc_put" => runDocPut req
  | "doc_get" => runDocGet req
  | "fuse" => runFuse req
  | "cited_match_kind" => runCitedMatchKind req
  | "cited_supporting_snippet" => runCitedSupportingSnippet req
  | "cited_build_citations" => runCitedBuildCitations req
  | "cited_render_answer" => runCitedRenderAnswer req
  | "eval_score_ranking" => runEvalScoreRanking req
  | "eval_abstention_counts" => runEvalAbstentionCounts req
  | "eval_verdict" => runEvalVerdict req
  | "stages_validate_recall_config" => runStagesValidateRecallConfig req
  | "stages_deduplicate_near_copies" => runStagesDeduplicateNearCopies req
  | "stages_rerank_cut" => runStagesRerankCut req
  | "stages_is_date_only" => runStagesIsDateOnly req
  | "stages_run_reranker" => runStagesRunReranker req
  | "expand_clean_window" => runExpandCleanWindow req
  | "expand_guard_terms" => runExpandGuardTerms req
  | "expand_normalize_decision" => runExpandNormalizeDecision req
  | "expand_merge_records" => runExpandMergeRecords req
  | "chunker_chunk_paragraphs" => runChunkerChunkParagraphs req
  | "registry_validate_channel_config" => runRegistryValidateChannelConfig req
  | "registry_effective_channel_config" => runRegistryEffectiveChannelConfig req
  | "filters_filter_fields" => runFiltersFilterFields req
  | "filters_doc_metadata" => runFiltersDocMetadata req
  | "filters_body_and_offset" => runFiltersBodyAndOffset req
  | "ignore_should_ignore" => runIgnoreShouldIgnore req
  | "reindex_resolve_mode" => runReindexResolveMode req
  | "source_clamp_concurrency" => runSourceClampConcurrency req
  | "source_validate_config" => runSourceValidateConfig req
  | "source_validate_ids" => runSourceValidateIds req
  | "source_document_record_id" => runSourceDocumentRecordId req
  | "source_ref_metadata" => runSourceRefMetadata req
  | "source_tally_coverage" => runSourceTallyCoverage req
  | "source_embed_plan" => runSourceEmbedPlan req
  | other => .error s!"unknown op: {other}"

end ProspectaSpec.CheckMain

public def main : IO UInt32 := do
  let stdin ← IO.getStdin
  let raw ← stdin.readToEnd
  match Json.parse raw with
  | .error err =>
    IO.println (Json.mkObj [("status", Json.str "error"), ("error", Json.str s!"json parse error: {err}")]).compress
    return 1
  | .ok req =>
    match ProspectaSpec.CheckMain.dispatch req with
    | .error err =>
      IO.println (Json.mkObj [("status", Json.str "error"), ("error", Json.str err)]).compress
      return 1
    | .ok resp =>
      IO.println resp.compress
      return 0
