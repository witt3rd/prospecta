import Lake
open System Lake DSL

package «vbm-docstore» where
  leanOptions := #[⟨`warningAsError, true⟩, ⟨`autoImplicit, false⟩]

/-- Verified agent memory, vendored at ../vbm-memory. -/
require «vbm-memory» from "../vbm-memory"

/-- The landing tool's Lean modules (obligation ledger vocabulary and reach walk), shared with the hub. -/
require «land-ledger» from "../../.land/tool/lean"

/-- The library: reverse-delta versioned document store algebra, CAS transitions, and sha256 integrity. Imports `Init`, `VbmMemory`, and itself only. -/
@[default_target]
lean_lib VbmDocstore where
  globs := #[.andSubmodules `VbmDocstore]

/-- The proofs: may import `Std` and `Lean`; NEVER linked (nothing in `VbmDocstore` may import it). -/
lean_lib VbmDocstoreProofs where
  globs := #[.andSubmodules `VbmDocstoreProofs]
