module

public import VbmDocstore.Delta
public import LeanJson.Print
public import ProspectaSpec.DocsStore.Types

namespace ProspectaSpec.FFI.Digest
@[expose] public section

@[export prospecta_lean_digest_bytes]
def digestBytes (data : ByteArray) : ByteArray := (VbmDocstore.sha256 data).bytes

@[export prospecta_lean_digest_hex]
def digestHex (data : ByteArray) : ByteArray :=
  ((digestBytes data).toList.flatMap fun b =>
    [LeanJson.hexDigit (b.toNat / 16), LeanJson.hexDigit (b.toNat % 16)]).toByteArray

/-- Preserve the existing proposal identifier independently of candidate order. -/
@[export prospecta_lean_proposal_id]
def proposalId (kind bank : String) (ids : Array String) : String :=
  let payload := kind ++ ":" ++ bank ++ ":" ++ String.intercalate "," ids.toList.mergeSort
  (String.fromUTF8! (digestHex payload.toUTF8)).take 16 |>.toString

/-- Native writes have an optional revision, unlike VBM's mandatory CAS argument. -/
@[export prospecta_lean_accept_revision]
def acceptRevision (hasExpected : Bool) (expected actual : UInt64) : Bool :=
  match DocsStore.checkCas (if hasExpected then some expected.toNat else none) actual.toNat with
  | .ok _ => true
  | .error _ => false

theorem acceptRevision_iff (present : Bool) (expected actual : UInt64) :
    acceptRevision present expected actual = true ↔ present = false ∨ expected = actual := by
  cases present <;> simp [acceptRevision, DocsStore.checkCas, UInt64.toNat_inj]
  by_cases h : expected = actual <;> simp [h]

example : acceptRevision true 7 8 = false := by decide
example : acceptRevision true 8 8 = true := by decide

end
end ProspectaSpec.FFI.Digest
