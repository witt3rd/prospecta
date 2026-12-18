module

public import VbmMemory.Privacy

/-!
# `VbmMemoryProofs.Privacy`: Proofs of grant-scoped privacy & non-interference
-/

namespace VbmMemory.Privacy

private theorem directReadAllowed_confined_false (members : Nat → List Principal)
    (p : Principal) (ps : List Principal) (hnot : ps.contains p = false) :
    directReadAllowed members p (.confined ps) = false := by
  cases p
  · exact hnot
  · exact hnot
  · rfl

private theorem hasGrantFor_confined_false (hasFact : FactKey → Bool) (grants : List Grant)
    (p : Principal) (ps : List Principal) (hno : NoConfinedGrant hasFact grants p ps) :
    hasGrantFor hasFact grants p (.confined ps) = false := by
  unfold hasGrantFor
  cases h : grants.any (fun g => g.isActive hasFact && g.fromScope == .confined ps && g.grantee == p)
  · rfl
  · exfalso
    rw [List.any_eq_true] at h
    rcases h with ⟨g, hmem, hcond⟩
    simp only [Bool.and_eq_true, beq_iff_eq] at hcond
    exact hno g hmem hcond.1.1 hcond.1.2 hcond.2

private theorem canRead_confined_false (hasFact : FactKey → Bool) (members : Nat → List Principal)
    (grants : List Grant) (p : Principal) (ps : List Principal)
    (hnot : ps.contains p = false) (hno : NoConfinedGrant hasFact grants p ps) :
    canRead hasFact members grants p (.confined ps) = false := by
  unfold canRead
  rw [directReadAllowed_confined_false members p ps hnot,
      hasGrantFor_confined_false hasFact grants p ps hno]
  rfl

private theorem filter_eq_filter_of_false_on_confined
    (pred : MemoryItem → Bool) (ps : List Principal)
    (hpred : ∀ item, item.scope = .confined ps → pred item = false) :
    ∀ xs : List MemoryItem,
      xs.filter pred = (xs.filter (fun item => item.scope != .confined ps)).filter pred
  | [] => rfl
  | x :: xs => by
      by_cases hx : x.scope = .confined ps
      · have hp : pred x = false := hpred x hx
        have hbeq : (x.scope != .confined ps) = false := by simp [hx]
        simp [List.filter, hp, hbeq, filter_eq_filter_of_false_on_confined pred ps hpred xs]
      · have hne : (x.scope != .confined ps) = true := bne_iff_ne.mpr hx
        simp [List.filter, hne, filter_eq_filter_of_false_on_confined pred ps hpred xs]

@[expose] public section

theorem lawMemoryNonInterference : LawMemoryNonInterference := by
  intro ch hasFact members grants p ps xs ys hnot hno hagree
  unfold channelView
  have hfalse : ∀ item : MemoryItem, item.scope = .confined ps →
      canRead hasFact members grants p item.scope = false := by
    intro item hsc
    rw [hsc]
    exact canRead_confined_false hasFact members grants p ps hnot hno
  rw [filter_eq_filter_of_false_on_confined (fun item => canRead hasFact members grants p item.scope) ps hfalse xs]
  rw [filter_eq_filter_of_false_on_confined (fun item => canRead hasFact members grants p item.scope) ps hfalse ys]
  rw [hagree]

theorem lawConfinedNoLeak : LawConfinedNoLeak := by
  intro ch hasFact members grants p ps items item hmem hsc hnot
  unfold channelView at hmem
  rw [List.mem_filter] at hmem
  have hcan : canRead hasFact members grants p (.confined ps) = true := by
    rw [← hsc]; exact hmem.2
  unfold canRead at hcan
  rw [directReadAllowed_confined_false members p ps hnot, Bool.false_or] at hcan
  unfold hasGrantFor at hcan
  rw [List.any_eq_true] at hcan
  rcases hcan with ⟨g, hgmem, hcond⟩
  simp only [Bool.and_eq_true, beq_iff_eq, Grant.isActive, Bool.not_eq_true'] at hcond
  exact ⟨g, hgmem, hcond.1.1.1, hcond.1.1.2, hcond.1.2, hcond.2⟩

theorem lawPluginOnlyTenant : LawPluginOnlyTenant := by
  intro ch hasFact members pid items item hmem
  unfold channelView at hmem
  rw [List.mem_filter] at hmem
  have hcan := hmem.2
  unfold canRead hasGrantFor at hcan
  simp only [List.any_nil, Bool.or_false] at hcan
  cases hsc : item.scope with
  | confined ps => simp [hsc, directReadAllowed] at hcan
  | project id => simp [hsc, directReadAllowed] at hcan
  | tenant => rfl

theorem lawRevokedOrUnrecordedInactive : LawRevokedOrUnrecordedInactive := by
  intro g hasFact
  constructor
  · intro hrev
    simp [Grant.isActive, hrev]
  · intro hno
    simp [Grant.isActive, hno]

/-! ## Non-vacuity witness -/

example :
    canRead (fun k => k == 1) (fun _ => []) [] (.plugin 7) .tenant = true ∧
    canRead (fun k => k == 1) (fun _ => []) [] (.plugin 7) (.confined [.user 1]) = false := by
  decide

end

end VbmMemory.Privacy
