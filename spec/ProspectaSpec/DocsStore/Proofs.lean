module

public import ProspectaSpec.DocsStore.Types

@[expose] public section

namespace ProspectaSpec.DocsStore

/-! ## 1. CAS State Machine Invariants (`checkCas`, `docPut`, `docGet`) -/

/-- `checkCas none actualRev` always succeeds. -/
theorem checkCas_none (actualRev : Nat) : checkCas none actualRev = .ok () := rfl

/-- `checkCas (some exp) actualRev` succeeds iff `exp = actualRev`. -/
theorem checkCas_some_ok_iff (exp actualRev : Nat) :
    checkCas (some exp) actualRev = .ok () ↔ exp = actualRev := by
  unfold checkCas
  by_cases h : exp = actualRev
  · simp [h]
  · simp [h]

/-- `checkCas (some exp) actualRev` fails with `revisionConflict exp actualRev` iff `exp ≠ actualRev`. -/
theorem checkCas_some_conflict_iff (exp actualRev : Nat) :
    checkCas (some exp) actualRev = .error (.revisionConflict exp actualRev) ↔ exp ≠ actualRev := by
  unfold checkCas
  by_cases h : exp = actualRev
  · simp [h]
  · simp [h]

/-- Creating a document from empty state (`headRev = 0`) rejects any `expectedRev = some k` with `k > 0`. -/
theorem docPut_absent_rejects_nonzero_expectedRev
    (content : String) (payload : DocPayload) (k : Nat) (hk : 0 < k) :
    docPut DocState.empty content payload (some k) true = .error (.revisionConflict k 0) := by
  unfold docPut DocState.empty checkCas
  have hne : (k == 0) = false := beq_false_of_ne (Nat.ne_of_gt hk)
  simp [hne]

/-- Non-vacuity witness: `docPut` on an absent document with `expectedRev = some 1` returns `revisionConflict 1 0`. -/
theorem docPut_absent_rejects_nonzero_witness :
    docPut DocState.empty "hello" { contentHash := "h1" } (some 1) true =
      .error (.revisionConflict 1 0) := rfl

/-- Creating a document from empty state with `expectedRev = none` or `some 0` succeeds with `rev = 1`
    and `status = .created`. -/
theorem docPut_absent_creates_rev1
    (content : String) (payload : DocPayload) (exp? : Option Nat)
    (hexp : exp? = none ∨ exp? = some 0) :
    ∃ out, docPut DocState.empty content payload exp? true = .ok out ∧
      out.rev = 1 ∧ out.status = .created ∧ out.state.headRev = 1 := by
  rcases hexp with rfl | rfl
  · exact ⟨_, rfl, rfl, rfl, rfl⟩
  · exact ⟨_, rfl, rfl, rfl, rfl⟩

/-- Non-vacuity witness: `docPut` on empty state with `expectedRev = some 0` creates rev 1. -/
theorem docPut_absent_creates_rev1_witness :
    match docPut DocState.empty "v1" { contentHash := "h1" } (some 0) true with
    | .ok out => out.rev = 1 ∧ out.status = .created ∧ out.state.headRev = 1
    | .error _ => False := by
  simp [docPut, DocState.empty, checkCas]

/-- On an existing document (`state.headRev > 0`), `docPut` with `expectedRev = some exp`
    where `exp ≠ state.headRev` always fails with `revisionConflict exp state.headRev`. -/
theorem docPut_existing_rejects_mismatch
    (state : DocState) (content : String) (payload : DocPayload) (exp : Nat)
    (hexists : 0 < state.headRev) (hmismatch : exp ≠ state.headRev) :
    docPut state content payload (some exp) true =
      .error (.revisionConflict exp state.headRev) := by
  unfold docPut checkCas
  have h0 : (state.headRev == 0) = false := beq_false_of_ne (Nat.ne_of_gt hexists)
  have hne : (exp == state.headRev) = false := beq_false_of_ne hmismatch
  simp [h0, hne]

/-- Non-vacuity witness: updating a rev-1 document with `expectedRev = some 2` returns `revisionConflict 2 1`. -/
theorem docPut_existing_rejects_mismatch_witness :
    let s1 : DocState :=
      { headRev := 1
        headText? := some "v1"
        headPayload? := some { contentHash := "h1" }
        revisions := [{ rev := 1, content := "v1", contentHash := "h1" }] }
    docPut s1 "v2" { contentHash := "h2" } (some 2) true =
      .error (.revisionConflict 2 1) := rfl

/-- Idempotent `docPut`: when `state.headRev > 0`, CAS matches, and `headPayload == payload`,
    `docPut` returns `status = .unchanged`, `rev = state.headRev`, and leaves `state` unchanged. -/
theorem docPut_unchanged_preserves_state
    (state : DocState) (content : String) (payload : DocPayload) (prevText : String)
    (hexists : 0 < state.headRev)
    (hp : state.headPayload? = some payload)
    (ht : state.headText? = some prevText)
    (exp? : Option Nat) (hcas : exp? = none ∨ exp? = some state.headRev) :
    docPut state content payload exp? true =
      .ok { rev := state.headRev, status := .unchanged, state := state } := by
  unfold docPut checkCas
  have h0 : (state.headRev == 0) = false := beq_false_of_ne (Nat.ne_of_gt hexists)
  rcases hcas with rfl | rfl
  · simp [h0, hp, ht]
  · simp [h0, hp, ht]

/-- Monotonic `headRev` progression on `docPut`:
    * `created` sets `headRev = 1` (from `0`)
    * `unchanged` keeps `headRev = state.headRev`
    * `updated` bumps `headRev = state.headRev + 1`
    In all successful cases, `state.headRev ≤ out.state.headRev` and `1 ≤ out.state.headRev`. -/
theorem docPut_headRev_monotone
    (state : DocState) (content : String) (payload : DocPayload)
    (exp? : Option Nat) (validSource : Bool) (out : PutOutput)
    (hok : docPut state content payload exp? validSource = .ok out) :
    state.headRev ≤ out.state.headRev ∧ 1 ≤ out.state.headRev := by
  unfold docPut at hok
  split at hok
  · simp at hok
  · split at hok
    · next h0 =>
      have hrev0 : state.headRev = 0 := beq_iff_eq.mp h0
      cases hcas : checkCas exp? 0 with
      | error e => simp [hcas] at hok
      | ok u =>
        simp [hcas] at hok
        rcases hok with rfl
        simp [hrev0]
    · next h0 =>
      have hne0 : state.headRev ≠ 0 := fun h => h0 (beq_iff_eq.mpr h)
      cases hcas : checkCas exp? state.headRev with
      | error e => simp [hcas] at hok
      | ok u =>
        simp only [hcas] at hok
        cases hp : state.headPayload? with
        | none => simp [hp] at hok
        | some prevPayload =>
          cases ht : state.headText? with
          | none => simp [hp, ht] at hok
          | some prevText =>
            simp only [hp, ht] at hok
            split at hok
            · simp at hok
              rcases hok with rfl
              dsimp; omega
            · simp at hok
              rcases hok with rfl
              dsimp; omega

/-- Non-vacuity witness for `docPut_unchanged_preserves_state`: matching payload returns `.unchanged`. -/
theorem docPut_unchanged_witness :
    let s1 : DocState :=
      { headRev := 1
        headText? := some "v1"
        headPayload? := some { contentHash := "h1" }
        revisions := [{ rev := 1, content := "v1", contentHash := "h1" }] }
    docPut s1 "v1" { contentHash := "h1" } (some 1) true =
      .ok { rev := 1, status := .unchanged, state := s1 } := by
  simp [docPut, checkCas]

/-- Non-vacuity witness: `docPut` update bumps `headRev` from `1` to `2` with `status = .updated`. -/
theorem docPut_update_witness :
    let s1 : DocState :=
      { headRev := 1
        headText? := some "v1"
        headPayload? := some { contentHash := "h1" }
        revisions := [{ rev := 1, content := "v1", contentHash := "h1" }] }
    match docPut s1 "v2" { contentHash := "h2" } (some 1) true with
    | .ok out => out.rev = 2 ∧ out.status = .updated ∧ out.state.headRev = 2
    | .error _ => False := by
  simp [docPut, checkCas]

/-- `docGet` on `headRev` (either `rev? = none` or `rev? = some state.headRev`) returns `(state.headRev, headText)` in O(1). -/
theorem docGet_head_returns_headText
    (state : DocState) (headText : String)
    (hexists : 0 < state.headRev)
    (ht : state.headText? = some headText)
    (rev? : Option Nat) (hrev : rev? = none ∨ rev? = some state.headRev) :
    docGet state rev? = .ok (state.headRev, headText) := by
  unfold docGet
  have h0 : (state.headRev == 0) = false := beq_false_of_ne (Nat.ne_of_gt hexists)
  rcases hrev with rfl | rfl
  · simp [h0, ht]
  · simp [h0, ht]

/-! ## 2. Line-Splitting & Reverse-Delta Roundtrip Lossless Reconstruction -/

private theorem String_join_snoc (xs : List String) (s : String) :
    String.join (xs ++ [s]) = String.join xs ++ s := by
  rw [String.join_append, String.join_cons, String.join_nil, String.append_empty]

private theorem String_ofList_cons (c : Char) (cs : List Char) :
    String.ofList (c :: cs) = String.singleton c ++ String.ofList cs := by
  have h : c :: cs = [c] ++ cs := rfl
  rw [h, String.ofList_append]
  rfl

private theorem splitLinesKeepEndsAux_eq
    (acc : List Char) (out : List String) (cs : List Char) :
    String.join (splitLinesKeepEndsAux acc out cs) =
      String.join out.reverse ++ String.ofList acc.reverse ++ String.ofList cs := by
  induction cs generalizing acc out with
  | nil =>
    unfold splitLinesKeepEndsAux
    cases acc with
    | nil =>
      simp
    | cons a as =>
      simp only [List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte, List.reverse_cons]
      rw [String_join_snoc]
      simp
  | cons c cs ih =>
    unfold splitLinesKeepEndsAux
    split
    · rw [ih [] (String.ofList (c :: acc).reverse :: out)]
      simp only [List.reverse_cons, List.reverse_nil]
      rw [String_join_snoc, String.ofList_append, String_ofList_cons]
      simp only [String.ofList_nil, String.append_empty, String.append_assoc, ← String_ofList_cons]
    · rw [ih (c :: acc) out]
      simp only [List.reverse_cons]
      rw [String.ofList_append, String_ofList_cons]
      simp only [String.ofList_nil, String.append_empty, String.append_assoc, ← String_ofList_cons]

/-- `String.join (splitLinesKeepEnds s) = s` for every `String`. -/
theorem join_splitLinesKeepEnds (s : String) :
    String.join (splitLinesKeepEnds s) = s := by
  unfold splitLinesKeepEnds
  rw [splitLinesKeepEndsAux_eq]
  simp [String.ofList_toList]

private theorem commonPrefixLen_le_left (xs ys : List String) :
    commonPrefixLen xs ys ≤ xs.length := by
  induction xs generalizing ys with
  | nil => simp [commonPrefixLen]
  | cons x xs ih =>
    cases ys with
    | nil => simp [commonPrefixLen]
    | cons y ys =>
      unfold commonPrefixLen
      split
      · have := ih ys; simp; omega
      · simp

private theorem commonPrefixLen_le_right (xs ys : List String) :
    commonPrefixLen xs ys ≤ ys.length := by
  induction xs generalizing ys with
  | nil => simp [commonPrefixLen]
  | cons x xs ih =>
    cases ys with
    | nil => simp [commonPrefixLen]
    | cons y ys =>
      unfold commonPrefixLen
      split
      · have := ih ys; simp; omega
      · simp

private theorem take_commonPrefixLen_eq (xs ys : List String) :
    xs.take (commonPrefixLen xs ys) = ys.take (commonPrefixLen xs ys) := by
  induction xs generalizing ys with
  | nil => simp [commonPrefixLen]
  | cons x xs ih =>
    cases ys with
    | nil => simp [commonPrefixLen]
    | cons y ys =>
      unfold commonPrefixLen
      split
      · next h =>
        have hxy : x = y := beq_iff_eq.mp h
        simp only [hxy, Nat.add_comm 1, List.take_succ_cons]
        exact congrArg (y :: ·) (ih ys)
      · simp

private theorem suffix_take_eq (xs ys : List String) :
    xs.drop (xs.length - commonSuffixLen xs ys) =
      ys.drop (ys.length - commonSuffixLen xs ys) := by
  have htake := take_commonPrefixLen_eq xs.reverse ys.reverse
  have h1 : (xs.reverse.take (commonPrefixLen xs.reverse ys.reverse)).reverse =
      xs.drop (xs.length - commonSuffixLen xs ys) := by
    rw [List.take_reverse]
    simp [commonSuffixLen]
  have h2 : (ys.reverse.take (commonPrefixLen xs.reverse ys.reverse)).reverse =
      ys.drop (ys.length - commonSuffixLen xs ys) := by
    rw [List.take_reverse]
    simp [commonSuffixLen]
  rw [← h1, ← h2, htake]

private theorem commonSuffixLen_le_left (xs ys : List String) :
    commonSuffixLen xs ys ≤ xs.length := by
  simpa [commonSuffixLen, List.length_reverse] using
    commonPrefixLen_le_left xs.reverse ys.reverse

/-- Main reverse-delta roundtrip theorem: for ALL strings `newText` and `oldText`,
    `applyReverseDelta newText (computeReverseDelta newText oldText) = oldText`. -/
theorem applyReverseDelta_computeReverseDelta (newText oldText : String) :
    applyReverseDelta newText (computeReverseDelta newText oldText) = oldText := by
  unfold computeReverseDelta
  split
  · next h =>
    have heq : newText = oldText := beq_iff_eq.mp h
    simp [applyReverseDelta, heq]
  · simp only [applyReverseDelta, Bool.false_eq_true, ↓reduceIte]
    let newLines := splitLinesKeepEnds newText
    let oldLines := splitLinesKeepEnds oldText
    let p := commonPrefixLen newLines oldLines
    let newRem := newLines.drop p
    let oldRem := oldLines.drop p
    let s := commonSuffixLen newRem oldRem
    let midOld := oldRem.take (oldRem.length - s)
    let midNewLen := newRem.length - s
    have hp_new : p ≤ newLines.length := commonPrefixLen_le_left newLines oldLines
    have hs_new : s ≤ newRem.length := commonSuffixLen_le_left newRem oldRem
    have hnewRem_len : newRem.length = newLines.length - p := List.length_drop
    have hs_total : s ≤ newLines.length - p := by simpa [hnewRem_len] using hs_new
    have hprefix_eq : newLines.take p = oldLines.take p := take_commonPrefixLen_eq newLines oldLines
    have hslice_prefix : sliceList newLines 0 p = oldLines.take p := by
      simp [sliceList, hprefix_eq]
    have hslice_suffix : sliceList newLines (newLines.length - s) newLines.length = oldRem.drop (oldRem.length - s) := by
      have hdrop_eq : newLines.drop (newLines.length - s) = newRem.drop (newRem.length - s) := by
        simp only [newRem, List.drop_drop, List.length_drop]
        congr 1
        omega
      have hdrop_take : (newLines.drop (newLines.length - s)).take (newLines.length - (newLines.length - s)) =
          newLines.drop (newLines.length - s) := by
        apply List.take_of_length_le
        simp
      rw [sliceList, hdrop_take, hdrop_eq]
      exact suffix_take_eq newRem oldRem
    have hpref_res :
        (if p > 0 then [DeltaOp.eq 0 p] else []).foldl (fun acc op => acc ++ applyDeltaOp newLines op) [] =
          oldLines.take p := by
      split
      · simp [applyDeltaOp, hslice_prefix]
      · next hp0 =>
        have hpz : p = 0 := by omega
        simp [hpz]
    have hmid_res : ∀ (init : List String),
        (if midOld.isEmpty then ([] : List DeltaOp)
         else if midNewLen == 0 then [.ins midOld] else [.rep midOld]).foldl
          (fun acc op => acc ++ applyDeltaOp newLines op) init = init ++ midOld := by
      intro init
      split
      · next hemp =>
        have hm : midOld = [] := List.isEmpty_iff.mp hemp
        simp [hm]
      · split <;> simp [applyDeltaOp]
    have hsuf_res : ∀ (init : List String),
        (if s > 0 then [DeltaOp.eq (newLines.length - s) newLines.length] else []).foldl
          (fun acc op => acc ++ applyDeltaOp newLines op) init =
          init ++ oldRem.drop (oldRem.length - s) := by
      intro init
      split
      · simp [applyDeltaOp, hslice_suffix]
      · next hs0 =>
        have hsz : s = 0 := by omega
        have hlen : oldRem.length - s = oldRem.length := by omega
        simp [hlen, List.drop_length]
    change String.join
        (((if p > 0 then [DeltaOp.eq 0 p] else []) ++
            (if midOld.isEmpty then ([] : List DeltaOp)
             else if midNewLen == 0 then [.ins midOld] else [.rep midOld]) ++
            (if s > 0 then [DeltaOp.eq (newLines.length - s) newLines.length] else [])).foldl
          (fun acc op => acc ++ applyDeltaOp newLines op) []) = oldText
    rw [List.foldl_append, List.foldl_append, hpref_res, hmid_res, hsuf_res]
    have hreconstruct :
        oldLines.take p ++ midOld ++ oldRem.drop (oldRem.length - s) = oldLines := by
      rw [List.append_assoc]
      have hmid_app : midOld ++ oldRem.drop (oldRem.length - s) = oldRem :=
        List.take_append_drop (oldRem.length - s) oldRem
      rw [hmid_app]
      exact List.take_append_drop p oldLines
    rw [hreconstruct]
    exact join_splitLinesKeepEnds oldText

/-- Non-vacuity witness: multi-line edit with replacement and insertion round-trips losslessly. -/
theorem applyReverseDelta_multiline_witness :
    let oldText := "alpha\nbeta\ngamma"
    let newText := "alpha\ndelta\nepsilon\ngamma\nzeta"
    applyReverseDelta newText (computeReverseDelta newText oldText) = oldText :=
  applyReverseDelta_computeReverseDelta _ _

/-- Non-vacuity witness: empty string to multi-line and back round-trips losslessly. -/
theorem applyReverseDelta_empty_witness :
    applyReverseDelta "" (computeReverseDelta "" "hello\nworld\n") = "hello\nworld\n" ∧
    applyReverseDelta "hello\nworld\n" (computeReverseDelta "hello\nworld\n" "") = "" :=
  ⟨applyReverseDelta_computeReverseDelta _ _, applyReverseDelta_computeReverseDelta _ _⟩

/-- Single-step `docPut` + `docGet` roundtrip:
    After updating an existing document from `prevText` to `newText`,
    `docGet` at `state.headRev` (the previous revision) reconstructs `prevText`,
    and `docGet` at `newRev` returns `newText`. -/
theorem docPut_update_docGet_roundtrip
    (state : DocState) (prevText newText : String)
    (prevPayload newPayload : DocPayload)
    (hexists : state.headRev = 1)
    (hp : state.headPayload? = some prevPayload)
    (ht : state.headText? = some prevText)
    (hrevs : state.revisions = [{ rev := 1, content := prevText, contentHash := prevPayload.contentHash }])
    (hne : prevPayload ≠ newPayload) :
    ∃ out, docPut state newText newPayload (some 1) true = .ok out ∧
      docGet out.state (some 1) = .ok (1, prevText) ∧
      docGet out.state (some 2) = .ok (2, newText) := by
  have hput : docPut state newText newPayload (some 1) true =
      .ok { rev := 2
            status := .updated
            state := { headRev := 2
                       headText? := some newText
                       headPayload? := some newPayload
                       revisions := [
                         { rev := 1
                           content := prevText
                           contentHash := prevPayload.contentHash
                           reverseDelta := some (computeReverseDelta newText prevText) },
                         { rev := 2
                           content := newText
                           contentHash := newPayload.contentHash
                           reverseDelta := none }
                       ] } } := by
    unfold docPut checkCas
    have hbeq_false : (prevPayload == newPayload) = false := beq_false_of_ne hne
    simp [hexists, hp, ht, hrevs, hbeq_false]
  refine ⟨_, hput, ?_, ?_⟩
  · unfold docGet walkReverseDeltas
    simp [applyReverseDelta_computeReverseDelta]
  · unfold docGet
    simp

/-- Non-vacuity witness for `docPut_update_docGet_roundtrip` and `docGet_head_returns_headText`:
    updating `"v1"` to `"v2"` allows `docGet` at rev `1` to reconstruct `"v1"` and rev `2` to return `"v2"`. -/
theorem docPut_update_docGet_roundtrip_witness :
    let s1 : DocState :=
      { headRev := 1
        headText? := some "v1"
        headPayload? := some { contentHash := "h1" }
        revisions := [{ rev := 1, content := "v1", contentHash := "h1" }] }
    match docPut s1 "v2" { contentHash := "h2" } (some 1) true with
    | .ok out =>
      out.rev = 2 ∧
        docGet out.state (some 1) = .ok (1, "v1") ∧
        docGet out.state (some 2) = .ok (2, "v2")
    | .error _ => False := by
  simp [docPut, checkCas, docGet, walkReverseDeltas, applyReverseDelta_computeReverseDelta]

/-! ## Line-range slicing (`sliceDocLines`) proofs -/

theorem sliceDocLines_rejects_zero_offset (text : String) (limit? : Option Nat) :
    sliceDocLines text (some 0) limit? = .error "offset must be >= 1" := by
  rfl

theorem sliceDocLines_rejects_zero_limit (text : String) (offset? : Option Nat)
    (hoff : offset? ≠ some 0) :
    sliceDocLines text offset? (some 0) = .error "limit must be >= 1" := by
  cases offset? with
  | none => rfl
  | some n =>
    cases n with
    | zero => exact absurd rfl hoff
    | succ k => rfl

/-- Omitting both `offset` and `limit` returns the exact original text with `truncated = false`. -/
theorem sliceDocLines_full_roundtrip (text : String) :
    sliceDocLines text none none =
      .ok {
        content := text
        totalLines := (splitLinesKeepEnds text).length
        lineOffset := 1
        linesReturned := (splitLinesKeepEnds text).length
        truncated := false
      } := by
  simp [sliceDocLines, join_splitLinesKeepEnds]

/-- Returned line count never exceeds `limit`. -/
theorem sliceDocLines_bounded_by_limit (text : String) (offset? : Option Nat) (lim : Nat)
    (res : LineSliceResult)
    (hok : sliceDocLines text offset? (some lim) = .ok res) :
    res.linesReturned ≤ lim := by
  cases offset? with
  | none =>
    cases lim with
    | zero => simp [sliceDocLines] at hok
    | succ k =>
      simp only [sliceDocLines, Option.getD_none, Nat.sub_self, List.drop_zero,
        Except.ok.injEq] at hok
      subst hok
      simp [List.length_take]
      omega
  | some off =>
    cases off with
    | zero => simp [sliceDocLines] at hok
    | succ o =>
      cases lim with
      | zero => simp [sliceDocLines] at hok
      | succ k =>
        simp only [sliceDocLines, Option.getD_some, Nat.add_sub_cancel, Except.ok.injEq] at hok
        subst hok
        simp [List.length_take]
        omega

/-- Reading starting past EOF yields empty content, 0 lines returned, and `truncated = false`. -/
theorem sliceDocLines_past_eof_empty (text : String) (off : Nat) (limit? : Option Nat)
    (res : LineSliceResult)
    (hgt : (splitLinesKeepEnds text).length < off)
    (hok : sliceDocLines text (some off) limit? = .ok res) :
    res.content = "" ∧ res.linesReturned = 0 ∧ res.truncated = false := by
  cases off with
  | zero => omega
  | succ o =>
    have hdrop : (splitLinesKeepEnds text).drop o = [] :=
      List.drop_eq_nil_of_le (by omega)
    cases limit? with
    | none =>
      simp only [sliceDocLines, Option.getD_some, Nat.add_sub_cancel, hdrop, List.length_nil,
        String.join_nil, Except.ok.injEq] at hok
      subst hok
      refine ⟨rfl, rfl, ?_⟩
      simp only [decide_eq_false_iff_not]
      omega
    | some lim =>
      cases lim with
      | zero => simp [sliceDocLines] at hok
      | succ k =>
        simp only [sliceDocLines, Option.getD_some, Nat.add_sub_cancel, hdrop, List.take_nil,
          List.length_nil, String.join_nil, Except.ok.injEq] at hok
        subst hok
        refine ⟨rfl, rfl, ?_⟩
        simp only [decide_eq_false_iff_not]
        omega

/-- Lossless pagination: reading lines `[1, k]` then `[k + 1, EOF]` concatenates to the exact original `text`. -/
theorem sliceDocLines_concat_adjacent (text : String) (k : Nat) (hk : k > 0) :
    match sliceDocLines text (some 1) (some k), sliceDocLines text (some (k + 1)) none with
    | .ok a, .ok b => a.content ++ b.content = text
    | _, _ => False := by
  cases k with
  | zero => omega
  | succ m =>
    simp only [sliceDocLines, Option.getD_some, Nat.sub_self, List.drop_zero, Nat.add_sub_cancel]
    rw [← String.join_append, List.take_append_drop, join_splitLinesKeepEnds]

/-- Non-vacuity witness for `sliceDocLines` on a 3-line document. -/
theorem sliceDocLines_witness :
    sliceDocLines "a\nb\nc\n" (some 2) (some 1) =
      .ok { content := "b\n", totalLines := 3, lineOffset := 2, linesReturned := 1, truncated := true } := by
  simp [sliceDocLines, splitLinesKeepEnds, splitLinesKeepEndsAux]

end ProspectaSpec.DocsStore

end
