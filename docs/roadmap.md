# Prospecta roadmap — architecture first

**Lean 4 → VBM → generated C23. Everything else is a client or a wrapper.** Remove every client and wrapper: the complete, functioning, verified PostgreSQL memory engine must remain. This governs every change, not just the end state.

**A07 in progress: shared request decoding, explicit answers, automatic recall, ghost-probe and epoch outcomes are wired. Document get/put receipts and index coverage now distinguish verified results from failures. Document listing and history now distinguish exhaustion from missing or incomplete records. Bank creation checks supplied model labels and profile updates verify readback and commit. Retention distinguishes confirmed replay, refresh and replacement. Feedback now checks identity and commit; accounting distinguishes valid empty totals from inconsistent receipts. Source reconciliation binds each result to its reference and distinguishes failed reads from absence. Explicit retrieval reports per-question mode and degradation. Dream receipts separate scan completeness, eligibility, proposal and transaction outcomes. The [A07 audit](public-contract.md) checks two cases per public route. Next: close the request-scope and failure-contract gaps in that audit before A08 ownership work.** The [ownership inventory](ownership.md) and [capability audit](capabilities.md) landed at `10af45e`. `2aaab61` retired handwritten dream configuration and generated service help data from Lean. The archive opt-in and ACL now use the same typed setting boundary. Source configuration now supports process and stepped hosts through one validator. Document settings are typed; the service and embedded caller attest separately. One raw mode read remains in the embedded host receipt (A08). Seven non-embedding model selectors now run in Lean. Endpoint and credential transport still uses native adapters. Embedding destination, model and key selection now run in Lean via a generated constructor binding. Endpoint suffix normalization and transfer policy remain A11/A13 work. Service configuration, PostgreSQL pool limits, schema selection, migration startup settings and worker activation now resolve in Lean. CLI globals, command recognition and help are Lean-owned. Service flags and 25 application routes are now Lean declarations. The six SDK methods use that route table, not C registration text. The CLI and SDK generator use typed operation selectors. Native and HTTP decoders share the same exhaustive match; independently exercise all 25 via `tests/native_consumer.sh`. Field-level SDK generation, complete response types and failure semantics remain open. Keep open the remaining A05 transport URL/key, embedded mode and timezone reads; their retirement depends on the generated ABI and shared runtime. No more product-specific host effects. Resume memory feature work only after the foundations and independent checks below. The old P identifiers remain historical locators, not the work queue.

## Non-negotiable constraints

- **Preserve current operations and memories throughout.** Leave agent capture, corpus synchronization, ingestion, recall, backups, authored writes and schedules alone. Never stop an agent feed to prevent Prospecta maintenance. No automatic consolidation, retirement, merging, supersession, promotion, pruning, hiding or narrative rewriting. No profile edits, backfills, provider disclosure, deployment or consumer switches on the authority of this plan. Follow [Decision 0002](decisions/0002-consolidation-and-reflection.md).
- Check compatible Lean `Init`/`Std`, then existing VBM implementations and specializations, then upstream extensions, then product-specific Lean. Generate target code and bindings. Handwrite only irreducible foreign effects after review. Preserve optimized JSON/SIMD and measured [retrieval semantics](postgres-hybrid.md). Moving handwritten application logic upstream is not convergence.
- When a foundation is missing, work on that foundation or another independent item. No temporary application path in C, Python, Rust, SQL or shell. A pin is not adoption. Exercise the production call path, prove the decision it runs, migrate consumers and delete the superseded copy.
- Use invented fixtures, counts-only reports and isolated restores. Report landed, independently audited, deployed and activated separately. A safety defect can interrupt the queue, but not waive the architecture or authorize a live change.

## A01 — enforced boundary and its limits

[The landing hook](../.land/land.d/post-rebase) runs before area selection on the rebased candidate. It compares against `LAND_BASE_REF`, normally `origin/main`. The lander takes the hook from the base once installed. After staging, run `LAND_BASE_REF=origin/main .land/land.d/post-rebase` locally on the build host. [Negative controls](../tests/native_boundary.sh) run in Tier 1.

The frozen surfaces are deletion-only: `native/`, project C/C++ sources and headers, Python outside `sdk/python/` (including tests and pinned tooling), and `tui/src/db/`. Vendored native dependencies are handled by pin review. A replacement counts as an addition, even in a shrinking file. Generated C belongs in build output. There is no bypass trailer. If a necessary generic binding or retirement needs a non-deletion edit, stop and obtain a separate reviewed boundary decision before changing the gate. Never waive it for a product setting or operation.

This is structural enforcement, not a proof of ownership. Reviewers must still examine changes outside the frozen paths, including Rust views, shell scripts, generators, SDK internals, upstream code, SQL and deletions that change behavior. A01 remains open for those checks. Do not confuse fewer lines with stronger assurance.

## Phase 0 evidence

- A01 (`5576f49`): landing guard and fault controls installed. A02/A03: every tracked unit in the inventory's application and build directories has a disposition, consumer and representative check. The audit separates pinned modules from compiled references. It found **no explicit VBM SIMD path in the engine object**; preserve the existing codec and qualify any acceleration separately. External caller discovery and execution tracing remain open.
- A04: `tests/native_ownership.sh` compares the ledger with source paths, native setting reads and compiled VBM references. Next, carry the configuration contract through the native service and independent client tests, including help, denial and redaction. Continue mapping transitional checks to native evidence through A21.

## Phase 1 evidence

- A07 (`dfbbe5f`): typed public operations, shared request decoding and direct/HTTP comparisons. `Answer.Outcome` now drives explicit answers and evaluation; reranker fallbacks are typed. `Expansion.Outcome` distinguishes clean misses, incomplete results, deadlines and withheld evidence. `Probe.Outcome` separates inline previews from traced discovery and inference, withholding counts on failed confirmation. `Archive.Outcome` distinguishes create, append, replay, conflict and authorized read integrity failures. `Documents.confirmed` binds write and indexing receipts to commit; `DocIndex.coverage` separates pending work from structural coverage. `Documents.Page` drives lookahead and continuation. History checks ledger structure before returning either representation. `Banks.Outcome` distinguishes creation, existing identities, profile reads, updates and no-ops. `Notes.applyDecision` gates retention on locked integrity and `Notes.publish` on confirmed commit. `Ledger.recordWith` checks scoped projections and `Ledger.accounting` is shared with local stats. `Sources.Outcome` and `Sources.Batch` validate source and worker receipts. `Search.Report` aggregates explicit question outcomes without losing semantic or rerank failures. `Dreaming.publish` checks preview rollback or apply commit and reports bounded scan coverage without a cursor. This is not M02 or M03. Reconcile the explicit task compatibility surface (single query, token valve, event recording) before consumer cutover.
- A08 (partial): the compiler now supplies the core FFI prototypes and module initialization graph. `tests/native_abi.sh` checks the compiled symbols and reachability from one root. Public wrappers, layout, reference ownership, failure injection and concurrency still need independent review.

## Execution order

Within a phase, use the first ready item; run independent checks in parallel. Each phase builds on the preceding phase. Investigate upstream requirements early. Each row needs working evidence, not an uncalled specification. A04 starts now and continues through A21.

### 0. Establish the boundary

| ID | Completion evidence |
|---|---|
| A01 | Reject new application ownership mechanically where possible. Replay the previous offending changes and demonstrate that a Lean replacement plus deletion passes. Review the uncovered paths above. |
| A02 | Inventory production calls, not just files. Classify every non-Lean responsibility as delete, generate, upstream, presentation or irreducible effect. Identify each remaining caller, test and trust assumption. |
| A03 | Map A02 to actual pinned and upstream capabilities. Check semantics, performance, proofs and adoption gaps; record upstream owners and dependencies. Start from [family boundaries](vbm-family-extractions.md), not package names. |
| A04 | Establish independent non-Python architecture, proof and regression checks. Map each transitional test to replacement evidence; demonstrate that seeded faults fail before removing a check. |

### 1. Make Lean the application entry point

| ID | Completion evidence |
|---|---|
| A05 | One Lean configuration vocabulary owns names, validation, defaults, precedence, redaction and help. Exercise unset, malformed and valid grants in the compiled engine. Remove `dream_grants` host dispatch and the handwritten service help entry from `c185f58` without weakening default denial. |
| A06 | Lean owns service declarations, CLI parsing and help. Verify command selection, transport, exit codes and bank defaults through real clients. |
| A07 | Derive routes, requests, responses, scope and degradation semantics from one typed application contract. Check independent engine and HTTP results against the same fixtures. |
| A08 | Generate ABI declarations, registration and ownership glue from the actual compiler interface. Test lifetime, allocation failure, concurrency and version compatibility; delete replaced manual wrappers. |
| A09 | Generate typed effect dispatch. Verify failure, cancellation, receipt validation and deadlines without product-specific host branches. |
| A10 | Move startup, worker scheduling, recovery and lifecycle policy into Lean. Demonstrate a new operation end to end without editing handwritten C. |

### 2. Adopt shared infrastructure

| ID | Completion evidence |
|---|---|
| A11 | Coordinate HTTP with VBM and Lung. Exercise real server/client framing, authentication, streaming and failures; remove bespoke transport copies. |
| A12 | Adopt typed PostgreSQL effects and shared pooling. Check parameter encoding, isolation, contention, rollback and interrupted migrations. Preserve applied SQL files. |
| A13 | Use shared provider codecs and transport. Put provider choice, batching and error decisions in Lean; preserve embedding identity and disclosure boundaries. |
| A14 | Reuse filesystem, time, timezone, concurrency and runtime primitives. Record each remaining foreign assumption and challenge failure paths. |
| A15 | Adopt compatible memory, document, ranking and chunking primitives. Compare stored data, retrieval order, offsets and revisions before deleting local equivalents. Document genuine incompatibilities. |

### 3. Remove competing implementations

| ID | Completion evidence |
|---|---|
| A16 | Finish generating public clients from A07, including request/response fields beyond the current route bindings. Verify the isolated optional SDK against the same [wire tests](../tests/native_consumer.sh) as an independent client. |
| A17 | Rehearse Animus recall and ingestion, cursor recovery, provenance, replacements and rollback. Follow the [consumer checklist](agent-consumers.md); switch only with separate approval. |
| A18 | Exercise actual Hermes paths for Forge and Augur separately: restart exclusions, deadlines, search, ask, tracing, shadow reads, dual writes and operations. Preserve new writes during rollback. |
| A19 | Remove TUI database queries and duplicate ranking. Exercise canonical search and explicit diagnostics without database credentials. Rust owns presentation only. |
| A20 | After confirmed adoption by all consumers, delete the legacy Python application, including direct dream execution. No compatibility application in the SDK. |
| A21 | Retire transitional Python tests and resolve vendor/landing dependencies upstream. Without Python or `sdk/python/`, build, verify, test, package, deploy and operate from a clean checkout. |
| A22 | Remove obsolete exports, adapters and compatibility layers. Reconcile the A02 inventory against linked artifacts and actual callers. |

### 4. Independently establish the architecture

| ID | Completion evidence |
|---|---|
| A23 | Independent review of theorem statements, assumptions, axioms and correspondence to executed paths. Publish exclusions and unresolved findings. |
| A24 | Account for every remaining foreign effect and trusted component. Confirm clients cannot substitute application decisions. |
| A25 | Rehearse persisted formats, history reconstruction, interrupted upgrade and rollback against a verified isolated restore. |
| A26 | Benchmark retrieval quality, latency, memory and concurrency against an attributed baseline. Separate deterministic provider fixtures from real inference evidence. |
| A27 | Independently reproduce the clean build, distribution and deployment rehearsal. Demonstrate standalone operation with clients removed. Record open objections before any release decision. |

### 5. Advance memory capabilities

[Decision 0002](decisions/0002-consolidation-and-reflection.md) retains the detailed acceptance criteria. These are engineering tasks, not permissions to activate them.

| ID | Completion evidence |
|---|---|
| M01 | Finish mutation safeguards across all paths. Resolve caller compatibility and require scoped authority independently of intent. See the preserved work below. |
| M02 | Complete resumable proposal-only coverage beyond 5,000 notes. Include restart, concurrent changes, cross-batch duplicates and final-row coverage. |
| M03 | Bind application to reviewed proposals, recheck versions and standing, preserve contrary evidence and demonstrate reversible, auditable changes. |
| M04 | Review Cookie's autobiographical, task and uncertain memories with agent and owner. No implied reclassification. |
| M05 | Offer scoped episodic memory to all four agents. Test denial, retraction and isolation. Require separate approval for capture, retention, audience and inference. |
| M06 | Develop reflection with Lumen and Continuum. Demonstrate cited agent-authored revisions, stale-write refusal and recovery. Agents own meaning; Prospecta owns integrity. |
| M07 | Repeat the independent audit for new capabilities and qualify a release separately from any deployment or activation. |

## Preserved evidence and compatibility holds

- `9339b08`: Roger deployment at schema 28, verified restore and in-place upgrade. This did not migrate direct database clients. `45f874e`: six HTTP bindings passed isolated SDK and curl checks, not full consumer parity.
- Former **P01** → **M01**: “ordinary operation and previews do not initiate consolidation.” `1e9259f` added PostgreSQL read-only previews; `c185f58` and `2143f1a` added [scoped authority](../spec/ProspectaSpec/Dream/Authority.lean). The [native tests](testing.md) exercise actionable previews, injected writes and mixed-plan refusal. A process-wide ceiling is not individual approval. These changes are not deployed on Roger.
- `POST /dream`, local CLI and the standalone client reach `dream.run`. Legacy `Memory.dream` and `prospecta.dream.run_dream` still use a separate adapter. `beings/systemd/being-dream@.service` asks for apply without a grant and would receive 403 after upgrade. **Do not deploy over that caller or change it implicitly.** Existing corpus and turn ingestion are not consolidation jobs.
- Historical IDs: P02–P04 → M02–M04; P05 → A06–A07/A16; P06–P08 → A17–A19; P09–P10 → A04/A20–A21; P11–P12 → A05–A15/A22; P13–P14 → M05–M06; P15 → A23–A27/M07.

## Tracking

Unless noted, items are open. Update the first ready item and record `in progress`, `blocked` (dependency or owner decision), or `accepted` (landed change, executed path, proof scope, independent test, removed duplicate and remaining consumers). Track deployment and activation separately.
