module

namespace VbmRank
@[expose] public section

/-- Accumulate a ranked stream in reverse, measuring each item once. -/
def packRev {α : Type} (cost : α → Nat) (budget : Nat)
    (cur : List α) (used : Nat) (done : List (List α)) : List α → List (List α)
  | [] => if cur.isEmpty then done.reverse else (cur.reverse :: done).reverse
  | x :: xs =>
    let n := cost x
    if !cur.isEmpty && used + n > budget then
      packRev cost budget [x] n (cur.reverse :: done) xs
    else
      packRev cost budget (x :: cur) (used + n) done xs

/-- Greedy consecutive batches. A single oversized item stays intact; callers
    decide whether the destination can handle it. Costs and budget share units. -/
def splitBatches {α : Type} (cost : α → Nat) (budget : Nat) (items : List α) : List (List α) :=
  packRev cost budget [] 0 [] items

end
end VbmRank
