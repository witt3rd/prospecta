module
public import ProspectaSpec.Dream.Input
public import ProspectaSpec.Dream.Run

namespace ProspectaSpec.Dream.Authority
open LeanJson
@[expose] public section

/-- Decision 0002: “A schedule, a permissive profile, a high similarity score or
    the passage of time is not consent.” The host supplies an independent ceiling;
    a request may select a bank but cannot construct grants. A merge includes its
    duplicate feedback, a promotion its source feedback, never unrelated retirement. -/
inductive Action where
  | merge
  | retire
  | promote (destination : String)
  deriving DecidableEq

abbrev Grants := List (String × Action)

def entry : Value → Option (String × Action)
  | .arr [.str src, .str "merge"] => do
      guard (SourceContract.isValidBankId src)
      return (src, .merge)
  | .arr [.str src, .str "retire"] => do
      guard (SourceContract.isValidBankId src)
      return (src, .retire)
  | .arr [.str src, .str "promote_from_staging", .str dst] => do
      guard (SourceContract.isValidBankId src && SourceContract.isValidBankId dst && src != dst)
      return (src, .promote dst)
  | _ => none

/-- One malformed grant invalidates the entire setting. No wildcard or default. -/
def decode (raw : String) : Grants := Id.run do
  let .ok (.arr entries) := parseFast raw.toUTF8 | return []
  return (entries.mapM entry).getD []

def allows (grants : Grants) (bank : String) (p : DreamProposal) : Bool :=
  if !p.applied then true else
  p.bankId == bank && match p.kind with
    | .merge => decide ((bank, Action.merge) ∈ grants)
    | .retire => decide ((bank, Action.retire) ∈ grants)
    | .promoteFromStaging => match p.targetBankId? with
      | none => false
      | some dst => decide ((bank, Action.promote dst) ∈ grants)

def covers (grants : Grants) (bank : String) (items : List Run.Item) : Bool :=
  items.all fun i => allows grants bank i.decision

/-- Roadmap P01: “test merge, retirement, promotion and target-bank effects
    separately.” Every applied item in a passing batch must have the exact
    source and action grant. The destination is the one used by Run.effects,
    including when it came from the stored profile rather than request JSON. -/
theorem exact_scope (g : Grants) (src : String) (items : List Run.Item) (i : Run.Item)
    (pass : covers g src items = true) (mem : i ∈ items) (applied : i.decision.applied = true) :
    i.decision.bankId = src ∧ match i.decision.kind with
      | .merge => (src, Action.merge) ∈ g
      | .retire => (src, Action.retire) ∈ g
      | .promoteFromStaging => ∃ dst, i.decision.targetBankId? = some dst ∧ (src, Action.promote dst) ∈ g := by
  have h := List.all_eq_true.mp pass i mem
  cases hk : i.decision.kind <;> cases ht : i.decision.targetBankId? <;>
    simp [allows, applied, hk, ht] at h ⊢ <;> exact h

def witnessItem : Run.Item :=
  ⟨{kind := .promoteFromStaging, bankId := "inbox", targetBankId? := some "kept",
    dryRun := false, applied := true}, default, none⟩

example : covers [("inbox", .promote "kept")] "inbox" [witnessItem] = true ∧
    witnessItem ∈ [witnessItem] ∧ witnessItem.decision.applied = true := by
  exact ⟨by decide, by simp, rfl⟩
example : covers [("inbox", .promote "elsewhere")] "inbox" [witnessItem] = false := by decide

end
end ProspectaSpec.Dream.Authority
