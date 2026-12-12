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

/-- Cross-epoch contradiction theorem: whenever `hasContradictionFor allAnswers ep = true`,
    `EscalationReason.contradiction` is emitted. -/
theorem contradiction_triggers_escalation (needsThresh entropyThresh : ExactRat)
    (allAnswers : List EpochAnswer) (ep : EpochAnswer)
    (hContra : hasContradictionFor allAnswers ep = true) :
    EscalationReason.contradiction ∈ reasonsForEpoch needsThresh entropyThresh allAnswers ep := by
  simp [reasonsForEpoch, hContra]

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

end ProspectaSpec.GhostProbe

end
