module
public import VbmRank.Relative

namespace VbmRank.Relative
@[expose] public section
variable {S α : Type} (r : Relative S) (score : α → S)

/-- docs/spec.md §5: every nonempty list has an attained maximum. -/
theorem best_spec (x : α) (xs : List α) :
    ∃ w ∈ x :: xs, r.best? score (x :: xs) = some (score w) ∧
      ∀ y ∈ x :: xs, r.le (score y) (score w) = true := by
  induction xs generalizing x with
  | nil => exact ⟨x, by simp, rfl, by simpa using (r.total (score x) (score x)).elim id id⟩
  | cons y ys ih =>
    let z := if r.le (score x) (score y) then y else x
    obtain ⟨w, hw, eq, top⟩ := ih z
    have both : r.le (score x) (score z) = true ∧ r.le (score y) (score z) = true := by
      unfold z
      split
      · exact ⟨by assumption, (r.total _ _).elim id id⟩
      · exact ⟨(r.total _ _).elim id id, (r.total _ _).resolve_left (by assumption)⟩
    refine ⟨w, ?_, ?_, ?_⟩
    · rcases List.mem_cons.mp hw with h | h
      · rw [h]; unfold z; split <;> simp
      · exact List.mem_cons_of_mem _ (List.mem_cons_of_mem _ h)
    · simp only [best?, List.foldl_cons] at eq ⊢
      unfold z at eq
      split <;> rename_i h <;> simpa [h] using eq
    · have hz := top z (by simp)
      intro a ha
      rcases List.mem_cons.mp ha with rfl | ha
      · exact r.trans both.1 hz
      rcases List.mem_cons.mp ha with rfl | ha
      · exact r.trans both.2 hz
      · exact top a (List.mem_cons_of_mem _ ha)

/-- docs/spec.md §5: exact list equality preserves multiplicity and order;
    both the no-cut branch and the threshold branch are specified. -/
theorem cut_spec (factor best : S) (items : List α) (h : r.best? score items = some best) :
    r.cut score factor items = if r.le best r.zero || r.le factor r.zero then items
      else items.filter (fun x => r.le (r.scale factor best) (score x)) := by
  simp only [cut, h]

theorem cut_sublist (factor : S) (items : List α) :
    (r.cut score factor items).Sublist items := by
  unfold cut
  split
  · exact List.nil_sublist _
  · split <;> first | exact List.Sublist.refl _ | exact List.filter_sublist

/-- docs/spec.md §5: a non-increasing scale on positive maxima preserves a
    best item. No such claim for arbitrary scales or factors above one. -/
theorem keeps_best (factor : S) (items : List α) (hne : items ≠ [])
    (bound : ∀ b, r.le b r.zero = false → r.le (r.scale factor b) b = true) :
    ∃ w ∈ r.cut score factor items, ∀ y ∈ items, r.le (score y) (score w) = true := by
  cases items with
  | nil => contradiction
  | cons x xs =>
    obtain ⟨w, hw, eq, top⟩ := r.best_spec score x xs
    refine ⟨w, ?_, top⟩
    rw [r.cut_spec score factor _ _ eq]
    split
    · exact hw
    · next h =>
      have hb := (Bool.or_eq_false_iff.mp (Bool.eq_false_iff.mpr h)).1
      exact List.mem_filter.mpr ⟨hw, bound _ hb⟩

theorem cut_witness :
    let percent : Relative Nat :=
      ⟨0, fun x y => decide (x ≤ y), fun p b => p*b/100, by simp; omega, by simp; omega⟩
    percent.best? id [5,4,10,5] = some 10 ∧
    percent.cut id 50 [5,4,10,5] = [5,10,5] ∧ percent.cut id 0 [0,2] = [0,2] ∧
    percent.cut id 101 [100] = [] := by decide

end
end VbmRank.Relative
