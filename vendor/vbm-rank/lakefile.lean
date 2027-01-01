import Lake
open System Lake DSL

package «vbm-rank» where
  leanOptions := #[⟨`warningAsError, true⟩, ⟨`autoImplicit, false⟩]

/-- The library: specification and code, one Lean core. Imports `Init` and itself only (checked by Tier 1). No dependency. -/
@[default_target]
lean_lib VbmRank where
  globs := #[.andSubmodules `VbmRank]

/-- The proofs: may import `Std` and `Lean`; NEVER linked (nothing in `VbmRank` may import it). -/
lean_lib VbmRankProofs where
  globs := #[.andSubmodules `VbmRankProofs]

/-- The landing tool's Lean modules (the obligation-ledger vocabulary and the reach walk, `land-lean ledger`). -/
require «land-ledger» from "../../.land/tool/lean"
