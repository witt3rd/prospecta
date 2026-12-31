module

public import ProspectaSpec.SourceContract.Index

namespace ProspectaSpec.FFI.SourceContract
open ProspectaSpec.SourceContract

/-- The legacy database client still requests bank-specific index names and DDL. -/
@[export prospecta_lean_bank_index]
public def leanBankIndex (bank stem suffix : String) (dim : UInt64) : String :=
  ((IndexKind.ofStem stem).bind fun k => k.render bank suffix dim.toNat).getD ""

@[export prospecta_lean_source_is_valid_bank_id]
public def leanIsValidBankId (s : String) : UInt8 :=
  if isValidBankId s then 1 else 0

end ProspectaSpec.FFI.SourceContract
