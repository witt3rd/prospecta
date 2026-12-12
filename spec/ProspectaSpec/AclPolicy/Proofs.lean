module

public import ProspectaSpec.AclPolicy.Types

@[expose] public section

namespace ProspectaSpec.AclPolicy

theorem canRead_channel_invariant (ch1 ch2 : AccessChannel) (f : AclFilter) (sc : VisibilityScope) :
    canReadOn ch1 f sc = canReadOn ch2 f sc := rfl

/-- Left monotonicity of `strictScopeMeet` for callers where `shared` is top-of-lattice (`allowShared = true`). -/
theorem strictScopeMeet_monotone_left (f : AclFilter) (s1 s2 : VisibilityScope)
    (hShared : f.allowShared = true)
    (h : canRead f (strictScopeMeet s1 s2) = true) :
    canRead f s1 = true := by
  cases s1 with
  | confined ps1 =>
    cases s2 with
    | confined ps2 =>
      simp only [strictScopeMeet, canRead, List.contains_eq_mem, decide_eq_true_eq, List.mem_filter] at h ⊢
      exact h.1
    | «scoped» sid2 => simp [strictScopeMeet, canRead] at h
    | shared => simpa [strictScopeMeet, canRead] using h
  | «scoped» sid1 =>
    cases s2 with
    | confined ps2 => simp [strictScopeMeet, canRead] at h
    | «scoped» sid2 =>
      unfold strictScopeMeet at h
      by_cases heq : sid1 == sid2
      · simp [heq] at h; exact h
      · simp [heq, canRead] at h
    | shared => simpa [strictScopeMeet, canRead] using h
  | shared =>
    simpa [canRead] using hShared

/-- Right monotonicity of `strictScopeMeet` for callers where `shared` is top-of-lattice (`allowShared = true`). -/
theorem strictScopeMeet_monotone_right (f : AclFilter) (s1 s2 : VisibilityScope)
    (hShared : f.allowShared = true)
    (h : canRead f (strictScopeMeet s1 s2) = true) :
    canRead f s2 = true := by
  cases s2 with
  | confined ps2 =>
    cases s1 with
    | confined ps1 =>
      simp only [strictScopeMeet, canRead, List.contains_eq_mem, decide_eq_true_eq, List.mem_filter] at h ⊢
      exact h.2
    | «scoped» sid1 => simp [strictScopeMeet, canRead] at h
    | shared => simpa [strictScopeMeet, canRead] using h
  | «scoped» sid2 =>
    cases s1 with
    | confined ps1 => simp [strictScopeMeet, canRead] at h
    | «scoped» sid1 =>
      unfold strictScopeMeet at h
      by_cases heq : sid1 == sid2
      · have h' : sid1 = sid2 := eq_of_beq heq
        subst h'
        simp at h
        exact h
      · simp [heq, canRead] at h
    | shared => simpa [strictScopeMeet, canRead] using h
  | shared =>
    simpa [canRead] using hShared

/-- Non-vacuity witness: confined scope denies unlisted principals. -/
example :
    let f : AclFilter := { principal := "bob", authorizedScopes := ["proj-1"], allowShared := true }
    canRead f (.confined ["alice"]) = false := by
  decide

/-- Non-vacuity witness: strictScopeMeet preserves authorized intersection and satisfies monotonicity. -/
example :
    let f : AclFilter := { principal := "alice", authorizedScopes := ["proj-1"], allowShared := true }
    canRead f (strictScopeMeet (.confined ["alice", "carol"]) (.confined ["alice", "bob"])) = true ∧
    canRead f (strictScopeMeet (.confined ["alice"]) (.scoped "proj-1")) = false := by
  decide

/-- Ghost probe channel enforces the exact same unified ACL gate as every other channel. -/
theorem ghostProbe_uses_unified_gate (f : AclFilter) (sc : VisibilityScope) :
    canReadOn .ghostProbe f sc = canRead f sc := rfl

/-- Non-vacuity witness: confined epoch is blocked on `.ghostProbe` for unauthorized caller. -/
example :
    canReadOn .ghostProbe
      { principal := "agent-b", authorizedScopes := [], allowShared := true }
      (.confined ["agent-a"]) = false := by
  decide

end ProspectaSpec.AclPolicy

end
