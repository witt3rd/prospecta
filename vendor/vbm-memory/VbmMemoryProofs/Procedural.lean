module

public import VbmMemory.Procedural

/-!
# `VbmMemoryProofs.Procedural`: Proofs of CoW sibling isolation & 4-gate promotion
-/

namespace VbmMemory.Procedural

@[expose] public section

theorem lawSiblingIsolated : LawSiblingIsolated := by
  intro st pidA pidB d
  constructor
  · rfl
  · intro hne
    unfold effectiveOverlay learnLocal
    have hbeq : (pidB == pidA) = false := beq_false_of_ne hne
    simp [hbeq]

theorem lawPromoteEnforcesFourGates : LawPromoteEnforcesFourGates := by
  intro st ev base' hprom
  unfold promoteProcedure at hprom
  split at hprom
  · rename_i hall
    unfold promotionAllowed at hall
    simp only [Bool.and_eq_true] at hall
    have hsan : ev.delta.isSanitized = true := hall.1.1.1
    have hfloor : impactFloorPreserved ev.baseReserved ev.candidateReserved
        ev.baseFloor ev.candidateFloor ev.hasBypass = true := hall.1.1.2
    have hhold : holdoutGatePassed ev.holdout = true := hall.1.2
    have hgrant : grantDecisionGatePassed ev.grantDecision = true := hall.2
    refine ⟨?_, hfloor, hhold, hgrant⟩
    intro ps hmem
    unfold ProceduralDelta.isSanitized at hsan
    rw [List.all_eq_true] at hsan
    have h := hsan (.confined ps) hmem
    cases h
  · cases hprom

/-! ## Non-vacuity witness -/

example :
    let delta : ProceduralDelta := {
      deltaId := 2, projectId := 5, kind := .skill,
      sourceScopes := [.project 5], contentHash := 20
    }
    let ev : PromotionEvidence := {
      delta := delta,
      baseReserved := [1, 2],
      candidateReserved := [1, 2, 3],
      baseFloor := .medium,
      candidateFloor := .serious,
      hasBypass := false,
      holdout := {
        metadataComplete := true, factRecorded := true, matchesStored := true,
        hashMatches := true, passed := true, holdoutCount := 10, failedCases := 0
      },
      grantDecision := {
        metadataComplete := true, factRecorded := true, authorizedDecider := true,
        matchesStored := true, approved := true, revoked := false,
        overlayMatches := true, hashMatches := true, targetScopeMatches := true
      }
    }
    promotionAllowed ev = true := by
  decide

end

end VbmMemory.Procedural
