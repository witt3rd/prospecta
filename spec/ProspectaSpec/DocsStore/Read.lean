module
public import ProspectaSpec.DocsStore.Types

namespace ProspectaSpec.DocsStore.Read
@[expose] public section

/-- Stored revision facts, independent of the PostgreSQL tuple representation. -/
structure Facts where
  rev : Nat
  digest : String
  bytes : Nat
  metadata : String
  created : String

structure Step where
  facts : Facts
  delta : ReverseDelta

def valid (hash : String → String) (f : Facts) (s : String) : Bool :=
  s.utf8ByteSize == f.bytes && hash s == f.digest

/-- Consume the descending suffix fetched from the revision ledger. No revision
    can be skipped, and a later full replacement cannot mask an earlier bad step. -/
def replay (hash : String → String) (target : Nat) (f : Facts) (s : String) :
    List Step → Except DocError (Facts × String)
  | [] =>
    if f.rev != target then .error (.documentNotFound (some target))
    else if valid hash f s then .ok (f, s) else .error (.integrityMismatch f.rev)
  | step :: rest =>
    if step.facts.rev + 1 != f.rev then .error (.documentNotFound (some target))
    else if valid hash f s then replay hash target step.facts (applyReverseDelta s step.delta) rest
    else .error (.integrityMismatch f.rev)

theorem replay_verified (hash : String → String) (target : Nat) (f : Facts) (s : String)
    (steps : List Step) (result : Facts) (text : String)
    (ok : replay hash target f s steps = .ok (result, text)) :
    result.rev = target ∧ text.utf8ByteSize = result.bytes ∧ hash text = result.digest ∧
    f.rev = target + steps.length := by
  induction steps generalizing f s with
  | nil =>
    simp [replay, valid] at ok
    split at ok <;> simp_all
    split at ok <;> simp_all
  | cons step rest ih =>
    simp only [replay] at ok
    split at ok
    · contradiction
    · rename_i h
      split at ok
      · have ⟨hr, hs, hd, hn⟩ := ih _ _ ok
        simp at h
        exact ⟨hr, hs, hd, by simp; omega⟩
      · contradiction

example : replay id 1 ⟨1, "x", 1, "{}", ""⟩ "x" [] =
    .ok (⟨1, "x", 1, "{}", ""⟩, "x") := by rfl
end
end ProspectaSpec.DocsStore.Read
