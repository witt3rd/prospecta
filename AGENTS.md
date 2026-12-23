# AGENTS.md: prospecta

Postgres + pgvector long-term memory for AI agents with a Lean 4–verified pure core: verbatim notes written as
chunks (no LLM at write time), retrieved by one SQL query (semantic + stemmed + exact) plus a cross-encoder,
returned as cited evidence. Pure policy, scoring, fusion, chunking, ACL, provenance, graph, dreaming, overlay,
versioned-doc, skeletal-epoch, and ghost-probe logic is specified and proved in Lean (`spec/lean-toolchain`,
currently `v4.37.0`, under `spec/ProspectaSpec/`), compiled into `native/build/libprospecta_core.so`, and shared
per P23 with the sole HTTP server — bare-metal C23 `prospecta-serve` (`native/`) — and the legacy Python
library (`prospecta/_core_ffi.py`), with a thin Rust TUI (`tui/`) over the compiled service CLI. The C23 host,
PostgreSQL/pgvector, external model providers, and legacy Python/TUI layers are outside the Lean proof boundary.

`README.md` is the overview; `spec/ProspectaSpec.lean` is the formal source of truth;
`docs/postgres-hybrid.md` is the normative retrieval design; `PRINCIPLES.md` holds the principles;
`CHANGELOG.md` the release notes.

Logo: docs/assets/prospecta-logo.png

## Layout

| path | role |
|---|---|
| `spec/` | Lean (`spec/lean-toolchain`, `ProspectaSpec`) formal proofs, `ProspectaSpec.FFI.*` exports, and `prospecta-check` executable |
| `native/` | C23 FFI shim (`prospecta_core_shim.c` -> `libprospecta_core.so`) and bare-metal zero-Python `prospecta-serve` (the sole HTTP server) |
| `db/migrations/` | Canonical numbered SQL files. Never edit an applied migration. |
| `prospecta/` | Legacy Python application being retired, not the SDK. There is no Python CLI. |
| `tui/` | Rust + Ratatui presentation only; no SQL or duplicate core logic (`cargo test --manifest-path tui/Cargo.toml`) |
| `deploy/` | Regenerate the compatibility recipe with `cp Dockerfile deploy/Dockerfile.bare`. |
| `scripts/` | `tier1.sh`, `build_core.sh`, `build_serve.sh`, `build_cli.sh`, `build_common_words.sh` |
| `docs/`, `skills/` | Architecture, schema, source contract, runbooks, and recall/operating skills |

- **[Correspondence](https://github.com/witt3rd/vbm/blob/4194167/guidelines/correspondence.md):** Separate source lineage from claim support. Trace corrections and restrictions through derived answers and caches. Treat inherited memory as attributed testimony. Preserve qualifications and material failures. Define stopping conditions for campaigns. Report structural checks separately from substantive review.
- **Formal work (VBM 4194167):** Read [ETHOS.md](ETHOS.md) and `.agents/skills/lean4-vbm/SKILL.md` first. Keep `lean4-vbm/local-practice.md` for supplementary build notes; the repository toolchain pin governs. Independent reviewers use `lean4-spec-auditor` for claims and `vbm-system-auditor` for execution.
- For each claim and each objection, put the source passage and locator beside the Lean declaration. Identify changed assumptions and scope. Report reconstruction fidelity, argument validity and conclusion status separately. A failed reconstruction or argument does not refute the conclusion. Preserve corrections. A high retrieval score does not establish that a passage supports a claim. Compare the original passage and provenance with the claim; check visibility and retraction through the serving path.

## VBM boundary — before every change

**Architectural target:** One executable, formally verified PostgreSQL memory engine. Lean 4 → VBM → generated C23. Everything else is a client or wrapper. Removing every client, wrapper and Python must leave the engine buildable, verifiable, testable, deployable and operational.

Follow the [architecture-first roadmap](docs/roadmap.md) and P23 (`PRINCIPLES.md`). Application behavior, including
configuration, help, defaults and dispatch, belongs in executable Lean (`spec/lean-toolchain`). Check compatible
`Init`/`Std`, the VBM library/registry (`witt3rd/vbm` `lib/` and `registry/`), and `.land/pins.lock` (`vendor/`)
first before writing product-specific Lean or upstream extensions. Generate bindings and C23; do not add
handwritten application adapters. A missing foundation is the next task, not permission for a temporary fallback.
Run `.land/land.d/post-rebase` with `LAND_BASE_REF=origin/main` after staging. Preserve agent workflows.

## Python boundary

The destination is no Python outside an optional `sdk/python/` client. No new Python
application, tooling or test paths. Migrate existing callers and replace boundary evidence
before deleting legacy code. Never relocate SQL, orchestration or direct database access
into the SDK. Resolve vendored tooling upstream. The native engine must operate without it.

## Tests & Builds

- **Tier 1 (fast, no Postgres):** `bash scripts/tier1.sh` runs `tests/native_service.sh` and the remaining non-DB Python suite.
- **Full Python suite:** `uv run --extra dev python -m pytest -q`. Postgres-backed tests start a pgvector testcontainer, or use a throwaway database through `PROSPECTA_TEST_PG_URL` (`docs/testing.md`); never point that at a live bank.
- **Docs & skills (no DB):** `python tests/test_docs_links.py` and `PROSPECTA_TIER1=1 uv run --extra dev python -m pytest -q tests/test_docs_links.py tests/test_skills.py`.
- **TUI:** `cargo test --manifest-path tui/Cargo.toml`.
- **Lean & native builds (build host only — never on a `no-build-host` box):** `cd spec && lake build`, `bash scripts/build_core.sh`, `bash scripts/build_serve.sh`.

## Invariants a small change can break

- No caps on content or evidence; a limit is physical, a design constant, or score-based (`docs/limits.md`).
- The write path calls no model. Recall degrades and says so; it never raises into the caller (P7, P22).
- Proof coverage is not execution evidence (P23): prove the Lean definitions actually executed on the production path, not just in `spec/`. No `sorry`, `admit`, `axiom` or `partial` in `spec/`. Existing C shims and Python callers are retirement targets, not required integration points.
- An applied migration is never edited. Migration `0020` rewrites `memory_items`: read `docs/exact-tsv.md`.
- Bank profiles (`0021`): `staging` banks refuse recall by default (`recall_allowed = false`); `lived_experience` banks never auto-retire in `dream`.
- Recall accounting (`0022`): `superseded` notes are excluded from Stage 1 by default unless `include_superseded=True`.
- Versioned docs (`0023`): `doc_heads` / `document_revisions` reverse-delta writes enforce SHA-256 verification and `expected_rev` CAS.
- ACL, provenance, KG, and overlays (`0024`): one unified ACL gate across all 5 channels (`recall`, `dream`, `overlayPromotion`, `graphQuery`, `ghostProbe`), absorbing `retracted` standing, closed-subgraph KG (no dangling edges), strict scope meet on merges/rollups, and 4-gate CoW overlay promotion.
- Queryable Memory (`0025`–`0026`): deterministic skeletal epochs strip inherited compaction summaries and keep lossless byte-range `EscapePointer`s; Ghost Probe enforces hard ACL + provenance non-leak and degrades gracefully on timeout.
- No real names or private note text in tests, panels, docs, issues or landings: invented examples, counts only.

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
