module

public import ProspectaSpec.DocsStore.Types
public import ProspectaSpec.FiltersIgnore.Types

namespace ProspectaSpec.DocsStore.Write
open FiltersIgnore
@[expose] public section

/-- Persistence obligations, in transaction order. Commit only after all succeed. -/
inductive Effect where
  | createDocument | createHead | saveDelta | updateDocument | updateHead | appendRevision
  | clearChunks | insertChunks | enqueue
  deriving DecidableEq, Repr

structure Plan where
  status : PutStatus
  rev : Nat
  digest : String
  delta : Option ReverseDelta
  effects : List Effect

inductive Decision where
  | conflict (expected actual : Nat)
  | corrupt
  | invalidMode
  | execute (plan : Plan)

open Effect

def persistence : PutStatus → List Effect
  | .created => [createDocument, createHead, appendRevision]
  | .updated => [saveDelta, updateDocument, updateHead, appendRevision]
  | .unchanged => []

def obligations (status : PutStatus) (mode : Except String ReindexMode) : Option (List Effect) :=
  match indexAction mode (status != .unchanged) with
  | .reject => none
  | .keep => some (persistence status)
  | .clear => some (persistence status ++ [clearChunks])
  | .replace => match mode with
    | .ok .async => some (persistence status ++ [clearChunks, enqueue])
    | _ => some (persistence status ++ [clearChunks, insertChunks])

/-- Only the old HEAD needs a new delta. Older revisions stay in Postgres, untouched. -/
def snapshot (rev : Nat) (digest text : String) : DocState :=
  if rev == 0 then .empty else
    { headRev := rev, headText? := some text, headPayload? := some { contentHash := digest }
      revisions := [{ rev, content := text, contentHash := digest }] }

/-- Native contract: supplying tags or metadata requests an explicit revision even if
    the bytes match. The equality key distinguishes that intent; it is never stored. -/
def decideWrite (hash : String → String) (actual : Nat) (expected : Option Nat)
    (oldHash oldText content : String) (explicitFields : Bool) (mode : String) : Decision :=
  match checkCas expected actual with
  | .error (.revisionConflict e a) => .conflict e a
  | .error _ => .corrupt
  | .ok () =>
    if actual != 0 && hash oldText != oldHash then .corrupt else
    let digest := hash content
    let payload : DocPayload := { contentHash := digest, metadataKey := if explicitFields then "explicit" else "" }
    match docPut (snapshot actual oldHash oldText) content payload with
    | .error _ => .corrupt
    | .ok out =>
      match obligations out.status (resolveReindexMode none (some mode)) with
      | none => .invalidMode
      | some effects =>
        .execute { status := out.status, rev := out.rev, digest, effects
                   delta := out.state.revisions.head?.bind (·.reverseDelta) }

end
end ProspectaSpec.DocsStore.Write
