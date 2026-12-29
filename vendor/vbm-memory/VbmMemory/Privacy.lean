module

public import VbmMemory.Authority

/-!
# `VbmMemory.Privacy`: Grant-Scoped Privacy & Non-Interference

Models a unified principal-scoped privacy and grant boundary governing all
four memory channels: Recall, Dreamtime consolidation, Copy-on-Write procedural
promotion, and Knowledge Graph extraction.

Confined conversations (`VisibilityScope.confined`) never cross boundaries into
another principal's view unless an explicit, unrevoked `Grant` recorded in the
fact store authorizes the flow.
-/

namespace VbmMemory.Privacy

@[expose] public section

/-- The same principals participate in ownership and visibility. -/
abbrev Principal := VbmAuthority.Principal

namespace Principal
export VbmAuthority.Principal (user agent plugin)
end Principal

/-- Visibility scope of a memory item.
- `confined ps`: private to the exact participant list `ps`.
- `project pid`: scoped to members of project `pid`.
- `tenant`: shared tenant commons. -/
inductive VisibilityScope where
  | confined (participants : List Principal)
  | project (projectId : Nat)
  | tenant
  deriving DecidableEq, Repr

/-- Identifier of an authorizing fact in an append-only fact store. -/
abbrev FactKey := Nat

/-- An explicit, recorded privacy grant authorizing flow from `fromScope` to
`grantee`, anchored by `factKey`. -/
structure Grant where
  fromScope : VisibilityScope
  toScope : VisibilityScope
  grantee : Principal
  factKey : FactKey
  revoked : Bool
  deriving DecidableEq, Repr

/-- A grant is active iff it is not revoked and its authorizing fact is
recorded (`hasFact g.factKey = true`). -/
def Grant.isActive (g : Grant) (hasFact : FactKey → Bool) : Bool :=
  !g.revoked && hasFact g.factKey

/-- A memory item carrying its visibility scope and payload identifier. -/
structure MemoryItem where
  id : Nat
  scope : VisibilityScope
  payload : Nat
  deriving DecidableEq, Repr

/-- The four memory channels governed by the single privacy gate. -/
inductive MemoryChannel where
  | recall
  | dreamtime
  | cowPromotion
  | graphExtraction
  deriving DecidableEq, Repr

/-- Direct read authorization without an explicit grant.
A plugin is admitted only to `.tenant`. -/
def directReadAllowed (members : Nat → List Principal) (p : Principal) : VisibilityScope → Bool
  | .confined ps =>
      match p with
      | .plugin _ => false
      | _ => ps.contains p
  | .project pid =>
      match p with
      | .plugin _ => false
      | _ => (members pid).contains p
  | .tenant => true

/-- Whether `grants` contains an active, recorded `Grant` authorizing `p` to
read `sc`. -/
def hasGrantFor (hasFact : FactKey → Bool) (grants : List Grant)
    (p : Principal) (sc : VisibilityScope) : Bool :=
  grants.any fun g => g.isActive hasFact && g.fromScope == sc && g.grantee == p

/-- Unified privacy gate: `p` can read `sc` iff directly authorized or backed
by an active recorded `Grant`. -/
def canRead (hasFact : FactKey → Bool) (members : Nat → List Principal)
    (grants : List Grant) (p : Principal) (sc : VisibilityScope) : Bool :=
  directReadAllowed members p sc || hasGrantFor hasFact grants p sc

/-- Observable memory view for principal `p` across any of the four memory
channels. All four channels pass through the same `canRead` gate. -/
def channelView (_ch : MemoryChannel) (hasFact : FactKey → Bool)
    (members : Nat → List Principal) (grants : List Grant)
    (p : Principal) (items : List MemoryItem) : List MemoryItem :=
  items.filter fun item => canRead hasFact members grants p item.scope

/-- Predicate stating that no active recorded `Grant` authorizes `p` to read
`VisibilityScope.confined ps`. -/
def NoConfinedGrant (hasFact : FactKey → Bool) (grants : List Grant)
    (p : Principal) (ps : List Principal) : Prop :=
  ∀ g, g ∈ grants → g.isActive hasFact = true → g.fromScope = .confined ps → g.grantee ≠ p

/-- Two memory lists agree on every item outside `VisibilityScope.confined ps`. -/
def AgreeOutsideConfined (ps : List Principal) (xs ys : List MemoryItem) : Prop :=
  xs.filter (fun item => item.scope != .confined ps) =
  ys.filter (fun item => item.scope != .confined ps)

/-! ## Laws (proofs live in `VbmMemoryProofs.Privacy`) -/

/-- **Non-Interference Across All Four Channels:**
For any channel, any principal `p` not in `ps`, and any store/grants with no
active recorded `Grant` from `confined ps` to `p`, the observable view
`channelView` is completely invariant under arbitrary mutations to `confined ps`
items. -/
def LawMemoryNonInterference : Prop :=
  ∀ (ch : MemoryChannel) (hasFact : FactKey → Bool) (members : Nat → List Principal)
    (grants : List Grant) (p : Principal) (ps : List Principal)
    (xs ys : List MemoryItem),
    ps.contains p = false →
    NoConfinedGrant hasFact grants p ps →
    AgreeOutsideConfined ps xs ys →
    channelView ch hasFact members grants p xs = channelView ch hasFact members grants p ys

/-- **Confined No-Leak:**
Any `confined ps` item appearing in `p`'s observable view when `p ∉ ps` must
be backed by an active, unrevoked `Grant` recorded in the fact store. -/
def LawConfinedNoLeak : Prop :=
  ∀ (ch : MemoryChannel) (hasFact : FactKey → Bool) (members : Nat → List Principal)
    (grants : List Grant) (p : Principal) (ps : List Principal)
    (items : List MemoryItem) (item : MemoryItem),
    item ∈ channelView ch hasFact members grants p items →
    item.scope = .confined ps →
    ps.contains p = false →
    ∃ g, g ∈ grants ∧ g.revoked = false ∧ hasFact g.factKey = true ∧
      g.fromScope = .confined ps ∧ g.grantee = p

/-- **Plugin Only Tenant:**
Without an explicit grant, a plugin principal is admitted only to `.tenant`
items, never to `.confined` or `.project` scopes. -/
def LawPluginOnlyTenant : Prop :=
  ∀ (ch : MemoryChannel) (hasFact : FactKey → Bool) (members : Nat → List Principal)
    (pid : Nat) (items : List MemoryItem) (item : MemoryItem),
    item ∈ channelView ch hasFact members [] (.plugin pid) items →
    item.scope = .tenant

/-- **Revoked or Unrecorded Grant Inactive:**
A revoked grant or a grant whose fact is absent from the store is never active. -/
def LawRevokedOrUnrecordedInactive : Prop :=
  ∀ (g : Grant) (hasFact : FactKey → Bool),
    (g.revoked = true → g.isActive hasFact = false) ∧
    (hasFact g.factKey = false → g.isActive hasFact = false)

end

end VbmMemory.Privacy
