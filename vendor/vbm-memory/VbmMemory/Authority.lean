module

/-! Authority for one operation on one resource. No memory types or I/O.
The trusted host resolves identity and supplies the current policy snapshot.
Incubating: candidate vbm-authority. -/
namespace VbmAuthority
@[expose] public section

inductive Principal where
  | user (id : Nat)
  | agent (id : Nat)
  | plugin (id : Nat)
  deriving DecidableEq, Repr

/-- Actor comes from the execution boundary. Author is a claim, not a credential. -/
structure Attribution where
  actor : Principal
  author : Option Principal
  deriving DecidableEq, Repr

structure Grant (Resource Operation : Type) where
  issuer : Principal
  recipient : Principal
  resource : Resource
  operation : Operation
  deriving DecidableEq, Repr

structure Policy (Resource Operation : Type) where
  owner : Resource → Option Principal
  grants : List (Grant Resource Operation) := []

variable {R O : Type} [DecidableEq R] [DecidableEq O]

/-- Authority is evaluated now, against the current owner, not a past issuer. -/
def Policy.allows (p : Policy R O) (actor : Principal) (resource : R) (op : O) : Bool :=
  match p.owner resource with
  | none => false
  | some owner => actor == owner || p.grants.contains ⟨owner, actor, resource, op⟩

/-- Only ownership delegates. Revoking removes every copy of this exact grant.
An unsuccessful policy transition returns no replacement policy. -/
def Policy.issue (p : Policy R O) (actor recipient : Principal) (resource : R) (op : O) :
    Option (Policy R O) := do
  guard (p.owner resource == some actor)
  let grant := Grant.mk actor recipient resource op
  return { p with grants := p.grants.insert grant }

def Policy.revoke (p : Policy R O) (actor recipient : Principal) (resource : R) (op : O) :
    Option (Policy R O) := do
  guard (p.owner resource == some actor)
  let grant := Grant.mk actor recipient resource op
  return { p with grants := p.grants.filter (· != grant) }

end
end VbmAuthority
