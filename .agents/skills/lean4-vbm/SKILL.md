---
name: lean4-vbm
description: "Lean 4.36.0 Verified Bare Metal (VBM) engineering best practices for minimizing RAM, CPU, rebuild times, merge conflicts, and blast radius: the Lean 4.36.0 module system (.olean.private), minimal imports (#min_imports), small-module Types/Proofs factoring, zero-sorry/zero-axiom proof hygiene, non-vacuity witnesses, and Lean 4.36.0 gotchas."
---

# lean4-vbm — Lean 4.36.0 Engineering & Optimization Practice

Apply these practices in every Lean 4.36.0 repository (libraries, specs, CLIs, and formal digital twins) to keep builds fast, RAM footprints small, proofs airtight, and parallel work conflict-free.

## 1. Opt Into the Lean 4.36.0 `module` System (RAM & Rebuild Hygiene)
- Place `module` on **line 1** of every new or refactored `.lean` file.
- Use `public import ...` **only** for modules whose types appear in your public signatures; use plain `import ...` for proof-only dependencies.
- Wrap exported types, functions, and theorem statements in `@[expose] public section ... end` so downstream `rfl` / `decide` witnesses still reduce cleanly.
- Keep helper lemmas and proof internals private — proof terms stay in `.olean.private` and are **never loaded into RAM** by downstream importers (~56% smaller public `.olean` footprint).

## 2. Minimize Imports & Stay Core-First
- **Core Lean 4 + `Std` first**, then pinned `vbm-*` libraries, then domain code. Avoid Mathlib unless strictly necessary — core Lean 4 with `Rat` / `Int` + `omega` / `grind` builds in ~2 s instead of minutes.
- Run `#min_imports` periodically to strip unused imports and break transitive import chains.
- Never import a monolithic "barrel" module when only one leaf type is needed.

## 3. Factor Small, Single-Responsibility Modules (Time, RAM, Conflicts, Blast Radius)
- Target **~150–250 lines** per Lean module.
- Split proof-heavy specs into **`FooTypes.lean`** (structures, enums, `DecidableEq`, total decision functions, basic witnesses) and **`FooProofs.lean`** (invariants, conservation/stability theorems) in separate commits/items.
  - Prevents long single-file reasoning turns and container wall/lease timeouts.
  - Keeps `.land/areas.json` blast radius narrow so unrelated areas skip rebuilds.
  - Eliminates shared-file merge conflicts across parallel workers.
- Never force every new feature to edit a central registry or monolithic aggregate file; derive aggregates at read/build time.

## 4. Proof Hygiene, Dual-Kernel Verification & Non-Vacuity Witnesses
- **Zero `sorry`, `admit`, `axiom`, `unsafe`, `implemented_by`, `csimp`.** Gate every landing with a static scan + axiom check.
- **Independent 2nd-kernel verification on release candidates (`LAND_RC=1`):** Run `lake env nl-fast --olean <Root>` (`nano-lean`, installed on `PATH` on build hosts) in parallel beside `land-lean recheck` — adds ~0 s wall-clock time while verifying every `.olean` / `.olean.private` declaration in an independent Rust NbE kernel (supports Lean 4.36.0).
- **Non-vacuity witnesses:** Beside every conditional theorem (`h : P x → Q x`), write a concrete `decide` or `simp` example proving the hypothesis `P x` is actually satisfiable.
- **Exact arithmetic in specs:** Use `Nat`, `Int`, or `Rat` in all decision and economic math; format to decimal strings only at CLI/JSON output boundaries.
- **Proofs, not duplicate tests:** Prove logic invariants in Lean; write shell/integration tests **only** for boundaries Lean cannot see (CLI flags, JSON wire format, files, sockets, clocks, process exit codes).

## 5. Lean 4.36.0 Gotchas & Build Host Discipline
- `given` and `show` are reserved keywords (do not use as parameter, field, or variable names).
- `String.<` in Lean 4.36.0 uses `ByteArray.instDecidableLT`, which does **not** reduce under `decide` / `rfl` (and `String.lt_trans` / `String.not_lt` / `String.lt_irrefl` / `String.le_antisymm` are deprecated in favor of `Std.*`). For kernel-reducible string ordering in sorted maps or witnesses, use `a.toList < b.toList` with `Std.lt_trans` / `Std.not_lt` / `Std.lt_irrefl` / `Std.le_antisymm` (note: `Std.lt_irrefl` takes `a` implicitly, so `String.lt_irrefl a h` becomes `Std.lt_irrefl h`).
- `Lean.Json.parse` in Lean 4.36.0 rejects duplicate JSON object keys instead of keeping the last value.
- `String.splitOn`, `String.trimAscii`, `String.toNat?`, and `List.mergeSort` do **not** reduce under `decide` — use `simp` or small structural `List Char` decoders for kernel-reducible witnesses.
- **C runtime / FFI shims across Lean versions:** `lean_string_push` and string runtime helpers changed ABI in 4.36.0; guard version-specific C glue with `#if LEAN_VERSION_MINOR < 36`.
- **Toolchain bumps (`4.x → 4.y`) must run unjailed on a build host:** `bwrap` only mounts the repo's currently pinned Lean version with `--unshare-net`. After bumping `lean-toolchain` / `mise.toml`, clean stale `.olean` caches (otherwise `ClosureGate` / downstream imports fail with `incompatible header`) and rebase C IR baselines (e.g. `scripts/cgate.py --write`).
- Never stack two `/-- ... -/` doc comments on a single declaration.
- **Never run `bwrap`-jailed Tier 1 from a worktree under `/tmp/`:** `bwrap` mounts a fresh `--tmpfs /tmp` inside the jail, shadowing any repo under `/tmp/`. Always use `scripts/wt switch -c agent/<id> --yes` under `*.wt/` (`--yes` auto-approves the `.lake` cache copy in non-interactive SSH).
- **Measure before multi-module refactors:** Benchmark suspected performance fixes on **one** module before applying across a repo.
- In memory-constrained containers, set `LEAN_NUM_THREADS=1` to avoid OOM spikes.
- Never run `lean`, `lake`, or `.land/land-direct` on a `no-build-host` machine (`/etc/vbm/no-build-host`); run builds on a designated build host.
