module

public import VbmDocstore.Types
public import VbmDocstore.Delta
public import VbmDocstore.Store
import VbmDocstoreProofs.Delta
import VbmDocstoreProofs.Store

/-! # Non-vacuity witnesses for `VbmDocstoreProofs`

Concrete examples showing the hypotheses of every conditional theorem are satisfiable:
* `verifyDigest_ok_iff`
* `applyReverse_digest_integrity`
* `diffReverse_applyReverse_exact`
* `put_cas_conflict_refused`
* `put_cas_succeeds_advances`
* `put_history_monotonic`
* `put_non_interference`
-/

namespace VbmDocstoreProofs

open VbmDocstore

@[expose] public section

/-! ### Delta & digest witnesses -/

/-- Witness: `verifyDigest_ok_iff` hypothesis and conclusion hold for concrete content. -/
example :
    let c : Content := ByteArray.mk #[1, 2, 3]
    verifyDigest (sha256 c) c = .ok () ∧ sha256 c = sha256 c := by
  dsimp only
  exact ⟨(verifyDigest_ok_iff _ _).mpr rfl, rfl⟩

/-- Witness: `diffReverse_applyReverse_exact` hypotheses hold for non-empty `old` and `new`,
and `applyReverse_digest_integrity` hypothesis holds on the resulting reverse delta. -/
example :
    let old : Content := ByteArray.mk #[1, 2, 3]
    let new : Content := ByteArray.mk #[1, 2, 4]
    old.size ≤ maxDocBytes ∧ new.size ≤ maxDocBytes ∧
    ∃ d, diffReverse old new 1 = .ok d ∧
      applyReverse new d = .ok old ∧
      sha256 old = d.targetDigest ∧ old.size = d.expectedLen := by
  dsimp only
  have hold : (ByteArray.mk #[1, 2, 3]).size ≤ maxDocBytes := by decide
  have hnew : (ByteArray.mk #[1, 2, 4]).size ≤ maxDocBytes := by decide
  obtain ⟨d, hdiff, happly⟩ := diffReverse_applyReverse_exact _ _ 1 hold hnew
  have hint := applyReverse_digest_integrity _ d _ happly
  exact ⟨hold, hnew, d, hdiff, happly, hint.1, hint.2⟩

/-- Witness: `diffReverse_applyReverse_exact` hypotheses hold when `old` is empty. -/
example :
    let old : Content := ByteArray.empty
    let new : Content := ByteArray.mk #[7, 8]
    old.size ≤ maxDocBytes ∧ new.size ≤ maxDocBytes ∧
    ∃ d, diffReverse old new 0 = .ok d ∧ applyReverse new d = .ok old := by
  dsimp only
  have hold : ByteArray.empty.size ≤ maxDocBytes := by decide
  have hnew : (ByteArray.mk #[7, 8]).size ≤ maxDocBytes := by decide
  exact ⟨hold, hnew, diffReverse_applyReverse_exact _ _ 0 hold hnew⟩

/-! ### Store CAS, history monotonicity, and non-interference witnesses -/

/-- Witness: `put_cas_conflict_refused` hypothesis (`expectedRev ≠ currentRev`) holds and refuses. -/
example :
    let s := Store.empty
    let sc := VbmMemory.Scope.domain "proj"
    (1 : Rev) ≠ currentRev s sc "doc1" ∧
    put s sc "doc1" 1 (ByteArray.mk #[1, 2]) = .error (.revConflict 1 0) := by
  dsimp only
  have hne : (1 : Rev) ≠ currentRev Store.empty (.domain "proj") "doc1" := by decide
  exact ⟨hne, put_cas_conflict_refused Store.empty (.domain "proj") "doc1" 1 _ hne⟩

/-- Witness: `put_cas_succeeds_advances` and `put_history_monotonic` on a fresh entry. -/
example :
    let s := Store.empty
    let sc := VbmMemory.Scope.domain "proj"
    let c := ByteArray.mk #[1, 2]
    ∃ s1 r1, put s sc "doc1" 0 c = .ok (s1, r1) ∧
      getRev s1 sc "doc1" r1 = .ok c ∧
      0 = currentRev s sc "doc1" ∧
      r1 = 1 ∧
      currentRev s1 sc "doc1" = 1 ∧
      (∃ e', findEntry s1.entries sc "doc1" = some e' ∧ e'.history = []) := by
  dsimp only
  let sc := VbmMemory.Scope.domain "proj"
  let c : Content := ByteArray.mk #[1, 2]
  let e : DocEntry := ⟨"doc1", sc, 1, c, sha256 c, []⟩
  let s1 : Store := Store.mk [e]
  have hput : put Store.empty sc "doc1" 0 c = .ok (s1, 1) := by
    simp [put, Store.empty, findEntry, replaceEntry, maxDocBytes, s1, e, sc, c]
    decide
  have ⟨hcur, hnr, hcur'⟩ := put_cas_succeeds_advances Store.empty s1 sc "doc1" 0 1 c hput
  have ⟨e', hf', hhist⟩ := put_history_monotonic Store.empty s1 sc "doc1" 0 1 c hput
  have hnone : findEntry Store.empty.entries sc "doc1" = none := rfl
  simp only [hnone] at hhist
  exact ⟨s1, 1, hput, put_getRev_roundtrip _ _ _ _ _ _ _ hput, hcur, hnr, hcur', e', hf', hhist⟩

/-- Witness: `put_cas_succeeds_advances`, `put_history_monotonic` (non-empty history),
and `put_non_interference` across distinct document IDs. -/
example :
    let sc := VbmMemory.Scope.domain "proj"
    let c1 := ByteArray.mk #[1, 2]
    let c2 := ByteArray.mk #[1, 3]
    let e1 : DocEntry := ⟨"doc1", sc, 1, c1, sha256 c1, []⟩
    let eOther : DocEntry := ⟨"doc2", sc, 1, c1, sha256 c1, []⟩
    let s1 : Store := Store.mk [e1, eOther]
    (sc, "doc2") ≠ (sc, "doc1") ∧
    ∃ s2 r2, put s1 sc "doc1" 1 c2 = .ok (s2, r2) ∧
      getRev s2 sc "doc1" r2 = .ok c2 ∧
      1 = currentRev s1 sc "doc1" ∧
      r2 = 2 ∧
      currentRev s2 sc "doc1" = 2 ∧
      (∃ e2, findEntry s2.entries sc "doc1" = some e2 ∧ ∃ v, e2.history = v :: e1.history) ∧
      findEntry s2.entries sc "doc2" = findEntry s1.entries sc "doc2" := by
  dsimp only
  let sc := VbmMemory.Scope.domain "proj"
  let c1 : Content := ByteArray.mk #[1, 2]
  let c2 : Content := ByteArray.mk #[1, 3]
  let e1 : DocEntry := ⟨"doc1", sc, 1, c1, sha256 c1, []⟩
  let eOther : DocEntry := ⟨"doc2", sc, 1, c1, sha256 c1, []⟩
  let s1 : Store := Store.mk [e1, eOther]
  have hne : (sc, "doc2") ≠ (sc, "doc1") := by decide
  have hold : c1.size ≤ maxDocBytes := by decide
  have hnew : c2.size ≤ maxDocBytes := by decide
  obtain ⟨d, hdiff, _⟩ := diffReverse_applyReverse_exact c1 c2 1 hold hnew
  let ver : DocVersion := ⟨1, sha256 c1, d⟩
  let e2 : DocEntry := ⟨"doc1", sc, 2, c2, sha256 c2, [ver]⟩
  let s2 : Store := Store.mk [e2, eOther]
  have hf1 : findEntry s1.entries sc "doc1" = some e1 := by
    simp [s1, e1, sc, findEntry]
  have hput : put s1 sc "doc1" 1 c2 = .ok (s2, 2) := by
    unfold put
    rw [hf1]
    have hnotDoc : ¬ c2.size > maxDocBytes := Nat.not_lt.mpr hnew
    have hnotHist : ¬ e1.history.length ≥ maxHistoryDepth := by decide
    simp only [hnotDoc, hnotHist, ↓reduceIte]
    have hdiff' : diffReverse e1.headContent c2 e1.headRev = .ok d := hdiff
    rw [hdiff']
    simp [s2, e2, e1, ver, s1, replaceEntry, sc]
  have ⟨hcur, hnr, hcur'⟩ := put_cas_succeeds_advances s1 s2 sc "doc1" 1 2 c2 hput
  have ⟨e2', hf2', hhist⟩ := put_history_monotonic s1 s2 sc "doc1" 1 2 c2 hput
  rw [hf1] at hhist
  have hni := put_non_interference s1 s2 sc sc "doc1" "doc2" 1 2 c2 hne hput
  exact ⟨hne, s2, 2, hput, put_getRev_roundtrip _ _ _ _ _ _ _ hput, hcur, hnr, hcur', ⟨e2', hf2', hhist⟩, hni⟩

end

end VbmDocstoreProofs
