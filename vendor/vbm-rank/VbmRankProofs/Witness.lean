module

public import VbmRank.Types
public import VbmRank.Rrf
public import VbmRank.MultiChannel
import VbmRankProofs.Rrf
import VbmRankProofs.MultiChannel

/-! # Non-vacuity witnesses for `VbmRankProofs`

Concrete examples showing the hypotheses of the conditional theorems are satisfiable:
* `RrfConfig.make`, `Channel.make`, `CutoffConfig.make`
* `rrfTerm_pos`, `rrfTerm_antitone`, `rrfTerm_strict_antitone`
* `fuseRrf_ok_spec`, `itemLe_tie_break`
* `rankMultiChannel_zero_weights`, `rankMultiChannel_ok_spec`, `applyCutoff_topK_le`
-/

namespace VbmRank

@[expose] public section

/-! ### Config & refusal witnesses -/

example :
    RrfConfig.make 0 = .error .zeroRrfK ∧
    (∃ cfg : RrfConfig, RrfConfig.make 60 = .ok cfg ∧ cfg.k = 60) :=
  ⟨rfl, ⟨⟨60, by decide⟩, rfl, rfl⟩⟩

example :
    (-1 : Rat) < 0 ∧
    Channel.make "bad" (-1) [] = .error (.negativeWeight "bad" (-1)) := by
  refine ⟨by decide, ?_⟩
  unfold Channel.make
  simp [show (-1 : Rat) < 0 by decide]

example :
    (-1 : Rat) < 0 ∧
    CutoffConfig.make (-1) none = .error (.negativeCutoff (-1)) := by
  refine ⟨by decide, ?_⟩
  unfold CutoffConfig.make
  simp [show (-1 : Rat) < 0 by decide]

/-! ### RRF witnesses -/

example :
    (1 : Nat) ≤ 2 ∧
    0 < rrfTerm RrfConfig.default 1 ∧
    rrfTerm RrfConfig.default 2 < rrfTerm RrfConfig.default 1 :=
  ⟨by decide, rrfTerm_pos RrfConfig.default 1, rrfTerm_strict_antitone RrfConfig.default (by decide)⟩

example :
    ∃ out : List RankedItem,
      fuseRrf RrfConfig.default Limits.default [["docB"], ["docA"]] = .ok out ∧
      List.Pairwise itemLe out ∧
      out.length ≤ Limits.default.maxOutputItems := by
  obtain ⟨out, hok, _⟩ := fuseRrf_tie_witness
  exact ⟨out, hok, fuseRrf_ok_spec hok⟩

example :
    let a : RankedItem := { id := "docA", score := 1 / 61 }
    let b : RankedItem := { id := "docB", score := 1 / 61 }
    itemLe a b ∧ a.score = b.score ∧ a.id ≤ b.id := by
  dsimp only
  have hle : itemLe { id := "docA", score := 1 / 61 } { id := "docB", score := 1 / 61 } := by
    right
    refine ⟨rfl, ?_⟩
    first
    | decide
    | (intro h
       have h1 : ("docA" : String) < "docB" := by
         change ("docA" : String).toByteArray.data.toList < ("docB" : String).toByteArray.data.toList
         decide
       exact Std.lt_irrefl (Std.lt_trans h1 h))
  exact ⟨hle, rfl, itemLe_tie_break hle rfl⟩

/-! ### MultiChannel witnesses -/

example :
    ∃ ch : Channel, ∃ cutoff : CutoffConfig,
      Channel.make "zero" 0 [{ id := "docA", score := 1 }] = .ok ch ∧
      CutoffConfig.make 0 none = .ok cutoff ∧
      [ch] ≠ [] ∧
      [ch].length ≤ Limits.default.maxChannels ∧
      totalWeight [ch] == 0 ∧
      rankMultiChannel Limits.default cutoff [ch] = .error .allWeightsZero := by
  let ch : Channel := ⟨"zero", 0, [{ id := "docA", score := 1 }], by decide⟩
  let cutoff : CutoffConfig := ⟨0, none, by decide⟩
  have hne : [ch] ≠ [] := by decide
  have hlen : [ch].length ≤ Limits.default.maxChannels := by decide
  have hzero : totalWeight [ch] == 0 := by
    simp [totalWeight, ch, Rat.add_zero]
  exact ⟨ch, cutoff, rfl, rfl, hne, hlen, hzero,
    rankMultiChannel_zero_weights hne hlen hzero⟩

example :
    ∃ ch1 ch2 : Channel, ∃ cutoff : CutoffConfig, ∃ out : List RankedItem,
      rankMultiChannel Limits.default cutoff [ch1, ch2] = .ok out ∧
      List.Pairwise itemLe out ∧
      out.length ≤ Limits.default.maxOutputItems ∧
      (∀ item ∈ out, cutoff.minScore ≤ item.score) ∧
      (∀ k, cutoff.topK = some k → out.length ≤ k) := by
  obtain ⟨ch1, ch2, cutoff, out, _, _, _, hok, _⟩ := rankMultiChannel_witness
  exact ⟨ch1, ch2, cutoff, out, hok, rankMultiChannel_ok_spec hok⟩

end

end VbmRank
