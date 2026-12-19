module
public import ProspectaSpec.DocsStore.Write
import ProspectaSpec.DocsStore.Proofs

namespace ProspectaSpec.DocsStore.Write
open FiltersIgnore Effect
public section

theorem mismatch_has_no_effects (hash : String → String) (actual expected : Nat)
    (oldHash oldText content : String) (fields : Bool) (mode : Except String ReindexMode) (h : expected ≠ actual) :
    decideWrite hash actual (some expected) oldHash oldText content fields mode =
      .conflict expected actual := by
  simp [decideWrite, checkCas, h]

theorem corrupt_head_refused (hash : String → String) (n : Nat) (expected : Option Nat)
    (oldHash oldText content : String) (fields : Bool) (mode : Except String ReindexMode)
    (h : checkCas expected (n+1) = .ok ()) (bad : hash oldText ≠ oldHash) :
    decideWrite hash (n+1) expected oldHash oldText content fields mode = .corrupt := by
  simp [decideWrite, h, bad]

theorem unchanged_no_work (mode : ReindexMode) : obligations .unchanged (.ok mode) = some [] := by
  cases mode <;> rfl

theorem sync_obligations (status : PutStatus) (h : status ≠ .unchanged) :
    obligations status (.ok .sync) = some (persistence status ++ [clearChunks, insertChunks]) := by
  cases status <;> first | rfl | contradiction

theorem async_obligations (status : PutStatus) (h : status ≠ .unchanged) :
    obligations status (.ok .async) = some (persistence status ++ [clearChunks, enqueue]) := by
  cases status <;> first | rfl | contradiction

example : obligations .created (.ok .async) = some [createDocument, createHead,
    appendRevision, clearChunks, enqueue] := rfl

theorem update_saves_delta_first (m : ReindexMode) (xs : List Effect)
    (h : obligations .updated (.ok m) = some xs) : xs.head? = some saveDelta := by
  cases m <;> exact (congrArg (fun v : Option (List Effect) => v.bind List.head?) h).symm

example : decideWrite id 2 (some 1) "" "" "" false (.ok .sync) = .conflict 1 2 := rfl
example : decideWrite id 1 none "old" "damaged" "next" false (.ok .sync) = .corrupt := by
  apply corrupt_head_refused id 0 <;> first | rfl | decide
example : obligations .updated (.ok .sync) = some [saveDelta, updateDocument, updateHead,
    appendRevision, clearChunks, insertChunks] := rfl
end
end ProspectaSpec.DocsStore.Write
