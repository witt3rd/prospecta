module

@[expose] public section

namespace ProspectaSpec.Provenance

/-- Standing of a derived memory item in read views. -/
inductive Standing where
  | active
  | disputed
  | retracted
  deriving DecidableEq, Repr, Inhabited

namespace Standing

def toString : Standing → String
  | .active => "active"
  | .disputed => "disputed"
  | .retracted => "retracted"

def ofString? : String → Option Standing
  | "active" => some .active
  | "disputed" => some .disputed
  | "retracted" => some .retracted
  | _ => none

end Standing

/-- Monotone standing meet: `.retracted` is absorbing (never upgraded to `.disputed` or `.active`),
    `.active` requires both operands `.active`, otherwise `.disputed`. -/
def meetStanding (a b : Standing) : Standing :=
  match a, b with
  | .retracted, _ => .retracted
  | _, .retracted => .retracted
  | .active, .active => .active
  | _, _ => .disputed

/-- One provenance link pointing to an immutable source record. -/
structure ProvenanceRef where
  sourceKey : String
  contentHash : String
  deriving DecidableEq, Repr, Inhabited

/-- A derived memory item carrying its standing and provenance chain. -/
structure DerivedItem where
  id : String
  standing : Standing
  provenance : List ProvenanceRef
  deriving DecidableEq, Repr, Inhabited

/-- Whether any source referenced by `item` is in `retracted`. -/
def isSourceRetracted (retracted : List String) (item : DerivedItem) : Bool :=
  item.provenance.any fun r => retracted.contains r.sourceKey

/-- Whether `item` is visible in active read views. -/
def isVisible (retracted : List String) (item : DerivedItem) : Bool :=
  (item.standing == .active) && !isSourceRetracted retracted item

/-- Filter derived items to those visible in active read views. -/
def filterVisible (retracted : List String) (items : List DerivedItem) : List DerivedItem :=
  items.filter (isVisible retracted)

/-- Record a soft-retraction for source key `k`. -/
def softRetract (retracted : List String) (k : String) : List String :=
  k :: retracted

end ProspectaSpec.Provenance

end
