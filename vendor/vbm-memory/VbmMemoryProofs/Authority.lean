module
public import VbmMemory.Authority

/-! README, Authority: positive ownership and exact delegation under current policy. -/
namespace VbmAuthority.Policy
@[expose] public section
variable {R O : Type} [DecidableEq R] [DecidableEq O]
  (p : Policy R O) (a b : Principal) (r : R) (o : O)

theorem owner_allowed (h : p.owner r = some a) : p.allows a r o = true := by
  simp [allows, h]

theorem unknown_denied (h : p.owner r = none) : p.allows a r o = false := by
  simp [allows, h]

theorem nonowner_cannot_delegate (h : p.owner r ≠ some a) :
    p.issue a b r o = none ∧ p.revoke a b r o = none := by
  simp [issue, revoke, guard, h]

/-- A change of authority is confined to the named principal, key and operation. -/
theorem issue_exact (q : Policy R O) (h : p.issue a b r o = some q)
    (actor : Principal) (key : R) (op : O) :
    p.owner r = some a ∧ q.owner = p.owner ∧
    (q.allows actor key op = true ↔ p.allows actor key op = true ∨
      (actor = b ∧ key = r ∧ op = o)) := by
  by_cases ha : p.owner r = some a
  · simp [issue, guard, ha] at h
    subst q
    cases hk : p.owner key <;> simp [allows, hk, ha, List.mem_insert_iff] <;> grind
  · rw [(nonowner_cannot_delegate p a b r o ha).1] at h
    contradiction

/-- Revocation cancels the named delegation only. Direct ownership survives. -/
theorem revoke_exact (q : Policy R O) (h : p.revoke a b r o = some q)
    (actor : Principal) (key : R) (op : O) :
    p.owner r = some a ∧ q.owner = p.owner ∧
    (q.allows actor key op = true ↔ p.allows actor key op = true ∧
      ((actor = b ∧ key = r ∧ op = o) → actor = a)) := by
  by_cases ha : p.owner r = some a
  · simp [revoke, guard, ha] at h
    subst q
    cases hk : p.owner key <;> simp [allows, hk, ha] <;> grind
  · rw [(nonowner_cannot_delegate p a b r o ha).2] at h
    contradiction

private def sample : Policy Nat Nat := ⟨fun k => if k == 1 then some (.agent 7) else none, []⟩
example : sample.owner 1 = some (.agent 7) ∧ sample.owner 2 = none ∧
    sample.owner 1 ≠ some (.user 7) := by decide
example : (do
    let q ← sample.issue (.agent 7) (.user 7) 1 0
    let t ← q.revoke (.agent 7) (.user 7) 1 0
    return (q.allows (.user 7) 1 0, q.allows (.user 7) 1 1, t.allows (.user 7) 1 0,
      t.allows (.agent 7) 1 0)) = some (true,false,false,true) := by decide

end
end VbmAuthority.Policy
