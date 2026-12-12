module

public import ProspectaSpec.EpochSkeletal.Types

@[expose] public section

namespace ProspectaSpec.EpochSkeletal

/-- Rule 1 theorem: no inherited compaction summary survives `stripInheritedSummary`. -/
theorem stripInheritedSummary_removes_headers (turns : List RawTurn) (t : RawTurn)
    (h : t ∈ stripInheritedSummary turns) :
    t.role ≠ .compactionSummary := by
  simp only [stripInheritedSummary, isInheritedSummary, List.mem_filter] at h
  intro hEq
  rw [hEq] at h
  simp at h

/-- Rule 1 idempotence: stripping inherited summaries twice equals stripping once. -/
theorem stripInheritedSummary_idempotent (turns : List RawTurn) :
    stripInheritedSummary (stripInheritedSummary turns) = stripInheritedSummary turns := by
  simp only [stripInheritedSummary, List.filter_filter]
  congr 1
  funext t
  simp [Bool.and_self]

/-- Rule 2 theorem: user prose, assistant prose, and tool calls are preserved byte-identically. -/
theorem skeletonize_preserves_prose (maxC : Nat) (t : RawTurn)
    (h : t.role = .user ∨ t.role = .assistant ∨ t.role = .toolCall) :
    (skeletonizeTurn maxC t).content = t.content ∧
    (skeletonizeTurn maxC t).trimmed = false := by
  rcases h with h | h | h <;> simp [skeletonizeTurn, h]

/-- Rule 2 / P5 theorem: every trimmed tool output carries a valid lossless `EscapePointer`
    with `byteStart < byteEnd`. -/
theorem skeletonize_trimmed_has_escape (maxC : Nat) (t : RawTurn)
    (h : (skeletonizeTurn maxC t).trimmed = true) :
    ∃ ptr, (skeletonizeTurn maxC t).escapePointer = some ptr ∧ ptr.byteStart < ptr.byteEnd := by
  cases hRole : t.role with
  | user => simp [skeletonizeTurn, hRole] at h
  | assistant => simp [skeletonizeTurn, hRole] at h
  | toolCall => simp [skeletonizeTurn, hRole] at h
  | compactionSummary => simp [skeletonizeTurn, hRole] at h
  | toolResult =>
    simp only [skeletonizeTurn, hRole] at h ⊢
    by_cases hCond : t.content.length > maxC && t.byteStart < t.byteEnd
    · simp only [hCond, ↓reduceIte]
      refine ⟨{ wireUri := t.wireUri, byteStart := t.byteStart, byteEnd := t.byteEnd, sha256 := t.sha256 }, rfl, ?_⟩
      simp only [Bool.and_eq_true, decide_eq_true_eq] at hCond
      exact hCond.2
    · simp [hCond] at h

/-- Idempotence theorem: re-normalizing a skeletal epoch is idempotent. -/
theorem skeletonize_idempotent (ep : SkeletalEpoch) :
    reskeletonizeEpoch (reskeletonizeEpoch ep) = reskeletonizeEpoch ep := by
  simp only [reskeletonizeEpoch, List.filter_filter]
  congr 1
  · congr 1
    funext t
    simp [Bool.and_self]
  · congr 1
    congr 1
    funext t
    simp [Bool.and_self]

/-- Non-vacuity witness 1: inherited compaction summary is stripped while user prose survives. -/
example :
    let raw : List RawTurn := [
      { turnIndex := 0, role := .compactionSummary, content := "old summary" },
      { turnIndex := 1, role := .user, content := "check cache invalidation" }
    ]
    (stripInheritedSummary raw).length = 1 := by
  decide

/-- End-to-end Rule 1: `skeletonizeEpoch` emits zero `compactionSummary` turns. -/
theorem skeletonizeEpoch_no_compaction_summary (maxC : Nat) (epId : EpochId) (uri : String)
    (turns : List RawTurn) (st : SkeletalTurn)
    (h : st ∈ (skeletonizeEpoch maxC epId uri turns).turns) :
    st.role ≠ .compactionSummary := by
  simp only [skeletonizeEpoch, List.mem_map] at h
  rcases h with ⟨rt, hMem, rfl⟩
  have hNe := stripInheritedSummary_removes_headers turns rt hMem
  cases hRole : rt.role with
  | compactionSummary => exact absurd hRole hNe
  | user => simp [skeletonizeTurn, hRole]
  | assistant => simp [skeletonizeTurn, hRole]
  | toolCall => simp [skeletonizeTurn, hRole]
  | toolResult =>
    simp only [skeletonizeTurn, hRole]
    split <;> simp

/-- End-to-end Rule 2 / P5: every escape pointer collected by `skeletonizeEpoch` has `byteStart < byteEnd`. -/
theorem skeletonizeEpoch_escape_pointers_valid (maxC : Nat) (epId : EpochId) (uri : String)
    (turns : List RawTurn) (ptr : EscapePointer)
    (h : ptr ∈ (skeletonizeEpoch maxC epId uri turns).escapePointers) :
    ptr.byteStart < ptr.byteEnd := by
  simp only [skeletonizeEpoch, collectEscapePointers, List.mem_filterMap, List.mem_map] at h
  rcases h with ⟨st, ⟨rt, _, rfl⟩, hPtr⟩
  cases hRole : rt.role with
  | user => simp [skeletonizeTurn, hRole] at hPtr
  | assistant => simp [skeletonizeTurn, hRole] at hPtr
  | toolCall => simp [skeletonizeTurn, hRole] at hPtr
  | compactionSummary => simp [skeletonizeTurn, hRole] at hPtr
  | toolResult =>
    simp only [skeletonizeTurn, hRole] at hPtr
    by_cases hCond : rt.content.length > maxC && rt.byteStart < rt.byteEnd
    · simp only [hCond, ↓reduceIte, Option.some.injEq] at hPtr
      subst hPtr
      simp only [Bool.and_eq_true, decide_eq_true_eq] at hCond
      exact hCond.2
    · simp [hCond] at hPtr

/-- Composition idempotence: `reskeletonizeEpoch` is a fixed point on every `skeletonizeEpoch` output. -/
theorem reskeletonizeEpoch_skeletonizeEpoch (maxC : Nat) (epId : EpochId) (uri : String)
    (turns : List RawTurn) :
    reskeletonizeEpoch (skeletonizeEpoch maxC epId uri turns) =
      skeletonizeEpoch maxC epId uri turns := by
  have hFilter :
      (skeletonizeEpoch maxC epId uri turns).turns.filter (fun t => t.role != .compactionSummary) =
        (skeletonizeEpoch maxC epId uri turns).turns := by
    apply List.filter_eq_self.mpr
    intro st hMem
    have hNe := skeletonizeEpoch_no_compaction_summary maxC epId uri turns st hMem
    simp [hNe]
  simp only [reskeletonizeEpoch, hFilter]
  rfl

/-- Non-vacuity witness 2: oversized tool output with valid byte range is trimmed with escape pointer. -/
example :
    let t : RawTurn := {
      turnIndex := 2
      role := .toolResult
      content := "0123456789abcdefghij"
      wireUri := "file:///archive/wire.jsonl"
      byteStart := 100
      byteEnd := 520
      sha256 := "deadbeef"
    }
    (skeletonizeTurn 8 t).trimmed = true ∧
    ((skeletonizeTurn 8 t).escapePointer.map (·.byteStart) = some 100) := by
  decide

/-- Non-vacuity witness 3: end-to-end `skeletonizeEpoch` strips summaries and collects escape pointers. -/
example :
    let ep := skeletonizeEpoch 8 { agentId := "a1", sessionId := "s1", epochSeq := 0 } "file:///w.jsonl" [
      { turnIndex := 0, role := .compactionSummary, content := "stale summary" },
      { turnIndex := 1, role := .user, content := "find the bug" },
      { turnIndex := 2, role := .toolResult, content := "0123456789abcdefghij",
        wireUri := "file:///w.jsonl", byteStart := 10, byteEnd := 90, sha256 := "abc" }
    ]
    ep.turns.length = 2 ∧ ep.escapePointers.length = 1 := by
  decide

end ProspectaSpec.EpochSkeletal

end
