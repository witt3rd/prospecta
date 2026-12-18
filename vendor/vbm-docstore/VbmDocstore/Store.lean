module

public import VbmDocstore.Delta

/-! # CAS `expected_rev` versioned store transitions for `vbm-docstore`

Pure Compare-And-Swap (`expectedRev`) transitions over `Store`:
- `findEntry`, `currentRev`, `get`: scoped lookup by `(VbmMemory.Scope, DocId)`.
- `getRev`: historical content reconstruction by walking `ReverseDelta` chains.
- `put`: CAS `expectedRev` transition with `maxDocBytes` / `maxHistoryDepth` checks
  and reverse-delta history recording. -/

namespace VbmDocstore

@[expose] public section

/-- Find the first `DocEntry` matching `(scope, id)` in `entries`. -/
def findEntry : List DocEntry → VbmMemory.Scope → DocId → Option DocEntry
  | [], _, _ => none
  | e :: rest, scope, id =>
    if e.scope == scope && e.id == id then some e else findEntry rest scope id

/-- Replace the first `DocEntry` matching `(scope, id)` in `entries`, or append `newEntry` if absent. -/
def replaceEntry : List DocEntry → VbmMemory.Scope → DocId → DocEntry → List DocEntry
  | [], _, _, newEntry => [newEntry]
  | e :: rest, scope, id, newEntry =>
    if e.scope == scope && e.id == id then newEntry :: rest
    else e :: replaceEntry rest scope id newEntry

/-- Current head revision of `(scope, id)` in `s` (`0` if absent). -/
def currentRev (s : Store) (scope : VbmMemory.Scope) (id : DocId) : Rev :=
  match findEntry s.entries scope id with
  | none => 0
  | some e => e.headRev

/-- Fetch the current `DocEntry` for `(scope, id)`, or `.error (.notFound id)`. -/
def get (s : Store) (scope : VbmMemory.Scope) (id : DocId) : Except Refusal DocEntry :=
  match findEntry s.entries scope id with
  | none => .error (.notFound id)
  | some e => .ok e

/-- Walk a reverse-delta history list from `cur` until `v.rev == target`. -/
def walkHistory (id : DocId) (target : Rev) : Content → List DocVersion → Except Refusal Content
  | _, [] => .error (.notFound id)
  | cur, v :: rest =>
    match applyReverse cur v.delta with
    | .error e => .error e
    | .ok prev =>
      if v.rev == target then
        .ok prev
      else
        walkHistory id target prev rest

/-- Reconstruct the content of `(scope, id)` at historical revision `rev`. -/
def getRev (s : Store) (scope : VbmMemory.Scope) (id : DocId) (rev : Rev) : Except Refusal Content :=
  if rev == 0 then
    .error (.notFound id)
  else
    match findEntry s.entries scope id with
    | none => .error (.notFound id)
    | some e =>
      if rev > e.headRev then
        .error (.notFound id)
      else if rev == e.headRev then
        .ok e.headContent
      else
        walkHistory id rev e.headContent e.history

/-- Compare-And-Swap write: succeeds iff `currentRev s scope id = expectedRev` and limits hold,
advancing `headRev` to `expectedRev + 1` and prepending the reverse delta to `history`. -/
def put (s : Store) (scope : VbmMemory.Scope) (id : DocId) (expectedRev : Rev) (content : Content) :
    Except Refusal (Store × Rev) :=
  match findEntry s.entries scope id with
  | none =>
    if expectedRev != 0 then
      .error (.revConflict expectedRev 0)
    else if content.size > maxDocBytes then
      .error (.limitExceeded "content exceeds maxDocBytes")
    else
      let newEntry : DocEntry := {
        id := id
        scope := scope
        headRev := 1
        headContent := content
        headDigest := sha256 content
        history := []
      }
      .ok ({ entries := replaceEntry s.entries scope id newEntry }, 1)
  | some e =>
    if expectedRev != e.headRev then
      .error (.revConflict expectedRev e.headRev)
    else if content.size > maxDocBytes then
      .error (.limitExceeded "content exceeds maxDocBytes")
    else if e.history.length >= maxHistoryDepth then
      .error (.limitExceeded "history exceeds maxHistoryDepth")
    else
      match diffReverse e.headContent content e.headRev with
      | .error err => .error err
      | .ok delta =>
        let newRev := e.headRev + 1
        let ver : DocVersion := {
          rev := e.headRev
          digest := e.headDigest
          delta := delta
        }
        let newEntry : DocEntry := {
          id := id
          scope := scope
          headRev := newRev
          headContent := content
          headDigest := sha256 content
          history := ver :: e.history
        }
        .ok ({ entries := replaceEntry s.entries scope id newEntry }, newRev)

end

end VbmDocstore
