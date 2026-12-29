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

/-! ## Resolution: exact release conditions, independent of bank ordering. -/

open Privacy

theorem no_snapshot (p id) : resolveProcedure p id none = .unavailable := rfl

theorem inherited_iff (p id) (s : ProcedureSnapshot) (b : BaseTemplate) :
    resolveProcedure p id (some s) = .inherited b ↔
    let read := canRead s.hasFact s.members s.grants p
    read (.project id) = true ∧ read s.baseScope = true ∧ s.head = none ∧ s.base = b := by
  rcases h : s.head with _ | ⟨parent, d⟩ <;> simp [resolveProcedure, h] <;> grind

theorem refined_iff (p id) (s : ProcedureSnapshot) (d : ProceduralDelta) :
    resolveProcedure p id (some s) = .refined d ↔
    let read := canRead s.hasFact s.members s.grants p
    read (.project id) = true ∧ read s.baseScope = true ∧ s.head = some (s.base, d) ∧
    d.projectId = id ∧ (∀ sc ∈ d.sourceScopes, read sc = true) ∧ d.kind = s.base.kind := by
  rcases h : s.head with _ | ⟨parent, actual⟩ <;> simp [resolveProcedure, h] <;> grind

/-- A conflict itself reveals the presence of a revision, so it requires access. -/
theorem conflict_iff (p id) (s : ProcedureSnapshot) (parent : BaseTemplate) (d : ProceduralDelta) :
    resolveProcedure p id (some {s with head := some (parent, d)}) = .conflict ↔
    let read := canRead s.hasFact s.members s.grants p
    read (.project id) = true ∧ read s.baseScope = true ∧ d.projectId = id ∧
    (∀ sc ∈ d.sourceScopes, read sc = true) ∧ ¬(parent = s.base ∧ d.kind = s.base.kind) := by
  simp [resolveProcedure]
  grind

theorem sibling_denied (p id) (s : ProcedureSnapshot) (parent : BaseTemplate)
    (d : ProceduralDelta) (h : d.projectId ≠ id) :
    resolveProcedure p id (some {s with head := some (parent, d)}) = .denied := by
  simp [resolveProcedure, h]

/-- Revoking the only grant cannot remove independent membership. For a
nonmember with no other grants it blocks both base and local release. -/
theorem revoked_only_grant (p id) (s : ProcedureSnapshot) (g : Grant)
    (h : directReadAllowed s.members p (.project id) = false) :
    resolveProcedure p id (some {s with grants := [{g with revoked := true}]}) = .denied := by
  simp [resolveProcedure, canRead, h, hasGrantFor, Grant.isActive]

/-! ## Non-vacuity witness -/

example :
    let b : BaseTemplate := ⟨1, .skill, 12, 42⟩
    let d : ProceduralDelta := ⟨3, 5, .skill, [.project 5], 43⟩
    let g : Grant := ⟨.project 5, .tenant, .agent 7, 9, false⟩
    let s : ProcedureSnapshot := ⟨b, .tenant, some (b, d), (· == 9), fun _ => [], [g]⟩
    let run := fun t => resolveProcedure (.agent 7) 5 (some t)
    run s = .refined d ∧ run {s with head := none} = .inherited b ∧
    run {s with base := {b with version := 13}} = .conflict ∧
    run {s with base := {b with contentHash := 44}} = .conflict ∧
    run {s with head := some (b, {d with projectId := 6})} = .denied ∧
    run {s with head := some (b, {d with sourceScopes := [.project 6]})} = .denied ∧
    run {s with baseScope := .project 6} = .denied ∧
    run {s with grants := [{g with revoked := true}]} = .denied ∧
    run {s with hasFact := fun _ => false} = .denied ∧
    resolveProcedure (.agent 7) 5 = .unavailable := by decide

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
