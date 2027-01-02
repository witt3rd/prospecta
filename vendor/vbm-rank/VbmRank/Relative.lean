module

namespace VbmRank
@[expose] public section

/-- A total preorder, not structural equality: distinct representations can tie.
    Callers supply zero and scaling in their own score representation. -/
structure Relative (S : Type) where
  zero : S
  le : S → S → Bool
  scale : S → S → S
  total : ∀ a b, le a b = true ∨ le b a = true
  trans : ∀ {a b c}, le a b = true → le b c = true → le a c = true

namespace Relative
variable {S α : Type} (r : Relative S) (score : α → S)

/-- Maximum observed score, choosing the later representation on ties. -/
def best? : List α → Option S
  | [] => none
  | x :: xs => some (xs.foldl (fun a y => let b := score y; if r.le a b then b else a) (score x))

/-- No cut for a nonpositive maximum or factor. Otherwise include the boundary. -/
def cut (factor : S) (items : List α) : List α :=
  match r.best? score items with
  | none => []
  | some best =>
    if r.le best r.zero || r.le factor r.zero then items else
    let floor := r.scale factor best
    items.filter (fun x => r.le floor (score x))

end Relative
end
end VbmRank
