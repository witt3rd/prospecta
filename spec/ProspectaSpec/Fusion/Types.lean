module

public import ProspectaSpec.Basic

@[expose] public section

namespace ProspectaSpec.Fusion

open ProspectaSpec

/-! ## ExactRat arithmetic helpers for RRF (`w / (k + rank)`) -/

namespace ExactRatOps

/-- Exact addition `a + b = (a.num * b.den + b.num * a.den) / (a.den * b.den)`. -/
def add (a b : ExactRat) : ExactRat :=
  { num := a.num * Int.ofNat b.den + b.num * Int.ofNat a.den
    den := a.den * b.den
    den_pos := Nat.mul_pos a.den_pos b.den_pos }

/-- Exact subtraction `a - b = (a.num * b.den - b.num * a.den) / (a.den * b.den)`. -/
def sub (a b : ExactRat) : ExactRat :=
  { num := a.num * Int.ofNat b.den - b.num * Int.ofNat a.den
    den := a.den * b.den
    den_pos := Nat.mul_pos a.den_pos b.den_pos }

/-- Exact negation `-a`. -/
def neg (a : ExactRat) : ExactRat :=
  { num := -a.num
    den := a.den
    den_pos := a.den_pos }

/-- Exact RRF contribution `w / (k + rank)` when `k + rank > 0`.
    If `k + rank = 0`, returns `ExactRat.zero` (not reachable for valid 1-based `rank ≥ 1`). -/
def rrfTerm (w : ExactRat) (k rank : Nat) : ExactRat :=
  let denom := k + rank
  if h : denom > 0 then
    { num := w.num
      den := w.den * denom
      den_pos := Nat.mul_pos w.den_pos h }
  else
    ExactRat.zero

/-- Exact rational equality `a.num * b.den = b.num * a.den`. -/
def eqv (a b : ExactRat) : Bool :=
  decide (a.num * Int.ofNat b.den = b.num * Int.ofNat a.den)

end ExactRatOps

/-! ## Core Fusion Data Model (`prospecta/channels/base.py`, `prospecta/channels/fusion.py`) -/

/-- Default RRF constant `k = 60` (`prospecta/channels/fusion.py:fuse`). -/
def defaultRrfK : Nat := 60

/-- A per-channel candidate item (`prospecta/channels/base.py:Candidate`).

    incubating: candidate vbm-rank -/
structure Candidate where
  documentId : String
  itemId : Option String := none
  source : String
  channel : String
  rank : Nat
  score : ExactRat := ExactRat.zero
  evidence : Option String := none
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Tie-break key for selecting the `best` evidence child of a document:
    `(-w, rank, channel)` (`prospecta/channels/fusion.py:fuse`).
    Smaller `BestKey` wins: larger weight `w` first, then smaller `rank`, then smaller `channel`. -/
structure BestKey where
  negWeight : ExactRat
  rank : Nat
  channel : String
  deriving Repr, DecidableEq, BEq, Inhabited

namespace BestKey

/-- Strict ordering on `BestKey`: `a < b` iff
    1. `a.negWeight < b.negWeight` (i.e., `b.weight < a.weight`), or
    2. `a.negWeight == b.negWeight` and `a.rank < b.rank`, or
    3. `a.negWeight == b.negWeight` and `a.rank == b.rank` and `a.channel < b.channel`. -/
def lt (a b : BestKey) : Bool :=
  if ExactRat.lt a.negWeight b.negWeight then true
  else if ExactRatOps.eqv a.negWeight b.negWeight then
    if a.rank < b.rank then true
    else if a.rank == b.rank then decide (a.channel.toList < b.channel.toList)
    else false
  else false

end BestKey

/-- Per-document accumulator during fusion (`prospecta/channels/fusion.py:fuse`). -/
structure DocAcc where
  documentId : String
  source : String
  score : ExactRat
  ranks : List (String × Nat)
  scores : List (String × ExactRat)
  best : Candidate
  bestKey? : Option BestKey
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Fused document output (`prospecta/channels/fusion.py:FusedDoc`).

    incubating: candidate vbm-rank -/
structure FusedDoc where
  documentId : String
  source : String
  score : ExactRat
  best : Candidate
  ranks : List (String × Nat)
  scores : List (String × ExactRat)
  deriving Repr, DecidableEq, BEq, Inhabited

/-! ## Association-list helpers -/

/-- Lookup a channel weight in `weights` (defaulting to `ExactRat.zero` if absent). -/
def lookupWeight (weights : List (String × ExactRat)) (channel : String) : ExactRat :=
  match weights.find? (fun p => p.1 == channel) with
  | some (_, w) => w
  | none => ExactRat.zero

/-- Lookup a channel's recorded rank in `ranks`. -/
def lookupRank? (ranks : List (String × Nat)) (channel : String) : Option Nat :=
  (ranks.find? (fun p => p.1 == channel)).map Prod.snd

/-- Insert or update a key-value pair in an association list, preserving first-seen key order. -/
def assocSet {α : Type} (k : String) (v : α) : List (String × α) → List (String × α)
  | [] => [(k, v)]
  | (k', v') :: rest =>
    if k' == k then (k, v) :: rest
    else (k', v') :: assocSet k v rest

/-! ## Deterministic Sorting Helpers -/

/-- Simple insertion sort by a Boolean strict-less comparator `lt` (stable).

    incubating: candidate vbm-rank -/
def sortBy {α : Type} (lt : α → α → Bool) : List α → List α
  | [] => []
  | x :: xs => insertSorted lt x (sortBy lt xs)
where
  insertSorted {α : Type} (lt : α → α → Bool) (x : α) : List α → List α
    | [] => [x]
    | y :: ys => if lt x y then x :: y :: ys else y :: insertSorted lt x ys

/-- Strict sort order on `FusedDoc`: `(-score, source, documentId)` ascending,
    i.e. higher `score` first, then lexicographically smaller `source`, then smaller `documentId`. -/
def fusedDocLt (a b : FusedDoc) : Bool :=
  if ExactRat.lt b.score a.score then true
  else if ExactRatOps.eqv a.score b.score then
    if a.source.toList < b.source.toList then true
    else if a.source == b.source then decide (a.documentId.toList < b.documentId.toList)
    else false
  else false

/-! ## Per-channel Best-Rank Deduplication & Weighted RRF Fusion -/

/-- Update a single `DocAcc` with candidate `c` from `channel` with weight `w` and RRF constant `k`.
    Mirrors lines 36-52 of `prospecta/channels/fusion.py`:
    - If `channel` already has a rank `r ≤ c.rank`, ignore `c`.
    - Otherwise, if `channel` had a prior worse rank `r > c.rank`, subtract `w / (k + r)`,
      then record `(channel, c.rank)` and `(channel, c.score)` and add `w / (k + c.rank)`.
    - Update `best`/`bestKey?` if `w > 0` and `(bestKey? = none ∨ (-w, c.rank, channel) < bestKey)`. -/
def updateDocAcc (channel : String) (w : ExactRat) (k : Nat) (c : Candidate) (d : DocAcc) : DocAcc :=
  match lookupRank? d.ranks channel with
  | some prevRank =>
    if prevRank ≤ c.rank then
      d
    else
      let score1 := ExactRatOps.sub d.score (ExactRatOps.rrfTerm w k prevRank)
      let score2 := ExactRatOps.add score1 (ExactRatOps.rrfTerm w k c.rank)
      let ranks' := assocSet channel c.rank d.ranks
      let scores' := assocSet channel c.score d.scores
      let key : BestKey := { negWeight := ExactRatOps.neg w, rank := c.rank, channel := channel }
      if ExactRat.isPos w then
        match d.bestKey? with
        | none => { d with score := score2, ranks := ranks', scores := scores', best := c, bestKey? := some key }
        | some bk =>
          if BestKey.lt key bk then
            { d with score := score2, ranks := ranks', scores := scores', best := c, bestKey? := some key }
          else
            { d with score := score2, ranks := ranks', scores := scores' }
      else
        { d with score := score2, ranks := ranks', scores := scores' }
  | none =>
    let score2 := ExactRatOps.add d.score (ExactRatOps.rrfTerm w k c.rank)
    let ranks' := assocSet channel c.rank d.ranks
    let scores' := assocSet channel c.score d.scores
    let key : BestKey := { negWeight := ExactRatOps.neg w, rank := c.rank, channel := channel }
    if ExactRat.isPos w then
      match d.bestKey? with
      | none => { d with score := score2, ranks := ranks', scores := scores', best := c, bestKey? := some key }
      | some bk =>
        if BestKey.lt key bk then
          { d with score := score2, ranks := ranks', scores := scores', best := c, bestKey? := some key }
        else
          { d with score := score2, ranks := ranks', scores := scores' }
    else
      { d with score := score2, ranks := ranks', scores := scores' }

/-- Create a fresh `DocAcc` for a newly seen `Candidate` `c` from `channel` with weight `w` and `k`. -/
def initDocAcc (channel : String) (w : ExactRat) (k : Nat) (c : Candidate) : DocAcc :=
  let key : BestKey := { negWeight := ExactRatOps.neg w, rank := c.rank, channel := channel }
  { documentId := c.documentId
    source := c.source
    score := ExactRatOps.rrfTerm w k c.rank
    ranks := [(channel, c.rank)]
    scores := [(channel, c.score)]
    best := c
    bestKey? := if ExactRat.isPos w then some key else none }

/-- Insert or update candidate `c` from `channel` into the document accumulator list `acc`. -/
def stepCandidate (channel : String) (w : ExactRat) (k : Nat) (acc : List DocAcc) (c : Candidate) :
    List DocAcc :=
  match acc.find? (fun d => d.documentId == c.documentId) with
  | none => acc ++ [initDocAcc channel w k c]
  | some _ =>
    acc.map (fun d => if d.documentId == c.documentId then updateDocAcc channel w k c d else d)

/-- Process all candidates in a single channel list. -/
def stepChannel (channel : String) (w : ExactRat) (k : Nat) (acc : List DocAcc)
    (cands : List Candidate) : List DocAcc :=
  cands.foldl (stepCandidate channel w k) acc

/-- Canonical sorted channel list: sorts `(channel, cands)` by `channel` name ascending
    (`for channel in sorted(lists):` in `prospecta/channels/fusion.py`). -/
def sortChannels (lists : List (String × List Candidate)) : List (String × List Candidate) :=
  sortBy (fun a b => decide (a.1.toList < b.1.toList)) lists

/-- Accumulate all channels in sorted channel-name order. -/
def accumulate (lists : List (String × List Candidate)) (weights : List (String × ExactRat))
    (k : Nat := defaultRrfK) : List DocAcc :=
  (sortChannels lists).foldl
    (fun acc (channel, cands) => stepChannel channel (lookupWeight weights channel) k acc cands)
    []

/-- Convert `DocAcc` to `FusedDoc`. -/
def DocAcc.toFusedDoc (d : DocAcc) : FusedDoc :=
  { documentId := d.documentId
    source := d.source
    score := d.score
    best := d.best
    ranks := d.ranks
    scores := d.scores }

/-- Pure specification of weighted reciprocal-rank fusion (`prospecta/channels/fusion.py:fuse`):
    1. Processes channels in sorted channel-name order.
    2. Deduplicates each document per channel at its best (lowest) rank.
    3. Sums `w_c / (k + rank_c(d))` across channels.
    4. Filters to `score > 0` (excluding zero-weight-only documents).
    5. Sorts by `(-score, source, documentId)`.
    6. Truncates to `pool` if `pool = some p`.

    incubating: candidate vbm-rank -/
def fuse (lists : List (String × List Candidate)) (weights : List (String × ExactRat))
    (k : Nat := defaultRrfK) (pool : Option Nat := none) : List FusedDoc :=
  let positive := (accumulate lists weights k).filter (fun d => ExactRat.isPos d.score)
  let fused := sortBy fusedDocLt (positive.map DocAcc.toFusedDoc)
  match pool with
  | none => fused
  | some p => fused.take p

/-! ## Pure Per-Channel Best-Rank Helper (for clean algebraic reasoning) -/

/-- Best (minimum) rank for `docId` in a single channel candidate list `cands`, if present. -/
def bestRankInChannel (docId : String) (cands : List Candidate) : Option Nat :=
  cands.foldl
    (fun best? c =>
      if c.documentId == docId then
        match best? with
        | none => some c.rank
        | some r => some (Nat.min r c.rank)
      else best?)
    none

/-- Pure per-channel RRF contribution of `docId` in channel `(channel, cands)` with weight `w`. -/
def channelRrfScore (w : ExactRat) (k : Nat) (docId : String) (cands : List Candidate) : ExactRat :=
  match bestRankInChannel docId cands with
  | none => ExactRat.zero
  | some r => ExactRatOps.rrfTerm w k r

end ProspectaSpec.Fusion

end
