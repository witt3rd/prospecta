module

@[expose] public section

namespace ProspectaSpec.DocsStore

/-! ## 1. Versioned Document CAS State Machine (`prospecta/docs_store.py:doc_put`, `doc_get`) -/

/-- Result status of a successful `doc_put` transition (`DocPutResult.status`). -/
inductive PutStatus where
  | created
  | updated
  | unchanged
  deriving Repr, DecidableEq, BEq, Inhabited

namespace PutStatus

def toString : PutStatus → String
  | .created => "created"
  | .updated => "updated"
  | .unchanged => "unchanged"

end PutStatus

/-- Pure specification state of a single versioned document `(bank_id, source)`.
    When `headRev = 0`, the document does not yet exist (`revisions = []`, `headPayload? = none`).
    When `headRev ≥ 1`, `headPayload? = some head` and `revisions` holds historical snapshots
    (in order `rev = 1, ..., headRev`, or as an indexed list of length `headRev`). -/
structure DocPayload where
  contentHash : String
  metadataKey : String := ""
  tagsKey : List String := []
  deriving Repr, DecidableEq, Inhabited

instance : BEq DocPayload := ⟨fun a b => decide (a = b)⟩
instance : LawfulBEq DocPayload where
  eq_of_beq h := of_decide_eq_true h
  rfl := decide_eq_true rfl

/-- Stored revision record in the pure model:
    `content` is the canonical text at that revision, `contentHash` is its hash,
    `reverseDelta?` is `none` for HEAD (or empty string in SQL) and `some delta` once superseded. -/
structure RevRecord (Delta : Type) where
  rev : Nat
  content : String
  contentHash : String
  reverseDelta : Option Delta := none
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Line-level reverse-delta opcode matching `prospecta/docs_store.py`:
    * `eq i1 i2` — copy slice `cur_lines[i1:i2]` from current (newer) text's lines
    * `rep lines` — emit replacement lines from `old_lines`
    * `ins lines` — emit inserted lines from `old_lines`

    incubating: candidate vbm-docstore -/
inductive DeltaOp where
  | eq (i1 i2 : Nat)
  | rep (lines : List String)
  | ins (lines : List String)
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Reverse-delta payload matching `{"v": 1, "noop"?: true, "ops": [...]}` in `prospecta/docs_store.py`.

    incubating: candidate vbm-docstore -/
structure ReverseDelta where
  noop : Bool := false
  ops : List DeltaOp := []
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Pure state of a single versioned document `(bank_id, source)`.
    * `headRev = 0`: document does not exist yet (`head? = none`, `revisions = []`).
    * `headRev ≥ 1`: document exists at `headRev`, `head? = some (headText, headPayload)`,
      and `revisions` stores revisions `[1 .. headRev]` in ascending `rev` order.

    incubating: candidate vbm-docstore, vbm-memory -/
structure DocState where
  headRev : Nat := 0
  headText? : Option String := none
  headPayload? : Option DocPayload := none
  revisions : List (RevRecord ReverseDelta) := []
  deriving Repr, DecidableEq, BEq, Inhabited

namespace DocState

def empty : DocState := {}

def existsDoc (s : DocState) : Bool :=
  s.headRev > 0

end DocState

/-- Errors raised by `docPut` / `docGet` CAS and lookup transitions. -/
inductive DocError where
  | invalidSource
  | invalidExpectedRev
  | revisionConflict (expectedRev actualRev : Nat)
  | documentNotFound (rev? : Option Nat)
  | integrityMismatch (rev : Nat)
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Output of a successful `docPut` transition. -/
structure PutOutput where
  rev : Nat
  status : PutStatus
  state : DocState
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Split a string into lines keeping trailing `\n`, matching Python `str.splitlines(keepends=True)`
    for `\n` line endings:
    * `""` → `[]`
    * `"a\nb"` → `["a\n", "b"]`
    * `"a\nb\n"` → `["a\n", "b\n"]` -/
def splitLinesKeepEndsAux (acc : List Char) (out : List String) : List Char → List String
  | [] =>
    if acc.isEmpty then out.reverse
    else (String.ofList acc.reverse :: out).reverse
  | c :: cs =>
    if c == '\n' then
      splitLinesKeepEndsAux [] (String.ofList (c :: acc).reverse :: out) cs
    else
      splitLinesKeepEndsAux (c :: acc) out cs

def splitLinesKeepEnds (s : String) : List String :=
  splitLinesKeepEndsAux [] [] s.toList

/-- Compute a canonical lossless `ReverseDelta` transforming `newText` → `oldText`.
    * If `newText == oldText`, emits `{ noop := true, ops := [] }` (matching Python's `noop: True`).
    * Otherwise, splits `newText` and `oldText` into keep-ends lines, matches maximal common
      prefix/suffix via `eq` slices and emits `rep`/`ins` for the differing middle, or a full `rep`. -/
def commonPrefixLen : List String → List String → Nat
  | a :: as, b :: bs => if a == b then 1 + commonPrefixLen as bs else 0
  | _, _ => 0

def commonSuffixLen (a b : List String) : Nat :=
  commonPrefixLen a.reverse b.reverse

def computeReverseDelta (newText oldText : String) : ReverseDelta :=
  if newText == oldText then
    { noop := true, ops := [] }
  else
    let newLines := splitLinesKeepEnds newText
    let oldLines := splitLinesKeepEnds oldText
    let nLen := newLines.length
    let oLen := oldLines.length
    let p := commonPrefixLen newLines oldLines
    let newRem := newLines.drop p
    let oldRem := oldLines.drop p
    let s := commonSuffixLen newRem oldRem
    let midOld := oldRem.take (oldRem.length - s)
    let midNewLen := newRem.length - s
    let opsPrefix : List DeltaOp := if p > 0 then [.eq 0 p] else []
    let opsMid : List DeltaOp :=
      if midOld.isEmpty then
        []
      else if midNewLen == 0 then
        [.ins midOld]
      else
        [.rep midOld]
    let opsSuffix : List DeltaOp :=
      if s > 0 then [.eq (nLen - s) nLen] else []
    let _ := oLen
    { noop := false, ops := opsPrefix ++ opsMid ++ opsSuffix }

/-- Slice `xs[i1:i2]` (0-indexed half-open `[i1, i2)`), matching Python list slicing. -/
def sliceList {α : Type} (xs : List α) (i1 i2 : Nat) : List α :=
  (xs.drop i1).take (i2 - i1)

/-- Apply a single `DeltaOp` against `curLines`. -/
def applyDeltaOp (curLines : List String) : DeltaOp → List String
  | .eq i1 i2 => sliceList curLines i1 i2
  | .rep lines => lines
  | .ins lines => lines

/-- Apply a `ReverseDelta` to `currentText`, matching `prospecta/docs_store.py:apply_reverse_delta`.

    incubating: candidate vbm-docstore -/
def applyReverseDelta (currentText : String) (delta : ReverseDelta) : String :=
  if delta.noop then
    currentText
  else
    let curLines := splitLinesKeepEnds currentText
    let out := delta.ops.foldl (fun acc op => acc ++ applyDeltaOp curLines op) []
    String.join out

/-- Check CAS precondition on `expectedRev?` against `actualRev` (`0` when document absent):
    * `none` → allowed
    * `some exp` → allowed iff `exp == actualRev` -/
def checkCas (expectedRev? : Option Nat) (actualRev : Nat) : Except DocError Unit :=
  match expectedRev? with
  | none => .ok ()
  | some exp =>
    if exp == actualRev then .ok ()
    else .error (.revisionConflict exp actualRev)

/-- Pure `doc_put` state transition (`prospecta/docs_store.py:doc_put`):
    * Validates `source` is non-blank (if `isNonBlank` check requested via `validSource`).
    * If `state.headRev = 0` (absent):
      - CAS requires `expectedRev?` to be `none` or `some 0`.
      - Creates rev `1`, `status = .created`, `revisions = [RevRecord 1 content hash none]`.
    * If `state.headRev ≥ 1` (exists):
      - CAS requires `expectedRev?` to be `none` or `some state.headRev`.
      - If `headPayload == newPayload`, returns `status = .unchanged` with `state` unmodified.
      - Otherwise bumps `newRev = state.headRev + 1`, attaches `computeReverseDelta content prevText`
        to the previous HEAD revision record, appends new HEAD revision record with `reverseDelta = none`.

    incubating: candidate vbm-docstore, vbm-memory -/
def docPut
    (state : DocState)
    (content : String)
    (payload : DocPayload)
    (expectedRev? : Option Nat := none)
    (validSource : Bool := true) : Except DocError PutOutput :=
  if !validSource then
    .error .invalidSource
  else if state.headRev == 0 then
    match checkCas expectedRev? 0 with
    | .error e => .error e
    | .ok () =>
      let rec1 : RevRecord ReverseDelta :=
        { rev := 1, content := content, contentHash := payload.contentHash, reverseDelta := none }
      let nextState : DocState :=
        { headRev := 1
          headText? := some content
          headPayload? := some payload
          revisions := [rec1] }
      .ok { rev := 1, status := .created, state := nextState }
  else
    match checkCas expectedRev? state.headRev with
    | .error e => .error e
    | .ok () =>
      match state.headPayload?, state.headText? with
      | some prevPayload, some prevText =>
        if prevPayload == payload then
          .ok { rev := state.headRev, status := .unchanged, state := state }
        else
          let newRev := state.headRev + 1
          let delta := computeReverseDelta content prevText
          let updatedRevs := state.revisions.map fun r =>
            if r.rev == state.headRev then { r with reverseDelta := some delta } else r
          let newRec : RevRecord ReverseDelta :=
            { rev := newRev, content := content, contentHash := payload.contentHash, reverseDelta := none }
          let nextState : DocState :=
            { headRev := newRev
              headText? := some content
              headPayload? := some payload
              revisions := updatedRevs ++ [newRec] }
          .ok { rev := newRev, status := .updated, state := nextState }
      | _, _ => .error (.documentNotFound none)

/-- Walk backwards from `headText` through `revisions` down to `targetRev`, applying each
    stored reverse delta (`rev = headRev - 1` down to `targetRev`), matching `doc_get`. -/
def walkReverseDeltas (headText : String) (targetRev headRev : Nat)
    (revs : List (RevRecord ReverseDelta)) : Option String :=
  if targetRev == headRev then
    some headText
  else if targetRev == 0 || targetRev > headRev then
    none
  else
    let descending := revs.reverse.filter (fun r => r.rev >= targetRev && r.rev < headRev)
    let expectedRevs := (List.range (headRev - targetRev)).map (fun k => headRev - 1 - k)
    if descending.map (fun r => r.rev) != expectedRevs then
      none
    else
      some (descending.foldl (fun txt r =>
        match r.reverseDelta with
        | none => txt
        | some delta => applyReverseDelta txt delta) headText)

/-- Pure `doc_get` read (`prospecta/docs_store.py:doc_get`).

    incubating: candidate vbm-docstore, vbm-memory -/
def docGet (state : DocState) (rev? : Option Nat := none) : Except DocError (Nat × String) :=
  if state.headRev == 0 then
    .error (.documentNotFound rev?)
  else
    match state.headText? with
    | none => .error (.documentNotFound rev?)
    | some headText =>
      let target := rev?.getD state.headRev
      if target == 0 || target > state.headRev then
        .error (.documentNotFound rev?)
      else if target == state.headRev then
        .ok (state.headRev, headText)
      else
        match walkReverseDeltas headText target state.headRev state.revisions with
        | none => .error (.documentNotFound rev?)
        | some reconstructed => .ok (target, reconstructed)

/-- Result of slicing a document by 1-indexed line `offset` and optional `limit`. -/
structure LineSliceResult where
  content : String
  totalLines : Nat
  lineOffset : Nat
  linesReturned : Nat
  truncated : Bool
  deriving DecidableEq, Repr, Inhabited

/-- Slice `text` by 1-indexed line `offset?` (default `1`) and optional max line count `limit?`.
    Rejects `offset? = some 0` or `limit? = some 0`. Preserves exact line endings via
    `splitLinesKeepEnds`. -/
def sliceDocLines (text : String) (offset? : Option Nat := none) (limit? : Option Nat := none) :
    Except String LineSliceResult :=
  match offset? with
  | some 0 => .error "offset must be >= 1"
  | _ =>
    match limit? with
    | some 0 => .error "limit must be >= 1"
    | _ =>
      let lines := splitLinesKeepEnds text
      let total := lines.length
      let effOffset := offset?.getD 1
      let startIdx := effOffset - 1
      let afterOffset := lines.drop startIdx
      let selected := match limit? with
        | none => afterOffset
        | some lim => afterOffset.take lim
      let returned := selected.length
      let isTruncated := decide (startIdx + returned < total)
      .ok {
        content := String.join selected
        totalLines := total
        lineOffset := effOffset
        linesReturned := returned
        truncated := isTruncated
      }

end ProspectaSpec.DocsStore

end
