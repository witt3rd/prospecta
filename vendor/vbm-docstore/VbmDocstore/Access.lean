module
public import VbmMemory.Authority
public import VbmDocstore.Store

/-! docs/spec.md, Actor boundary. The caller authenticates the actor and binds
trusted policy. Never derive either from the submitted document or its author. -/
namespace VbmDocstore.Access
open VbmAuthority
@[expose] public section

abbrev Key := VbmMemory.Scope × DocId
inductive Operation where
  | read | write
  deriving DecidableEq, Repr
abbrev Rules := Policy Key Operation

inductive Failure where
  | denied
  | storage (reason : Refusal)
  deriving DecidableEq, Repr

structure Receipt where
  revision : Rev
  attribution : Attribution
  deriving DecidableEq, Repr

def read (rules : Rules) (actor : Principal) (s : Store) (key : Key) (rev : Rev) :
    Except Failure Content :=
  if rules.allows actor key .read then
    (getRev s key.1 key.2 rev).mapError Failure.storage
  else .error .denied

/-- Check before CAS: denial must not disclose the current revision. -/
def write (rules : Rules) (actor : Principal) (s : Store) (key : Key) (expected : Rev)
    (bytes : Content) (author : Option Principal) : Store × Except Failure Receipt :=
  if rules.allows actor key .write then
    match put s key.1 key.2 expected bytes with
    | .ok (next, rev) => (next, .ok ⟨rev, ⟨actor, author⟩⟩)
    | .error reason => (s, .error (.storage reason))
  else (s, .error .denied)

end
end VbmDocstore.Access
