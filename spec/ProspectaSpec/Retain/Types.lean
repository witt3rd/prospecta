module

namespace ProspectaSpec.Retain
@[expose] public section

/-- The locked lookup prefers the unique matching digest, otherwise any prior
    unversioned row for the requested source. Versioned rows are never inputs. -/
structure Existing where
  id : String
  source : String
  digest : String
  tagsMatch : Bool
  metadataMatch : Bool

inductive Decision where
  | create
  | replace
  | conflict (source : String)
  | unchanged (id : String)
  | refresh (id : String)
  deriving DecidableEq, Repr

/-- A content change at one source gets a new id. Only a metadata or tag
    change on identical content refreshes the existing row in place. -/
def decideRetain (source digest : String) : Option Existing → Decision
  | none => .create
  | some row =>
    if row.digest != digest then .replace
    else if row.source != source then .conflict row.source
    else if row.tagsMatch && row.metadataMatch then .unchanged row.id
    else .refresh row.id

inductive Effect where
  | insert | update | clearItems | pruneSource | embed
  deriving DecidableEq, Repr

def Decision.effects : Decision → List Effect
  | .conflict _ | .unchanged _ => []
  | .refresh _ => [.update, .clearItems, .pruneSource, .embed]
  | .create => [.insert, .embed]
  | .replace => [.insert, .pruneSource, .embed]

def Decision.status : Decision → String
  | .create => "created"
  | .refresh _ | .replace => "replaced"
  | .conflict _ => "conflict"
  | .unchanged _ => "unchanged"

end
end ProspectaSpec.Retain
