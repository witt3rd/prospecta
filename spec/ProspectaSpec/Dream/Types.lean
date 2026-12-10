module

public import ProspectaSpec.ProfilePolicy.Types

@[expose] public section

namespace ProspectaSpec.Dream

open ProspectaSpec.ProfilePolicy

/-- Minimum harmful feedback count that triggers a `retire` proposal (`REVIEW_HARMFUL_MIN`). -/
def reviewHarmfulMin : Nat := 1

/-- Minimum recalled-without-use count that triggers a `retire` proposal
    (`REVIEW_RECALLED_WITHOUT_USE_MIN`). -/
def reviewRecalledWithoutUseMin : Nat := 3

/-- Default minimum `used` count for staging promotion (`DEFAULT_PROMOTE_USED_MIN`). -/
def defaultPromoteUsedMin : Nat := 1

/-- Verification status of a `NoteSnapshot` (`prospecta/dream.py`). -/
inductive VerificationStatus where
  | unverified
  | verified
  | harmful
  | superseded
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Reason a `retire` proposal is emitted (`prospecta/dream.py:plan_dream`). -/
inductive RetireReason where
  | harmfulFeedback
  | recalledWithoutUse
  | retentionExpired
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Reason a `promote_from_staging` proposal is emitted. -/
inductive PromoteReason where
  | verifiedInStaging
  | usedInStaging
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Reason a proposal is blocked from auto-application (`DreamProposal.blocked_reason`). -/
inductive DreamBlockReason where
  | livedExperienceProtected
  | autoRetireDisabled
  | missingTargetBank
  deriving Repr, DecidableEq, BEq, Inhabited

namespace DreamBlockReason

def ofRetireBlockReason : RetireBlockReason → DreamBlockReason
  | .livedExperienceProtected => .livedExperienceProtected
  | .autoRetireDisabled => .autoRetireDisabled

def toString : DreamBlockReason → String
  | .livedExperienceProtected => "lived_experience_protected"
  | .autoRetireDisabled => "auto_retire_disabled"
  | .missingTargetBank => "missing_target_bank"

end DreamBlockReason

/-- Pure specification view of a `NoteSnapshot` for dreaming policy and windowing.
    `createdOnDays?` represents the resolved `_note_date(note)` as an integer day offset. -/
structure NoteView where
  documentId : String
  source : String := ""
  considered : Nat := 0
  recalled : Nat := 0
  used : Nat := 0
  harmful : Nat := 0
  verificationStatus : VerificationStatus := .unverified
  createdOnDays? : Option Int := none
  deriving Repr, DecidableEq, BEq, Inhabited

namespace NoteView

def isSuperseded (n : NoteView) : Bool :=
  n.verificationStatus == .superseded

def isHarmful (n : NoteView) : Bool :=
  decide (n.harmful ≥ reviewHarmfulMin) || n.verificationStatus == .harmful

end NoteView

/-- Extract a positive `Int` policy value (`_positive_int_policy`). -/
def positiveIntPolicy : Option Int → Option Int
  | some n => if 0 < n then some n else none
  | none => none

/-- Compute note age in days relative to `asOf` (`_retention_age_days`). -/
def noteAgeDays (n : NoteView) (asOf : Int) : Option Int :=
  n.createdOnDays?.map (fun d => asOf - d)

/-- Trailing window membership predicate (`_filter_by_window`).
    When `windowDays? = none`, every note is in-window.
    When `windowDays? = some w` (with `0 < w`), a note is in-window iff it has a date `d`
    with `0 ≤ asOf - d` and `asOf - d ≤ w`. Undated notes are excluded. -/
def inTrailingWindow (windowDays? : Option Int) (asOf : Int) (n : NoteView) : Bool :=
  match windowDays? with
  | none => true
  | some w =>
    match noteAgeDays n asOf with
    | none => false
    | some age => decide (0 ≤ age ∧ age ≤ w)

/-- Filter notes to the trailing `windowDays?` days relative to `asOf` (`_filter_by_window`). -/
def filterByWindow (windowDays? : Option Int) (asOf : Int) (notes : List NoteView) : List NoteView :=
  match windowDays? with
  | none => notes
  | some w => notes.filter (inTrailingWindow (some w) asOf)

/-- Resolve the effective trailing window from `EffectiveProfileConfig`. -/
def effectiveWindow (eff : EffectiveProfileConfig) : Option Int :=
  positiveIntPolicy eff.window

/-- Resolve the effective retention days from `EffectiveProfileConfig`. -/
def effectiveRetentionDays (eff : EffectiveProfileConfig) : Option Int :=
  positiveIntPolicy eff.retentionDays

/-- Filter notes by `includeSuperseded` and `includeHarmful` guardrails (`_filter_notes`). -/
def filterNotes
    (notes : List NoteView)
    (includeSuperseded : Bool := false)
    (includeHarmful : Bool := true) : List NoteView :=
  notes.filter fun n =>
    (!n.isSuperseded || includeSuperseded) && (!n.isHarmful || includeHarmful)

/-- Compute the `RetireReason` for a note under `profile`, `retentionDays?`, and `asOf`
    (`plan_dream` retire branch). -/
def retireReason?
    (profile : BankProfile)
    (retentionDays? : Option Int)
    (asOf : Int)
    (n : NoteView) : Option RetireReason :=
  if n.isHarmful then
    some .harmfulFeedback
  else if decide (n.recalled ≥ reviewRecalledWithoutUseMin) &&
      n.used == 0 &&
      n.verificationStatus == .unverified then
    some .recalledWithoutUse
  else
    match positiveIntPolicy retentionDays?, profile, noteAgeDays n asOf with
    | some r, .taskDomain, some age =>
      if decide (age ≥ r) then some .retentionExpired else none
    | some r, .staging, some age =>
      if decide (age ≥ r) then some .retentionExpired else none
    | _, _, _ => none

/-- Compute the `PromoteReason` for a staging note (`plan_dream` promotion branch). -/
def promoteReason?
    (profile : BankProfile)
    (promoteUsedMin : Nat := defaultPromoteUsedMin)
    (n : NoteView) : Option PromoteReason :=
  if profile == .staging && n.harmful == 0 && n.verificationStatus != .harmful then
    if n.verificationStatus == .verified then
      some .verifiedInStaging
    else if decide (n.used ≥ promoteUsedMin) then
      some .usedInStaging
    else
      none
  else
    none

/-- Typed specification of a `DreamProposal` (`prospecta/dream.py`). -/
structure DreamProposal where
  kind : ProposalKind
  bankId : String
  targetBankId? : Option String := none
  dryRun : Bool := true
  applied : Bool := false
  autoApplyAllowed : Bool := false
  blockedReason? : Option DreamBlockReason := none
  retireReason? : Option RetireReason := none
  promoteReason? : Option PromoteReason := none
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Construct a `merge` proposal (`plan_dream`). Always starts with `applied = false`. -/
def mkMergeProposal (bankId : String) (dryRun : Bool := true) : DreamProposal :=
  { kind := .merge
    bankId := bankId
    targetBankId? := some bankId
    dryRun := dryRun
    applied := false
    autoApplyAllowed := true
    blockedReason? := none }

/-- Construct a `retire` proposal (`plan_dream`).
    `autoApplyAllowed` and `blockedReason?` are governed by `effectiveProfileConfig` and
    `retireBlockReason`. Always starts with `applied = false`. -/
def mkRetireProposal
    (bankId : String)
    (profile : BankProfile)
    (stored : ProfileConfig := {})
    (reason : RetireReason)
    (dryRun : Bool := true) : DreamProposal :=
  let eff := effectiveProfileConfig profile stored
  let blocked := (retireBlockReason profile stored).map DreamBlockReason.ofRetireBlockReason
  { kind := .retire
    bankId := bankId
    targetBankId? := none
    dryRun := dryRun
    applied := false
    autoApplyAllowed := eff.autoRetire
    blockedReason? := blocked
    retireReason? := some reason }

/-- Construct a `promote_from_staging` proposal (`plan_dream`).
    Blocked with `missingTargetBank` when `targetBankId? = none`. -/
def mkPromoteProposal
    (bankId : String)
    (targetBankId? : Option String)
    (reason : PromoteReason)
    (dryRun : Bool := true) : DreamProposal :=
  { kind := .promoteFromStaging
    bankId := bankId
    targetBankId? := targetBankId?
    dryRun := dryRun
    applied := false
    autoApplyAllowed := targetBankId?.isSome
    blockedReason? := if targetBankId?.isSome then none else some .missingTargetBank
    promoteReason? := some reason }

/-- Plan per-note `retire` and `promote_from_staging` proposals for eligible windowed notes. -/
def planNoteProposals
    (bankId : String)
    (profile : BankProfile)
    (stored : ProfileConfig := {})
    (targetBankId? : Option String := none)
    (dryRun : Bool := true)
    (promoteUsedMin : Nat := defaultPromoteUsedMin)
    (asOf : Int := 0)
    (notes : List NoteView) : List DreamProposal :=
  let eff := effectiveProfileConfig profile stored
  let win? := effectiveWindow eff
  let ret? := effectiveRetentionDays eff
  let windowed := filterByWindow win? asOf notes
  windowed.filterMap fun n =>
    match retireReason? profile ret? asOf n with
    | some r => some (mkRetireProposal bankId profile stored r dryRun)
    | none =>
      match promoteReason? profile promoteUsedMin n with
      | some pr => some (mkPromoteProposal bankId targetBankId? pr dryRun)
      | none => none

/-- Apply a single `DreamProposal` (`_apply_proposals` in `prospecta/dream.py`),
    enforcing both `dryRun` safety and the belt-and-suspenders `auto_retire` guard. -/
def applyProposal
    (dryRun : Bool)
    (profile : BankProfile)
    (stored : ProfileConfig := {})
    (p : DreamProposal) : DreamProposal :=
  if dryRun then
    { p with dryRun := true, applied := false }
  else if !p.autoApplyAllowed then
    p
  else
    match p.kind with
    | .merge =>
      { p with applied := true }
    | .retire =>
      let eff := effectiveProfileConfig profile stored
      if !eff.autoRetire then
        { p with
          autoApplyAllowed := false
          blockedReason? := (retireBlockReason profile stored).map DreamBlockReason.ofRetireBlockReason
          applied := false }
      else
        { p with applied := true }
    | .promoteFromStaging =>
      if p.targetBankId?.isNone then
        { p with
          autoApplyAllowed := false
          blockedReason? := some .missingTargetBank
          applied := false }
      else
        { p with applied := true }

/-- Apply a list of `DreamProposal`s (`_apply_proposals` + `run_dream` `if not dry_run`). -/
def applyProposals
    (dryRun : Bool)
    (profile : BankProfile)
    (stored : ProfileConfig := {})
    (proposals : List DreamProposal) : List DreamProposal :=
  if dryRun then
    proposals
  else
    proposals.map (applyProposal false profile stored)

/-- Count of proposals with `applied = true`. -/
def appliedCount (proposals : List DreamProposal) : Nat :=
  (proposals.filter (fun p => p.applied)).length

end ProspectaSpec.Dream

end
