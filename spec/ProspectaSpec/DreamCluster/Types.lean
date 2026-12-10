module

public import ProspectaSpec.Dream.Types

@[expose] public section

namespace ProspectaSpec.DreamCluster

open ProspectaSpec
open ProspectaSpec.Dream

/-- Default cosine threshold `0.90 = 90 / 100` (`prospecta/dream.py:DEFAULT_COSINE_THRESHOLD`). -/
def defaultCosineThreshold : ExactRat :=
  { num := 90, den := 100, den_pos := by decide }

/-- Default Jaccard threshold `0.85 = 85 / 100` (`prospecta/dream.py:DEFAULT_JACCARD_THRESHOLD`). -/
def defaultJaccardThreshold : ExactRat :=
  { num := 85, den := 100, den_pos := by decide }

/-- Match signal emitted for a near-duplicate cluster (`prospecta/dream.py:cluster_near_duplicates`). -/
inductive MatchSignal where
  | exactTsv
  | pgvector
  deriving Repr, DecidableEq, BEq, Inhabited

namespace MatchSignal

def toString : MatchSignal → String
  | .exactTsv => "exact_tsv"
  | .pgvector => "pgvector"

def ofString? : String → Option MatchSignal
  | "exact_tsv" => some .exactTsv
  | "pgvector" => some .pgvector
  | _ => none

end MatchSignal

/-- Pure specification view of a `NoteSnapshot` for clustering, guardrails, and canonical selection.
    `embedding?` uses `List Int` (exact integer/scaled coordinates) and `exactTokens` uses
    deduplicated token lists (`List String`). -/
structure ClusterNoteView where
  note : NoteView
  embedding? : Option (List Int) := none
  exactTokens : List String := []
  deriving Repr, DecidableEq, BEq, Inhabited

namespace ClusterNoteView

def documentId (n : ClusterNoteView) : String := n.note.documentId
def source (n : ClusterNoteView) : String := n.note.source
def considered (n : ClusterNoteView) : Nat := n.note.considered
def recalled (n : ClusterNoteView) : Nat := n.note.recalled
def used (n : ClusterNoteView) : Nat := n.note.used
def harmful (n : ClusterNoteView) : Nat := n.note.harmful
def verificationStatus (n : ClusterNoteView) : VerificationStatus := n.note.verificationStatus
def isSuperseded (n : ClusterNoteView) : Bool := n.note.isSuperseded
def isHarmful (n : ClusterNoteView) : Bool := n.note.isHarmful

end ClusterNoteView

/-! ## Exact Cosine and Jaccard Predicates -/

/-- Exact integer dot product of two equal-length integer vectors. -/
def intDot : List Int → List Int → Int
  | x :: xs, y :: ys => x * y + intDot xs ys
  | _, _ => 0

/-- Exact squared Euclidean norm of an integer vector. -/
def intNormSq (v : List Int) : Int :=
  intDot v v

/-- Exact cosine similarity threshold predicate without `sqrt` or floats:
    for `cosineThreshold = t` (`t ≥ 0`) and vectors `a`, `b`:
    - `a` and `b` must be non-empty of equal length,
    - `normSq a > 0` and `normSq b > 0`,
    - `dot(a, b) * t.den ≥ 0` (non-negative cosine when `t ≥ 0`) or handled via
      `0 ≤ dot(a, b)` when `0 ≤ t`, and
    - `dot(a, b)^2 * t.den^2 ≥ t.num^2 * normSq(a) * normSq(b)` (when `t ≥ 0`),
    or when `t < 0`: either `0 ≤ dot(a, b)` or
      `dot(a, b)^2 * t.den^2 ≤ t.num^2 * normSq(a) * normSq(b)`.
    When `t ≥ 0`, this is exact equivalence to `dot / sqrt(na * nb) ≥ t`. -/
def cosineMeetsThreshold (a b : List Int) (threshold : ExactRat) : Bool :=
  if a.isEmpty || b.isEmpty || a.length != b.length then
    false
  else
    let na := intNormSq a
    let nb := intNormSq b
    if na ≤ 0 || nb ≤ 0 then
      false
    else
      let dot := intDot a b
      let d := Int.ofNat threshold.den
      let lhs := dot * dot * d * d
      let rhs := threshold.num * threshold.num * na * nb
      if threshold.num ≥ 0 then
        decide (0 ≤ dot ∧ rhs ≤ lhs)
      else
        decide (0 ≤ dot ∨ lhs ≤ rhs)

/-- Optional-vector wrapper matching `cosine_similarity(ni.embedding, nj.embedding) >= threshold`. -/
def embeddingMeetsThreshold (a? b? : Option (List Int)) (threshold : ExactRat) : Bool :=
  match a?, b? with
  | some a, some b => cosineMeetsThreshold a b threshold
  | _, _ => false

/-- Deduplicated token list (`frozenset[str]` model). -/
def dedupTokens (toks : List String) : List String :=
  toks.eraseDups

/-- Count of tokens in `a` that also appear in `b` (intersection cardinality on deduplicated lists). -/
def tokenInterCount (a b : List String) : Nat :=
  let da := dedupTokens a
  let db := dedupTokens b
  (da.filter (fun t => db.contains t)).length

/-- Union cardinality on deduplicated token lists: `|A ∪ B| = |A| + |B| - |A ∩ B|`. -/
def tokenUnionCount (a b : List String) : Nat :=
  let da := dedupTokens a
  let db := dedupTokens b
  let inter := (da.filter (fun t => db.contains t)).length
  da.length + db.length - inter

/-- Exact rational Jaccard similarity `|A ∩ B| / |A ∪ B|`, or `0` when either set is empty. -/
def exactJaccard (a b : List String) : ExactRat :=
  let da := dedupTokens a
  let db := dedupTokens b
  if da.isEmpty || db.isEmpty then
    ExactRat.zero
  else
    let inter := (da.filter (fun t => db.contains t)).length
    let union := da.length + db.length - inter
    if h : union > 0 then
      { num := Int.ofNat inter, den := union, den_pos := h }
    else
      ExactRat.zero

/-- Exact Jaccard threshold predicate (`jaccard_similarity(a, b) >= threshold`). -/
def jaccardMeetsThreshold (a b : List String) (threshold : ExactRat) : Bool :=
  let da := dedupTokens a
  let db := dedupTokens b
  if da.isEmpty || db.isEmpty then
    ExactRat.le threshold ExactRat.zero
  else
    ExactRat.le threshold (exactJaccard da db)

/-- Edge predicate between two `ClusterNoteView`s in `cluster_near_duplicates`. -/
def notesSimilar
    (cosineThreshold jaccardThreshold : ExactRat)
    (a b : ClusterNoteView) : Bool :=
  embeddingMeetsThreshold a.embedding? b.embedding? cosineThreshold ||
  jaccardMeetsThreshold a.exactTokens b.exactTokens jaccardThreshold

/-! ## `_filter_notes` Guardrails -/

/-- Filter `ClusterNoteView`s by `includeSuperseded` and `includeHarmful` guardrails (`_filter_notes`). -/
def filterClusterNotes
    (notes : List ClusterNoteView)
    (includeSuperseded : Bool := false)
    (includeHarmful : Bool := true) : List ClusterNoteView :=
  notes.filter fun n =>
    (!n.isSuperseded || includeSuperseded) && (!n.isHarmful || includeHarmful)

/-! ## `_canonical_rank_key` Total Order -/

/-- Tuple key mirroring `prospecta/dream.py:_canonical_rank_key`:
    `(is_superseded, is_harmful, is_verified, -used, -recalled, harmful, -considered, source, document_id)`. -/
structure CanonicalRankKey where
  isSuperseded : Nat
  isHarmful : Nat
  isVerified : Nat
  negUsed : Int
  negRecalled : Int
  harmful : Nat
  negConsidered : Int
  source : String
  documentId : String
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Compute `_canonical_rank_key(note)`. -/
def canonicalRankKey (n : ClusterNoteView) : CanonicalRankKey :=
  { isSuperseded := if n.isSuperseded then 1 else 0
    isHarmful := if n.isHarmful then 1 else 0
    isVerified := if n.verificationStatus == .verified then 0 else 1
    negUsed := -Int.ofNat n.used
    negRecalled := -Int.ofNat n.recalled
    harmful := n.harmful
    negConsidered := -Int.ofNat n.considered
    source := n.source
    documentId := n.documentId }

/-- Strict lexicographic order on `CanonicalRankKey`. -/
def CanonicalRankKey.lt (a b : CanonicalRankKey) : Bool :=
  if a.isSuperseded != b.isSuperseded then a.isSuperseded < b.isSuperseded
  else if a.isHarmful != b.isHarmful then a.isHarmful < b.isHarmful
  else if a.isVerified != b.isVerified then a.isVerified < b.isVerified
  else if a.negUsed != b.negUsed then decide (a.negUsed < b.negUsed)
  else if a.negRecalled != b.negRecalled then decide (a.negRecalled < b.negRecalled)
  else if a.harmful != b.harmful then a.harmful < b.harmful
  else if a.negConsidered != b.negConsidered then decide (a.negConsidered < b.negConsidered)
  else if a.source != b.source then a.source < b.source
  else a.documentId < b.documentId

/-- Total preorder `a ≤ b` on `CanonicalRankKey` (`¬ (b < a)`). -/
def CanonicalRankKey.le (a b : CanonicalRankKey) : Bool :=
  !CanonicalRankKey.lt b a

/-- Note-level rank comparison `canonicalRankLe a b` (`key(a) ≤ key(b)`). -/
def canonicalRankLe (a b : ClusterNoteView) : Bool :=
  CanonicalRankKey.le (canonicalRankKey a) (canonicalRankKey b)

/-- Structural insertion helper for deterministic sorting. -/
def insertBy {α : Type} (le : α → α → Bool) (x : α) : List α → List α
  | [] => [x]
  | y :: ys => if le x y then x :: y :: ys else y :: insertBy le x ys

/-- Structural insertion sort (kernel-reducible for `decide` witnesses). -/
def sortBy {α : Type} (le : α → α → Bool) : List α → List α
  | [] => []
  | x :: xs => insertBy le x (sortBy le xs)

/-- Sort notes deterministically by `_canonical_rank_key`. -/
def rankClusterNotes (notes : List ClusterNoteView) : List ClusterNoteView :=
  sortBy canonicalRankLe notes

/-! ## Connected-Component Clustering -/

/-- One step of transitive closure over an adjacency predicate `adj` on `active`:
    returns the reachable subset from `frontier` within `active`. -/
def reachStep
    (adj : ClusterNoteView → ClusterNoteView → Bool)
    (active : List ClusterNoteView)
    (visited frontier : List Nat) : List Nat :=
  let next :=
    (List.range active.length).filter fun j =>
      !visited.contains j &&
      frontier.any fun i =>
        match active[i]?, active[j]? with
        | some ni, some nj => i != j && (adj ni nj || adj nj ni)
        | _, _ => false
  next

/-- Fuel-bounded BFS collecting all indices in the connected component of `start` in `active`. -/
def bfsComponentAux
    (adj : ClusterNoteView → ClusterNoteView → Bool)
    (active : List ClusterNoteView) :
    Nat → List Nat → List Nat → List Nat
  | 0, visited, _ => visited
  | fuel + 1, visited, frontier =>
    if frontier.isEmpty then
      visited
    else
      let next := reachStep adj active visited frontier
      bfsComponentAux adj active fuel (visited ++ next) next

/-- Connected component of index `start` in `active` (ordered by index). -/
def componentIndices
    (adj : ClusterNoteView → ClusterNoteView → Bool)
    (active : List ClusterNoteView)
    (start : Nat) : List Nat :=
  if start < active.length then
    let visited := bfsComponentAux adj active active.length [start] [start]
    sortBy (fun a b => decide (a ≤ b)) visited
  else
    []

/-- Partition `active` indices `[0 .. active.length - 1]` into connected components. -/
def partitionComponentsAux
    (adj : ClusterNoteView → ClusterNoteView → Bool)
    (active : List ClusterNoteView) :
    List Nat → List Nat → List (List Nat)
  | [], _ => []
  | i :: rest, seen =>
    if seen.contains i then
      partitionComponentsAux adj active rest seen
    else
      let comp := componentIndices adj active i
      comp :: partitionComponentsAux adj active rest (seen ++ comp)

/-- Connected-component clusters with `notes.length ≥ 2`, ranked canonically. -/
structure DreamClusterSpec where
  notes : List ClusterNoteView
  canonical : ClusterNoteView
  duplicates : List ClusterNoteView
  matchSignals : List MatchSignal
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Compute `matchSignals` for a cluster's ranked notes (`pgvector` / `exact_tsv` sorted). -/
def clusterMatchSignals
    (cosineThreshold jaccardThreshold : ExactRat)
    (notes : List ClusterNoteView) : List MatchSignal :=
  let hasVec :=
    notes.any fun a =>
      notes.any fun b =>
        a.documentId != b.documentId &&
        embeddingMeetsThreshold a.embedding? b.embedding? cosineThreshold
  let hasTsv :=
    notes.any fun a =>
      notes.any fun b =>
        a.documentId != b.documentId &&
        jaccardMeetsThreshold a.exactTokens b.exactTokens jaccardThreshold
  let s1 := if hasTsv then [MatchSignal.exactTsv] else []
  let s2 := if hasVec then [MatchSignal.pgvector] else []
  s1 ++ s2

/-- Pure specification of `prospecta/dream.py:cluster_near_duplicates`.
    1. Filters `notes` with `filterClusterNotes` (`includeSuperseded`, `includeHarmful`).
    2. Computes connected components under `notesSimilar cosineThreshold jaccardThreshold`.
    3. Drops singletons (`comp.length < 2`).
    4. Sorts each component by `canonicalRankKey` (`canonical = ranked[0]`, `duplicates = ranked[1:]`). -/
def clusterNearDuplicates
    (notes : List ClusterNoteView)
    (cosineThreshold : ExactRat := defaultCosineThreshold)
    (jaccardThreshold : ExactRat := defaultJaccardThreshold)
    (includeSuperseded : Bool := false)
    (includeHarmful : Bool := true) : List DreamClusterSpec :=
  let active := filterClusterNotes notes includeSuperseded includeHarmful
  if active.length < 2 then
    []
  else
    let adj := notesSimilar cosineThreshold jaccardThreshold
    let comps := partitionComponentsAux adj active (List.range active.length) []
    comps.filterMap fun idxs =>
      if idxs.length < 2 then
        none
      else
        let groupNotes := idxs.filterMap (fun i => active[i]?)
        let ranked := rankClusterNotes groupNotes
        match ranked with
        | [] => none
        | [_] => none
        | canonical :: duplicates =>
          some
            { notes := ranked
              canonical := canonical
              duplicates := duplicates
              matchSignals := clusterMatchSignals cosineThreshold jaccardThreshold ranked }

end ProspectaSpec.DreamCluster

end
