module

@[expose] public section

namespace ProspectaSpec.FFI.Runtime

/-- ABI version exposed by the Lean 4.36.0 core library. -/
def abiVersion : UInt32 := 1

/-- Health-check ping value returned by the Lean 4.36.0 runtime. -/
def pingValue : UInt32 := 42

@[export prospecta_lean_abi_version]
def leanAbiVersion (_ : Unit) : UInt32 := abiVersion

@[export prospecta_lean_ping]
def leanPing (x : UInt32) : UInt32 :=
  if x == 0 then pingValue else x

theorem abiVersion_eq : abiVersion = 1 := rfl
theorem pingValue_eq : pingValue = 42 := rfl

end ProspectaSpec.FFI.Runtime
