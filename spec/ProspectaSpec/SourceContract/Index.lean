module
public import ProspectaSpec.SourceContract.Types

/-! PostgreSQL identifier compatibility. The 8-digit MD5 suffix is part of existing
    index names, not a credential or a uniqueness guarantee. PostgreSQL or the host
    supplies it. Index naming and DDL are defined only here. -/
namespace ProspectaSpec.SourceContract
@[expose] public section

inductive IndexKind where
  | embedding | body | exact
  deriving DecidableEq

def IndexKind.ofStem : String → Option IndexKind
  | "embedding" => some .embedding
  | "body_tsv" => some .body
  | "exact_tsv" => some .exact
  | _ => none

def IndexKind.stem : IndexKind → String
  | .embedding => "embedding"
  | .body => "body_tsv"
  | .exact => "exact_tsv"

def IndexKind.candidate (kind : IndexKind) (bank suffix : String) : Option String :=
  if !isValidBankId bank then none else
  let pre := "memory_items_" ++ kind.stem ++ "_"
  let post := if kind == .embedding then "_chunk_idx" else "_chunk_gin"
  let safe := bank.replace "-" "_"
  let full := pre ++ safe ++ post
  if full.utf8ByteSize ≤ 63 then some full else
  if !(suffix.length == 8 && suffix.toList.all fun c => isAsciiDigit c || ('a' ≤ c && c ≤ 'f')) then none else
  let tail := "_" ++ suffix ++ post
  let room := 63 - (pre.utf8ByteSize + tail.utf8ByteSize)
  let short := pre ++ (safe.take room).toString ++ tail
  some short

def IndexKind.name (kind : IndexKind) (bank suffix : String) : Option String :=
  (kind.candidate bank suffix).filter fun s => s.utf8ByteSize ≤ 63

theorem index_name_fits (kind : IndexKind) (bank suffix result : String)
    (h : kind.name bank suffix = some result) : result.utf8ByteSize ≤ 63 := by
  simp [IndexKind.name, Option.filter_eq_some_iff] at h
  exact h.2

theorem invalid_bank_has_no_index (kind : IndexKind) (bank suffix : String)
    (h : isValidBankId bank = false) : kind.name bank suffix = none := by
  simp [IndexKind.name, IndexKind.candidate, h]

example : IndexKind.body.name "" "" = none := invalid_bank_has_no_index _ _ _ rfl

/-- A zero dimension requests just the name for catalog lookup, not DDL. -/
def IndexKind.render (kind : IndexKind) (bank suffix : String) (dim : Nat) : Option String := do
  let name ← kind.name bank suffix
  if dim == 0 then return name
  let method := match kind with
    | .embedding => s!"hnsw ((embedding::vector({dim})) vector_cosine_ops) WITH (m = 16, ef_construction = 64)"
    | k => s!"gin ({k.stem})"
  return s!"CREATE INDEX CONCURRENTLY IF NOT EXISTS \"{name}\" ON memory_items USING {method} WHERE bank_id = '{bank}' AND kind = 'chunk'"
end
end ProspectaSpec.SourceContract
