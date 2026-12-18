module
public import ProspectaSpec.Engine.Commands

namespace ProspectaSpec.Engine.Banks
open ProfilePolicy
public section

/- `prospecta/memory.py:Memory.create_bank` at 36cc3ca: "A bank that exists is never changed".
   Scope: the dimension-check continuation, including the concurrent insert
   loser. Assume libpq returned the one canonical decimal dimension. No
   continuation (including DDL) can run in the mismatched branch. -/
theorem mismatch_stops (bank : String) (expected actual : Nat) (next : Program)
    (h : actual ≠ expected) :
    checkDimension bank expected actual next =
      .done (failure s!"Bank '{bank}' exists with embedding_dim={actual}, refusing to recreate with embedding_dim={expected}" 409) := by
  simp [checkDimension, h]

example (next : Program) : checkDimension "trial" 3 3 next = next := rfl

/-- `ProfilePolicy.ValidationError.livedExperienceAutoRetire`:
    "lived_experience banks cannot enable auto_retire". A profile-only
    update must not import a true override from the previous profile. -/
theorem inherited_auto_retire_rejected (bank : String) (old : BankProfile) (cfg : ProfileConfig)
    (h : cfg.autoRetire = some true) :
    resolve ⟨bank, some .livedExperience, none⟩ old cfg = .error .livedExperienceAutoRetire := by
  simp [resolve, validateProfileConfig, h, show (BankProfile.livedExperience == .livedExperience) = true from rfl]
  rfl

example : resolve ⟨"trial", some .livedExperience, none⟩ .taskDomain { autoRetire := some true }
    = .error .livedExperienceAutoRetire := by rfl
example : resolve ⟨"trial", some .livedExperience, some {}⟩ .taskDomain { autoRetire := some true }
    = .ok (.livedExperience, {}) := by rfl

-- Explicit caller dimensions bypass probing, even without a provider.
theorem explicit_no_probe (env : Environment) (n : Nat) (h : 0 < n) (next : Nat → Program) :
    withDimension env (some n) "unavailable" next = next n := by simp [withDimension, h]

end
end ProspectaSpec.Engine.Banks
