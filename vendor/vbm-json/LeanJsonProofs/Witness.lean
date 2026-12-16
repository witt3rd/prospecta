module

public import LeanJson
public import LeanJsonSimd
public import LeanJsonProofs.Parse
public import LeanJsonProofs.Print
public import LeanJsonProofs.Fast
public import LeanJsonProofs.FastLoop
public import LeanJsonProofs.PrintTape
public import LeanJsonProofs.PrintSimd
public import LeanJsonProofs.Stage1
public import LeanJsonProofs.Stage1Avx
public import LeanJsonProofs.ParseC

/-! # Non-vacuity witnesses for `LeanJsonProofs`

Concrete examples showing the hypotheses of the conditional theorems in `LeanJsonProofs`
are satisfiable, and that the reference parser/printer, fused tape, and SIMD paths agree
on concrete inputs. -/

namespace LeanJsonProofs

@[expose] public section

open LeanJson VbmSimd

/-! ### Reference parser & printer witnesses (`Parse`, `Print`, `Fast`) -/

/-- Witness: `parse_complete` / `parse_ok_iff` and `print_roundtrip` hypotheses hold for a concrete `Value`. -/
example :
    let v : Value := .obj [("ok", .bool true), ("xs", .arr [.null, .num ⟨false, .zero, none, none⟩])]
    v.depth ≤ maxDepth ∧
    Json (print v) v ∧
    parse (print v) = .ok v ∧
    parseFast ⟨(print v).toArray⟩ = .ok v := by
  dsimp only
  have hd : (Value.obj [("ok", .bool true), ("xs", .arr [.null, .num ⟨false, .zero, none, none⟩])]).depth ≤ maxDepth := by
    decide
  exact ⟨hd, print_json _, print_roundtrip hd, parseFast_print hd⟩

/-- Witness: `parse_canonical` hypothesis (`parse bs = .ok v`) holds on a concrete byte list. -/
example :
    let bs : Bytes := [0x5B, 0x74, 0x72, 0x75, 0x65, 0x2C, 0x30, 0x5D]
    let v : Value := .arr [.bool true, .num ⟨false, .zero, none, none⟩]
    parse bs = .ok v ∧ parse (print v) = .ok v := by
  dsimp only
  have hp : parse [0x5B, 0x74, 0x72, 0x75, 0x65, 0x2C, 0x30, 0x5D] =
      .ok (.arr [.bool true, .num ⟨false, .zero, none, none⟩]) := rfl
  exact ⟨hp, print_canonical hp⟩

/-- Witness: `parse_too_deep` and `parseFast_too_deep` hypotheses (`Json bs v`, `maxDepth < v.depth`) are satisfiable. -/
example :
    let bs : Bytes := List.replicate (maxDepth + 1) (0x5B : UInt8) ++ [0x30] ++ List.replicate (maxDepth + 1) (0x5D : UInt8)
    ∃ v : Value, Json bs v ∧ maxDepth < v.depth ∧
    (∃ e, parse bs = .error e) ∧
    (∃ e, parseFast ⟨bs.toArray⟩ = .error e) := by
  have hrep : ∀ (n : Nat) (x : UInt8), List.replicate n x ++ [x] = x :: List.replicate n x := by
    intro n x
    induction n with
    | zero => rfl
    | succ n ih => simp [List.replicate_succ, ih]
  have hdepth : ∀ d : Nat, ∃ v : Value, v.depth = d ∧
      print v = List.replicate d (0x5B : UInt8) ++ [0x30] ++ List.replicate d (0x5D : UInt8) := by
    intro d
    induction d with
    | zero => exact ⟨.num ⟨false, .zero, none, none⟩, rfl, rfl⟩
    | succ d ih =>
      obtain ⟨v, hv, hp⟩ := ih
      refine ⟨.arr [v], ?_, ?_⟩
      · simp [Value.depth, depthList, hv]
      · simp [print, printElems, hp, List.replicate_succ, List.append_assoc, hrep]
  obtain ⟨v, hv, hp⟩ := hdepth (maxDepth + 1)
  have hjson : Json (print v) v := print_json v
  have hgt : maxDepth < v.depth := by omega
  have hjson' : Json (List.replicate (maxDepth + 1) (0x5B : UInt8) ++ [0x30] ++ List.replicate (maxDepth + 1) (0x5D : UInt8)) v := by
    rw [← hp]; exact hjson
  have hL : L ⟨(List.replicate (maxDepth + 1) (0x5B : UInt8) ++ [0x30] ++ List.replicate (maxDepth + 1) (0x5D : UInt8)).toArray⟩ =
      List.replicate (maxDepth + 1) (0x5B : UInt8) ++ [0x30] ++ List.replicate (maxDepth + 1) (0x5D : UInt8) := by
    simp [L]
  have hjson'' : Json (L ⟨(List.replicate (maxDepth + 1) (0x5B : UInt8) ++ [0x30] ++ List.replicate (maxDepth + 1) (0x5D : UInt8)).toArray⟩) v := by
    rw [hL]; exact hjson'
  exact ⟨v, hjson', hgt, parse_too_deep hjson' hgt, parseFast_too_deep hjson'' hgt⟩

/-! ### Tape encoding & SIMD printer witnesses (`PrintTape`, `PrintSimd`) -/

/-- Witness: `printTape_encode` hypotheses (`v.depth ≤ maxDepth`, `wordsV v < 2^50`, `(textV v).length < 2^50`)
and `printTapeS_eq` / `escapeCheckedS_eq` hold for a concrete `Value` and `String`. -/
example :
    let v : Value := .arr [.str "hi", .bool false]
    v.depth ≤ maxDepth ∧
    wordsV v < 2 ^ 50 ∧
    (textV v).length < 2 ^ 50 ∧
    printTapeS (encValue v ⟨.empty, .empty⟩).tape (encValue v ⟨.empty, .empty⟩).text = some (ba (print v)) ∧
    escapeCheckedS "hi".toUTF8 = some (ba (printString "hi")) := by
  dsimp only
  have hd : (Value.arr [.str "hi", .bool false]).depth ≤ maxDepth := by decide
  have hw : wordsV (.arr [.str "hi", .bool false]) < 2 ^ 50 := by decide
  have ht : (textV (.arr [.str "hi", .bool false])).length < 2 ^ 50 := by decide
  refine ⟨hd, hw, ht, ?_, ?_⟩
  · rw [printTapeS_eq]
    exact printTape_encode _ hd hw ht
  · rw [escapeCheckedS_eq]
    exact escapeChecked_eq "hi"

/-! ### Stage 1 & SIMD parser witnesses (`Stage1`, `Stage1Avx`, `ParseC`, `FastLoop`) -/

/-- Witness: `stage1_spec`, `stage1_stream`, `stage1Fast_eq`, and `parseTapeSimd_eq` hypotheses (`a.size < 2^31`)
and conclusions hold for a concrete JSON `ByteArray`. -/
example :
    let a : ByteArray := "[1,2]".toUTF8
    a.size < 2 ^ 31 ∧
    (stage1 a).size = 8 * ((a.size + 63) / 64) ∧
    curStream (wordAt (stage1 a)) (wordCount (stage1 a)) (cursorStart (stage1 a)).1 (cursorStart (stage1 a)).2 = specIndex a ∧
    stage1Fast a = stage1 a ∧
    parseTapeSimd a = parseTape a := by
  dsimp only
  have hsz : "[1,2]".toUTF8.size < 2 ^ 31 := by decide
  refine ⟨hsz, (stage1_spec _ hsz).1, stage1_stream _ hsz, stage1Fast_eq _ hsz, ?_⟩
  rw [parseTapeSimd_eq, parseTapeFast_eq]

/-- Witness: `parseTapeFast_ok` and `parseTapeFast_error` hypotheses are both satisfiable. -/
example :
    let okBytes : ByteArray := "[1,2]".toUTF8
    let errBytes : ByteArray := "{".toUTF8
    (∃ v, parse (L okBytes) = .ok v ∧ parseTapeSimd okBytes = tapeOk (encValue v ⟨.empty, .empty⟩)) ∧
    (∃ e, parse (L errBytes) = .error e ∧ parseTapeSimd errBytes = tapeErr e) := by
  dsimp only
  have hok : parse (L "[1,2]".toUTF8) =
      .ok (.arr [.num ⟨false, .nz ⟨0, by decide⟩ [], none, none⟩, .num ⟨false, .nz ⟨1, by decide⟩ [], none, none⟩]) := rfl
  have herr : parse (L "{".toUTF8) = .error .syntax := rfl
  refine ⟨⟨_, hok, ?_⟩, ⟨_, herr, ?_⟩⟩
  · rw [parseTapeSimd_eq]; exact parseTapeFast_ok hok
  · rw [parseTapeSimd_eq]; exact parseTapeFast_error herr

end

end LeanJsonProofs
