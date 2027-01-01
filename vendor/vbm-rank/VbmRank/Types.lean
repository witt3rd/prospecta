module

/-! # Core types for vbm-rank

Document identifiers, typed refusals, resource limits, validated RRF and
cutoff configurations, ranked items, and weighted retrieval channels.
-/

namespace VbmRank

@[expose] public section

/-- The library's name, as the registry and the scorecard spell it. -/
def libraryName : String := "vbm-rank"

/-- Opaque document identifier used as merge key and deterministic tie-breaker. -/
abbrev DocId := String

/-- Typed refusal returned on invalid configuration or limit violation. -/
inductive Refusal where
  | emptyChannels
  | zeroRrfK
  | negativeWeight (channel : String) (weight : Rat)
  | allWeightsZero
  | negativeCutoff (cutoff : Rat)
  | inputExceedsLimit (count maxItems : Nat)
  deriving Repr, DecidableEq

/-- Resource limits for untrusted inputs. -/
structure Limits where
  maxChannels : Nat
  maxItemsPerChannel : Nat
  maxOutputItems : Nat
  deriving Repr, DecidableEq

/-- Default limits: 64 channels, 10,000 items per channel, 10,000 output items. -/
def Limits.default : Limits :=
  { maxChannels := 64, maxItemsPerChannel := 10000, maxOutputItems := 10000 }

/-- Validated RRF smoothing constant `k > 0`. -/
structure RrfConfig where
  k : Nat
  valid_pos : 0 < k
  deriving Repr

/-- Default RRF smoothing constant (`k = 60`). -/
def RrfConfig.default : RrfConfig :=
  { k := 60, valid_pos := by decide }

/-- Construct a validated `RrfConfig`, refusing `k = 0`. -/
def RrfConfig.make (k : Nat) : Except Refusal RrfConfig :=
  if hPos : 0 < k then
    .ok { k := k, valid_pos := hPos }
  else
    .error .zeroRrfK

/-- A document identifier paired with its exact rational score. -/
structure RankedItem where
  id : DocId
  score : Rat
  deriving Repr, DecidableEq

/-- A named retrieval channel with a validated non-negative weight and ranked items. -/
structure Channel where
  name : String
  weight : Rat
  items : List RankedItem
  weight_nonneg : 0 ≤ weight
  deriving Repr

/-- Construct a validated `Channel`, refusing negative weights. -/
def Channel.make (name : String) (weight : Rat) (items : List RankedItem) : Except Refusal Channel :=
  if hNeg : weight < 0 then
    .error (.negativeWeight name weight)
  else
    .ok { name := name, weight := weight, items := items, weight_nonneg := Rat.not_lt.mp hNeg }

/-- Validated score cutoff (`0 ≤ minScore`) and optional `topK` cap. -/
structure CutoffConfig where
  minScore : Rat
  topK : Option Nat
  valid_nonneg : 0 ≤ minScore
  deriving Repr

/-- Construct a validated `CutoffConfig`, refusing negative `minScore`. -/
def CutoffConfig.make (minScore : Rat) (topK : Option Nat := none) : Except Refusal CutoffConfig :=
  if hNeg : minScore < 0 then
    .error (.negativeCutoff minScore)
  else
    .ok { minScore := minScore, topK := topK, valid_nonneg := Rat.not_lt.mp hNeg }

end

end VbmRank
