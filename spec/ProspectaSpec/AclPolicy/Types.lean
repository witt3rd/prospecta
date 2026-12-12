module

@[expose] public section

namespace ProspectaSpec.AclPolicy

/-- Visibility scope attached to a memory document, chunk, entity, or link.
- `confined principals`: readable only by listed principals.
- `scoped scopeId`: readable only when `scopeId` is in the caller's authorized scopes.
- `shared`: readable by any caller with `allowShared = true`. -/
inductive VisibilityScope where
  | confined (principals : List String)
  | scoped (scopeId : String)
  | shared
  deriving DecidableEq, Repr, Inhabited

/-- The four memory access channels governed by the unified ACL gate. -/
inductive AccessChannel where
  | recall
  | dream
  | overlayPromotion
  | graphQuery
  | ghostProbe
  deriving DecidableEq, Repr, Inhabited

/-- Caller-supplied resolved ACL filter. -/
structure AclFilter where
  principal : String
  authorizedScopes : List String
  allowShared : Bool := true
  deriving DecidableEq, Repr, Inhabited

/-- Unified read authorization predicate across all memory channels. -/
def canRead (f : AclFilter) : VisibilityScope → Bool
  | .confined ps => ps.contains f.principal
  | .scoped sid => f.authorizedScopes.contains sid
  | .shared => f.allowShared

/-- Channel-indexed entry point proving every channel uses the exact same gate. -/
def canReadOn (_ch : AccessChannel) (f : AclFilter) (sc : VisibilityScope) : Bool :=
  canRead f sc

/-- Strict meet (most restrictive) visibility scope of two scopes.
For callers where `shared` is top-of-lattice (`allowShared = true`), never widens visibility beyond either operand. -/
def strictScopeMeet (s1 s2 : VisibilityScope) : VisibilityScope :=
  match s1, s2 with
  | .confined ps1, .confined ps2 =>
      .confined (ps1.filter fun p => ps2.contains p)
  | .confined _, .scoped _ => .confined []
  | .scoped _, .confined _ => .confined []
  | .confined ps, .shared => .confined ps
  | .shared, .confined ps => .confined ps
  | .scoped sid1, .scoped sid2 =>
      if sid1 == sid2 then .scoped sid1 else .confined []
  | .scoped sid, .shared => .scoped sid
  | .shared, .scoped sid => .scoped sid
  | .shared, .shared => .shared

end ProspectaSpec.AclPolicy

end
