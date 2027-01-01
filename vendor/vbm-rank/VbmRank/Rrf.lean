module

public import VbmRank.Types

/-! # Reciprocal Rank Fusion (RRF) in exact rational arithmetic

Provides exact `Rat`/`Nat` RRF term computation, score accumulation across
ranked lists, deterministic descending-score / ascending-`DocId` tie-breaking,
and total limit-checked fusion.
-/

namespace VbmRank

@[expose] public section

/-- Exact RRF term `1 / (k + rank)` for a validated `RrfConfig` (`0 < cfg.k`). -/
def rrfTerm (cfg : RrfConfig) (rank : Nat) : Rat :=
  1 / ((cfg.k + rank : Nat) : Rat)

/-- Order relation for ranked output: descending `score`, ties broken by ascending `id`. -/
def itemLe (a b : RankedItem) : Prop :=
  b.score < a.score ∨ (a.score = b.score ∧ a.id ≤ b.id)

/-- Boolean decision procedure for `itemLe`. -/
def itemLeBool (a b : RankedItem) : Bool :=
  decide (b.score < a.score) || (decide (a.score = b.score) && decide (a.id ≤ b.id))

/-- Sort ranked items in descending score order, breaking ties by ascending `DocId`. -/
def sortRankedItems (items : List RankedItem) : List RankedItem :=
  items.mergeSort itemLeBool

/-- Add `delta` to `docId` in `acc`, or insert a new `RankedItem` if not present. -/
def addScore (acc : List RankedItem) (docId : DocId) (delta : Rat) : List RankedItem :=
  match acc with
  | [] => [{ id := docId, score := delta }]
  | item :: rest =>
    if item.id == docId then
      { id := item.id, score := item.score + delta } :: rest
    else
      item :: addScore rest docId delta

/-- Accumulate RRF terms for a single ranked list of `DocId`s starting at `rank`. -/
def accumulateList (cfg : RrfConfig) (rank : Nat) (ids : List DocId) (acc : List RankedItem) :
    List RankedItem :=
  match ids with
  | [] => acc
  | docId :: rest =>
    accumulateList cfg (rank + 1) rest (addScore acc docId (rrfTerm cfg rank))

/-- Fuse multiple ranked `DocId` lists (1-based rank per list) and sort deterministically. -/
def rrfFuseLists (cfg : RrfConfig) (lists : List (List DocId)) : List RankedItem :=
  let fused := lists.foldl (fun acc ids => accumulateList cfg 1 ids acc) []
  sortRankedItems fused

def checkChannelSizes (maxItems : Nat) (lists : List (List DocId)) : Except Refusal Unit :=
  match lists with
  | [] => .ok ()
  | ids :: rest =>
    if ids.length > maxItems then
      .error (.inputExceedsLimit ids.length maxItems)
    else
      checkChannelSizes maxItems rest

/-- Limit-checked RRF fusion over ranked `DocId` lists. -/
def fuseRrf (cfg : RrfConfig) (limits : Limits) (lists : List (List DocId)) :
    Except Refusal (List RankedItem) :=
  if lists.isEmpty then
    .error .emptyChannels
  else if lists.length > limits.maxChannels then
    .error (.inputExceedsLimit lists.length limits.maxChannels)
  else
    match checkChannelSizes limits.maxItemsPerChannel lists with
    | .error e => .error e
    | .ok () => .ok ((rrfFuseLists cfg lists).take limits.maxOutputItems)

end

end VbmRank
