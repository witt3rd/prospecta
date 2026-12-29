module

public import VbmDocstore.Store
public import VbmDocstoreProofs.Delta

/-! # CAS conflict safety, history monotonicity, and non-interference proofs for `VbmDocstore.Store`

Proves:
1. `put_cas_conflict_refused`: `expectedRev ≠ currentRev s scope id` → `put` returns `.error (.revConflict expectedRev (currentRev s scope id))`.
2. `put_cas_succeeds_advances`: when `put` succeeds, `expectedRev = currentRev s scope id`, the returned revision is `expectedRev + 1`, and `currentRev s' scope id = expectedRev + 1`.
3. `put_history_monotonic`: when `put` succeeds on `(scope, id)` with an existing entry `e`, the new entry's history has `e.history` as its tail (`∃ v, e'.history = v :: e.history`), and on a fresh entry `e'.history = []`.
4. `put_non_interference`: `put` on `(scope, id)` preserves `findEntry` for every `(scope', id') ≠ (scope, id)`.
5. Non-vacuity witnesses. -/

namespace VbmDocstoreProofs

open VbmDocstore

@[expose] public section

private theorem scope_beq_true_iff (a b : VbmMemory.Scope) : (a == b) = true ↔ a = b := by
  constructor
  · intro h
    cases a <;> cases b <;> simp_all [BEq.beq]
  · intro h
    cases h
    cases a <;> simp [BEq.beq]

private theorem string_beq_true_iff (a b : String) : (a == b) = true ↔ a = b :=
  beq_iff_eq

private theorem entry_match_iff (e : DocEntry) (scope : VbmMemory.Scope) (id : DocId) :
    (e.scope == scope && e.id == id) = true ↔ e.scope = scope ∧ e.id = id := by
  rw [Bool.and_eq_true, scope_beq_true_iff, string_beq_true_iff]

private theorem findEntry_replaceEntry_same :
    ∀ (entries : List DocEntry) (scope : VbmMemory.Scope) (id : DocId) (newEntry : DocEntry),
      newEntry.scope = scope → newEntry.id = id →
      findEntry (replaceEntry entries scope id newEntry) scope id = some newEntry
  | [], scope, id, newEntry, hs, hid => by
    unfold replaceEntry findEntry
    have hm : (newEntry.scope == scope && newEntry.id == id) = true :=
      (entry_match_iff newEntry scope id).mpr ⟨hs, hid⟩
    simp [hm]
  | x :: rest, scope, id, newEntry, hs, hid => by
    unfold replaceEntry
    by_cases hm : (x.scope == scope && x.id == id) = true
    · simp only [hm, ↓reduceIte]
      unfold findEntry
      have hmNew : (newEntry.scope == scope && newEntry.id == id) = true :=
        (entry_match_iff newEntry scope id).mpr ⟨hs, hid⟩
      simp [hmNew]
    · simp only [hm, ↓reduceIte, Bool.false_eq_true]
      unfold findEntry
      simp only [hm, ↓reduceIte, Bool.false_eq_true]
      exact findEntry_replaceEntry_same rest scope id newEntry hs hid

private theorem findEntry_replaceEntry_other :
    ∀ (entries : List DocEntry) (scope scope' : VbmMemory.Scope) (id id' : DocId) (newEntry : DocEntry),
      (scope', id') ≠ (scope, id) →
      newEntry.scope = scope → newEntry.id = id →
      findEntry (replaceEntry entries scope id newEntry) scope' id' = findEntry entries scope' id'
  | [], scope, scope', id, id', newEntry, hne, hs, hid => by
    unfold replaceEntry findEntry
    have hnot : (newEntry.scope == scope' && newEntry.id == id') = false := by
      cases h : (newEntry.scope == scope' && newEntry.id == id')
      · rfl
      · exfalso
        have ⟨hs', hid'⟩ := (entry_match_iff newEntry scope' id').mp h
        apply hne
        exact Prod.ext (hs'.symm.trans hs) (hid'.symm.trans hid)
    simp [hnot, findEntry]
  | x :: rest, scope, scope', id, id', newEntry, hne, hs, hid => by
    unfold replaceEntry
    by_cases hm : (x.scope == scope && x.id == id) = true
    · simp only [hm, ↓reduceIte]
      have ⟨hxs, hxid⟩ := (entry_match_iff x scope id).mp hm
      have hnot1 : (newEntry.scope == scope' && newEntry.id == id') = false := by
        cases h : (newEntry.scope == scope' && newEntry.id == id')
        · rfl
        · exfalso
          have ⟨hs', hid'⟩ := (entry_match_iff newEntry scope' id').mp h
          exact hne (Prod.ext (hs'.symm.trans hs) (hid'.symm.trans hid))
      have hnot2 : (x.scope == scope' && x.id == id') = false := by
        cases h : (x.scope == scope' && x.id == id')
        · rfl
        · exfalso
          have ⟨hs', hid'⟩ := (entry_match_iff x scope' id').mp h
          exact hne (Prod.ext (hs'.symm.trans hxs) (hid'.symm.trans hxid))
      unfold findEntry
      simp [hnot1, hnot2]
    · simp only [hm, ↓reduceIte, Bool.false_eq_true]
      unfold findEntry
      by_cases hm' : (x.scope == scope' && x.id == id') = true
      · simp [hm']
      · simp only [hm', ↓reduceIte, Bool.false_eq_true]
        exact findEntry_replaceEntry_other rest scope scope' id id' newEntry hne hs hid

/-- CAS conflict refusal: whenever `expectedRev ≠ currentRev s scope id`, `put` refuses with
`.revConflict expectedRev (currentRev s scope id)`. -/
theorem put_cas_conflict_refused (s : Store) (scope : VbmMemory.Scope) (id : DocId)
    (expectedRev : Rev) (content : Content)
    (hne : expectedRev ≠ currentRev s scope id) :
    put s scope id expectedRev content = .error (.revConflict expectedRev (currentRev s scope id)) := by
  unfold put currentRev
  cases hf : findEntry s.entries scope id with
  | none =>
    simp only [currentRev, hf] at hne
    have hneB : (expectedRev != 0) = true := bne_iff_ne.mpr hne
    simp [hneB]
  | some e =>
    simp only [currentRev, hf] at hne
    have hneB : (expectedRev != e.headRev) = true := bne_iff_ne.mpr hne
    simp [hneB]

/-- CAS success soundness: if `put` succeeds with `(s', newRev)`, then `expectedRev = currentRev s scope id`,
`newRev = expectedRev + 1`, and `currentRev s' scope id = expectedRev + 1`. -/
theorem put_cas_succeeds_advances (s s' : Store) (scope : VbmMemory.Scope) (id : DocId)
    (expectedRev newRev : Rev) (content : Content)
    (hput : put s scope id expectedRev content = .ok (s', newRev)) :
    expectedRev = currentRev s scope id ∧
    newRev = expectedRev + 1 ∧
    currentRev s' scope id = expectedRev + 1 := by
  unfold put at hput
  cases hf : findEntry s.entries scope id with
  | none =>
    simp only [hf] at hput
    by_cases hrev : expectedRev = 0
    · subst hrev
      simp only [bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at hput
      split at hput
      · cases hput
      · injection hput with hPair
        let newEntry : DocEntry := ⟨id, scope, 1, content, sha256 content, []⟩
        have hs' : s' = Store.mk (replaceEntry s.entries scope id newEntry) :=
          congrArg Prod.fst hPair.symm
        have hnr : 1 = newRev := congrArg Prod.snd hPair
        refine ⟨by simp [currentRev, hf], hnr.symm, ?_⟩
        rw [hs']
        unfold currentRev
        rw [findEntry_replaceEntry_same s.entries scope id newEntry rfl rfl]
    · have hneB : (expectedRev != 0) = true := bne_iff_ne.mpr hrev
      simp [hneB] at hput
  | some e =>
    simp only [hf] at hput
    by_cases hrev : expectedRev = e.headRev
    · have heqb : (expectedRev != e.headRev) = false := by simp [hrev]
      simp only [heqb, Bool.false_eq_true, ↓reduceIte] at hput
      split at hput
      · cases hput
      split at hput
      · cases hput
      cases hd : diffReverse e.headContent content e.headRev with
      | error err =>
        simp [hd] at hput
      | ok delta =>
        simp only [hd] at hput
        injection hput with hPair
        let ver : DocVersion := ⟨e.headRev, e.headDigest, delta⟩
        let newEntry : DocEntry := ⟨id, scope, e.headRev + 1, content, sha256 content, ver :: e.history⟩
        have hs' : s' = Store.mk (replaceEntry s.entries scope id newEntry) :=
          congrArg Prod.fst hPair.symm
        have hnr : e.headRev + 1 = newRev := congrArg Prod.snd hPair
        refine ⟨by simp [currentRev, hf, hrev], hnr.symm.trans (congrArg (· + 1) hrev.symm), ?_⟩
        rw [hs']
        unfold currentRev
        rw [findEntry_replaceEntry_same s.entries scope id newEntry rfl rfl]
        exact congrArg (· + 1) hrev.symm
    · have hneB : (expectedRev != e.headRev) = true := bne_iff_ne.mpr hrev
      simp [hneB] at hput

/-- History monotonicity: a successful `put` on `(scope, id)` never drops prior history.
If `(scope, id)` already had entry `e`, the new entry `e'` satisfies `∃ v, e'.history = v :: e.history`.
If `(scope, id)` was absent, `e'.history = []`. -/
private theorem put_entry (s s' : Store) (scope : VbmMemory.Scope) (id : DocId)
    (expectedRev newRev : Rev) (content : Content)
    (hput : put s scope id expectedRev content = .ok (s', newRev)) :
    ∃ e', findEntry s'.entries scope id = some e' ∧ e'.headContent = content ∧
      (match findEntry s.entries scope id with
       | none => e'.history = []
       | some e => ∃ v, e'.history = v :: e.history) := by
  unfold put at hput
  cases hf : findEntry s.entries scope id with
  | none =>
    simp only [hf] at hput
    split at hput
    · cases hput
    split at hput
    · cases hput
    injection hput with hPair
    let newEntry : DocEntry := ⟨id, scope, 1, content, sha256 content, []⟩
    have hs' : s' = Store.mk (replaceEntry s.entries scope id newEntry) :=
      congrArg Prod.fst hPair.symm
    refine ⟨newEntry, ?_, rfl, rfl⟩
    rw [hs']
    exact findEntry_replaceEntry_same s.entries scope id newEntry rfl rfl
  | some e =>
    simp only [hf] at hput
    split at hput
    · cases hput
    split at hput
    · cases hput
    split at hput
    · cases hput
    cases hd : diffReverse e.headContent content e.headRev with
    | error err => simp [hd] at hput
    | ok delta =>
      simp only [hd] at hput
      injection hput with hPair
      let ver : DocVersion := ⟨e.headRev, e.headDigest, delta⟩
      let newEntry : DocEntry := ⟨id, scope, e.headRev + 1, content, sha256 content, ver :: e.history⟩
      have hs' : s' = Store.mk (replaceEntry s.entries scope id newEntry) :=
        congrArg Prod.fst hPair.symm
      refine ⟨newEntry, ?_, rfl, ⟨ver, rfl⟩⟩
      rw [hs']
      exact findEntry_replaceEntry_same s.entries scope id newEntry rfl rfl

/-- A successful write preserves the history behind the new head. -/
theorem put_history_monotonic (s s' : Store) (scope : VbmMemory.Scope) (id : DocId)
    (expectedRev newRev : Rev) (content : Content)
    (hput : put s scope id expectedRev content = .ok (s', newRev)) :
    ∃ e', findEntry s'.entries scope id = some e' ∧
      (match findEntry s.entries scope id with
       | none => e'.history = []
       | some e => ∃ v, e'.history = v :: e.history) := by
  obtain ⟨e, found, _, history⟩ := put_entry s s' scope id expectedRev newRev content hput
  exact ⟨e, found, history⟩

/-- Store.put and Store.getRev: every successful create or update returns a
revision that reads back exactly the supplied bytes in the same scope. -/
theorem put_getRev_roundtrip (s s' : Store) (scope : VbmMemory.Scope) (id : DocId)
    (expectedRev newRev : Rev) (content : Content)
    (hput : put s scope id expectedRev content = .ok (s', newRev)) :
    getRev s' scope id newRev = .ok content := by
  obtain ⟨e, found, bytes, _⟩ := put_entry s s' scope id expectedRev newRev content hput
  obtain ⟨_, rev, head⟩ := put_cas_succeeds_advances s s' scope id expectedRev newRev content hput
  simp only [currentRev, found] at head
  simp [getRev, found, rev, head, bytes]

/-- Non-interference: `put` on `(scope, id)` leaves every other `(scope', id') ≠ (scope, id)` untouched. -/
theorem put_non_interference (s s' : Store) (scope scope' : VbmMemory.Scope) (id id' : DocId)
    (expectedRev newRev : Rev) (content : Content)
    (hne : (scope', id') ≠ (scope, id))
    (hput : put s scope id expectedRev content = .ok (s', newRev)) :
    findEntry s'.entries scope' id' = findEntry s.entries scope' id' := by
  unfold put at hput
  cases hf : findEntry s.entries scope id with
  | none =>
    simp only [hf] at hput
    split at hput
    · cases hput
    split at hput
    · cases hput
    injection hput with hPair
    let newEntry : DocEntry := ⟨id, scope, 1, content, sha256 content, []⟩
    have hs' : s' = Store.mk (replaceEntry s.entries scope id newEntry) :=
      congrArg Prod.fst hPair.symm
    rw [hs']
    exact findEntry_replaceEntry_other s.entries scope scope' id id' newEntry hne rfl rfl
  | some e =>
    simp only [hf] at hput
    split at hput
    · cases hput
    split at hput
    · cases hput
    split at hput
    · cases hput
    cases hd : diffReverse e.headContent content e.headRev with
    | error err => simp [hd] at hput
    | ok delta =>
      simp only [hd] at hput
      injection hput with hPair
      let ver : DocVersion := ⟨e.headRev, e.headDigest, delta⟩
      let newEntry : DocEntry := ⟨id, scope, e.headRev + 1, content, sha256 content, ver :: e.history⟩
      have hs' : s' = Store.mk (replaceEntry s.entries scope id newEntry) :=
        congrArg Prod.fst hPair.symm
      rw [hs']
      exact findEntry_replaceEntry_other s.entries scope scope' id id' newEntry hne rfl rfl

-- Non-vacuity witnesses for CAS conflict safety, history monotonicity, and non-interference.
example :
    let s := Store.empty
    let sc := VbmMemory.Scope.domain "proj"
    currentRev s sc "doc1" = 0 ∧ (1 : Rev) ≠ currentRev s sc "doc1" := by
  decide

example :
    let s := Store.empty
    let sc := VbmMemory.Scope.domain "proj"
    let c := ByteArray.mk #[1, 2]
    ∃ s1 r1, put s sc "doc1" 0 c = .ok (s1, r1) ∧ r1 = 1 := by
  let e : DocEntry := ⟨"doc1", .domain "proj", 1, ByteArray.mk #[1, 2], sha256 (ByteArray.mk #[1, 2]), []⟩
  exact ⟨Store.mk [e], 1, by simp [put, Store.empty, findEntry, replaceEntry, maxDocBytes, e]; decide, rfl⟩

example :
    (VbmMemory.Scope.domain "proj", "doc2") ≠ (VbmMemory.Scope.domain "proj", "doc1") := by
  decide

end

end VbmDocstoreProofs
