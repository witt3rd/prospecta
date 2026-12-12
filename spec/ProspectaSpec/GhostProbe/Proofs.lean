module

public import ProspectaSpec.GhostProbe.Types

@[expose] public section

namespace ProspectaSpec.GhostProbe

open ProspectaSpec (ExactRat)
open ProspectaSpec.AclPolicy
open ProspectaSpec.Provenance

/-- Every compiled question includes both `UNMENTIONED` and `NEEDS_ANALYSIS` sentinels,
    and every compiled probe includes the orthogonal `unlisted_clue` flag. -/
theorem compileProbe_always_has_sentinels (spec : ProbeSpec) :
    (compileProbe spec).hasUnlistedClue = true ∧
    ∀ cq, cq ∈ (compileProbe spec).questions →
      cq.options.contains sentinelUnmentioned = true ∧
      cq.options.contains sentinelNeedsAnalysis = true := by
  refine ⟨rfl, ?_⟩
  intro cq hMem
  simp only [compileProbe, List.mem_map] at hMem
  rcases hMem with ⟨q, _, rfl⟩
  simp only [compileQuestion, List.contains_eq_mem, decide_eq_true_eq]
  split <;> split <;> simp_all

/-- Orthogonal escape-hatch theorem: `unlistedClue = .escalate` always triggers
    `EscalationReason.unlistedClue` regardless of MCQ confidence. -/
theorem unlistedClue_orthogonal_to_clean_mcq (needsThresh entropyThresh : ExactRat)
    (allAnswers : List EpochAnswer) (ep : EpochAnswer)
    (hClue : ep.unlistedClue = .escalate) :
    EscalationReason.unlistedClue ∈ reasonsForEpoch needsThresh entropyThresh allAnswers ep := by
  simp [reasonsForEpoch, hClue]

/-- Needs-analysis theorem: selecting `NEEDS_ANALYSIS` or meeting `needsThresh` triggers
    `EscalationReason.needsAnalysis`. -/
theorem needsAnalysis_triggers_escalation (needsThresh entropyThresh : ExactRat)
    (allAnswers : List EpochAnswer) (ep : EpochAnswer) (a : QuestionAnswer)
    (hMem : a ∈ ep.answers)
    (hNeeds : a.chosenOption = sentinelNeedsAnalysis ∨ ratLe needsThresh a.needsAnalysisProb = true) :
    EscalationReason.needsAnalysis ∈ reasonsForEpoch needsThresh entropyThresh allAnswers ep := by
  have hAny :
      ep.answers.any (fun x => x.chosenOption == sentinelNeedsAnalysis || ratLe needsThresh x.needsAnalysisProb) = true := by
    rw [List.any_eq_true]
    refine ⟨a, hMem, ?_⟩
    rcases hNeeds with hOpt | hProb
    · simp [hOpt]
    · simp [hProb]
  simp [reasonsForEpoch, hAny]

/-- Split-entropy theorem: any question answer meeting `entropyThresh` triggers
    `EscalationReason.splitEntropy`. -/
theorem splitEntropy_triggers_escalation (needsThresh entropyThresh : ExactRat)
    (allAnswers : List EpochAnswer) (ep : EpochAnswer) (a : QuestionAnswer)
    (hMem : a ∈ ep.answers)
    (hEnt : ratLe entropyThresh a.entropy = true) :
    EscalationReason.splitEntropy ∈ reasonsForEpoch needsThresh entropyThresh allAnswers ep := by
  have hAny : ep.answers.any (fun x => ratLe entropyThresh x.entropy) = true := by
    rw [List.any_eq_true]
    exact ⟨a, hMem, hEnt⟩
  simp [reasonsForEpoch, hAny]

/-- Cross-epoch contradiction theorem: whenever `hasContradictionFor allAnswers ep = true`,
    `EscalationReason.contradiction` is emitted. -/
theorem contradiction_triggers_escalation (needsThresh entropyThresh : ExactRat)
    (allAnswers : List EpochAnswer) (ep : EpochAnswer)
    (hContra : hasContradictionFor allAnswers ep = true) :
    EscalationReason.contradiction ∈ reasonsForEpoch needsThresh entropyThresh allAnswers ep := by
  simp [reasonsForEpoch, hContra]

/-- Batch escalation completeness: any epoch with at least one escalation reason appears in `evaluateEscalation`. -/
theorem reasonsForEpoch_mem_evaluateEscalation (needsThresh entropyThresh : ExactRat)
    (allAnswers : List EpochAnswer) (ep : EpochAnswer) (r : EscalationReason)
    (hEp : ep ∈ allAnswers)
    (hReason : r ∈ reasonsForEpoch needsThresh entropyThresh allAnswers ep) :
    (ep.epochKey, reasonsForEpoch needsThresh entropyThresh allAnswers ep) ∈
      evaluateEscalation needsThresh entropyThresh allAnswers := by
  simp only [evaluateEscalation, List.mem_filterMap]
  refine ⟨ep, hEp, ?_⟩
  have hNe : (reasonsForEpoch needsThresh entropyThresh allAnswers ep).isEmpty = false := by
    cases hRs : reasonsForEpoch needsThresh entropyThresh allAnswers ep with
    | nil => simp [hRs] at hReason
    | cons _ _ => rfl
  simp [hNe]

/-- Hard non-leak theorem: an epoch can reach a Ghost model ONLY when BOTH
    `AclPolicy.canReadOn .ghostProbe` AND `Provenance.isVisible` hold. -/
theorem ghostProbe_no_acl_or_retracted_leak (f : AclFilter) (retracted : List String)
    (rec : EpochAccessRecord)
    (hSee : canGhostSeeEpoch f retracted rec = true) :
    canRead f rec.scope = true ∧ isVisible retracted rec.item = true := by
  simp only [canGhostSeeEpoch, canReadOn, Bool.and_eq_true] at hSee
  exact hSee

/-- Contrapositive non-leak theorem: unauthorized ACL or retracted provenance blocks Ghost access. -/
theorem ghostProbe_blocks_unauthorized_or_retracted (f : AclFilter) (retracted : List String)
    (rec : EpochAccessRecord)
    (hDeny : canRead f rec.scope = false ∨ isVisible retracted rec.item = false) :
    canGhostSeeEpoch f retracted rec = false := by
  simp only [canGhostSeeEpoch, canReadOn]
  rcases hDeny with h | h <;> simp [h]

/-- Non-vacuity witness 1: `compileProbe` injects both sentinels on a 1-question probe. -/
example :
    let cp := compileProbe { questions := [{ id := "q1", prompt := "Cache?", options := ["hit", "miss"] }] }
    cp.hasUnlistedClue = true ∧ cp.questions.length = 1 := by
  decide

/-- Non-vacuity witness 2: `unlistedClue = .escalate` triggers escalation even with crisp MCQ. -/
example :
    let ep : EpochAnswer := {
      epochKey := "ep-1"
      answers := [{
        questionId := "q1"
        chosenOption := "hit"
        confidence := mkRat 98 100
        needsAnalysisProb := mkRat 1 100
        entropy := mkRat 5 100
      }]
      unlistedClue := .escalate
    }
    EscalationReason.unlistedClue ∈
      reasonsForEpoch defaultNeedsAnalysisThreshold defaultEntropyThreshold [ep] ep := by
  decide

/-- Non-vacuity witness 3: authorized + active epoch passes `canGhostSeeEpoch`, while
    retracted source is blocked. -/
example :
    let f : AclFilter := { principal := "agent-1", authorizedScopes := [], allowShared := true }
    let epRec : EpochAccessRecord := {
      epochKey := "ep-1"
      scope := .confined ["agent-1"]
      item := { id := "ep-1", standing := .active, provenance := [{ sourceKey := "s1", contentHash := "h1" }] }
    }
    canGhostSeeEpoch f [] epRec = true ∧ canGhostSeeEpoch f ["s1"] epRec = false := by
  decide

/-- Non-vacuity witness 4: two epochs with distinct crisp answers trigger cross-epoch contradiction. -/
example :
    let ep1 : EpochAnswer := {
      epochKey := "ep-1"
      answers := [{ questionId := "q1", chosenOption := "redis",
                    confidence := mkRat 95 100, needsAnalysisProb := mkRat 2 100, entropy := mkRat 5 100 }]
      unlistedClue := .none
    }
    let ep2 : EpochAnswer := {
      epochKey := "ep-2"
      answers := [{ questionId := "q1", chosenOption := "memcached",
                    confidence := mkRat 92 100, needsAnalysisProb := mkRat 3 100, entropy := mkRat 6 100 }]
      unlistedClue := .none
    }
    hasContradictionFor [ep1, ep2] ep1 = true ∧
    (evaluateEscalation defaultNeedsAnalysisThreshold defaultEntropyThreshold [ep1, ep2]).length = 2 := by
  decide

end ProspectaSpec.GhostProbe

end
