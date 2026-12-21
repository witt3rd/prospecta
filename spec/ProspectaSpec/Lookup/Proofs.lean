module
public import ProspectaSpec.Lookup.Types

namespace ProspectaSpec.Lookup
public section

/-- USER_STORIES.md 1A: “original passage, correct date, source and offsets”.
    Both endpoints must come from this row and count exactly the returned characters.
    Assumes storage supplied the correct position; length alone cannot prove that. -/
theorem checkedSpan_iff (text : String) (lo hi : Option Nat) (a b : Nat) :
    checkedSpan text lo hi = some (a,b) ↔ lo = some a ∧ hi = some b ∧ b = a + text.length := by
  cases lo <;> cases hi <;> simp [checkedSpan] <;> grind

example : checkedSpan "é🌙" (some 3) (some 5) = some (3,5) ∧
    checkedSpan "é🌙" (some 3) (some 9) = none := by decide

theorem distinct_sublist (xs : List Hit) (seen : List Key) :
    (distinctFrom seen xs).Sublist xs := by
  induction xs generalizing seen with
  | nil => exact .slnil
  | cons x xs ih =>
    rw [distinctFrom]
    split
    · exact .cons _ (ih _)
    · exact .cons_cons _ (ih _)

theorem distinct_keys (xs : List Hit) (seen : List Key) :
    ((distinctFrom seen xs).map Hit.key).Nodup ∧
    ∀ k, k ∈ (distinctFrom seen xs).map Hit.key ↔ k ∈ xs.map Hit.key ∧ k ∉ seen := by
  induction xs generalizing seen with
  | nil => simp [distinctFrom]
  | cons x xs ih =>
    rw [distinctFrom]
    split
    · rename_i h
      refine ⟨(ih seen).1, fun k => ?_⟩
      rw [(ih seen).2]
      by_cases e : k = x.key <;> simp [e, h]
    · rename_i h
      have ⟨unique, mem⟩ := ih (x.key :: seen)
      rw [List.map_cons, List.nodup_cons]
      refine ⟨⟨by simp [mem], unique⟩, fun k => ?_⟩
      by_cases e : k = x.key <;> simp [List.mem_cons, mem, e, h]

theorem selection_preserves_order (xs : List Hit) (limit : Nat) :
    (select xs limit).Sublist xs := (List.take_sublist _ _).trans (distinct_sublist xs [])

theorem selection_unique (xs : List Hit) (limit : Nat) :
    ((select xs limit).map Hit.key).Nodup := by
  rw [select, List.map_take]
  exact (distinct_keys xs []).1.sublist (List.take_sublist _ _)

theorem selection_bounded (xs : List Hit) (limit : Nat) :
    (select xs limit).length ≤ limit := by simp [select]; omega

theorem best_row_survives (x : Hit) (xs : List Hit) (n : Nat) :
    (select (x :: xs) (n + 1)).head? = some x := by simp [select, distinctFrom]

end
end ProspectaSpec.Lookup
