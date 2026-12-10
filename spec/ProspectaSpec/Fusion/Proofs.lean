module

public import ProspectaSpec.Fusion.Types

@[expose] public section

namespace ProspectaSpec.Fusion

open ProspectaSpec

/-! ## 1. ExactRatOps Arithmetic & RRF Monotonicity Theorems -/

/-- `eqv` is reflexive. -/
theorem ExactRatOps.eqv_refl (a : ExactRat) : ExactRatOps.eqv a a = true := by
  simp [ExactRatOps.eqv]

/-- If `w > 0` and `k + rank > 0`, then `rrfTerm w k rank > 0`. -/
theorem ExactRatOps.rrfTerm_pos {w : ExactRat} {k rank : Nat}
    (hw : ExactRat.isPos w = true) (hdenom : k + rank > 0) :
    ExactRat.isPos (ExactRatOps.rrfTerm w k rank) = true := by
  unfold ExactRatOps.rrfTerm
  simp only [hdenom, ↓reduceDIte]
  exact hw

/-- If `w.num = 0`, then `(rrfTerm w k rank).num = 0`. -/
theorem ExactRatOps.rrfTerm_num_eq_zero {w : ExactRat} (hw : w.num = 0) (k rank : Nat) :
    (ExactRatOps.rrfTerm w k rank).num = 0 := by
  unfold ExactRatOps.rrfTerm
  dsimp
  split
  · exact hw
  · rfl

/-- If `w = ExactRat.zero`, then `(rrfTerm w k rank).num = 0`. -/
theorem ExactRatOps.rrfTerm_zero_num (k rank : Nat) :
    (ExactRatOps.rrfTerm ExactRat.zero k rank).num = 0 :=
  ExactRatOps.rrfTerm_num_eq_zero rfl k rank

/-- If `w.num = 0`, then `rrfTerm w k rank` is not positive (`isPos = false`). -/
theorem ExactRatOps.rrfTerm_nonpos_of_num_eq_zero {w : ExactRat} (hw : w.num = 0) (k rank : Nat) :
    ExactRat.isPos (ExactRatOps.rrfTerm w k rank) = false := by
  simp [ExactRat.isPos, ExactRatOps.rrfTerm_num_eq_zero hw k rank]

/-- Monotonicity of `rrfTerm`: for `w > 0` and `r1 < r2` (with `k + r1 > 0`),
    `w / (k + r2) < w / (k + r1)`. -/
theorem ExactRatOps.rrfTerm_strict_anti {w : ExactRat} {k r1 r2 : Nat}
    (hw : ExactRat.isPos w = true) (hr1 : k + r1 > 0) (hlt : r1 < r2) :
    ExactRat.lt (ExactRatOps.rrfTerm w k r2) (ExactRatOps.rrfTerm w k r1) = true := by
  have hr2 : k + r2 > 0 := Nat.lt_trans hr1 (Nat.add_lt_add_left hlt k)
  unfold ExactRatOps.rrfTerm
  simp only [hr1, hr2, ↓reduceDIte, ExactRat.lt, decide_eq_true_eq]
  have hw_pos : (0 : Int) < w.num := of_decide_eq_true hw
  have hwd_pos : (0 : Int) < Int.ofNat w.den := Int.ofNat_lt.mpr w.den_pos
  have hlt_int : Int.ofNat (k + r1) < Int.ofNat (k + r2) :=
    Int.ofNat_lt.mpr (Nat.add_lt_add_left hlt k)
  have hden_lt : Int.ofNat (w.den * (k + r1)) < Int.ofNat (w.den * (k + r2)) := by
    rw [Int.ofNat_eq_natCast, Int.ofNat_eq_natCast, Int.natCast_mul, Int.natCast_mul]
    exact Int.mul_lt_mul_of_pos_left hlt_int hwd_pos
  exact Int.mul_lt_mul_of_pos_left hden_lt hw_pos

/-- Non-strict monotonicity of `rrfTerm`: for `w ≥ 0` and `r1 ≤ r2` (with `k + r1 > 0`),
    `w / (k + r2) ≤ w / (k + r1)`. -/
theorem ExactRatOps.rrfTerm_anti {w : ExactRat} {k r1 r2 : Nat}
    (hw : ExactRat.isNonNeg w = true) (hr1 : k + r1 > 0) (hle : r1 ≤ r2) :
    ExactRat.le (ExactRatOps.rrfTerm w k r2) (ExactRatOps.rrfTerm w k r1) = true := by
  have hr2 : k + r2 > 0 := Nat.lt_of_lt_of_le hr1 (Nat.add_le_add_left hle k)
  unfold ExactRatOps.rrfTerm
  simp only [hr1, hr2, ↓reduceDIte, ExactRat.le, decide_eq_true_eq]
  have hw_nn : (0 : Int) ≤ w.num := of_decide_eq_true hw
  have hwd_pos : (0 : Int) < Int.ofNat w.den := Int.ofNat_lt.mpr w.den_pos
  have hle_int : Int.ofNat (k + r1) ≤ Int.ofNat (k + r2) :=
    Int.ofNat_le.mpr (Nat.add_le_add_left hle k)
  have hden_le : Int.ofNat (w.den * (k + r1)) ≤ Int.ofNat (w.den * (k + r2)) := by
    rw [Int.ofNat_eq_natCast, Int.ofNat_eq_natCast, Int.natCast_mul, Int.natCast_mul]
    exact Int.mul_le_mul_of_nonneg_left hle_int (Int.le_of_lt hwd_pos)
  exact Int.mul_le_mul_of_nonneg_left hden_le hw_nn

/-- Adding two zero-numerator `ExactRat`s preserves `.num = 0`. -/
theorem ExactRatOps.add_zero_num {a b : ExactRat} (ha : a.num = 0) (hb : b.num = 0) :
    (ExactRatOps.add a b).num = 0 := by
  simp [ExactRatOps.add, ha, hb]

/-- Subtracting two zero-numerator `ExactRat`s preserves `.num = 0`. -/
theorem ExactRatOps.sub_zero_num {a b : ExactRat} (ha : a.num = 0) (hb : b.num = 0) :
    (ExactRatOps.sub a b).num = 0 := by
  simp [ExactRatOps.sub, ha, hb]

/-! ## 2. Pool Truncation & Output Ordering Properties -/

/-- `fuse` with `pool = some p` returns at most `p` documents. -/
theorem fuse_pool_length_le (lists : List (String × List Candidate))
    (weights : List (String × ExactRat)) (k p : Nat) :
    (fuse lists weights k (some p)).length ≤ p := by
  unfold fuse
  dsimp
  exact List.length_take_le p _

/-- `fuse` with `pool = none` returns every positive-score fused document (no truncation). -/
theorem fuse_pool_none_is_take_all (lists : List (String × List Candidate))
    (weights : List (String × ExactRat)) (k p : Nat) :
    fuse lists weights k (some p) = (fuse lists weights k none).take p := by
  simp [fuse]

private theorem sortBy_mem_iff {α : Type} (lt : α → α → Bool) (xs : List α) (x : α) :
    x ∈ sortBy lt xs ↔ x ∈ xs := by
  induction xs with
  | nil => simp [sortBy]
  | cons y ys ih =>
    simp only [sortBy, List.mem_cons]
    suffices h : ∀ (z : α) (zs : List α), x ∈ sortBy.insertSorted lt z zs ↔ x = z ∨ x ∈ zs by
      rw [h y (sortBy lt ys), ih]
    intro z zs
    induction zs with
    | nil => simp [sortBy.insertSorted]
    | cons w ws ih_ins =>
      simp only [sortBy.insertSorted]
      split
      · simp [List.mem_cons]
      · simp only [List.mem_cons, ih_ins]
        exact ⟨fun h => by rcases h with rfl | rfl | h <;> simp [*],
               fun h => by rcases h with rfl | rfl | h <;> simp [*]⟩

/-- Every document returned by `fuse` has strictly positive score (`isPos d.score = true`). -/
theorem fuse_all_positive (lists : List (String × List Candidate))
    (weights : List (String × ExactRat)) (k : Nat) (pool : Option Nat) :
    ∀ d ∈ fuse lists weights k pool, ExactRat.isPos d.score = true := by
  intro d hd
  have hd_none : d ∈ fuse lists weights k none := by
    cases pool with
    | none => exact hd
    | some p =>
      rw [fuse_pool_none_is_take_all] at hd
      exact List.mem_of_mem_take hd
  unfold fuse at hd_none
  dsimp at hd_none
  rw [sortBy_mem_iff] at hd_none
  rw [List.mem_map] at hd_none
  rcases hd_none with ⟨acc, hacc_mem, hacc_eq⟩
  rw [List.mem_filter] at hacc_mem
  rw [← hacc_eq]
  exact hacc_mem.2

/-! ## 3. Zero-Weight & Absent-Channel Exclusion -/

/-- If a channel is absent from `weights`, `lookupWeight` returns `ExactRat.zero`. -/
theorem lookupWeight_absent (weights : List (String × ExactRat)) (channel : String)
    (habs : ∀ p ∈ weights, p.1 ≠ channel) :
    lookupWeight weights channel = ExactRat.zero := by
  unfold lookupWeight
  have hfind : weights.find? (fun p => p.1 == channel) = none := by
    rw [List.find?_eq_none]
    intro p hp
    simp [habs p hp]
  rw [hfind]

private theorem updateDocAcc_zero_weight_preserves_zero_num (channel : String) (w : ExactRat)
    (hw : w.num = 0) (k : Nat) (c : Candidate) (d0 : DocAcc) (hd0 : d0.score.num = 0) :
    (updateDocAcc channel w k c d0).score.num = 0 := by
  unfold updateDocAcc
  have hpos : ExactRat.isPos w = false := by simp [ExactRat.isPos, hw]
  cases lookupRank? d0.ranks channel with
  | none =>
    dsimp
    simp only [hpos, Bool.false_eq_true, ↓reduceIte]
    exact ExactRatOps.add_zero_num hd0 (ExactRatOps.rrfTerm_num_eq_zero hw k c.rank)
  | some prevRank =>
    dsimp
    split
    · exact hd0
    · simp only [hpos, Bool.false_eq_true, ↓reduceIte]
      exact ExactRatOps.add_zero_num
        (ExactRatOps.sub_zero_num hd0 (ExactRatOps.rrfTerm_num_eq_zero hw k prevRank))
        (ExactRatOps.rrfTerm_num_eq_zero hw k c.rank)

private theorem stepCandidate_zero_weight_preserves_zero_num (channel : String) (w : ExactRat)
    (hw : w.num = 0) (k : Nat) (acc : List DocAcc) (c : Candidate)
    (hacc : ∀ d ∈ acc, d.score.num = 0) :
    ∀ d ∈ stepCandidate channel w k acc c, d.score.num = 0 := by
  unfold stepCandidate
  split
  · intro d hd
    rw [List.mem_append, List.mem_singleton] at hd
    rcases hd with hd_acc | rfl
    · exact hacc d hd_acc
    · exact ExactRatOps.rrfTerm_num_eq_zero hw k c.rank
  · intro d hd
    rw [List.mem_map] at hd
    rcases hd with ⟨d0, hd0_mem, rfl⟩
    have hd0_zero := hacc d0 hd0_mem
    split
    · exact updateDocAcc_zero_weight_preserves_zero_num channel w hw k c d0 hd0_zero
    · exact hd0_zero

private theorem stepChannel_zero_weight_preserves_zero_num (channel : String) (w : ExactRat)
    (hw : w.num = 0) (k : Nat) (cands : List Candidate) (acc : List DocAcc)
    (hacc : ∀ d ∈ acc, d.score.num = 0) :
    ∀ d ∈ stepChannel channel w k acc cands, d.score.num = 0 := by
  unfold stepChannel
  induction cands generalizing acc with
  | nil => exact hacc
  | cons c cs ih =>
    simp only [List.foldl_cons]
    exact ih (stepCandidate channel w k acc c)
      (stepCandidate_zero_weight_preserves_zero_num channel w hw k acc c hacc)

/-- If every channel in `lists` has zero weight (or is absent from `weights`), `fuse` returns `[]`. -/
theorem fuse_all_zero_weights_empty (lists : List (String × List Candidate))
    (weights : List (String × ExactRat)) (k : Nat) (pool : Option Nat)
    (hzero : ∀ p ∈ lists, (lookupWeight weights p.1).num = 0) :
    fuse lists weights k pool = [] := by
  have hacc : ∀ d ∈ accumulate lists weights k, d.score.num = 0 := by
    unfold accumulate
    have hsorted : ∀ p ∈ sortChannels lists, (lookupWeight weights p.1).num = 0 := by
      intro p hp
      rw [sortChannels, sortBy_mem_iff] at hp
      exact hzero p hp
    suffices h : ∀ (chs : List (String × List Candidate)) (init : List DocAcc),
        (∀ p ∈ chs, (lookupWeight weights p.1).num = 0) →
        (∀ d ∈ init, d.score.num = 0) →
        ∀ d ∈ chs.foldl (fun acc (ch, cands) => stepChannel ch (lookupWeight weights ch) k acc cands) init,
          d.score.num = 0 by
      exact h (sortChannels lists) [] hsorted (fun _ h => by contradiction)
    intro chs init hchs hinit
    induction chs generalizing init with
    | nil => exact hinit
    | cons p ps ih =>
      simp only [List.foldl_cons]
      apply ih
      · intro q hq; exact hchs q (List.mem_cons_of_mem p hq)
      · exact stepChannel_zero_weight_preserves_zero_num p.1 (lookupWeight weights p.1)
          (hchs p (List.mem_cons_self ..)) k p.2 init hinit
  have hpos_empty : (accumulate lists weights k).filter (fun d => ExactRat.isPos d.score) = [] := by
    rw [List.filter_eq_nil_iff]
    intro d hd
    have hdz := hacc d hd
    simp [ExactRat.isPos, hdz]
  unfold fuse
  rw [hpos_empty]
  cases pool <;> simp [sortBy]

/-- Non-vacuity witness: zero-weight channel contributes nothing and is excluded. -/
example :
    let lists : List (String × List Candidate) :=
      [("dark", [{ documentId := "x", source := "x.md", channel := "dark", rank := 1 }])]
    fuse lists [("dark", ExactRat.zero)] 60 none = [] := by
  decide

/-! ## 4. Per-Channel Best-Rank Deduplication Invariants -/

private theorem foldl_min_le_init (docId : String) (init : Nat) (cands : List Candidate) :
    ∃ m, cands.foldl
      (fun best? c =>
        if c.documentId == docId then
          match best? with
          | none => some c.rank
          | some r => some (Nat.min r c.rank)
        else best?)
      (some init) = some m ∧ m ≤ init := by
  induction cands generalizing init with
  | nil => exact ⟨init, rfl, Nat.le_refl init⟩
  | cons c cs ih =>
    simp only [List.foldl_cons]
    split
    · rcases ih (Nat.min init c.rank) with ⟨m, hm, hle⟩
      exact ⟨m, hm, Nat.le_trans hle (Nat.min_le_left init c.rank)⟩
    · exact ih init

/-- `bestRankInChannel` returns `r ≤ c.rank` for every occurrence `c` of `docId` in `cands`. -/
theorem bestRankInChannel_le_all (docId : String) (cands : List Candidate) (r : Nat)
    (hr : bestRankInChannel docId cands = some r) :
    ∀ c ∈ cands, c.documentId = docId → r ≤ c.rank := by
  unfold bestRankInChannel at hr
  suffices h : ∀ (init? : Option Nat) (cs : List Candidate) (res : Nat),
      cs.foldl
        (fun best? c =>
          if c.documentId == docId then
            match best? with
            | none => some c.rank
            | some r => some (Nat.min r c.rank)
          else best?)
        init? = some res →
      ∀ c ∈ cs, c.documentId = docId → res ≤ c.rank by
    exact h none cands r hr
  intro init? cs res hfold
  induction cs generalizing init? with
  | nil => intro c hc; contradiction
  | cons x xs ih =>
    intro c hc hdoc
    simp only [List.foldl_cons] at hfold
    simp only [List.mem_cons] at hc
    rcases hc with rfl | hxs
    · have heq : (c.documentId == docId) = true := beq_iff_eq.mpr hdoc
      simp only [heq, ↓reduceIte] at hfold
      cases init? with
      | none =>
        rcases foldl_min_le_init docId c.rank xs with ⟨m, hm, hle⟩
        rw [hm] at hfold
        cases hfold
        exact hle
      | some r0 =>
        rcases foldl_min_le_init docId (Nat.min r0 c.rank) xs with ⟨m, hm, hle⟩
        rw [hm] at hfold
        cases hfold
        exact Nat.le_trans hle (Nat.min_le_right r0 c.rank)
    · split at hfold
      · exact ih _ hfold c hxs hdoc
      · exact ih init? hfold c hxs hdoc

/-- `bestRankInChannel` is independent of duplicate worse-rank entries:
    if `c2.documentId = c1.documentId = docId` and `c1.rank ≤ c2.rank`,
    `bestRankInChannel` on `[c1, c2]` equals `some c1.rank` regardless of order. -/
theorem bestRankInChannel_two_comm (docId : String) (c1 c2 : Candidate)
    (h1 : c1.documentId = docId) (h2 : c2.documentId = docId) (hle : c1.rank ≤ c2.rank) :
    bestRankInChannel docId [c1, c2] = some c1.rank ∧
    bestRankInChannel docId [c2, c1] = some c1.rank := by
  simp [bestRankInChannel, h1, h2, Nat.min_eq_left hle, Nat.min_eq_right hle]

/-- Non-vacuity witness for per-channel best-rank deduplication in `fuse`:
    a document appearing twice in channel `"a"` at ranks 2 and 1 counts once at rank 1 (`w / (k + 1)`). -/
example :
    let c1 : Candidate := { documentId := "d1", itemId := some "i1", source := "s.md", channel := "a", rank := 2 }
    let c2 : Candidate := { documentId := "d1", itemId := some "i2", source := "s.md", channel := "a", rank := 1 }
    let out1 := fuse [("a", [c1, c2])] [("a", ExactRat.one)] 60 none
    let out2 := fuse [("a", [c2])] [("a", ExactRat.one)] 60 none
    out1.length = 1 ∧ out2.length = 1 ∧
    (out1.head?.map (fun f => ExactRatOps.eqv f.score (ExactRatOps.rrfTerm ExactRat.one 60 1)) = some true) ∧
    (out1.head?.map FusedDoc.ranks = out2.head?.map FusedDoc.ranks) := by
  decide

/-! ## 5. Single-Channel Order Preservation & Tie-Breaking Witnesses -/

/-- Single-channel exact RRF score formula: for any two candidates `c1`, `c2` from a single channel
    with positive weight `w > 0` and strictly increasing ranks `c1.rank < c2.rank` (with `k + c1.rank > 0`),
    `c1`'s RRF score is strictly greater than `c2`'s RRF score, so `fusedDocLt` places `c1` before `c2`. -/
theorem singleChannel_rank_order_preserved (w : ExactRat) (k : Nat) (c1 c2 : Candidate)
    (hw : ExactRat.isPos w = true) (hk : k + c1.rank > 0) (hrank : c1.rank < c2.rank)
    (f1 f2 : FusedDoc)
    (hf1 : f1.score = ExactRatOps.rrfTerm w k c1.rank)
    (hf2 : f2.score = ExactRatOps.rrfTerm w k c2.rank) :
    fusedDocLt f1 f2 = true := by
  unfold fusedDocLt
  rw [hf1, hf2]
  have hlt := ExactRatOps.rrfTerm_strict_anti hw hk hrank
  simp [hlt]

/-- Tie-breaking by `source` name when two `FusedDoc`s have equal RRF scores:
    if `f1.score == f2.score` (via `ExactRatOps.eqv`) and `f1.source < f2.source`,
    then `fusedDocLt f1 f2 = true` (deterministic order independent of channel insertion order). -/
theorem fusedDocLt_tie_breaks_by_source (f1 f2 : FusedDoc)
    (heqv : ExactRatOps.eqv f1.score f2.score = true)
    (hsrc : f1.source < f2.source) :
    fusedDocLt f1 f2 = true := by
  unfold fusedDocLt
  have hnotlt : ExactRat.lt f2.score f1.score = false := by
    simp only [ExactRat.lt, decide_eq_false_iff_not]
    have heq : f1.score.num * Int.ofNat f2.score.den = f2.score.num * Int.ofNat f1.score.den :=
      of_decide_eq_true heqv
    omega
  simp [hnotlt, heqv, hsrc]

/-- Non-vacuity witness: single-channel `fuse` preserves candidate rank order (`d1` rank 1 before `d2` rank 2),
    and ties break deterministically by `source` regardless of channel list order. -/
example :
    let c1 : Candidate := { documentId := "d1", source := "zeta.md", channel := "hybrid_chunk", rank := 1 }
    let c2 : Candidate := { documentId := "d2", source := "alpha.md", channel := "hybrid_chunk", rank := 2 }
    (fuse [("hybrid_chunk", [c2, c1])] [("hybrid_chunk", ExactRat.one)] 60 none).map FusedDoc.documentId =
      ["d1", "d2"] := by
  decide

example :
    let ca : Candidate := { documentId := "dz", source := "zeta", channel := "a", rank := 1 }
    let cb : Candidate := { documentId := "dy", source := "alpha", channel := "b", rank := 1 }
    let w := [("a", ExactRat.one), ("b", ExactRat.one)]
    (fuse [("a", [ca]), ("b", [cb])] w 60 none).map FusedDoc.source = ["alpha", "zeta"] ∧
    (fuse [("b", [cb]), ("a", [ca])] w 60 none).map FusedDoc.source = ["alpha", "zeta"] := by
  decide

/-- Non-vacuity witness: heaviest channel wins `best` evidence child even if another channel has a lower rank
    (`tests/test_channels.py:test_fuse_weighted_rrf_math_and_order`). -/
example :
    let d2a : Candidate := { documentId := "d2", source := "s2", channel := "a", rank := 2 }
    let d2b : Candidate := { documentId := "d2", source := "s2", channel := "b", rank := 1 }
    let w := [("a", ExactRat.ofNat 4), ("b", ExactRat.ofNat 1)]
    let out := fuse [("a", [d2a]), ("b", [d2b])] w 60 none
    out.head?.map (fun f => f.best.channel) = some "a" := by
  decide

end ProspectaSpec.Fusion

end
