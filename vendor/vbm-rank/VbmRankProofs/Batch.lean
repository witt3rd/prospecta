module
public import VbmRank.Batch

namespace VbmRank
@[expose] public section

private theorem pack_spec {α : Type} (cost : α → Nat) (limit : Nat)
    (cur : List α) (used : Nat) (done : List (List α)) (xs : List α)
    (weight : (cur.map cost).sum = used)
    (fits : cur.length ≤ 1 ∨ used ≤ limit)
    (valid : ∀ b ∈ done, b ≠ [] ∧ (b.length ≤ 1 ∨ (b.map cost).sum ≤ limit)) :
    let out := packRev cost limit cur used done xs
    out.flatten = done.reverse.flatten ++ cur.reverse ++ xs ∧
      ∀ b ∈ out, b ≠ [] ∧ (b.length ≤ 1 ∨ (b.map cost).sum ≤ limit) := by
  induction xs generalizing cur used done with
  | nil =>
    cases cur with
    | nil => simpa [packRev] using valid
    | cons x xs =>
      have h : ∀ b ∈ (x :: xs).reverse :: done, b ≠ [] ∧ (b.length ≤ 1 ∨ (b.map cost).sum ≤ limit) := by
        intro b hb
        rcases List.mem_cons.mp hb with rfl | rest
        · refine ⟨by simp, ?_⟩
          simpa only [List.length_reverse, List.map_reverse, List.sum_reverse, weight] using fits
        · exact valid b rest
      constructor
      · simp [packRev]
      · simpa only [packRev, List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte, List.mem_reverse] using h
  | cons x xs ih =>
    simp only [packRev]
    split
    · next overflow =>
      have ne : cur ≠ [] := by intro e; simp [e] at overflow
      have h := ih [x] (cost x) (cur.reverse :: done) (by simp) (by simp) (by
        intro b hb
        rcases List.mem_cons.mp hb with rfl | rest
        · exact ⟨by simpa using ne, by simpa [List.map_reverse, List.sum_reverse, weight] using fits⟩
        · exact valid b rest)
      simpa [List.append_assoc] using h
    · next room =>
      have h := ih (x :: cur) (used + cost x) done (by simp [weight, Nat.add_comm]) (by
        cases cur with
        | nil => simp
        | cons y ys => right; simpa using room) valid
      simpa [List.append_assoc] using h

/-- docs/spec.md §4: flattening returns the original ranked list, with no
    empty batch and no over-budget batch containing more than one item.
    The measured cost is supplied by the caller, not an external meter. -/
theorem splitBatches_spec {α : Type} (cost : α → Nat) (budget : Nat) (xs : List α) :
    (splitBatches cost budget xs).flatten = xs ∧
    ∀ b ∈ splitBatches cost budget xs, b ≠ [] ∧ (b.length ≤ 1 ∨ (b.map cost).sum ≤ budget) := by
  simpa [splitBatches] using pack_spec cost budget [] 0 [] xs rfl (by simp) (by simp)

theorem splitBatches_witness :
    splitBatches id 4 [2, 2, 5, 1] = [[2, 2], [5], [1]] ∧
    splitBatches id 0 [0, 1, 0] = [[0], [1], [0]] := by decide

end
end VbmRank
