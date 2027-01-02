import VbmRank.Types
import VbmRankProofs.Batch
import VbmRankProofs.Relative
import VbmRankProofs.Rrf
import VbmRankProofs.MultiChannel
import LandLedger

/-! # Core type proofs & obligation ledger for vbm-rank -/

namespace VbmRank

theorem libraryName_nonempty : libraryName ≠ "" := by
  decide

theorem RrfConfig.default_k : RrfConfig.default.k = 60 := by
  rfl

theorem RrfConfig.make_zero :
    RrfConfig.make 0 = .error .zeroRrfK := by
  rfl

theorem RrfConfig.make_ok_witness :
    ∃ cfg : RrfConfig, RrfConfig.make 60 = .ok cfg ∧ cfg.k = 60 := by
  refine ⟨⟨60, by decide⟩, rfl, rfl⟩

theorem Channel.make_negative {name : String} {w : Rat} {items : List RankedItem} (hw : w < 0) :
    Channel.make name w items = .error (.negativeWeight name w) := by
  unfold Channel.make
  simp [hw]

theorem Channel.make_ok_witness :
    ∃ ch : Channel, Channel.make "bm25" 1 [] = .ok ch ∧ ch.weight = 1 := by
  refine ⟨⟨"bm25", 1, [], by decide⟩, rfl, rfl⟩

theorem CutoffConfig.make_negative {c : Rat} {k : Option Nat} (hc : c < 0) :
    CutoffConfig.make c k = .error (.negativeCutoff c) := by
  unfold CutoffConfig.make
  simp [hc]

theorem CutoffConfig.make_ok_witness :
    ∃ cfg : CutoffConfig, CutoffConfig.make 0 (some 10) = .ok cfg ∧ cfg.minScore = 0 := by
  refine ⟨⟨0, some 10, Rat.le_refl⟩, rfl, rfl⟩

theorem Limits.default_values :
    Limits.default.maxChannels = 64 ∧
    Limits.default.maxItemsPerChannel = 10000 ∧
    Limits.default.maxOutputItems = 10000 := by
  exact ⟨rfl, rfl, rfl⟩

end VbmRank

open Land.Ledger

def ledger : List Obligation := [
  O "relative-cut" (.proved [``VbmRank.Relative.best_spec, ``VbmRank.Relative.cut_spec, ``VbmRank.Relative.cut_sublist, ``VbmRank.Relative.keeps_best, ``VbmRank.Relative.cut_witness]),
  O "lossless-budgeted-batches" (.proved [``VbmRank.splitBatches_spec, ``VbmRank.splitBatches_witness]),
  O "the-library-has-a-name" (.proved [``VbmRank.libraryName_nonempty]),
  O "rrf-config-valid" (.proved [``VbmRank.RrfConfig.default_k, ``VbmRank.RrfConfig.make_zero, ``VbmRank.RrfConfig.make_ok_witness]),
  O "channel-weight-nonneg" (.proved [``VbmRank.Channel.make_negative, ``VbmRank.Channel.make_ok_witness]),
  O "cutoff-config-valid" (.proved [``VbmRank.CutoffConfig.make_negative, ``VbmRank.CutoffConfig.make_ok_witness]),
  O "limits-default-values" (.proved [``VbmRank.Limits.default_values]),
  O "rrf-positivity" (.proved [``VbmRank.rrfTerm_pos, ``VbmRank.rrfTerm_witness]),
  O "rrf-monotonicity" (.proved [``VbmRank.rrfTerm_antitone, ``VbmRank.rrfTerm_strict_antitone]),
  O "rrf-deterministic-tie-breaking" (.proved [``VbmRank.sortRankedItems_pairwise, ``VbmRank.rrfFuseLists_pairwise, ``VbmRank.fuseRrf_ok_spec, ``VbmRank.itemLe_tie_break, ``VbmRank.fuseRrf_tie_witness]),
  O "multichannel-nonnegativity" (.proved [``VbmRank.totalWeight_nonneg, ``VbmRank.addScore_nonneg, ``VbmRank.accumulateChannel_nonneg, ``VbmRank.accumulateChannels_nonneg, ``VbmRank.weightedCombine_nonneg]),
  O "multichannel-cutoffs-and-tie-breaking" (.proved [``VbmRank.weightedCombine_pairwise, ``VbmRank.applyCutoff_minScore, ``VbmRank.applyCutoff_topK_le, ``VbmRank.applyCutoff_pairwise, ``VbmRank.rankMultiChannel_empty, ``VbmRank.rankMultiChannel_zero_weights, ``VbmRank.rankMultiChannel_ok_spec, ``VbmRank.rankMultiChannel_witness])
]
