module

public import VbmRank.Types
public import VbmRank.Rrf

/-! # Multi-channel weighted ranking and score cutoffs

Provides exact `Rat` weighted score accumulation across validated `Channel`s,
score cutoffs (`minScore` and `topK`), deterministic descending-score /
ascending-`DocId` sorting, and total limit-checked ranking.
-/

namespace VbmRank

@[expose] public section

/-- Sum of weights across a list of validated channels. -/
def totalWeight (channels : List Channel) : Rat :=
  match channels with
  | [] => 0
  | ch :: rest => ch.weight + totalWeight rest

/-- Check that every channel's item count is within `maxItems`. -/
def checkMultiChannelSizes (maxItems : Nat) (channels : List Channel) : Except Refusal Unit :=
  match channels with
  | [] => .ok ()
  | ch :: rest =>
    if ch.items.length > maxItems then
      .error (.inputExceedsLimit ch.items.length maxItems)
    else
      checkMultiChannelSizes maxItems rest

/-- Accumulate weighted item scores for a single channel into `acc`. -/
def accumulateChannel (weight : Rat) (items : List RankedItem) (acc : List RankedItem) :
    List RankedItem :=
  match items with
  | [] => acc
  | item :: rest =>
    accumulateChannel weight rest (addScore acc item.id (weight * item.score))

/-- Accumulate weighted item scores across all channels into `acc`. -/
def accumulateChannels (channels : List Channel) (acc : List RankedItem) : List RankedItem :=
  match channels with
  | [] => acc
  | ch :: rest =>
    accumulateChannels rest (accumulateChannel ch.weight ch.items acc)

/-- Combine weighted scores across channels and sort deterministically. -/
def weightedCombine (channels : List Channel) : List RankedItem :=
  sortRankedItems (accumulateChannels channels [])

/-- Filter items by `cutoff.minScore` and cap to `cutoff.topK` if specified. -/
def applyCutoff (cutoff : CutoffConfig) (items : List RankedItem) : List RankedItem :=
  let filtered := items.filter (fun item => decide (cutoff.minScore ≤ item.score))
  match cutoff.topK with
  | none => filtered
  | some k => filtered.take k

/-- Limit-checked multi-channel weighted ranking with score cutoff and `topK` cap. -/
def rankMultiChannel (limits : Limits) (cutoff : CutoffConfig) (channels : List Channel) :
    Except Refusal (List RankedItem) :=
  if channels.isEmpty then
    .error .emptyChannels
  else if channels.length > limits.maxChannels then
    .error (.inputExceedsLimit channels.length limits.maxChannels)
  else if totalWeight channels == 0 then
    .error .allWeightsZero
  else
    match checkMultiChannelSizes limits.maxItemsPerChannel channels with
    | .error e => .error e
    | .ok () =>
      let ranked := applyCutoff cutoff (weightedCombine channels)
      .ok (ranked.take limits.maxOutputItems)

end

end VbmRank
