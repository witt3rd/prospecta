module

public import VbmDocstore.Delta

/-! # Exact invertibility and SHA-256 digest integrity proofs for `VbmDocstore.Delta`

Proves:
1. `verifyDigest_ok_iff`: `verifyDigest expected c = .ok () ↔ sha256 c = expected`.
2. `applyReverse_digest_integrity`: `applyReverse new d = .ok out → sha256 out = d.targetDigest ∧ out.size = d.expectedLen`.
3. `diffReverse_applyReverse_exact`: for any `old new` within `maxDocBytes`,
   `applyReverse new (diffReverse old new rev) = .ok old`.
4. Non-vacuity witnesses via `decide` / `diffReverse_applyReverse_exact`. -/

namespace VbmDocstoreProofs

open VbmDocstore

@[expose] public section

private theorem digest_beq_true_iff (a b : Digest) : (a == b) = true ↔ a = b := by
  cases a with | mk ba =>
  cases b with | mk bb =>
  constructor
  · intro h
    have hEqv : ba.data.isEqv bb.data (fun x y => x == y) = true := by
      simpa [BEq.beq] using h
    rw [Array.isEqv_iff_rel] at hEqv
    rcases hEqv with ⟨hsize, hrel⟩
    have hdata : ba.data = bb.data := by
      apply Array.ext hsize
      intro i hi1 _
      exact beq_iff_eq.mp (hrel i hi1)
    exact congrArg Digest.mk (ByteArray.ext hdata)
  · intro h
    cases h
    show (ba.data.isEqv ba.data (fun x y => x == y)) = true
    rw [Array.isEqv_iff_rel]
    refine ⟨rfl, ?_⟩
    intro i _
    exact beq_self_eq_true _

/-- `verifyDigest expected content = .ok ()` iff `sha256 content = expected`. -/
theorem verifyDigest_ok_iff (expected : Digest) (content : Content) :
    verifyDigest expected content = .ok () ↔ sha256 content = expected := by
  unfold verifyDigest
  by_cases h : (sha256 content == expected) = true
  · have heq := (digest_beq_true_iff _ _).mp h
    simp [h]
    exact heq
  · simp [h]
    intro heq
    exact h ((digest_beq_true_iff _ _).mpr heq)

/-- `applyReverse` succeeds only when the reconstructed content matches both
`d.targetDigest` and `d.expectedLen`. -/
theorem applyReverse_digest_integrity (new : Content) (d : ReverseDelta) (out : Content)
    (h : applyReverse new d = .ok out) :
    sha256 out = d.targetDigest ∧ out.size = d.expectedLen := by
  unfold applyReverse at h
  split at h
  · cases h
  split at h
  · cases h
  split at h
  · cases h
  cases hOps : applyOps new ByteArray.empty d.ops with
  | error e =>
    simp [hOps] at h
  | ok res =>
    simp only [hOps] at h
    split at h
    · cases h
    · rename_i hLen
      have hLenEq : res.size = d.expectedLen := by
        simpa using hLen
      cases hVer : verifyDigest d.targetDigest res with
      | error e =>
        simp [hVer] at h
      | ok u =>
        simp only [hVer] at h
        injection h with hEq
        subst hEq
        exact ⟨(verifyDigest_ok_iff d.targetDigest res).mp hVer, hLenEq⟩

private theorem commonPrefixFrom_spec (a b : Content) (i fuel : Nat)
    (ha : i ≤ a.size) (hb : i ≤ b.size) :
    i + commonPrefixFrom a b i fuel ≤ a.size ∧
    i + commonPrefixFrom a b i fuel ≤ b.size ∧
    (∀ k, k < commonPrefixFrom a b i fuel →
      ∃ (hka : i + k < a.size) (hkb : i + k < b.size), a[i + k] = b[i + k]) := by
  induction fuel generalizing i with
  | zero =>
    unfold commonPrefixFrom
    refine ⟨ha, hb, ?_⟩
    intro k hk
    omega
  | succ fuel ih =>
    unfold commonPrefixFrom
    by_cases h1 : i < a.size
    · by_cases h2 : i < b.size
      · by_cases heq : a[i] = b[i]
        · have ih' := ih (i + 1) (by omega) (by omega)
          simp only [h1, h2, heq, ↓reduceDIte, beq_self_eq_true, ↓reduceIte]
          refine ⟨by omega, by omega, ?_⟩
          intro k hk
          cases k with
          | zero =>
            exact ⟨h1, h2, heq⟩
          | succ k' =>
            have hk' : k' < commonPrefixFrom a b (i + 1) fuel := by omega
            have ⟨hka, hkb, hget⟩ := ih'.2.2 k' hk'
            refine ⟨by omega, by omega, ?_⟩
            simpa [Nat.add_assoc, Nat.add_comm 1 k'] using hget
        · have hne : (a[i] == b[i]) = false := beq_false_of_ne heq
          simp only [h1, h2, hne, ↓reduceDIte, Bool.false_eq_true, ↓reduceIte]
          refine ⟨ha, hb, ?_⟩
          intro k hk
          omega
      · simp only [h1, h2, ↓reduceDIte]
        refine ⟨ha, hb, ?_⟩
        intro k hk
        omega
    · simp only [h1, ↓reduceDIte]
      refine ⟨ha, hb, ?_⟩
      intro k hk
      omega

private theorem byteArray_extract_0_eq_of_prefix (old new : Content) (p : Nat)
    (hp1 : p ≤ old.size) (hp2 : p ≤ new.size)
    (hpre : ∀ k, k < p → ∃ (hko : k < old.size) (hkn : k < new.size), old[k] = new[k]) :
    new.extract 0 p = old.extract 0 p := by
  apply ByteArray.ext
  apply Array.ext
  · have hs1 : (new.extract 0 p).data.size = p := by
      have := ByteArray.size_extract (a := new) (b := 0) (e := p)
      simp only [ByteArray.size] at this hp2
      omega
    have hs2 : (old.extract 0 p).data.size = p := by
      have := ByteArray.size_extract (a := old) (b := 0) (e := p)
      simp only [ByteArray.size] at this hp1
      omega
    omega
  · intro i hi1 hi2
    have hi_lt : i < p := by
      have hs1 := ByteArray.size_extract (a := new) (b := 0) (e := p)
      simp only [ByteArray.size] at hs1 hi1 hp2
      omega
    have ⟨hko, hkn, hget⟩ := hpre i hi_lt
    have h1 : (new.extract 0 p).data[i] = new[0 + i] :=
      ByteArray.getElem_extract (b := new) (start := 0) (stop := p) (i := i) hi1
    have h2 : (old.extract 0 p).data[i] = old[0 + i] :=
      ByteArray.getElem_extract (b := old) (start := 0) (stop := p) (i := i) hi2
    have hget' : new[0 + i] = old[0 + i] := by simpa [Nat.zero_add] using hget.symm
    exact h1.trans (hget'.trans h2.symm)

private theorem byteArray_extract_split (a : Content) (p : Nat) (hp : p ≤ a.size) :
    a.extract 0 p ++ a.extract p a.size = a := by
  apply ByteArray.ext
  rw [ByteArray.data_append, ByteArray.data_extract, ByteArray.data_extract]
  rw [Array.extract_append_extract]
  have hmin : min 0 p = 0 := Nat.zero_min p
  have hmax : max p a.size = a.size := Nat.max_eq_right hp
  rw [hmin, hmax]
  exact Array.extract_eq_self_of_le (Nat.le_refl a.data.size)

private theorem byteArray_extract_0_size (a : Content) :
    a.extract 0 a.size = a := by
  apply ByteArray.ext
  rw [ByteArray.data_extract]
  exact Array.extract_eq_self_of_le (Nat.le_refl a.data.size)

private theorem byteArray_empty_size : ByteArray.empty.size = 0 := rfl

private theorem applyReverse_mk (new : Content) (rev : Rev) (old : Content) (ops : List DeltaOp)
    (hnew : ¬ new.size > maxDocBytes)
    (hops : ¬ ops.length > maxDeltaOps)
    (hold : ¬ old.size > maxDocBytes)
    (happly : applyOps new ByteArray.empty ops = .ok old) :
    applyReverse new { targetRev := rev, expectedLen := old.size, targetDigest := sha256 old, ops := ops } = .ok old := by
  unfold applyReverse
  simp only [hnew, hops, hold, ↓reduceIte, happly, bne_self_eq_false, Bool.false_eq_true]
  have hVer : verifyDigest (sha256 old) old = .ok () := (verifyDigest_ok_iff _ _).mpr rfl
  simp [hVer]

/-- Exact invertibility of reverse-delta diff/apply: for any `old` and `new` within
`maxDocBytes`, `diffReverse` succeeds and `applyReverse` reconstructs `old` identically. -/
theorem diffReverse_applyReverse_exact (old new : Content) (rev : Rev)
    (hold : old.size ≤ maxDocBytes) (hnew : new.size ≤ maxDocBytes) :
    ∃ d, diffReverse old new rev = .ok d ∧ applyReverse new d = .ok old := by
  have hNotOld : ¬ old.size > maxDocBytes := Nat.not_lt.mpr hold
  have hNotNew : ¬ new.size > maxDocBytes := Nat.not_lt.mpr hnew
  have hSpec := commonPrefixFrom_spec old new 0 (min old.size new.size) (Nat.zero_le _) (Nat.zero_le _)
  let p := commonPrefixFrom old new 0 (min old.size new.size)
  have hp1 : p ≤ old.size := by simpa [p] using hSpec.1
  have hp2 : p ≤ new.size := by simpa [p] using hSpec.2.1
  have hpre : ∀ k, k < p → ∃ (hko : k < old.size) (hkn : k < new.size), old[k] = new[k] := by
    intro k hk
    simpa [p] using hSpec.2.2 k hk
  have hPreEq : new.extract 0 p = old.extract 0 p :=
    byteArray_extract_0_eq_of_prefix old new p hp1 hp2 hpre
  unfold diffReverse
  simp only [hNotOld, hNotNew, ↓reduceIte]
  change ∃ d,
    (let rawOps : List DeltaOp :=
      if (p == 0) = true then
        if (old.size == 0) = true then [] else [.insert old]
      else if (p == old.size) = true then
        [.copy 0 p]
      else
        [.copy 0 p, .insert (old.extract p old.size)]
     if rawOps.length > maxDeltaOps then
       (Except.error (.limitExceeded "reverse delta exceeds maxDeltaOps") : Except Refusal ReverseDelta)
     else
       Except.ok { targetRev := rev, expectedLen := old.size, targetDigest := sha256 old, ops := rawOps }) = Except.ok d ∧
    applyReverse new d = Except.ok old
  by_cases hp0 : p = 0
  · have hp0b : (p == 0) = true := beq_iff_eq.mpr hp0
    by_cases hold0 : old.size = 0
    · have hold0b : (old.size == 0) = true := beq_iff_eq.mpr hold0
      have hOldEmpty : old = ByteArray.empty := by
        apply ByteArray.ext
        apply Array.ext
        · exact hold0
        · intro i hi1 _
          exfalso
          have : old.data.size = 0 := hold0
          omega
      simp only [hp0b, hold0b, ↓reduceIte, List.length_nil, show ¬ (0 > maxDeltaOps) by decide]
      refine ⟨_, rfl, ?_⟩
      apply applyReverse_mk new rev old [] hNotNew (by decide) hNotOld
      simp only [applyOps, hOldEmpty]
    · have hold0b : (old.size == 0) = false := beq_false_of_ne hold0
      simp only [hp0b, hold0b, ↓reduceIte, Bool.false_eq_true, List.length_singleton,
        show ¬ (1 > maxDeltaOps) by decide]
      refine ⟨_, rfl, ?_⟩
      apply applyReverse_mk new rev old [.insert old] hNotNew (by simp [maxDeltaOps]) hNotOld
      simp only [applyOps, applyOp, byteArray_empty_size, Nat.zero_add, hold, ↓reduceIte,
        ByteArray.empty_append]
  · have hp0b : (p == 0) = false := beq_false_of_ne hp0
    by_cases hpeq : p = old.size
    · have hpeqb : (p == old.size) = true := beq_iff_eq.mpr hpeq
      simp only [hp0b, hpeqb, ↓reduceIte, Bool.false_eq_true, List.length_singleton,
        show ¬ (1 > maxDeltaOps) by decide]
      refine ⟨_, rfl, ?_⟩
      apply applyReverse_mk new rev old [.copy 0 p] hNotNew (by simp [maxDeltaOps]) hNotOld
      have hCopyBound : 0 + p ≤ new.size := by omega
      have hOutEq : new.extract 0 (0 + p) = old := by
        calc new.extract 0 (0 + p) = new.extract 0 p := by simp
          _ = old.extract 0 p := hPreEq
          _ = old.extract 0 old.size := by rw [hpeq]
          _ = old := byteArray_extract_0_size old
      simp only [applyOps, applyOp, hCopyBound, ↓reduceIte, ByteArray.empty_append, hOutEq]
    · have hpeqb : (p == old.size) = false := beq_false_of_ne hpeq
      simp only [hp0b, hpeqb, ↓reduceIte, Bool.false_eq_true, List.length_cons, List.length_nil,
        show ¬ (2 > maxDeltaOps) by decide]
      refine ⟨_, rfl, ?_⟩
      apply applyReverse_mk new rev old [.copy 0 p, .insert (old.extract p old.size)] hNotNew (by simp [maxDeltaOps]) hNotOld
      have hCopyBound : 0 + p ≤ new.size := by omega
      have hExtSize : (new.extract 0 p).size = p := by
        have := ByteArray.size_extract (a := new) (b := 0) (e := p)
        omega
      have hTailSize : (old.extract p old.size).size = old.size - p := by
        have := ByteArray.size_extract (a := old) (b := p) (e := old.size)
        omega
      have hInsBound : (ByteArray.empty ++ new.extract 0 (0 + p)).size + (old.extract p old.size).size ≤ maxDocBytes := by
        rw [ByteArray.empty_append, Nat.zero_add, hExtSize, hTailSize]
        omega
      have hOutEq : (ByteArray.empty ++ new.extract 0 (0 + p)) ++ old.extract p old.size = old := by
        rw [ByteArray.empty_append, Nat.zero_add, hPreEq]
        exact byteArray_extract_split old p hp1
      simp only [applyOps, applyOp, hCopyBound, ↓reduceIte, hInsBound, hOutEq]

-- Non-vacuity witnesses for `diffReverse_applyReverse_exact` and `verifyDigest_ok_iff`.
example : (ByteArray.mk #[1, 2, 3]).size ≤ maxDocBytes ∧ (ByteArray.mk #[1, 2, 4]).size ≤ maxDocBytes := by
  decide

example : ByteArray.empty.size ≤ maxDocBytes ∧ (ByteArray.mk #[7, 8]).size ≤ maxDocBytes := by
  decide

example : sha256 (ByteArray.mk #[1, 2, 3]) = sha256 (ByteArray.mk #[1, 2, 3]) :=
  rfl

end

end VbmDocstoreProofs
