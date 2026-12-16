module

public import VbmSimd
import VbmSimdProofs.PrefixXor
import VbmSimdProofs.Escape
import VbmSimdProofs.Lanes
import VbmSimdProofs.Pack
import VbmSimdProofs.Shims
import VbmSimdProofs.Cursor
import VbmSimdProofs.Mask
import VbmSimdProofs.Bytes
import VbmSimdProofs.Find
import VbmSimdProofs.Inset
import VbmSimdProofs.Append
import VbmSimdProofs.Classify

/-! # Non-vacuity witnesses for `VbmSimdProofs`

Concrete examples showing the hypotheses of the conditional theorems in `VbmSimdProofs`
are satisfiable, and that the specifications and kernels agree on concrete inputs. -/

namespace VbmSimdProofs

open VbmSimd

@[expose] public section

/-! ### PrefixXor (`[VS-1]`) -/

/-- Witness: `prefixXor_spec` and `prefixXorC_spec` hold for a concrete mask and carry. -/
example :
    let x : UInt64 := 0x05
    bit (prefixXor x) 2 = scanXor x 2 ∧
    bit (prefixXorC x (carryWord true)) 2 = (true ^^ scanXor x 2) ∧
    bit (prefixXorC x (carryWord true)) 63 = (true ^^ scanXor x 63) := by
  dsimp only
  exact ⟨prefixXor_spec 0x05 2 (by decide),
    prefixXorC_spec 0x05 true 2 (by decide),
    prefixXorC_carry 0x05 true⟩

/-! ### Escape (`[VS-2]`) -/

/-- Witness: `escaped_spec` and `quote_not_escaped_spec` hypotheses hold for non-trivial masks (`q &&& b = 0`, `bit b i = false`). -/
example :
    let q : UInt64 := 0x0A
    let b : UInt64 := 0x05
    q &&& b = 0 ∧
    bit b 1 = false ∧
    bit (escaped b (carryWord false)) 1 = escSpec b false 1 ∧
    bit (q &&& ~~~(escaped b (carryWord true))) 3 = (bit q 3 && !escSpec b true 3) := by
  dsimp only
  have hqb : (0x0A : UInt64) &&& 0x05 = 0 := by decide
  have hb1 : bit (0x05 : UInt64) 1 = false := by decide
  exact ⟨hqb, hb1,
    escaped_spec 0x05 false 1 (by decide) hb1,
    quote_not_escaped_spec 0x0A 0x05 true hqb 3 (by decide)⟩

/-! ### Lanes & Pack (`[VS-3]`, `[VS-4]`) -/

/-- Witness: `eqLanes_spec`, `eqLanes_low`, `pack8_spec`, and `pack8_high` hypotheses are satisfiable. -/
example :
    let c : UInt64 := 0x2222222222222222
    let w : UInt64 := 0x0022000000000022
    let m : UInt64 := eqLanes c w
    bit m 7 = laneEq c w 0 ∧
    bit m 6 = false ∧
    (∀ i, i < 64 → i % 8 ≠ 7 → bit m i = false) ∧
    bit (pack8 m) 0 = laneFlag m 0 ∧
    bit (pack8 m) 8 = false := by
  dsimp only
  have hlow : ∀ i, i < 64 → i % 8 ≠ 7 → bit (eqLanes 0x2222222222222222 0x0022000000000022) i = false :=
    fun i hi h7 => eqLanes_low _ _ i hi h7
  exact ⟨eqLanes_spec _ _ 0 (by decide),
    eqLanes_low _ _ 6 (by decide) (by decide),
    hlow,
    pack8_spec _ hlow 0 (by decide),
    pack8_high _ hlow 8 (by decide)⟩

/-! ### Shims (`[VS-5]`, `[VS-6]`) -/

/-- Witness: `ctzModel_spec` (`x ≠ 0`) and `ld64Model_st64Model_self` / `_other` (`8 * k + 8 ≤ a.size`, `j ≠ k`). -/
example :
    let x : UInt64 := 0x10
    let a : ByteArray := zeroBytes 16
    let w : UInt64 := 0x0102030405060708
    x ≠ 0 ∧
    (ctzModel x).toNat < 64 ∧
    8 * 0 + 8 ≤ a.size ∧
    (1 : Nat) ≠ 0 ∧
    ld64Model (st64Model a 0 w) 0 = w ∧
    ld64Model (st64Model a 0 w) 8 = ld64Model a 8 := by
  dsimp only
  have hx : (0x10 : UInt64) ≠ 0 := by decide
  have hctz := ctzModel_spec 0x10 hx
  have hsz : 8 * 0 + 8 ≤ (zeroBytes 16).size := by
    rw [(zeroBytes_spec 16).1]; omega
  have hne : (1 : Nat) ≠ 0 := by omega
  exact ⟨hx, hctz.1, hsz, hne,
    ld64Model_st64Model_self _ 0 0x0102030405060708 hsz,
    ld64Model_st64Model_other _ 0 0x0102030405060708 1 hne⟩

/-! ### Cursor & nextSet (`[VS-7]`, `[VS-10]`) -/

/-- Witness: `cursorStart_spec`, `cursorNext_spec` (`m ≠ 0`), and `nextSet_spec` (`j ≤ 64 * wordCount masks`). -/
example :
    let masks : ByteArray := st64Model (zeroBytes 8) 0 0x12
    let m : UInt64 := 0x12
    m ≠ 0 ∧
    2 ≤ 64 * wordCount masks ∧
    curStream (wordAt masks) (wordCount masks) (cursorStart masks).1 (cursorStart masks).2 =
      streamFrom (wordAt masks) (wordCount masks) 0 ∧
    curStream (wordAt masks) (wordCount masks) 0 m =
      curPos 0 m :: curStream (wordAt masks) (wordCount masks) (cursorNext masks 0 m).1 (cursorNext masks 0 m).2 ∧
    2 ≤ nextSet masks 2 := by
  dsimp only
  have hm : (0x12 : UInt64) ≠ 0 := by decide
  have hwc : wordCount (st64Model (zeroBytes 8) 0 0x12) = 1 := by
    unfold wordCount
    rw [st64Model_size, (zeroBytes_spec 8).1]
  have hj : 2 ≤ 64 * wordCount (st64Model (zeroBytes 8) 0 0x12) := by
    rw [hwc]; omega
  exact ⟨hm, hj,
    (cursorStart_spec _).1,
    (cursorNext_spec _ 0 0x12 hm).1,
    (nextSet_spec _ 2 hj).1⟩

/-! ### Mask & Bytes (`[VS-8]`, `[VS-9]`) -/

/-- Witness: `eqMask64_spec` (`k < 8`, `j < 8`) and `zeroBytes_spec`. -/
example :
    bit (eqMask64 0x2222222222222222 0x22 0 0 0 0 0 0 0) (8 * 0 + 0) =
      laneEq 0x2222222222222222 (blockWord 0x22 0 0 0 0 0 0 0 0) 0 ∧
    (zeroBytes 8).size = 8 :=
  ⟨eqMask64_spec 0x2222222222222222 0x22 0 0 0 0 0 0 0 0 0 (by decide) (by decide),
   (zeroBytes_spec 8).1⟩

/-! ### Find (`[VS-11]`) -/

/-- Witness: `first_lane` (`low`, `m ≠ 0`) and `findFirstOf_spec` on a concrete array. -/
example :
    let m : UInt64 := 0x8000
    let a : ByteArray := ByteArray.mk #[0x41, 0x2C, 0x42]
    m ≠ 0 ∧
    (∀ p, p < 64 → p % 8 ≠ 7 → bit m p = false) ∧
    (∃ l, l < 8 ∧ (ctz m >>> 3).toNat = l ∧ bit m (8 * l + 7) = true) ∧
    findFirstOf a 0x2C2C2C2C 0 = findSpec a 0x2C2C2C2C 0 := by
  dsimp only
  have hm : (0x8000 : UInt64) ≠ 0 := by decide
  have hlow : ∀ p, p < 64 → p % 8 ≠ 7 → bit (0x8000 : UInt64) p = false := by
    intro p hp h7
    have : ∀ j : Fin 64, j.val % 8 ≠ 7 → bit (0x8000 : UInt64) j.val = false := by decide
    exact this ⟨p, hp⟩ h7
  obtain ⟨l, hl8, hl, hbit, _⟩ := first_lane 0x8000 hlow hm
  exact ⟨hm, hlow, ⟨l, hl8, hl, hbit⟩, findFirstOf_spec _ 0x2C2C2C2C 0⟩

/-! ### Inset, Append, Classify (`[VS-12]`, `[VS-13]`, `[VS-14]`) -/

/-- Witness: `bit_insetSpec` (`p < 64`), `appendBytes_spec`, `bit_classSpec` (`p < 64`), and `classify_word0`..`classify_word3` (`32 ≤ out.size`). -/
example :
    let a : ByteArray := ByteArray.mk #[0x2C, 0x3A]
    let t : ByteArray := zeroBytes 32
    let out : ByteArray := zeroBytes 32
    32 ≤ out.size ∧
    bit (insetSpec a 0 0x2C2C2C2C) 0 = (decide (0 + 0 < a.size) && inSet 0x2C2C2C2C (byteAt0 a (0 + 0))) ∧
    appendBytes ByteArray.empty a 0 2 = ByteArray.empty ++ a.extract 0 2 ∧
    bit (classSpec a 0 t 0x01) 0 = (decide (0 + 0 < a.size) && ((classByte t (byteAt0 a (0 + 0)) &&& 0x01) != 0)) ∧
    ld64Model (classifyModel a 0 t 0x04030201 out) 0 = classSpec a 0 t 0x01 ∧
    ld64Model (classifyModel a 0 t 0x04030201 out) 24 = classSpec a 0 t 0x04 := by
  dsimp only
  have hout : 32 ≤ (zeroBytes 32).size := by rw [(zeroBytes_spec 32).1]; exact Nat.le_refl _
  have happ : appendBytes ByteArray.empty (ByteArray.mk #[0x2C, 0x3A]) 0 2 =
      ByteArray.empty ++ (ByteArray.mk #[0x2C, 0x3A]).extract 0 2 := by
    simpa using appendBytes_spec ByteArray.empty (ByteArray.mk #[0x2C, 0x3A]) 0 2
  exact ⟨hout,
    bit_insetSpec _ 0 0x2C2C2C2C 0 (by decide),
    happ,
    bit_classSpec _ 0 _ 0x01 0 (by decide),
    classify_word0 _ 0 _ 0x04030201 _ hout,
    classify_word3 _ 0 _ 0x04030201 _ hout⟩

end

end VbmSimdProofs
