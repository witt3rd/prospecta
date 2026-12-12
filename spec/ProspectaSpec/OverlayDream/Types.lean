module

public import ProspectaSpec.AclPolicy.Types
public import ProspectaSpec.Provenance.Types

@[expose] public section

namespace ProspectaSpec.OverlayDream

open ProspectaSpec.AclPolicy
open ProspectaSpec.Provenance

/-- Four-gate attestation required before promoting a copy-on-write document
overlay into a base bank. -/
structure PromotionAttestation where
  sanitized : Bool
  floorPreserved : Bool
  evalCertified : Bool
  grantRecorded : Bool
  deriving DecidableEq, Repr, Inhabited

/-- Promotion is permitted iff all four gates pass. -/
def canPromoteOverlay (att : PromotionAttestation) : Bool :=
  att.sanitized && att.floorPreserved && att.evalCertified && att.grantRecorded

/-- An item eligible for watermarked cross-bank dream rollup. -/
structure RollupItem where
  id : String
  seq : Nat
  scope : VisibilityScope
  standing : Standing
  provenance : List ProvenanceRef
  deriving DecidableEq, Repr, Inhabited

/-- Filter items strictly past `watermark` that pass both ACL and provenance visibility. -/
def eligibleRollupItems (f : AclFilter) (retracted : List String)
    (watermark : Nat) (items : List RollupItem) : List RollupItem :=
  items.filter fun x =>
    decide (watermark < x.seq) &&
    canRead f x.scope &&
    isVisible retracted { id := x.id, standing := x.standing, provenance := x.provenance }

/-- Meet (most restrictive) scope across a list of rollup inputs. -/
def foldScope : List RollupItem → VisibilityScope
  | [] => .shared
  | [x] => x.scope
  | x :: rest => strictScopeMeet x.scope (foldScope rest)

/-- Union of provenance references across rollup inputs (no fabrication). -/
def foldProvenance (items : List RollupItem) : List ProvenanceRef :=
  items.flatMap (·.provenance)

/-- Advance watermark to the maximum `seq` across consolidated items. -/
def nextWatermark (watermark : Nat) (items : List RollupItem) : Nat :=
  items.foldl (fun acc x => max acc x.seq) watermark

end ProspectaSpec.OverlayDream

end
