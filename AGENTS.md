# AGENTS.md: prospecta

Long-term memory for agents on Postgres + pgvector: verbatim notes written as chunks (no model at write
time), found by one SQL query (semantic + stemmed + exact) plus a cross-encoder, returned as cited evidence.
Pure policy, scoring, fusion, chunking, dreaming, and versioned-doc logic is formally specified in Lean 4
(`spec/ProspectaSpec/`), compiled into `native/build/libprospecta_core.so`, and called from Python via FFI
(`prospecta/_core_ffi.py`), alongside an in-progress zero-Python C23 HTTP server (`native/`) and a Rust TUI
(`tui/`).

`README.md` is the overview; `docs/postgres-hybrid.md` is the one normative design; `PRINCIPLES.md` holds
the principles; `CHANGELOG.md` the release notes.

Logo: docs/assets/prospecta-logo.png

## Layout

| path | role |
|---|---|
| `prospecta/` | Python library, CLI (`prospecta/cli/`), reference HTTP service (`prospecta/service.py`), SQL migrations (`prospecta/db/migrations/0001`–`0023`), FFI bridge (`_core_ffi.py`) |
| `spec/` | Lean 4 (`ProspectaSpec`) formal proofs, `ProspectaSpec.FFI.*` exports, and `prospecta-check` executable |
| `native/` | C23 FFI shim (`prospecta_core_shim.c` -> `libprospecta_core.so`) and in-progress zero-Python `prospecta-serve` HTTP/libpq/migration server |
| `tui/` | Rust + Ratatui observability TUI (`cargo test --manifest-path tui/Cargo.toml`) |
| `deploy/` | `Dockerfile.bare` (zero-Python `prospecta-serve` image) and `lung-memory/` deployment files |
| `scripts/` | `tier1.sh`, `build_core.sh`, `build_serve.sh`, `build_common_words.py` |
| `docs/`, `skills/` | Architecture, schema, source contract, runbooks, and recall/operating skills |

- **Lean 4.36.0 VBM skill (load first):** Before authoring, refactoring, or debugging Lean 4.36.0 specs or proofs, load `.agents/skills/lean4-vbm/SKILL.md` (line-1 `module` / `.olean.private` RAM hygiene, `#min_imports`, ~150–250 LOC `Types`/`Proofs` splits, zero-sorry/axiom & non-vacuity rules, dual-kernel `nl-fast` checks, `bwrap` worktree discipline, and Lean 4.36.0 gotchas like `String.<` / `trimAscii` / `Std.lt_irrefl`).

## Tests & Builds

- **Tier 1 (fast, no Postgres):** `bash scripts/tier1.sh` (`PROSPECTA_TIER1=1 uv run --extra dev python -m pytest -q -p no:cacheprovider`).
- **Full Python suite:** `uv run --extra dev python -m pytest -q`. Postgres-backed tests start a pgvector testcontainer, or use a throwaway database through `PROSPECTA_TEST_PG_URL` (`docs/testing.md`); never point that at a live bank.
- **Docs & skills (no DB):** `python tests/test_docs_links.py` and `PROSPECTA_TIER1=1 uv run --extra dev python -m pytest -q tests/test_docs_links.py tests/test_skills.py`.
- **TUI:** `cargo test --manifest-path tui/Cargo.toml`.
- **Lean & native builds (build host only — never on a `no-build-host` box):** `cd spec && lake build`, `bash scripts/build_core.sh`, `bash scripts/build_serve.sh`.

## Invariants a small change can break

- No caps on content or evidence; a limit is physical, a design constant, or score-based (`docs/limits.md`).
- The write path calls no model. Recall degrades and says so; it never raises into the caller (P7, P22).
- **Verified bare-metal rule (mandatory for every new feature):** All pure decision/policy/scoring/fusion/chunking/dream/docs-store/ACL/provenance/graph/overlay logic MUST live in Lean 4.36.0 (`spec/ProspectaSpec/<Mod>/{Types,Proofs}.lean`), be exported via `@[export]` in `spec/ProspectaSpec/FFI/*.lean` (using vendored `vbm-json` `LeanJson.Compat`), wrapped in `native/prospecta_core_shim.c` (`libprospecta_core.so`), and called from Python (`prospecta/_core_ffi.py`) and/or C23 `prospecta-serve` with **zero duplicate pure-Python policy logic**. Keep zero `sorry`/`admit`/`axiom`/`partial` in `spec/`.
- An applied migration (`0001`–`0023`) is never edited. Migration `0020` rewrites `memory_items`: read `docs/exact-tsv.md`.
- Bank profiles (`0021`): `staging` banks refuse recall by default (`recall_allowed = false`); `lived_experience` banks never auto-retire in `dream`.
- Recall accounting (`0022`): `superseded` notes are excluded from Stage 1 by default unless `include_superseded=True`.
- Versioned docs (`0023`): `doc_heads` / `document_revisions` reverse-delta writes enforce SHA-256 verification and `expected_rev` CAS.
- No real names or private note text in tests, panels, docs, issues or PRs: invented examples, counts only.

## Skills (`skills/`)

| skill | one line |
|---|---|
| [`recall`](skills/recall/SKILL.md) | Mode 1: when to search or skip, building the searches, the date-window rule, merging, the cited block |
| [`retain`](skills/retain/SKILL.md) | the chunk-only write path: note date, sources, idempotence, `exact_tsv`, why nothing else is written |
| [`search-and-ask`](skills/search-and-ask/SKILL.md) | typed search, Stage 1 and Stage 2, the fallbacks, citations, `ask` |
| [`tuning-and-testing`](skills/tuning-and-testing/SKILL.md) | changing recall without guessing: invented panels, before and after, read-only replay, counts-only reports |
| [`operating`](skills/operating/SKILL.md) | backups, migrations, restarts, the live-plugin rule, per-bank settings, what never to do |

Spire and rung-memory-prospecta adopt or adapt these skills; lessons found elsewhere land directly back to
these skills via `.land/land-direct`; every recall change states the skill it follows or changes.

## Landing (`vbm-land`)

**Strict `vbm-land` direct landing (zero PRs):** Every change MUST land directly to `main` via `.land/land-direct` from a worktree under `*.wt/` on a build host. **Never open or merge a GitHub PR** and never push `main` by hand — `protect-main` enforces fast-forward-only history, and `.land/land-direct` is the sole gatekeeper. `.land/` is protected (`LAND_PROTECTED=.land/* scripts/tier1.sh`). Area-scoped Tier 1 rules live in `.land/areas.json` (`docs/plans/*` is inert for steward planning waves).
