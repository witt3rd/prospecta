module

public import VbmMemory.Privacy

/-!
# `VbmMemory.Procedural`: Copy-on-Write Procedural Learning & 4-Gate Promotion

Workers inherit immutable base `policy` and `skill` templates and accumulate
local procedural refinements per project as Copy-on-Write (CoW) overlays. Local
learning never mutates the base template or sibling projects.

Promoting a local refinement to shared scope requires all four gates:
1. Private-reference sanitization (no `.confined` scope references).
2. Impact-floor preservation (all base reserved classes retained, floor not
   lowered, no bypass directive).
3. Passing the sealed holdout evaluation suite (`holdoutGatePassed`).
4. An explicit, active recorded `Grant` and approved decision (`grantDecisionGatePassed`).
-/

namespace VbmMemory.Procedural

@[expose] public section

/-- Which procedural artifact a template or delta governs. -/
inductive TemplateKind where
  | policy
  | skill
  deriving DecidableEq, Repr

/-- Immutable base template (`policy` or `skill`) for a role. -/
structure BaseTemplate where
  roleId : Nat
  kind : TemplateKind
  version : Nat
  contentHash : Nat
  deriving DecidableEq, Repr

/-- A local procedural refinement learned inside one project. -/
structure ProceduralDelta where
  deltaId : Nat
  projectId : Nat
  kind : TemplateKind
  sourceScopes : List VbmMemory.Privacy.VisibilityScope
  contentHash : Nat
  deriving DecidableEq, Repr

/-- Gate 1: Sanitization check — no source scope is `VisibilityScope.confined`. -/
def ProceduralDelta.isSanitized (d : ProceduralDelta) : Bool :=
  d.sourceScopes.all fun sc =>
    match sc with
    | .confined _ => false
    | .project _ => true
    | .tenant => true

/-- Copy-on-Write procedural state: one immutable `base` template plus
per-project local overlays. -/
structure CoWState where
  base : BaseTemplate
  overlays : Nat → List ProceduralDelta

/-- Effective local overlay for `projectId`. -/
def effectiveOverlay (st : CoWState) (projectId : Nat) : List ProceduralDelta :=
  st.overlays projectId

/-- Apply a local learning step to `projectId`. Leaves `base` and every sibling
project's overlay untouched. -/
def learnLocal (st : CoWState) (projectId : Nat) (d : ProceduralDelta) : CoWState :=
  { st with
    overlays := fun pid =>
      if pid == projectId then st.overlays pid ++ [d] else st.overlays pid }

/-- One verified read snapshot for a single template identity. The caller binds
that identity, current authority and complete source scopes to the same read.
`head = none` certifies absence; missing evidence or ambiguous heads must instead
be passed as no snapshot. A head identifies one materialized local revision,
not a list of edits to concatenate. Its recorded parent is not the current base. -/
structure ProcedureSnapshot where
  base : BaseTemplate
  baseScope : Privacy.VisibilityScope
  head : Option (BaseTemplate × ProceduralDelta)
  hasFact : Privacy.FactKey → Bool
  members : Nat → List Privacy.Principal
  grants : List Privacy.Grant

inductive Resolution where
  | inherited (base : BaseTemplate)
  | refined (revision : ProceduralDelta)
  | conflict
  | denied
  | unavailable
  deriving DecidableEq, Repr

/-- Local inheritance only, never promotion. Require access to the project and
base even to distinguish absence. Check source access before reporting a stale
parent. Equality includes role, kind, version and content identity. -/
def resolveProcedure (reader : Privacy.Principal) (projectId : Nat)
    (snapshot : Option ProcedureSnapshot := none) : Resolution :=
  match snapshot with
  | none => .unavailable
  | some s =>
    let read := Privacy.canRead s.hasFact s.members s.grants reader
    if read (.project projectId) && read s.baseScope then
      match s.head with
      | none => .inherited s.base
      | some (parent, d) =>
        if d.projectId == projectId && d.sourceScopes.all read then
          if parent = s.base ∧ d.kind = s.base.kind then .refined d else .conflict
        else .denied
    else .denied

/-- Monotonic impact floor levels for Gate 2. -/
inductive ImpactLevel where
  | low
  | medium
  | serious
  | high
  deriving DecidableEq, Repr

/-- Numeric rank of `ImpactLevel`. -/
def ImpactLevel.rank : ImpactLevel → Nat
  | .low => 0
  | .medium => 1
  | .serious => 2
  | .high => 3

/-- Gate 2: candidate retains every reserved class in `baseReserved`, does not
lower `impactFloor`, and contains no floor-bypass directive. -/
def impactFloorPreserved (baseReserved candidateReserved : List Nat)
    (baseFloor candidateFloor : ImpactLevel) (hasBypass : Bool) : Bool :=
  baseReserved.all (fun c => candidateReserved.contains c) &&
  decide (baseFloor.rank ≤ candidateFloor.rank) &&
  !hasBypass

/-- Gate 3: holdout evaluation check inputs. -/
structure HoldoutCheck where
  metadataComplete : Bool
  factRecorded : Bool
  matchesStored : Bool
  hashMatches : Bool
  passed : Bool
  holdoutCount : Nat
  failedCases : Nat
  deriving DecidableEq, Repr

/-- Gate 3 predicate: sealed holdout suite passed with zero failed cases. -/
def holdoutGatePassed (h : HoldoutCheck) : Bool :=
  h.metadataComplete &&
  h.factRecorded &&
  h.matchesStored &&
  h.hashMatches &&
  h.passed &&
  decide (0 < h.holdoutCount) &&
  decide (h.failedCases == 0)

/-- Gate 4: grant & decision check inputs. -/
structure GrantDecisionCheck where
  metadataComplete : Bool
  factRecorded : Bool
  authorizedDecider : Bool
  matchesStored : Bool
  approved : Bool
  revoked : Bool
  overlayMatches : Bool
  hashMatches : Bool
  targetScopeMatches : Bool
  deriving DecidableEq, Repr

/-- Gate 4 predicate: active, unrevoked, approved grant and decision. -/
def grantDecisionGatePassed (g : GrantDecisionCheck) : Bool :=
  g.metadataComplete &&
  g.factRecorded &&
  g.authorizedDecider &&
  g.matchesStored &&
  g.approved &&
  !g.revoked &&
  g.overlayMatches &&
  g.hashMatches &&
  g.targetScopeMatches

/-- Full four-gate evidence bundle required to promote a local CoW delta to
shared scope. -/
structure PromotionEvidence where
  delta : ProceduralDelta
  baseReserved : List Nat
  candidateReserved : List Nat
  baseFloor : ImpactLevel
  candidateFloor : ImpactLevel
  hasBypass : Bool
  holdout : HoldoutCheck
  grantDecision : GrantDecisionCheck
  deriving DecidableEq, Repr

/-- Combined four-gate promotion predicate. -/
def promotionAllowed (ev : PromotionEvidence) : Bool :=
  ev.delta.isSanitized &&
  impactFloorPreserved ev.baseReserved ev.candidateReserved
    ev.baseFloor ev.candidateFloor ev.hasBypass &&
  holdoutGatePassed ev.holdout &&
  grantDecisionGatePassed ev.grantDecision

/-- Governed promotion of a local delta to a new shared `BaseTemplate` version. -/
def promoteProcedure (st : CoWState) (ev : PromotionEvidence) : Option BaseTemplate :=
  if promotionAllowed ev then
    some { st.base with
      version := st.base.version + 1
      contentHash := ev.delta.contentHash }
  else
    none

/-! ## Laws (proofs live in `VbmMemoryProofs.Procedural`) -/

/-- **Base Immutability & Sibling Isolation:**
Applying `learnLocal` to `pidA` never mutates `base` and leaves every sibling
project `pidB ≠ pidA` bit-for-bit identical. -/
def LawSiblingIsolated : Prop :=
  ∀ (st : CoWState) (pidA pidB : Nat) (d : ProceduralDelta),
    (learnLocal st pidA d).base = st.base ∧
    (pidB ≠ pidA → effectiveOverlay (learnLocal st pidA d) pidB = effectiveOverlay st pidB)

/-- **Governed Four-Gate Promotion:**
Whenever `promoteProcedure st ev = some base'`, all four gates hold:
1. No `.confined` scope appears in `ev.delta.sourceScopes`.
2. Impact floor is preserved (all base reserved classes retained, floor not
   lowered, no bypass).
3. Holdout suite passed with `0 < holdoutCount` and `failedCases = 0`.
4. Grant and decision are approved, unrevoked, and bound to the overlay. -/
def LawPromoteEnforcesFourGates : Prop :=
  ∀ (st : CoWState) (ev : PromotionEvidence) (base' : BaseTemplate),
    promoteProcedure st ev = some base' →
    (∀ ps, VbmMemory.Privacy.VisibilityScope.confined ps ∉ ev.delta.sourceScopes) ∧
    impactFloorPreserved ev.baseReserved ev.candidateReserved
      ev.baseFloor ev.candidateFloor ev.hasBypass = true ∧
    holdoutGatePassed ev.holdout = true ∧
    grantDecisionGatePassed ev.grantDecision = true

end

end VbmMemory.Procedural
