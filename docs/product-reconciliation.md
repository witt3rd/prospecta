# Prospecta Mission-Driven Product Reconciliation & Retrospective

> **Status:** Retrospective synthesis and proposed objectives for owner review.  
> **Audited baseline:** `b2d6da9b69bda2285c00cdd88c38cf256fa3f2d8` (`main`).  
> **Scope & authority:** Chief-directed synthesis of five completed read-only findings against committed source, specs, docs, and historical control-plane records. This document is **not** a new feature roadmap and confers **no** authority to change product behavior, edit databases, run live queries, add gates/tools, or deploy.

---

## 1. Executive Judgment

Prospecta has a strong, formally verified pure core (`spec/ProspectaSpec.lean`, Lean 4.37.0, zero `sorry`/`axiom`/`partial` asserted by `AGENTS.md`/`PRINCIPLES.md`) and a working zero-Python bare-metal HTTP service (`prospecta-serve`) and CLI (`prospecta-cli`) covering 25 public routes (`docs/public-contract.md`). However, **product integrity and operational convergence remain incomplete across four critical seams**:

1. **Dual-runtime split & unmigrated consumers:** Both the native Lean/C23 engine and the 46-file legacy Python application (`prospecta/`) coexist with independent SQL, effect interpreters, and subtle behavioral divergence (e.g., `retain` hash-only source lookup vs. compiled refresh-vs-replace, Python `Memory.dream` bypassing service grants). Neither Animus nor Hermes (`hermes-prospecta` at `0c4a44b` / `07853c4`) has cut over to `prospecta-serve`, and the Rust TUI (`tui/src/db/`) still runs direct SQL reads and independent lexical ranking.
2. **Observability blind spot in the native engine:** While `PRINCIPLES.md` (P19) commits to durable Postgres event trails, **no native writers exist** in `spec/` or `native/` for `retain_events`, `recall_events`, `recall_event_candidates`, or `llm_calls` (only `recall_feedback`/`note_accounting`, `sweep_passes`/`sweeper_state`, and `ghost_probe_runs` have native SQL writers).
3. **Unestablished P24 unified ACL/retraction on primary paths:** Provenance/retraction/ACL gates (`AclPolicy.canReadOn`) are enforced in Archive (`epochs.*`), Probe (`ghost.probe`), and `ReembedSql`, **not** established in ordinary `Lookup.Postgres` search/recall/ask, `Documents`, or `Dreaming` SQL paths.
4. **Factory over-production vs. owner-approved value:** Historical control-plane waves (166 landed / 134 cancelled across `P-01`–`P-07`, plus 272 archived plans) built substantial machinery—including unrequested or unresolved items (KG/overlays/watermarks, Probe Approach B)—while leaving core mission promises (full-bank resumable dreaming beyond 5,000 rows, automatic recall instrumentation, Animus/Hermes cutover) unfinished.

**Recommendation:** Hold deployment and profile/consumer switches (`docs/roadmap.md`, `docs/decisions/0002-consolidation-and-reflection.md`). Focus owner review on: (a) closing the P19 native telemetry gap, (b) resolving P24 ACL/retraction scope on ordinary notes/docs/dream, (c) completing M01–M03 resumable proposal-only dreaming and A17–A19 consumer cutovers, and (d) retiring the legacy Python application and TUI SQL paths once parity is verified.

---

## 2. Mission Goals, Outcome KRs / KPIs & Observable Verification

Organized around Prospecta's five mission goals (`MISSION.md`, `PRINCIPLES.md`):

### Goal 1: Remember faithfully
*Store verbatim notes, versioned documents, and deterministic session archives with zero write-time LLM lossiness and strict source/revision integrity.*

| KR / KPI | Baseline (at `b2d6da9`) | Proposed Target | Observable Verification |
|---|---|---|---|
| **KR1.1** Write-path model-freedom & verbatim fidelity | `Notes.persist` (`spec/ProspectaSpec/Engine/Notes.lean`) embeds chunks only, no LLM call; `Documents` (`0023`) enforces SHA-256 + `expected_rev` CAS. **Gap:** Python `_retain.py` hash-only lookup can retain prior source on changed content. | 100% of writes through compiled `Notes`/`Documents`/`Archive` paths; zero Python `_retain` writers. | `tests/native_consumer.sh` + `docs/public-contract.md` retain/doc fixtures; `prospecta/` write path retired (A20). |
| **KR1.2** Retain & doc write observability | **0** native writers for `retain_events` (`grep` on `spec/`, `native/`). | 100% of native `notes.retain` commits emit a `retain_events` row (or explicit P19 amendment). | Isolated PG test verifying `retain_events` row count & fields after `POST /retain`. |
| **KR1.3** Source & file ingestion integrity | `SourceSync` locks references and rechecks host views; `FileInput` accepts caller-supplied `documents` (`plugin` mode) and markdown frontmatter. | All host/file ingestion verified for binding consistency and partial-batch attribution. | `tests/native_source_sync` / `docs/source-contract.md` checks; `coverage` reconciliation parity. |

### Goal 2: Recover relevant attributable evidence
*Retrieve verbatim chunks via single-query hybrid SQL + cross-encoder reranking with honest degradation and cited, recoverable evidence.*

| KR / KPI | Baseline (at `b2d6da9`) | Proposed Target | Observable Verification |
|---|---|---|---|
| **KR2.1** Explicit & automatic recall outcome honesty | Compiled `Search`, `Answer`, `Recall` distinguish `skipped`, `empty`, `evidence`, `partial`, `incomplete`, `unavailable`, `deadline`, `withheld` (`docs/recall-stages.md`). | 100% of consumers (CLI, SDK, Animus, Hermes) consume `outcome` rather than `items.length == 0`. | `tests/native_consumer.sh` + Hermes `prefetch_contract.py` & Animus cutover rehearsal (A17–A18). |
| **KR2.2** Citation binding vs. entailment clarity | `Answer.bind` proves verbatim `quote` occurrence in `hit.content` (`bound_quote` theorem); does **not** prove entailment. | All `/ask` answers pass `bound_quote` or return `unavailable`/`not in memory`; UI/docs state occurrence-only limit. | `tests/test_engine_answer.py` + Lean proof `Answer.bound_quote`. |
| **KR2.3** Recall & LLM telemetry durability | **0** native writers for `recall_events`, `recall_event_candidates`, `llm_calls`. | Native engine writes `recall_events`, `recall_event_candidates`, `llm_calls` (or owner approves scoped alternative). | Isolated PG test asserting candidate ranks/scores and `llm_calls` cost/token persistence. |
| **KR2.4** Retrieval quality & latency baseline | **Unknown** at scale on `main` (no attributed benchmark suite run on `b2d6da9`; `docs/exact-tsv.md` cites synthetic 73k-chunk bank). | Attributed latency/quality baseline across `standard`/`deep` and provider vs. deterministic fixtures. | A26 benchmark report on invented corpus (`docs/roadmap.md`). |

### Goal 3: Maintain continuity across sessions
*Preserve agent continuity via versioned context documents, deterministic skeletal epochs, on-demand ghost probing, and resumable consolidation.*

| KR / KPI | Baseline (at `b2d6da9`) | Proposed Target | Observable Verification |
|---|---|---|---|
| **KR3.1** Complete, resumable dream coverage | `Dream.Input.normalize` caps at 5,000 rows (`default 500`), oldest `(created_at, id)` first, no durable cursor (`docs/decisions/0002-consolidation-and-reflection.md`). | 100% bank coverage >5,000 notes via resumable proposal-only pass with durable checkpoint (M02). | Invented >5,000-note PG rehearsal testing cross-batch duplicates, equal timestamps, final row. |
| **KR3.2** Skeletal epoch & ghost probe continuity | `Archive` (`epochs.put`/`get`) and `Probe` (`ghost-probe` Approaches A & C) implemented in Lean; **Approach B unresolved**. | Owner decision on Approach B; isolated opt-in rehearsal for Cookie/Forge/Augur/Lumen (M05). | `docs/queryable-memory.md` receipts (`created`/`appended`/`replayed`/`conflict`, `ProbeOutcome` theorems). |
| **KR3.3** Versioned doc indexing & reflection primitives | `Documents` + `DocIndex` (`sync`/`async`/`none` via `doc_index_jobs` `0028`) implemented; async worker polling in `prospecta-serve`. | Cited, stale-write-safe reflection demonstrated with Lumen/Continuum (M06). | `expected_rev` CAS conflict tests + `docs.index_status` coverage checks. |

### Goal 4: Protect integrity and agency
*Enforce unified ACLs, provenance/retractions, bank profile boundaries, and owner-authorized mutations (no silent consolidation).*

| KR / KPI | Baseline (at `b2d6da9`) | Proposed Target | Observable Verification |
|---|---|---|---|
| **KR4.1** Unified ACL & retraction enforcement (P24) | Enforced in `Archive`, `Probe`, `ReembedSql`. **Not established** in `Lookup.Postgres`, `Documents`, or `Dreaming`. No observed production disclosure. | Either P24 `AclPolicy.canReadOn` + `retracted_sources` enforced on ordinary search/docs/dream, or P24 scope explicitly narrowed by owner. | Cross-scope and soft-retraction leak tests across all 5 P24 channels. |
| **KR4.2** Mutation authority & grant safety | `POST /dream` & CLI `dream --apply` require `PROSPECTA_DREAM_GRANTS` (`Dream.Authority`); **gap:** Python `Memory.dream` / `prospecta.dream` bypasses service grants; `being-dream@.service` lacks grants. | 100% of apply paths gated by scoped, proposal-bound authority (M01, M03); legacy Python dream retired. | `tests/native_archive_dream.sh` + denied mixed-batch & ungranted apply 403 checks. |
| **KR4.3** Bank profile & provider disclosure boundaries | `staging` refuses recall (`403`); `lived_experience` blocks `auto_retire`. Provider URLs/keys are opt-in; `PROSPECTA_ZDR_ATTESTED=1` is operator-asserted. | Zero implicit provider disclosure; explicit per-agent approval before enabling probes or external models. | `docs/public-contract.md` refusal witnesses + `ServiceOptions` help/redaction checks. |

### Goal 5: Operate one independently verifiable engine
*Converge on Lean 4 → VBM → generated C23 (`prospecta-serve`, `prospecta-cli`) with zero Python on the hot path and verified restore/build parity.*

| KR / KPI | Baseline (at `b2d6da9`) | Proposed Target | Observable Verification |
|---|---|---|---|
| **KR5.1** Single engine & client footprint | 46 Python app files (`prospecta/`), 118 test `.py` files (154 total test/helper files), 11 landing/vendor `.py` files, 2 allowed `sdk/python/` `.py` files; TUI has `tui/src/db/` direct SQL. | 0 Python app files; 0 TUI SQL queries (`A19`, `A20`); `sdk/python/` remains optional with 6+ generated routes. | `tests/native_ownership.sh`, `tests/native_boundary.sh`, `tests/native_service.sh` passing from SDK-free checkout (A21). |
| **KR5.2** Formal & ABI correspondence | `ProspectaSpec` compiled to `libprospecta_core.so`; 57 generated string forwarders; `vbm-json`/`vbm-simd` pinned (`LeanJson.parseFast` executed, **no explicit SIMD path** in engine object). | Independent proof/assumption audit (A23) + foreign effect audit (A24) completed. | `tests/native_abi.sh`, `tests/native_ownership.sh`, `PROSPECTA_TIER1=1` + Tier 2 PG suite. |
| **KR5.3** Packaging, updates & restore readiness | `Dockerfile` / `deploy/Dockerfile.bare` parity; migrations `0001`–`0028` (`0020` `ACCESS EXCLUSIVE` lock). Roger at schema 28 (`9339b08`), newer dream grants not deployed. | Reproducible clean build + verified isolated restore rehearsal (A25, A27) before any Roger upgrade. | `tests/native_image.sh` + isolated restore & rollback rehearsal. |

---

## 3. Bounded Epics & Beneficiary Stories

Capabilities are grouped into finite epics. **Shared exclusions across all epics for this pass:** no live database/production mutations, no new features/gates/tools, no automatic consolidation/reclassification, and no requirement to generate SDK wrappers for routes without an active consumer.

### Epic E1: Verbatim Retention, Metadata, Ingestion & Sweeps
- **Beneficiary story:** *As an agent or corpus operator (Hermes, Animus, CLI user), I can retain notes, markdown frontmatter, file inputs, and host view records idempotently so that identical content replays cleanly, metadata refreshes preserve document IDs, and drift is detected without silent deletion.*
- **Capabilities:** `notes.retain` (`Notes.lean`), `FileInput.lean` (accepts supplied `documents` in plugin mode), `Sweep.lean` (presence-only `sweep_passes`/`sweeper_state`), `Sources`/`SourceSync`/`SourceCoverage` (`0017`), `Hindsight` import (`Hindsight.lean`).
- **Done when:** Native retain, file/source sync, and sweep receipts match `docs/source-contract.md`; Animus/Hermes ingestion parity is rehearsed on isolated banks (A17–A18); Python `_retain.py` hash-only divergence is retired (A20).
- **Not required for this pass:** Adding native `retain_events` writers unless prioritized by owner; changing Hindsight foreign dump formats.

### Epic E2: Hybrid Retrieval, Citation & Evaluation
- **Beneficiary story:** *As an agent caller, I can run explicit search/recall/ask or automatic chat/task expansion and receive cited verbatim chunks plus honest `outcome`/`degraded` receipts so I never mistake a failed search for an empty memory.*
- **Capabilities:** `Lookup.Postgres` (Stage 1 semantic+stemmed+exact RRF), `Rerank.lean` (Stage 2 cross-encoder), `Answer.lean` (Mode 2B cited synthesis), `Sufficiency.lean` (Stage 3), `Recall.lean`/`Expansion.lean` (Mode 1 automatic recall & task lookup), `Evaluate.lean` (offline panel evaluation).
- **Done when:** All callers handle `outcome` (`skipped`, `empty`, `evidence`, `partial`, `incomplete`, `unavailable`, `deadline`, `withheld`); explicit vs. automatic/task lookup contracts are reconciled (A07); A26 benchmark baseline is recorded.
- **Not required for this pass:** Turning evaluation into automatic recall; proving semantic entailment beyond verbatim `bound_quote` occurrence.

### Epic E3: Versioned Context, Continuity & Queryable Archives
- **Beneficiary story:** *As an agent maintaining long-running narrative context or session history, I can read/write reverse-delta versioned documents with CAS and archive deterministic skeletal epochs for on-demand ghost probing without compaction rumor echoes.*
- **Capabilities:** `Documents.lean` + `DocIndex.lean` (`0023`, `0028` `sync`/`async`/`none`), `Archive.lean` (`0025`, `0027` `epochs.put`/`get`), `Probe.lean`/`ProbeWire.lean` (`0026` `ghost-probe` Approaches A & C).
- **Done when:** CAS/history/indexing receipts verified; Probe Approach B disposition decided by owner; per-agent opt-in privacy/disclosure policies approved before any episodic archival activation (M05–M06).
- **Not required for this pass:** Implementing Probe Approach B; dereferencing external `EscapePointer` URIs in the engine.

### Epic E4: Integrity, Profiles, Feedback, Accounting & Safe Dreaming
- **Beneficiary story:** *As a memory owner/steward, I can isolate banks by profile, record explicit recall feedback, inspect accounting, and preview bounded consolidation proposals without risking silent rewrites or cross-scope leaks.*
- **Capabilities:** `Banks.lean` (`0021` `task_domain`/`lived_experience`/`staging`), `Ledger.lean` (`0022` `recall_feedback`/`note_accounting`), `Dreaming.lean` (`Dream.Authority` `PROSPECTA_DREAM_GRANTS`), `AclPolicy`/`Provenance`/`GraphView`/`OverlayDream` (`0024`).
- **Done when:** P24 ACL/retraction scope on ordinary search/docs/dream is decided and wired if required; M01–M03 resumable >5,000-note proposal-only dreaming and proposal-bound apply are complete; Python `Memory.dream` is retired.
- **Not required for this pass:** Enabling fleet-wide dreaming; reclassifying Cookie's bank without owner/agent review (M04); building unrequested KG/overlay UI.

### Epic E5: Single-Engine Convergence, Operations & Verification
- **Beneficiary story:** *As an operator/maintainer, I can build, migrate, back up, re-embed, and monitor one Lean/C23 engine (`prospecta-serve`, `prospecta-cli`, `tui`) with zero Python on the hot path and verified upstream VBM pins.*
- **Capabilities:** `ServiceOptions`/`ServiceSettings`/`Configuration`/`Routes`/`Http` (`Std.Http`), `Migrations` (`0001`–`0028`), `Reembed.lean`, `Stats.lean`, `tui/`, `sdk/python/` (6 generated routes), `scripts/tier1.sh` & `.land/land-direct`.
- **Done when:** `tui/src/db/` direct SQL removed (A19); Python app & transitional tests retired (A20–A21); clean SDK-free build, isolated restore (A25), and independent proof/foreign-effect audits (A23–A24) completed.
- **Not required for this pass:** Dropping `vbm-simd` (required by `vbm-json`); adding SDK methods for unused routes; rewriting applied migrations.

---

## 4. End-to-End Journey Traces & Dispositions

Dispositions use: **Keep** | **Wire** | **Complete** | **Consolidate** | **Simplify** | **Remove** | **Unresolved**.

### J1. Explicit & Compiled Retention (`POST /retain` / CLI `retain` / Python `Memory.retain`)
- **Entry → Executing definitions:** `Routes.lean` (`notes.retain`) → `Commands.lean` → `Notes.decode` → `FFI.Retain.normalize` → `Notes.matching` (`FOR UPDATE` lock + SHA-256 check) → `Retain.decideRetain` → `Notes.persist` (`insertChunks` + `.embed`).
- **Persistent effects & result:**
  - Same content + same source + metadata/tags changed → `Decision.refresh`: **preserves `document_id`**, updates row, deletes & rebuilds `memory_items` chunks, returns `status: "replaced"` (with `explain: true` outcome `"refreshed"`).
  - Changed content at same source → `Decision.replace`: inserts **new `document_id`**, prunes old source rows, embeds new chunks, returns `status: "replaced"`.
  - Same content + different source → `409 source_conflict`.
  - **Divergence:** Legacy Python `prospecta/_retain.py` performs a hash-only lookup first (`SELECT id, source ... WHERE content_hash = ...`) and can retain the prior source/behavior differently on changed content.
  - **Observability gap:** No native writer for `retain_events`.
- **Dispositions:** **Keep** compiled `Notes.lean` + `Retain/Types.lean`; **Wire** native `retain_events` emission (or amend P19); **Remove** `prospecta/_retain.py` after consumer cutover (A20).

### J2. File Ingestion, Plugins & Sweeps (`index`, `sweep`, `FileInput`, `Sources`)
- **Entry → Executing definitions:** `FileInput.decode` (`spec/ProspectaSpec/Engine/FileInput.lean`) accepts caller-supplied `documents` (`plugin` mode) or parses markdown frontmatter (`Retain.Frontmatter.split`); `Sweep.run` (`Engine/Sweep.lean`) records `sweep_passes` and `sweeper_state` (`files_pruned = 0`, presence-only per P14); `Sources`/`SourceSync`/`SourceCoverage` (`0017`) index host views read-only with reference locking and recheck before revision bind.
- **Persistent effects & result:** Chunks written to `memory_items`, `source_refs` updated without storing original text on host anchors; `sweep_passes`/`sweeper_state` updated durably.
- **Dispositions:** **Keep** `FileInput.lean`, `Sweep.lean`, `SourceSync.lean`, `SourceCoverage.lean`; **Remove** `prospecta/source.py` stepped Python adapter after cutover (A20).

### J3. Explicit Hybrid Retrieval & Answer Synthesis (`/lookup`, `/search`, `/recall`, `/ask`)
- **Entry → Executing definitions:** `Search.decode` (`Engine/Search.lean`) → `Lookup.Postgres.render` (single SQL query: semantic HNSW 25 + stemmed `body_tsv` 20 + exact `exact_tsv` 20 → weighted RRF top 50, or `windowSql` for date-only) → `Rerank` (`PROSPECTA_RERANK_URL`) → `Search.recheckSql` (re-evaluates scope after provider latency) → `Answer.decode` / `Answer.bind` (`/ask`, optional `Sufficiency`).
- **Persistent effects & result:** Read-only (`BEGIN` … `ROLLBACK`, `release_requires_close` theorem). Returns `outcome` (`skipped`/`empty`/`evidence`/`partial`/`incomplete`), `degraded`, `semantic_degraded`. `/ask` checks verbatim `quote` occurrence (`bound_quote`), **not** entailment; missing default bank returns `404 unknown_bank`.
- **Observability & P24 gaps:** **No native writers** for `recall_events`, `recall_event_candidates`, or `llm_calls`. `Lookup.Postgres.scope` checks `superseded` (`0022`) and `_allow` (`audience_key`/`project`), **not** P24 `AclPolicy.canReadOn` or `retracted_sources`.
- **Dispositions:** **Keep** `Lookup.Postgres`, `Search`, `Answer`; **Wire** native `recall_events`/`recall_event_candidates`/`llm_calls` (or amend P19); **Unresolved** P24 `AclPolicy`/`retracted_sources` on ordinary search/recall/ask; **Consolidate** request scope aliases (`bank` vs `bank_id`, blank `Ledger.scope` vs `Sources.decode`, `docs/public-contract.md` §1); **Remove** `prospecta/channels/` & `prospecta/stages.py` (A20).

### J4. Automatic Recall & Task Lookup (`POST /expand`, `POST /lookup {"task":...}`, `Evaluate`)
- **Entry → Executing definitions:** `Recall.gate` (`PROSPECTA_DECISION_URL`, bypassed for tasks) → `Recall.write` (`PROSPECTA_QUERY_WRITER_URL`, deterministic `guardTerms` filter, fallback to prompt) → `.parallel` child searches → `Recall.receipt` + `Search.recheckWith` → `RecallMerge`. Separate from `Evaluate.lean` (offline panel scoring, `unavailable_skips_judge`).
- **Persistent effects & result:** Read-only + structured `outcome` (`skipped`, `empty`, `evidence`, `partial`, `incomplete`, `unavailable`, `deadline`, `withheld`). Task lookup split between `POST /lookup {"task":...}` and `POST /expand` (`docs/public-contract.md` §3).
- **Dispositions:** **Keep** `Recall.lean`, `RecallMerge.lean`, `Evaluate.lean`; **Consolidate** task lookup contract between `/lookup` and `/expand`; **Remove** `prospecta/_expand*.py` (A20).

### J5. Bank Profiles, Feedback, Accounting & Dreaming (`/banks*`, `/feedback`, `/accounting`, `/dream`)
- **Entry → Executing definitions:** `Banks.lean` (`0021`, 409 on requested model mismatch); `Ledger.lean` + `FeedbackSql.lean` (`0022` `recall_feedback` + `note_accounting`); `Dreaming.lean` (`Dream.Input.normalize` cap 500/5,000 oldest-first + `Dream.Authority` `PROSPECTA_DREAM_GRANTS`).
- **Persistent effects & result:** Explicit feedback updates `recall_feedback` and `note_accounting`; **no automatic instrumentation** in native search/recall. `Dreaming.classify` distinguishes `empty`, `no_eligible`, `no_proposals`, `incomplete`, `preview`, `blocked`, `applied`. **Gap:** Python `Memory.dream` (`prospecta/dream.py`) bypasses `PROSPECTA_DREAM_GRANTS`; `beings/systemd/being-dream@.service` requests apply without a grant (`docs/roadmap.md`).
- **Dispositions:** **Keep** `Banks`, `Ledger`, `Dreaming` authority checks; **Complete** M01–M03 resumable >5,000-note proposal-only coverage & proposal-bound apply; **Remove** `prospecta/dream.py` after caller review (A20).

### J6. Versioned Docs & Queryable Memory (`/docs/*`, `/epochs/*`, `/ghost-probe`)
- **Entry → Executing definitions:** `Documents.lean` (`0023` reverse-delta CAS, `expected_rev`, `checkedHead`/`checkedText`, `historySql`) + `DocIndex.lean` (`0028` `doc_index_jobs` `sync`/`async`/`none` vs. in-memory indexing); `Archive.lean` (`0025`/`0027` `epochs.put`/`get` enforcing `AclPolicy` + `retracted_sources`); `Probe.lean`/`ProbeWire.lean` (`0026` Approaches A & C, `ghost_probe_runs`, `ProbeOutcome` theorems).
- **Persistent effects & result:** Verified CAS/history & durable async job claims (`FOR UPDATE SKIP LOCKED`, ticket recheck `changed_cannot_publish`). Epochs distinguish `created`/`appended`/`replayed`/`conflict` (`409`) and `found`/`not_found` (`404` for missing or denied)/`corrupt` (`503`). Ghost Probe enforces `PROSPECTA_ARCHIVE_ACL` ceiling + `retracted_sources` and withholds on unconfirmed trace.
- **Dispositions:** **Keep** `Documents`, `DocIndex`, `Archive`, `Probe` (A & C); **Unresolved** Probe **Approach B** and P24 `AclPolicy` on `Documents`; **Remove** `prospecta/docs_store.py`, `prospecta/docs_reindex.py` (A20).

### J7. Operations, TUI, SDK & Build/Verification Tooling
- **CLI & HTTP/Auth:** `prospecta-cli` (`CliGlobals`, `CliBinding`) and `prospecta-serve` (`Engine.Http` via `Std.Http`, `http_server.c` bearer token, `GET /healthz` unauthenticated). `ep_retain_crypto.c` still mutates/reads `PROSPECTA_TIMEZONE`/`TZ` in C (`docs/capabilities.md`).
- **Migrations, Import, Re-embed, Backup:** `pg_migrate.c` (`0001`–`0028`, `0020` `ACCESS EXCLUSIVE` lock), `Hindsight.lean` (`accounts_for_all`), `Reembed.lean` (requires `--verify-only` or `--confirm-backup`), `cli_migrate.c` (`libpq` backup/restore).
- **TUI & SDK:** `tui/src/shell.rs` reads CLI JSON retain receipt, but `tui/src/db/` still executes direct SQL and independent lexical ranking. `sdk/python/` has 2 allowed `.py` files exposing 6 generated routes (`create_bank`, `retain`, `search`, `recall`, `ask`, `expand`) as keyword dicts.
- **VBM & Generators:** `vbm-json` (`0.2.4`) requires `vbm-simd` (`0.2.2`); engine object runs `LeanJson.parseFast` without explicit SIMD execution—absence of explicit SIMD execution does **not** justify dropping `vbm-simd`. Build generators (`FactoryBinding`, `ServiceBinding`, `CliBinding`, `ExportHeader`, `sdk/python/Generate.lean`) remain product-local pending upstream VBM consolidation (A08–A09).
- **Dispositions:** **Keep** `prospecta-serve`, `prospecta-cli`, `vbm-simd` pin, 6-method `sdk/python/`; **Simplify** C timezone/provider env reads into Lean (A05/A14); **Remove** `tui/src/db/` SQL (A19), 46 Python app files & 118 test `.py` files after parity (A20–A21).

---

## 5. Consumer Cutover Status (Animus, Hermes, Lung & Agent Roles)

- **Animus:** Direct library/corpus delta loader and recall backend not yet cut over to `prospecta-serve`. Cutover requires isolated bank rehearsal of cursor recovery, duplicate provenance, source replacements, embedding compatibility, and recall (`docs/agent-consumers.md`). Existing Animus ingestion is **not** a Prospecta consolidation job.
- **Hermes (`hermes-prospecta`):** Two un-upgraded checkouts inspected (`0c4a44b` pinning v1.1.0; `07853c4` pinning v1.0.0). Must be exercised separately for **Forge** and **Augur** across: idempotent retain (replacing SQL `_existing_note`), session turn-source restart recovery (`_read_turn_sources`/`_recover_last_answer`), tool JSON/depth/windows (`_search_tool`/`_recall_tool`), `prefetch_contract.py` outcome mapping, background shadow/dual-write isolation, health/embedding spaces, and `cli.py`/`importer.py` (`docs/agent-consumers.md`).
- **Lung:** Client-specific `POST /lung-memory/1` and `deploy/lung-memory/` were intentionally removed in `v2.0.0` (P2). Lung adopts/adapts `skills/` and coordinates HTTP/VBM infrastructure (`docs/roadmap.md` A11).
- **Agent roles (per committed docs, no private names/text):**
  - **Cookie:** Large ordinary-note bank (168,463 illustrative docs in `0002`); requires owner + agent profile review (autobiographical vs. task-domain) before any reclassification (M04).
  - **Forge & Augur:** Hermes plugin consumers (80,300 and 12,003 illustrative docs in `0002`); separate Hermes cutover rehearsals (A18) and explicit episodic archival opt-in (M05).
  - **Lumen & Continuum:** Co-developers for agent-owned reflection over versioned `stories/active/*` and `stories/now_threads.md` (M06); Lumen also scoped for episodic archival opt-in (M05).

---

## 6. Historical Commission Audit (`PROSPECTA-P0`, `P-01`–`P-07`) & Archived Plans

Assessed against each wave's **original commission** (using the chief's read-only control-plane snapshot; no live DB queries or automatic closures):

| Wave | Landed / Cancelled | Original Commission | Evidence-Qualified Assessment |
|---|---:|---|---|
| **PROSPECTA-P0** | 7 completed / 0 active | Shared dreaming and recall accounting | **Partially met in spirit, incomplete at scale:** `0021`/`0022` profiles, feedback, and accounting landed and are wired in Lean, but dreaming remains capped at 5,000 oldest-first rows without a durable cursor (`0002`), and native recall lacks automatic event instrumentation. |
| **P-01** | 63 / 7 | Profiles, accounting, dreaming | **Delivered core schema & policy:** Migrations `0021`–`0022`, `ProfilePolicy`, `Dream`/`DreamCluster`, and `Dream.Authority` landed; Python `Memory.dream` bypass and >5,000-row coverage gap remained open. |
| **P-02** | 5 / 0 | Zero-disk versioned context | **Delivered:** Migration `0023` (`doc_heads`, `document_revisions` reverse deltas, SHA-256 + `expected_rev` CAS) and `0028` (`doc_index_jobs`) landed and are tested in `Documents.lean` / `DocIndex.lean`. |
| **P-03** | 20 / 2 | Lean formalization / differential gate | **Delivered:** `ProspectaSpec` formalized pure policy/scoring/ACL/docstore/epoch/probe invariants in Lean 4.37.0 with `prospecta-check` and `tests/native_abi.sh`; independent theorem/foreign-effect audit (A23–A24) still open. |
| **P-04** | 41 / 7 | Thin Python shell and VBM reuse | **Mixed:** `libprospecta_core.so` FFI and `vbm-json`/`vbm-llm`/`vbm-docstore` pins landed, **but** 46 Python app files and 118 test `.py` files remain, and `vbm-simd` is pinned without active SIMD execution in the engine object. |
| **P-05** | 24 / 114 | Bare-metal runtime | **High cancellation ratio (82.6% cancelled), core goal achieved:** `prospecta-serve` and `prospecta-cli` replaced the Python HTTP server (`v2.0.0`), but 114 cancelled items reflect excessive speculative/adapter churn before the A01 boundary was enforced. |
| **P-06** | 9 / 0 | Audit remediation | **Delivered:** Addressed contract/receipt/integrity findings across banks, retain, feedback, sources, search/ask, expand, dream, docs, epochs, and probes (`CHANGELOG.md` `[Unreleased]`). |
| **P-07** | 4 / 4 | Rational / sort / codec polish | **Delivered core:** `ExactRat`, `SortText`, and JSON/wire codec fixes landed; remaining 4 cancelled as unneeded. |
| **Total** | **166 / 134** | | |

### Grouping of 272 Archived Plans & Factory Lessons
*(Note: `docs/plans/` is empty on `b2d6da9`; this grouping synthesizes the historical 272-plan corpus referenced in the control-plane snapshot.)*
- **Intentional retirements (good hygiene, do not resurrect):**
  1. Question-indexing write path & question lane (`v1.0.0`, P7/P20).
  2. Original entity/graph linker, `link` CLI, and map-reduce (`v1.0.0`).
  3. Legacy channels (`dense_chunk`, `meta`, in-process BM25/keyword, `floor_union`, legacy Sonnet/Jev hops).
  4. Python CLI (`prospecta` entry point) and Python HTTP server (`v2.0.0`, P25).
  5. Lung-specific `POST /lung-memory/1` wire and `deploy/lung-memory/` (`v2.0.0`, P2).
- **Lost promises & unresolved drift:**
  1. Full-bank resumable dreaming beyond 5,000 rows (`0002` M02).
  2. Native P19 observability writers (`retain_events`, `recall_events`, `recall_event_candidates`, `llm_calls`).
  3. P24 unified ACL/retraction enforcement across ordinary search/docs/dream.
  4. Animus/Hermes consumer cutover and TUI SQL removal (A17–A19).
  5. Unrequested/unresolved machinery: KG/overlays/watermarks (`0024`), Probe Approach B.
- **What a mission / real-journey / hard-stop rule would and would not have prevented:**
  - *Would have prevented:* Speculative `P-05` churn (114 cancelled items), building KG/overlay/Approach B machinery without a beneficiary journey, and shipping `prospecta-serve` without P19 event writers or consumer cutover.
  - *Would NOT have prevented:* Genuine upstream discovery (e.g., `vbm-simd` not being wired into `LeanJson.parseFast`), external provider ZDR constraints requiring model changes, or schema lock realities (`0020` `ACCESS EXCLUSIVE` rewrite).
  - **Concrete Stop Condition (for future waves):** *Before starting any new wave or epic, require: (1) a named beneficiary and real-journey `done_when` (`MISSION.md` Practical Resource Test), (2) a deletion/cutover target if replacing an existing path, and (3) a hard stop if >30% of wave items are cancelled or if a foundational dependency (e.g., consumer rehearsal, P19/P24 decision) remains unresolved after 2 slices.*

---

## 7. Evidence Provenance & Unresolved Owner Decisions

### Evidence Classification
- **Historical intent:** `MISSION.md`, `PRINCIPLES.md`, `CHANGELOG.md`, `docs/decisions/0002-consolidation-and-reflection.md`, control-plane snapshot (`PROSPECTA-P0`, `P-01`–`P-07`, 272 archived plans).
- **Source inspection (at `b2d6da9`):** `spec/ProspectaSpec/*.lean`, `native/`, `prospecta/` (46 files), `tests/` (118 `.py` / 154 total), `.land/` + `vendor/` (11 `.py`), `sdk/python/` (2 `.py`), `tui/src/`.
- **Tests present vs. observed in this pass:** `python3 tests/test_docs_links.py` observed passing (230 files, 399 refs, 0 broken). `scripts/tier1.sh`, `uv run pytest`, `lake build`, `cargo test`, and Tier 2 Postgres suites are **present in repo, not executed** in this read-only doc pass (`uv`/`pytest` not on PATH here).
- **Proof assumptions:** Lean theorems (`bound_quote`, `decideRetain` proofs, `Archive`/`ProbeOutcome` release proofs, `release_requires_close`) assume truthful libpq/OS receipts, UTF-8 environment strings, and pinned Lean runtime layout (`docs/capabilities.md`, `docs/queryable-memory.md`).
- **Deployed vs. `main`:** Roger deployment recorded at schema 28 (`9339b08`, `docs/roadmap.md`), which **does not** include the later `PROSPECTA_DREAM_GRANTS` enforcement (`c185f58`/`2143f1a`); deployment remains on hold.

### Owner Decisions Still Needed
1. **P19 native telemetry:** Wire native writers for `retain_events`, `recall_events`, `recall_event_candidates`, and `llm_calls` into `spec/`/`native/`, or formally narrow P19?
2. **P24 unified ACL & retraction scope:** Wire `AclPolicy.canReadOn` and `retracted_sources` into ordinary `Lookup.Postgres`, `Documents`, and `Dreaming` SQL, or explicitly scope P24 to Archive/Probe/KG/Overlays?
3. **Probe Approach B & `0024` KG/Overlays:** Keep dormant/unwired, complete, or remove?
4. **Public contract & task lookup:** Reconcile `bank` vs. `bank_id`, blank-bank semantics (`Ledger.scope` vs. `Sources.decode`), and `POST /lookup {"task":...}` vs. `POST /expand`?
5. **Cutover & deployment sequencing:** Approve isolated Animus/Hermes (Forge, Augur) cutover rehearsals, `being-dream@.service` grant migration, and Cookie's M04 profile review before lifting the Roger deployment hold?
