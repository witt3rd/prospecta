# Prospecta: what agents need, what works, and what remains

**Captain’s retrospective for owner review · evidence baseline `b2d6da9b69bda2285c00cdd88c38cf256fa3f2d8` · 20 December 2026.** This replaces the first synthesis at `93356c3`. The objectives and acceptance criteria below are proposals, not a populated backlog, an assertion of completion or permission to change a running system.

> To give agents durable, trustworthy memory across experiences and time, enabling them to recover what they have learned, preserve the integrity of their experience, and build understanding without losing their history.

> Prospecta is responsible for the integrity of an agent's memory. The agent is responsible for the meaning of its experience.

— [Mission and Practical Resource Test](../MISSION.md)

## Judgment

**Keep the engine. Finish the transitions. Do not rebuild the product.** An agent can already retain a note, retrieve a passage, cite it, revise a document and revisit an archived session through the compiled application. An operator can recover a database and rehearse an upgrade. Those are substantial results. They do not establish that every consumer can leave the legacy application, that every path honors a withdrawal, or that an operator can reconstruct what happened after a session ends.

The decisive test is a single experience across time. An agent records a qualified observation, loses its working context, recovers the original evidence, encounters a correction, and revises its account. Another agent without permission cannot recover the protected material. The operator can explain the result, restore it and repeat it after replacing the client. **If a step depends on a different memory engine, silently drops the qualification, or mistakes an outage for absence, that journey is not complete.**

**Spire is a primary customer, not merely a deployment target.** Its corporate OS needs institutional memory across people, projects and successive Lung specialists. Personal continuity and organizational continuity both matter. A worker must be able to improve a skill for its authorized scope without silently changing the skill for everyone. The owner confirmed this requirement after the original retrospective. It corrects the earlier recommendation to defer graph and overlay journeys for lack of a beneficiary; it does not establish that they work today.

My recommendations:

- **Protect the commitments, not their implementations.** Keep durable accountability (P19) and visibility and retraction across channels (P24) as obligations. Do not declare them satisfied by the schema, or weaken them to match today’s code. Resolve what may be recorded before collecting sensitive payloads.
- **Make real consumers the measure of convergence.** A Python-free server matters. A Python-free server alongside indispensable Python writers is not the destination. Preserve the existing feeds until their replacements have passed recovery and rollback rehearsals.
- **Keep maintenance subordinate to agency.** A bounded preview is useful. It is neither full coverage nor consent. Defer activation, new consolidation capabilities and speculative interfaces. Keep unresolved historical commitments visible without treating them as orders to build.

### Owner’s scorecard

| Outcome | What we can rely on today at the audited revision | What prevents acceptance |
|---|---|---|
| Faithful capture | Compiled writes distinguish replay, refresh, replacement and conflict. | A changed source can mean a different operation to a legacy writer. |
| Useful recall | Explicit and automatic paths return evidence and report degradation. | No paired acceptance baseline for real task recovery; the two task interfaces differ. |
| Continuity | Documents retain revisions; epochs preserve attributed session material. | A restarted agent recovering, correcting and safely revising its account is not demonstrated across consumers. |
| Integrity and agency | Scoped archive checks, read-only preview and grant checks exist. | Ordinary-channel retraction, legacy bypass, complete coverage and proposal-specific consent remain open. |
| Independent operation | Native binaries and recovery fixtures exist. | Consumer SQL, missing event trails, handwritten host decisions and Python-dependent verification remain. |

### Acceptance snapshot

| Objective | Satisfied | Partial | Missing | Unverified | Deferred | Stories |
|---|---:|---:|---:|---:|---:|---:|
| Faithful capture | 2 | 3 | 0 | 1 | 0 | 6 |
| Useful recall | 0 | 4 | 0 | 2 | 0 | 6 |
| Continuity | 2 | 2 | 0 | 3 | 0 | 7 |
| Integrity and agency | 0 | 7 | 1 | 3 | 0 | 11 |
| Independent operation | 1 | 9 | 1 | 2 | 0 | 13 |
| **Total** | **5** | **25** | **2** | **11** | **0** | **43** |

These are not equally sized units or a percentage of the product built. The two **Missing** judgments concern complete journeys: resuming review beyond the oldest batch and reconstructing an ordinary retrieval decision after restart. A **Partial** story can still lack a critical protection. In particular, do not infer that ordinary-channel withdrawal is safe or that an active consumer can be switched. An **Unverified** story calls for evidence before code. Proposed deferrals of mechanisms are not owner deferrals of stories.

**Where I would start after review:** can a team teach the next specialist a better procedure without changing how other teams work? Use a fresh worker to show the improvement changes the work, not just the stored bytes. Graph traversal, probing an archive and publishing an improvement each deliver separate value. None is a prerequisite for this handoff.

## How to read this assessment

The five objectives describe benefits. Each **key result** names a KPI, current evidence and a proposed acceptance target. Each **epic** groups a small number of beneficiary stories under those results. The right-hand column of each story table is its `done_when`; each epic ends with `not_required_for_this_pass`. These are acceptance examples for the existing product, not a sequence of implementation waves. The same exercise can satisfy several criteria.

**Story acceptance at `7ec0e1d`.** The findings under each table follow story order. **Satisfied** means prior execution evidence covers the stated result at the named boundary. **Partial** means a working part of the journey is demonstrated but a specific obligation remains. **Missing** means the required capability is absent on the intended path. **Unverified** means the evidence at the beneficiary’s boundary is insufficient to decide. **Deferred** requires explicit owner agreement. These judgments use existing evidence, not a fresh runtime or production audit. Test filenames below are relative to `tests/`.

**Measurement rules.** Use fixed, versioned, invented cases and the actual affected consumer, not just a simulated request. For parity, compare the same inputs, settings and initial data on the incumbent and candidate. Record the revision, environment, denominator, failures and exclusions. A skipped or unavailable case is not a pass. An empty denominator is **unknown**, not 100%. Zero-defect targets below mean zero observed exceptions in the named acceptance set, not a universal proof. Keep a separate result per consumer and per operating mode; do not average away a failed path. Live rates are unknown unless explicitly identified. Historical counts are not current telemetry.

**Evidence boundaries.** The five source reviews used the same committed baseline. The Captain checked the plan inventory, representative executable definitions, historical commits and a read-only Lung snapshot. Earlier build-host runs at `0e419c8` exercised 25 direct/HTTP pairs twice, the native image and synthetic provider and PostgreSQL fixtures. `b2d6da9` changed landing-area selection, not application code. The audit did not rerun the full integration suite or inspect private memories; one review sandbox passed the boundary check but lacked the build toolchain. File and test references below are locators, not fresh passes. The [public contract](public-contract.md) covers representative cases, not all branches.

Unless qualified, Lean names below are relative to [ProspectaSpec](../spec/ProspectaSpec), with engine modules under [Engine](../spec/ProspectaSpec/Engine). `Routes.table` → `Commands.decodePublic` → `Commands.execute` is the shared application entry. `Program` requests effects; native hosts supply receipts. A proof about a receipt does not prove the host truthful, durable storage, model quality or human consent.

**Disposition key:** **Keep** justified working behavior; **Wire** connect an existing responsibility to its intended execution path; **Complete** finish a partial journey; **Consolidate** converge competing owners; **Simplify** remove unnecessary machinery around a needed behavior; **Remove** retire an obsolete path after its last dependency is gone; **Unresolved** evidence or owner choice is missing. A disposition is not permission to delete data or disable a caller.

### Who owns the feature?

Start each story with the beneficiary and the result, **before** naming a client, route or table. Ask whether a second, different application would benefit from the same behavior. If likely, place it upstream now, without waiting for a second copy. Choose the owner by what must remain true when the client is replaced:

- **Prospecta** owns durable memory semantics: identity, versions, lineage, scoped access, retrieval, retraction and recovery. A client must not have to retrieve unauthorized data and filter it locally.
- **Lung** owns agent execution: give a worker authorized tools and context, capture an intentional change, reconcile its receipt and supply the right context to a later run. It should not implement a memory store.
- **VBM** owns reusable primitives and proofs that make sense independently of both memory and agent execution. Use Lean core or `Std` first. A reusable algorithm is not a reason to move the whole product feature into a library.
- **Leaf applications** own their business facts, domain decisions and experience. Spire determines who holds a role, which project is served and who may authorize publication. It should consume shared behavior, not maintain a parallel implementation of it.

**Ownership test:** replace the named customer with another organization. What still has to work? That behavior belongs in a shared product. The epic lead answers for the end-to-end result. Each story inherits that owner unless it names a different one in bold. An exception assigns only that guarantee, not a second implementation. Customer names in the acceptance cases identify where to prove the outcome, not where to build it. This is the intended split, not a claim about current wiring.

A requirement in a leaf’s theory can be satisfied by applying a shared law to the leaf’s facts. Keep the proof that the mapping is correct; do not keep two implementations of the law. Extract only the part a second product could use unchanged. No shared component earns a commission merely by being general.

### Two tests for every story

**Acceptance:** Can the beneficiary achieve the stated outcome on the real path, including the relevant failure cases?

**Necessity:** What did we add or keep that the outcome does not require? Review the whole change, including dependencies, configuration, permissions, stored data and ongoing work. For each material addition or existing mechanism, ask: **If we omitted it or used the simplest existing alternative, which acceptance case or binding obligation would fail, and how do we know?**

A specific safety, privacy, recovery, compatibility or verification obligation counts even if the happy path works without it. Cite the requirement and show the failure with an isolated comparison, a counterexample or a proof. “A test uses it” and “we might need it later” are not enough. If the simpler version meets the same obligations, use it. Leave unjustified additions out. For existing machinery, check dependents before removal; if the evidence is missing, mark it **Unresolved**. Passing acceptance does not excuse unnecessary scope.

## 1. Remember faithfully

**Objective:** An agent or corpus owner can put experience into memory once, recover its origin and know what happened when a write was interrupted or repeated.

| Key result and KPI | Baseline | Proposed target and measurement |
|---|---|---|
| 1A. Faithful capture: source journeys with correct bytes, date, identity and intended revision / journeys attempted | Compiled note transactions exist; Python and native replacement semantics differ. Consumer parity unknown. | Every accepted fixture round-trips with the intended identity and provenance. Zero unintended overwrites, rebinding or duplicate effects after replay. Compare stored rows and subsequent citations, not just write status. |
| 1B. Recoverable ingestion: input identities accounted for after interruption / input identities in the agreed snapshot | File and source receipts exist; end-to-end corpus cursor recovery is unverified. | Every identity is current, explicitly excluded, or reported pending with a recoverable reason. Zero unexplained losses. On a healthy rerun no eligible record remains pending and no duplicate is introduced. |

### Epic: Record an observation once and correct it safely · 1A

**Lead: Prospecta.** The author identifies the source and decides whether a change is a correction or a new observation. Prospecta owns identity, replay, replacement and the write receipt. Lung must reconcile an uncertain tool result before retrying.

| Beneficiary story | Done when |
|---|---|
| As an agent I can save exactly what I observed so later retrieval does not substitute a summary. | A Unicode note with frontmatter, a caller-supplied date and a qualification returns the original passage, correct date, source and offsets. No generative call occurs on write. |
| As an agent I can retry after losing a reply without inventing another turn. | Same input preserves the ID without another embedding; different source with identical content conflicts. Changed tags refresh the same ID and rebuild the chunks. Changed content replaces the ordinary source with a new ID only where that is the agreed source policy. |
| As an operator I can distinguish a confirmed write, a refusal and an unknown result so I know when it is safe to retry. | A failed embedding or rejected transaction preserves prior content and chunks; a damaged candidate is not acknowledged or silently repaired. An ambiguous commit is reconciled before retrying over newer work. |

- **Partial — faithful capture.** `test_native_doc_transaction.py:test_retain_locked_decisions` checks frontmatter, Unicode and stored offsets; `test_engine.py:test_standalone_memory` checks caller date and returned citation. The same qualified observation has not been traced through both checks together.
- **Satisfied — replay and replacement, compiled ordinary notes.** Those tests and `native_archive_dream.sh` exercise concurrent identical inputs, embedding count, refresh, conflict and changed identity. This is not acceptance of the Python source policy.
- **Partial — uncertain writes.** `RetainContract.lean` withholds an unconfirmed ID and the deferred-failure rehearsal preserved the original. No demonstrated caller reconciles a lost success after an intervening edit.

**Trace and disposition.** **Keep** `/retain` and `prospecta-cli retain` → `Notes.decode/locked`, `Retain.decideRetain`, `Decision.effects`, `Notes.publish` → `documents.original_text` plus `memory_items` chunks and generated lexical indexes. A refresh embeds again; `status` stays `replaced`, `explain:true` distinguishes `refreshed`. `unchanged` verifies the candidate, not every chunk. **Consolidate** `prospecta/_retain.py` and `Memory.retain`: the Python lookup matches the digest and can leave an earlier document under the same source. Python accepts broader metadata; compiled HTTP accepts `created_on`, `project`, `person`, `kind`. Require a reviewed mapping for consumer metadata, dates, path mirroring and duplicate provenance. Do not flatten append-only experience into replaceable keys. Evidence: [write semantics](schema.md#write-semantics), `tests/RetainContract.lean`, `tests/test_native_doc_transaction.py`.

**Not required:** New chunking, question generation, silent deduplication across owners, or changing existing source keys.

### Epic: Keep memory current as source material changes · 1A, 1B

**Lead: Prospecta.** The source owner supplies stable identities, revisions, audience changes and deletion facts. Prospecta owns safe synchronization and coverage. A source-specific feed owns its checkpoint, not its own indexing or deduplication engine.

| Beneficiary story | Done when |
|---|---|
| As a file owner I can index a directory and detect drift without turning a scan error into deletion. | Replay, rename, ignored file, symlink, unreadable directory and interrupted watch fixtures preserve ownership; the sweep reports failures and unseen files separately and never prunes on its own. |
| As a host application I can change a record’s text or audience without publishing an obsolete projection. | A move to a different opaque revision, even one that sorts earlier, rebinds correctly. A change during embedding rolls back. Wrong binding, mixed audiences or an unreadable view cannot authorize removal. A confirmed tombstone removes only the intended projection. |
| **Animus** — As a corpus operator I can restart an interrupted feed without losing an observation or its independent sources. | Interrupt Cookie’s actual delta loader across a checkpoint in isolation. Compare its cursor to Prospecta’s committed identities and provenance after replaying duplicates and replacements. No source is skipped or acknowledged ahead of storage. |

- **Partial — directory drift.** `native_files.sh` exercises ignored paths, symlinks, an unavailable root and a running watch. Evidence is missing for a rename across interruption and restart without unintended loss.
- **Satisfied — host projection.** `fixtures/source-contract.sh` and `test_engine_source.py` cover backwards-looking revisions, audience changes, mid-embedding changes, conflicting bindings, mixed audiences, unavailable views and tombstones in disposable PostgreSQL.
- **Unverified — feed checkpoint.** The [Animus requirements](agent-consumers.md) describe the test, not a comparison of the actual loader’s cursor with committed records after interruption.

**Trace and disposition.** **Keep** `index` → `FileInput.lean` (`Files.decode`) → `Files.index` and `sweep` → `Sweep.run` → owned documents, chunks, `sweep_passes` and `sweeper_state`. **Keep** `/index`, `/remove`, `/reconcile`, `/coverage` → `SourceRows`, `SourceSync`, `Sources`, `SourceCoverage` → text-free anchors, `source_refs`, derived chunks and reference-level outcomes. A successful view that omits a live row is not distinguishable from deletion; the host must change revisions and validate its view. **Complete** parser and caller parity: `FileInput` accepts supplied `documents` and raw file identity; this does not establish a replacement for every Python `ParserPlugin`. **Remove** the stepped Python adapters only after the actual consumer exercises the replacement. Evidence: [source contract](source-contract.md), [consumer checklist](agent-consumers.md), `tests/fixtures/source-contract.sh`, `tests/native_files.sh`.

**Not required:** A new plugin framework, a new corpus ledger, a live switch, or pausing ingestion.

## 2. Recover relevant, attributable evidence

**Objective:** An agent can find what matters without knowing the exact wording, recognize limits on the answer, and return to the passage that supports or contradicts it.

| Key result and KPI | Baseline | Proposed target and measurement |
|---|---|---|
| 2A. Useful recovery: hit@1, hit@10, reciprocal rank, multi-note coverage and time to usable evidence by query class | Explicit evaluation exists. Comparable current automatic, production-scale, p95 latency and cost baselines are unknown. | On paired panels, meet or exceed incumbent hit@10 and multi-note coverage per class, with no increase in p95 time or cost per useful turn unless the owner accepts a measured trade. Publish hit@1, MRR, missed cases, timeouts and unavailable share alongside. |
| 2B. Honest evidence: attributable claims / claims returned; false clean misses / injected retrieval failures | Quotation checks and typed outcomes exist. Semantic support and consumer handling are not established. | Every returned claim has an accessible source passage. Zero unsupported claims on the independently reviewed acceptance panel and zero outages reported to a caller as absence. Score unsupported, qualified, abstained and unavailable separately. |

### Epic: Find and substantiate an answer · 2A, 2B

**Lead: Prospecta.** Rank and cite authorized evidence once for all clients. The reader judges its meaning. Portable ranking or text primitives belong in VBM when they preserve the same semantics; the choice of memory ranking policy stays here.

| Beneficiary story | Done when |
|---|---|
| As an investigator I can find an identifier, a paraphrase or a dated observation without crossing my scope. | Exact, stemmed, semantic, date-only and negative cases recover the intended evidence under the same bank, date, exclusions, audience and project. A wordless date listing needs no model. |
| As a reader I can check the answer instead of trusting a fluent paraphrase. | Each claim resolves to the quoted bytes and source. A reviewer checks meaning, contrary evidence and qualifications. An invented quote withholds synthesis; an unavailable search never becomes “not in memory.” |
| As an operator I can choose the less expensive retrieval path when the extra ranking step does not improve answers. | Compare the same initial pool with and without reranking, separating healthy and degraded trials. Show panel membership, provider, latency, cost and losses, including cases where a strong lexical match was displaced. |

- **Partial — scoped discovery.** `fixtures/search-contract.sh` and `test_native_doc_transaction.py` demonstrate scoped lexical and date paths. Synthetic vectors establish plumbing, not recovery of an intended paraphrase under the same restrictions.
- **Partial — substantiation.** `fixtures/answer-contract.sh` rejects unbound quotes and separates failure from abstention. No independent judgment of meaning and omitted contrary evidence is recorded for the answer panel.
- **Partial — ranking value.** `native_files.sh` demonstrates paired ranking and synthetic displacement. `Evaluate.measure` reports provider receipts, not comparable end-to-end cost and latency for the incumbent and candidate.

**Trace and disposition.** **Keep** `/lookup` questions, `/search`, `/recall` → `Search.askOne`, `Lookup/Postgres.lean`, `Rerank.run` → scoped `memory_items`, `documents` and `note_accounting` → ordered hits. Weighted per-chunk RRF uses 0.45 semantic, 0.25 stemmed, 0.30 exact, k=60, lane limits 25/20/20. The output pool is **not always 50**: `Lookup/Plan.lean:candidatePool` and `Search.search` use 3× explicit limit, 25 for task lookup, at least 50 for answers and 50 for automatic searches. **Keep** `/ask` → `Search.respondAnswer`, `Sufficiency`, `Answer.bind` → cited claims, abstention or refusal. One broadened retry can remove the date window but must retain other scope. `bound_quote` proves occurrence, not entailment. `Search.guarded` rechecks evidence after remote ranking/synthesis; explicit embedding can still hold a connection across provider latency. Measure contention before prescribing a change.

**Consolidate** `prospecta/db/queries.py`, `channels/`, `stages.py`, `cited.py` and `Memory.ask` against those journeys. Check per-bank tuning: the compiled query fixes lane sizes and `hnsw.ef_search`, while legacy paths consult channel parameters. **Keep** `prospecta-cli eval` → `Evaluate.sample/panel/meter` and `Eval/Report.lean`; its explicit paired run is not an automatic-recall benchmark. See [evaluation](eval.md), [retrieval design](postgres-hybrid.md), `tests/fixtures/search-contract.sh` and `tests/fixtures/answer-contract.sh`.

**Not required:** A new ranker, expanded channel set, new gate, live inference or treating a model judge as proof of truth.

### Epic: Resume a task without knowing the questions · 2A, 2B

**Lead: Lung** for the agent turn. Lung knows the session, turn type, remaining time and what the worker has already seen. Prospecta owns the memory search, expansion, ordering and honest outcome. Other hosts must meet the same caller obligations, not import Lung to use Prospecta.

| Beneficiary story | Done when |
|---|---|
| **Prospecta** — As an agent beginning a task I can recover the relevant context without a chat gate suppressing it. | A fixed brief exercises names, quoted identifiers, dates, related searches and own-project ordering. The chosen interface honors its documented deadline and evidence budget and cites how each item was found. |
| As a returning agent I can resume without treating my last answer as independent evidence. | Restart the host. Recover the last two source identities in order, distinguish same-prefix sessions and pass only the intended exclusions to Prospecta. The host suppresses skill and scheduled turns where required. |
| As a user I can continue a turn when a provider fails and tell which evidence is missing. | Rehearse Forge and Augur separately through Hermes: a single gate, relative dates, late siblings, missing writer, embedding or reranker failure, withdrawn evidence and no-record mode produce the correct notices, tool JSON and deadline behavior. Compare per-run latency, usage and cost to the incumbent. |

- **Partial — task context.** `test_engine_expand.py` exercises task bypass, identifiers, dates and deadlines. The chosen caller path still needs to demonstrate the evidence budget; `Search.group` task lookup is not equivalent to expansion.
- **Unverified — restart exclusions.** The [Hermes checklist](agent-consumers.md) names `_recover_last_answer` and `_echo_sources`. Supplying an exclusion list in a fixture does not show the host recovers it for the right session.
- **Unverified — degraded turns.** `RecallContract.lean` covers engine failures, not separate Forge and Augur runs through `prefetch_contract.py` with timing, cost and no-record evidence.

**Trace and disposition.** **Keep** `/expand` → `Expansion.decode`, `Recall.lean:gate/write/joined`, `RecallMerge.lean` → parallel scoped queries, revalidation and a cited block with per-search fallbacks. **Consolidate** with Python `_expand.py`, `_expand_run.py` and Hermes `prefetch_contract.py`. `/lookup {task:…}` instead concatenates one query, bypasses reranking and validates but does not enforce `max_tokens` (`FFI/LookupRequest.lean:taskFields`, `Search.rank/group`). It is not the multi-search journey. Prefer the existing expansion path where required; prove actual caller compatibility before retiring a wire form. Do not copy a permissive fallback if it would release unverifiable evidence. **Complete** missing timing, exclusion recovery and no-record behavior where the [Hermes contract](agent-consumers.md) requires them.

**Not required:** Another task API, a second writer, removing the existing compatibility shape before adoption, or automatically enabling shadow traffic.

## 3. Maintain continuity across sessions

**Objective:** After context loss an agent can recover a previous account, revisit the experience behind it and author a correction without surrendering its own interpretation.

| Key result and KPI | Baseline | Proposed target and measurement |
|---|---|---|
| 3A. Recoverable history: byte-exact readable revisions / expected revisions; stale updates accepted | CAS, reverse deltas and durable job paths exist. Current fleet-wide recovery rate unknown. | Recover every revision in an independent fixture manifest after restore; reject every stale CAS. Report missing, corrupt and inaccessible separately where disclosure permits. |
| 3B. Continuity: interrupted sessions successfully resumed with authorized evidence / agreed scenarios | Epoch reads and A/C probes exist; end-to-end adoption and episodic-to-semantic lineage unknown. | Each approved scenario recovers the right session, qualifications and passage or the correct refusal. No inherited summary represented as firsthand evidence. No story changes without its author’s decision. |

### Epic: Recover and revise an authored account · 3A, 3B

**Lead: Prospecta.** Preserve versions and protect competing edits. Lung supplies authorized context and write tools. The agent, not the store or scheduler, owns the decision to change its account.

| Beneficiary story | Done when |
|---|---|
| As an agent I can resume from versioned context without a required local copy. | On a clean client, list and read the intended head, a Unicode line range and an older revision. A missing intermediate row is distinguished from a nonexistent revision; a concurrent edit wins over stale input. |
| As an author I can tell whether a saved revision can already be found by search. | A failed synchronous write preserves the old head and chunks. An interrupted asynchronous job resumes; an obsolete ticket cannot publish. Verify an actual retrieval, not only equal chunk counts. Deliberately unindexed text remains retrievable as a document. |
| **Authoring agent** — As an agent I can reconsider what an experience meant without erasing my earlier account. | In a synthetic Lumen/Continuum exercise the agent cites evidence, decides whether to revise an active story and current threads, uses expected revisions, and recovers both accounts. An explicit decision not to revise is valid. |

- **Satisfied — document recovery, standalone client.** `test_engine.py:test_standalone_documents` reads a historical Unicode slice and races writers. `native_archive_dream.sh` distinguishes a missing intermediate row from a future revision. This does not certify every downstream adapter.
- **Partial — searchability.** `test_engine_doc_index.py` covers restart and stale tickets; `test_native_doc_transaction.py` covers rollback. A recovered job’s chunk count does not show the intended revision actually won a retrieval.
- **Unverified — reflection.** [Decision 0002](decisions/0002-consolidation-and-reflection.md) specifies the Lumen/Continuum exercise. No agent-authored decision and recovered before/after account are evidenced here.

**Trace and disposition.** **Keep** `/docs/{put,get,list,history,index-status}` and one-way `sync-docs` → `Documents`, `DocsStore.Read.replay`, `DocsStore.Write.decideWrite`, `DocIndex.work` → `documents`, `doc_heads`, `document_revisions` (0023), durable `doc_index_jobs` (0028). CAS is optional for general writes; require it for competing authors. History pages check ledger structure, not historical text; offsets are not stable across independent snapshots. Unchanged writes do not repair gaps. **Consolidate** Python `docs_store.py` and `docs_reindex.py`: an in-memory executor is not durable job recovery. **Keep** reflection with the agent, not the engine. Evidence: `tests/DocumentSettings.lean`, `scripts/audit_docs.sql`, [Decision 0002](decisions/0002-consolidation-and-reflection.md).

**Not required:** Rewriting stories, flattening narratives into notes, background reflection, historical backfill or prescribing an agent’s beliefs.

### Epic: Revisit a session with permission · 3B, 4A

**Lead: Prospecta.** Preserve and probe attributable session evidence. The host owns capture and raw-wire custody; the memory owner authorizes the audience and disclosure. Lung brings the right evidence into a subsequent run.

| Beneficiary story | Done when |
|---|---|
| As an archivist I can keep a growing journal without importing earlier summaries as facts. | Replay preserves identity; only complete new turns append. Attempts to alter prior text, provenance, audience or escape pointers fail. An authorized reader can distinguish damaged projection from absence. |
| As an agent I can ask whether an earlier session contains relevant testimony. | Distinguish disabled, inline preview, zero authorized matches, provider unavailable, abstention, escalation and cited witness. A changed source, denied scope or failed trace releases no evidence. Compare an independent raw-wire excerpt where authorized. |
| As a memory owner I can permit storage without permitting transmission. | For each proposed agent opt-in, an isolated rehearsal demonstrates separate capture, audience, retention, withdrawal and provider permissions. No access or disclosure is inferred from a service token. |
| **Lung** — As a new specialist I can recover why a previous decision was qualified, so I do not repeat a ruled-out approach. | Lung supplies the authorized session context. Prospecta returns a cited passage with the qualification, distinguishes a missing provider from no match and withholds revoked material before disclosure. The worker can identify the ruled-out approach. |

- **Satisfied — journal integrity, synthetic archive.** `ArchiveSettings.lean`, `test_engine_archive.py` and `native_archive_dream.sh` cover summary exclusion, stable replay, append boundaries, refused edits, pointer preservation and authorized corruption reporting.
- **Partial — historical testimony.** `ArchiveSettings.lean` and `native_archive_dream.sh` cover probe outcomes and refusal paths. The quoted projection has not been compared with an independently recovered authorized raw-wire excerpt.
- **Unverified — separate permissions.** `Probe.run` checks deployment opt-in; individual capture, withdrawal and provider-disclosure rehearsals in Decision 0002 are not evidenced.
- **Unverified — learning from a past session.** Lung’s `QueryableMemory.lean` provides the call. No fresh specialist has demonstrated identifying the ruled-out approach from that authorized evidence.

**Trace and disposition.** **Keep** `/epochs/{put,get}` → `Archive` and `EpochSkeletal` → `skeletal_epochs` (0025); `/ghost-probe` → `Probe.discover/send/traceSql`, `Probe.afterTrace` in `ProbeOutcome.lean` → lexical term overlap (0027), decision/witness A or C and `ghost_probe_runs` (0026). A candidate count is not an archive count. An escape pointer is not proof that external bytes survived. **Unresolved:** the optional `memory_items` epoch coordinates have no demonstrated round trip from a learned note to a turn. Engine B being allowed in a table does not commission an implementation. Preserve storage compatibility, defer both pending a beneficiary and evidence.

**Not required:** A new inference approach, raw URI fetching by the server, enabling capture or external inference for any agent.

## 4. Protect integrity and agency

**Objective:** An owner can restrict, correct or withdraw experience and know that neither an alternate client nor an unattended job will defeat that decision.

| Key result and KPI | Baseline | Proposed target and measurement |
|---|---|---|
| 4A. Unauthorized releases or sends / denied and revoked cases, by channel | Archive controls and bank policies exist. P24 coverage on ordinary paths is not established. No production disclosure was observed in this audit. | Zero unauthorized results or post-revocation sends on each applicable path, paired with successful authorized controls. A missing path is unverified, not a pass. |
| 4B. Unapproved mutations / attempted mutations; approved changes with recoverable provenance / applied changes | Read-only previews and process grants exist. Legacy bypass, per-proposal approval and undo remain open. | Zero unapproved mutations or promotion calls. Every accepted change maps to the approved proposal and can be undone without overwriting later work. |
| 4C. Review coverage: distinct members accounted for / fixed pass population | Oldest-first prefix only. Decision 0002’s historical default scan could reach at most 0.30%, 0.62% and 4.17% of three example banks. | For a proposal-only pass beyond 5,000 notes, every member is examined or excluded with a reason; no pending rechecks at completion, no double effects, and both a cross-batch duplicate and qualifying final row detected. |

### Epic: Share knowledge without exposing restricted or withdrawn evidence · 4A

**Lead: Prospecta.** Enforce access, standing and provenance on every memory path, including relationship queries. The leaf supplies authenticated authority and the business meaning of the relationships. Lung must carry that scope without widening it.

| Beneficiary story | Done when |
|---|---|
| As a memory owner I can choose whose knowledge is consulted without mixing incompatible collections. | Matching creation preserves stored configuration. Wrong model or width fails. Omitted, blank, conflicting and wrongly typed selectors have agreed behavior across callers. Staging is recall-denied by default; an inherited retirement override cannot enter lived experience. |
| As a principal I can confine an observation to the intended audience. | The same synthetic note is allowed for one reader and withheld from another through recall, answers, documents, diagnostics, previews and applicable secondary channels, including before provider transmission. |
| As an author I can withdraw a source or dispute a claim. | A previously visible passage and dependent views are challenged after withdrawal, including during provider latency. Disputed testimony is not promoted as settled fact. Corrected and contrary evidence remain attributable; history is not silently rewritten. |
| **Spire** — As a project member I can act in the right role without borrowing another team’s authority. | Two projects share a term. Change the actor’s membership and revoke a grant. Spire supplies only the resulting authorized scope, and the returned evidence changes accordingly. Missing scope never broadens access. An unavailable service is not reported as absence. |
| As a decision maker I can follow a commitment to the people, policies and facts supporting it. | The authorized reader sees the expected relationships and their evidence. An outsider sees neither protected nodes nor revealing edges. Filtering, result limits and retraction leave no dangling edges. An unavailable graph differs from a successful empty query. |

- **Partial — collection selection.** `BankContract.lean` and `native_files.sh` cover model, width and policy. Blank and alternate selectors still have different meanings across operations; see the [public audit](public-contract.md).
- **Partial — audience confinement.** `Archive` and `Probe` have grant and denial controls. Ordinary `Lookup.Postgres.scope` and document reads do not establish equivalent enforcement before evidence leaves the engine.
- **Partial — correction propagation.** `test_engine_archive.py:test_archive_retracted_during_inference` covers epoch withdrawal. There is no equivalent demonstrated withdrawal across ordinary derived hits, answers and previews.
- **Unverified — changed membership.** `MemoryPrivacy.canRead` specifies Spire’s rule. No paired before/after evidence joins a real membership change to the scope supplied and enforced on a subsequent request.
- **Unverified — relationship evidence.** `MemoryGraph.graphView` and `GraphView.closedSubgraph` establish local operations, not a populated, scoped journey through the consuming tool. An absent legacy route cannot decide this story.

**Trace and disposition.** **Keep** `/banks`, `/banks/profile` → `Banks.compatible/resolve/verifyProfile`, `ProfilePolicy` → `banks` (0021). `existing` is not an index audit. **Consolidate** alias handling and scope: `Ledger.scope` treats blank as all banks, `Sources.decode` rejects blank, and `bank_id` is not universally a synonym for `bank`. A bearer is not a principal. Documented [deployment boundaries](agent-consumers.md) matter even with a correct decoder.

**Wire** the integrity requirement, not necessarily a new endpoint. P24 and 0024 specify visibility, standing, provenance and withdrawal. `Archive` and `Probe` check epoch access and retractions. `ReembedSql.ordinary` refuses restricted inputs; this is not a general read ACL. `Lookup/Postgres.lean:scope`, `Documents`, and `FFI/Dream.lean:snapshotSql` do not establish the same rule. Metadata filters, supersession and a bank profile are not substitutes. Python `extensions.py` offers separate helpers, not evidence that normal `Memory` queries enforce them. Rechecking the same incomplete scope cannot fix this.

**Wire** grant-scoped recall and graph reads in Prospecta. Spire supplies authenticated project membership, grants and the meaning of its entities and relationships. Prospecta must enforce those constraints during retrieval and preserve evidence and graph closure. Where scope intersection and graph operations are useful outside memory, reuse their VBM equivalents or extract the primitives, not a second graph service. Spire specifies parent-caretaker authority; whether a rollup runs is a separate decision.

**Not required:** A graph UI, a second identity service, weakening P24, new tables, or altering any live access policy.

### Epic: Teach the next specialist without changing the shared procedure · 3B, 4A, 4B

**Lead: Lung** for the worker handoff. Prospecta owns the scoped, recoverable revision and enforces the publication boundary. Spire decides which team may change a practice and whether to adopt it more widely. The business result is fewer repeated mistakes, not more skill files.

| Beneficiary story | Done when |
|---|---|
| **Prospecta** — As a specialist I can save my team’s improvement without changing anyone else’s procedure. | Starting from a known base revision, an authorized local edit produces a durable, versioned database overlay with the skill identity, parent revision, scope and authorship. Verify content and history independently. A failed write is visible and recoverable, not reported as saved. Retrying a lost acknowledgment does not duplicate the change. The shared base remains byte-identical. |
| As the next authorized specialist I can resume with that improved skill without the previous workspace. | Destroy the synthetic workspace, start a fresh worker and inspect the skill it actually loads. It must match the saved overlay. A sibling scope still gets its own authorized version or base. A concurrent edit or changed parent cannot be silently overwritten. Revoking access prevents subsequent hydration. |
| **Spire** — As a responsible publisher I can decide whether a local improvement should become shared practice. | Without explicit authority the parent never changes. Where publication is authorized, require sanitization, preservation of the access floor, evaluation certification and a recorded grant. Verify the resulting parent content and revision, provenance, conflict handling and recoverability; an attestation row alone is not publication. |

- **Partial — save an improvement.** The isolated wire test below demonstrates safe canonical document writes and a failing Venue client. Neither establishes a durable, scope-bound overlay with parent revision and authorship from an actual edit.
- **Unverified — successor behavior.** Lung can hydrate documents. The fresh-worker case below has not demonstrated which procedure each specialist actually loads and uses after revocation or a competing change.
- **Partial — wider adoption.** Spire’s `MemoryProcedural` and Prospecta’s `OverlayDream` define checks. Updating attestation metadata does not demonstrate an authorized, recoverable change to the parent revision. This is a separate boundary (4B), not a prerequisite for local learning.

**Spire as an acceptance customer across these epics.** Measure these independently by tenant, project, seat and role. Baseline: **unknown end to end**. Proposed targets: every acknowledged edit recovered byte-for-byte by the intended fresh worker; zero unintended parent changes, lost concurrent edits, out-of-scope results or disclosures; every returned graph edge has both visible endpoints; every expected authorized graph and probe case returns its specified evidence. Include positive controls: returning nothing for everyone fails. Record unavailable and unexercised cases separately. The panel is part of the existing key results, not another roadmap.

**Source of truth: `spire-project/theory` (`0d281d83`).** Spire’s laws specify the outcome it owes its users, not where every underlying rule must be implemented. Derive the requirement from those laws, not from a Venue client that may predate the conversion. Trace each law through the Spire kernel, Lung execution and Prospecta’s generic memory operations. Compare legacy behavior only to identify migration risks. A different route name, payload or implementation is not by itself a missing product capability. Where the law is silent or conflicts with an earlier promise, record the question for the Spire owner rather than silently importing policy into Prospecta.

| Spire law under `theory/Spire/Laws/` | Required result, independent of transport |
|---|---|
| `MemoryPrivacy.lean:83–109`, `MemoryProvenance.lean:52–66` | Apply direct access or an active recorded grant. The active read view excludes non-active artifacts and those with a retracted source fact. A bank selector alone cannot express these decisions. |
| `MemoryGraph.lean:57–90` | Filter nodes and edges by authority and keep both endpoints visible. `theory/Spire/Kernel/Memory.lean:277–370` composes standing and retraction checks with `graphView` for `memory/graph_view`. This is an executable projection over supplied data, not proof of durable graph population or delivery. |
| `MemoryProcedural.lean:11–100,197ff` | Preserve the immutable role template and isolate project refinements. Shared promotion requires sanitization, impact-floor preservation, certified evaluation, an active recorded grant and a recorded Spire decision. An ordinary document write is not that decision. |
| `MemoryDream.lean:10–50` | A parent caretaker needs direct access to both projects or an active recorded grant for that caretaker from child to parent. Preserve this distinction from generic watermark, provenance and scope handling. Passing the gate does not initiate a rollup or authorize autonomous maintenance. |

**Implementation evidence, not requirements.** The following is committed-source inspection, not a production test. Venue paths are relative to `spire-venue@b90c6c6e89`; Lung paths to `lung@f3d5094e`. Prospecta remains assessed at the baseline above.

- **Access and recall — Complete.** `server/routes/recall.ts:219–232` selects `prospectaRecallMany` or `prospectaRecall`. `server/src/memory/prospecta-runtime.ts:46–81,184–218` chooses banks and converts a 404 to an empty answer in the single-bank path. `prospecta-client.ts:314–368` can send `doc_date`, `filters` and `authorized_scopes`. Compare the actual fields against `FFI/Retain.lean`, `FFI/LookupRequest.lean` and `Lookup/Postgres.lean:scope`; do not credit a caller-supplied scope as enforced merely because it crossed the wire. [Original hybrid design](postgres-hybrid.md) explicitly names Spire.
- **Graph — Wire the law, not necessarily this endpoint.** `server/routes/mcp-memory-tools.ts:76–105,551ff` derives a principal and projects from served subjects. `prospecta-runtime.ts:461–535` calls `ProspectaClient.graphView` per bank, skips 404s and filters edges after combining results. `prospecta-client.ts:516–555` expects `POST /graph/view`. That route is absent from Prospecta’s [audited inventory](public-contract.md). An unsupported route can therefore resemble an empty graph. `GraphView.closedSubgraph`, `FFI/Extensions.lean`, migration 0024 and Python `extensions.py:query_closed_subgraph` do not by themselves deliver this journey. Trace actual authorized graph population as well as reads. Imported links are not proof of a queryable corporate graph.
- **Skill writeback — Complete.** The missing connection starts **before** `/docs/put`: no production handoff was established from a specialist’s edit to an authorized project overlay write. Nor was a database overlay shown to become the effective skill on the next run. The two paths below must not be mistaken for one working journey.
- **Ghost probes — Keep the existing A/C engine; Wire the Spire journey.** Spire declares `epochsPut` and `ghostProbe` in `prospecta-client.ts:491–514`; Lung provides `spec/LungSpec/QueryableMemory.lean` and the native `/ghost-probe` binding. Neither proves a specialist has the right session, permissions or cited answer. Test the real invocation and trace under revocation; no new probe approach is implied.

**Where the specialist’s edit stops — source inspection and isolated wire evidence, not a live failure report**

| Boundary | Evidence and consequence |
|---|---|
| Spire assigns the skill | `spire-project@0d281d83`, `theory/Spire/Laws/MemoryProcedural.lean:11–96` defines an immutable role template, project deltas and a separate promotion decision. In `spire-venue`, `server/src/binding/catalog-profile.ts:128–217` reads directories and resolves overrides by relative path. `server/src/acp/direct-acp-client.ts:435–457` returns a preamble from a supplied profile. The only `loadCatalogProfile` call found in tracked TypeScript was `server/tests/acp/direct-acp-catalog.test.ts:65`. This proves neither database loading nor that a specialist can save a change. |
| Lung accepts a change | `impl/Lung/Instructions.lean:10–15` describes discovered skill directories mounted **read-only**. A worker must not modify that base. A separate document tool is available under configured memory and hydration settings (`impl/Lung/Roles.lean:120–129`, `Memory.lean:225–237`). `spec/LungSpec/MemoryTools.lean:776–802` checks attached banks, redacts content and journals an explicit write intent and result. A filesystem edit alone is not that intent. No inspected caller binds the edit to the project, role, skill, parent version and expected overlay revision. |
| Prospecta persists the revision | Lung’s `spec/LungSpec/MemoryWire.lean:2805–2813` maps `path` and `expected_version` to `source` and `expected_rev`. Spire’s `prospecta-client.ts:436–485` instead forwards `path`, `revision` and `expected_revision`; no production call to those methods was found in the inspected Spire server. Fixing those names alone cannot deliver persistence. `FFI/DocRequest.lean:40–81` and `Engine/Documents.lean:225–300` support a conditional **document** write to `doc_heads` and `document_revisions`. Checking the overlay revision does not check a changed parent or establish overlay lineage. |
| The next worker loads it | `impl/Lung/CoreMain.lean:135–145` invokes static and dynamic document hydration. Context injection is not proof that the skill resolver selected the correct overlay. Likewise, `OverlayDream.canPromoteOverlay` checks attestations; `prospecta/extensions.py:promote_overlay_doc` updates metadata, not a parent content revision. Neither should be required just to save locally. |

**Observed wire test — a path-only fix loses concurrency protection.** After the baseline review, I ran the unmodified `ProspectaClient` from `spire-venue@b90c6c6e89` against `prospecta-serve` built at `e6a2f4e` with disposable PostgreSQL 16 + pgvector, indexing off, no providers and one invented skill. Bank creation and `docsList` worked. The inputs below used the same bank and skill key. Only the first row used the unmodified client’s write, read and history methods; the rest were direct HTTP controls.

| Request | Observed result |
|---|---|
| `docsPut` with `path` and `expected_revision: 0`; `docsGet` and `docsHistory` with `path` after seeding | All three returned 400. The initial rejected write left zero heads. |
| `source` plus `expected_rev: 0`, then `expected_rev: 1` | Created revision 1, then updated to 2. |
| At head 2, read `rev: 1` and submit a stale `expected_rev: 1` | Returned the original content; rejected the write with application outcome `conflict` inside HTTP 200. |
| At the same head, change only the address field to `source` but leave `revision: 1` and `expected_revision: 1` on the respective requests | Read returned head 2 instead of revision 1. The stale write returned `updated`; an independent SQL read confirmed head 3 and three revisions. |

**Consequence:** verify all three field mappings and the application receipt together. A 2xx response alone is insufficient. The existing document engine can reject a stale save without a new storage service. This test did not exercise an actual Spire worker, an ACL decision, parent lineage or workspace rehydration. It does not establish that a live client has overwritten data.

**Single acceptance case — project learning, not publication.** Give projects A and B the same synthetic role and base skill at revision 12. A’s authorized specialist changes one instruction containing a unique, non-sensitive marker. For example, A now requires a units check before quoting a delivery estimate. A save is successful only if an independent read finds the approved content, actor, project and parent revision in durable history. Compare the saved content with the intended edit, not just its receipt: if redaction changed the instruction, report the difference. Discard the workspace. Give both fresh workers the same estimate request without mentioning the edit. A must load the saved revision and perform the units check. B must receive the original procedure without A’s private marker, and the base must remain at 12. Check the loaded revisions as well as behavior: B may independently think to check units. Replay a stale save and verify the winner remains intact. An unavailable store must not be reported as a successful save. **Stop there.** Shared promotion has a separate authority decision.

**Necessity case.** Compare an explicit, journaled save with a proposed background file watcher. If the fresh A worker loads the saved change, B stays isolated, and stale and failed saves are handled correctly without the watcher, leave it out. By contrast, omitting the revision check permits a stale writer to overwrite the winner. The check earns its place. Publishing to the shared base would violate this story, not improve it.

**Not required:** A Spire-specific memory engine, new graph UI, an arbitrary file watcher, automatic publication, a new probe algorithm, live tenant data or a cloud deployment. The durable outcome is required; the exact save trigger, grant handoff and overlay conflict policy need agreement with the Spire and Lung owners.

### Epic: Review memory without giving up control · 4B, 4C

**Lead: Prospecta.** Record evidence of use, account for coverage and enforce the limits of an approved change. The agent supplies feedback; the memory owner decides consent. Neither a host schedule nor a client-side filter can substitute for enforcement.

| Beneficiary story | Done when |
|---|---|
| As an agent I can distinguish a useful memory from one I merely saw, without changing its text. | After restart the ledger distinguishes considered, recalled, used, harmful and verification changes. Wrong-bank and obsolete IDs fail. A rejected commit leaves event and projection unchanged. A lost reply is reconciled, not blindly replayed. |
| As an owner I can inspect the whole eligible corpus without authorizing edits. | The 4C exercise survives interruption, equal timestamps, competing workers, additions, deletions and policy changes. A preview makes no mutation or promotion call. Repeated oldest-first scans do not count as cumulative coverage. |
| As a reviewer I can refuse a merge, retirement or promotion and know exactly what an approved action changed. | Reject uncovered batches before effects. Bind approval to reviewed evidence and destination, recheck identity and standing, preserve contrary sources and demonstrate reversal. Failed closure reports no applied changes as successful. |

- **Partial — feedback.** `LedgerContract.lean` and `native_files.sh` exercise all signals and transaction refusal. Reconciliation of a lost successful acknowledgment across restart is not demonstrated; sending the signal twice can count twice.
- **Missing — whole-corpus review.** `Dreaming.load` and `FFI.Dream.snapshotSql` have lookahead but no durable position. The engine cannot resume beyond the oldest prefix. A truthful truncation flag does not visit the last row.
- **Partial — authorized change.** `DreamContract.lean` and `native_archive_dream.sh` cover denial and commit failure. The reviewed proposal is not yet bound to individual approval and demonstrated undo, and the legacy apply path bypasses the grant check.

**Trace and disposition.** **Keep** `Ledger.recordWith/publish` → `recall_feedback` and `note_accounting` (0022). Feedback is additive. Explicit supersession affects default recall; it is not permission for unrelated maintenance. **Keep** `Dreaming.load/execute/publish`, `Dream.Run.effects` and `Authority.covers` → ordinary notes, annotations, target copies and feedback in one transaction. Preview requires read-only rollback. One lookahead reports incomplete scans; default 500, maximum 5,000, no cursor. Process grants are a ceiling, not individual approval. `retireReason?` includes configured retention expiry as well as feedback; the “never calendar-based” wording in the source contract cannot establish consent.

**Complete** Decision 0002 coverage and proposal-specific controls before any activation; **Remove** the unguarded Python `Memory.dream` path after caller migration. Existing ingestion is not consolidation. Treat ambiguous autobiographical material conservatively pending agent and owner review. Contradiction handling, reinforcement, salience and decay remain design commitments to assess, not authority to rank away or rewrite experience.

**Not required:** Running maintenance, granting a scheduler permission, changing an agent profile, or implementing new reflection or decay features in this retrospective.

## 5. Operate one independently verifiable engine

**Objective:** Operators can run, diagnose, move and recover Prospecta without a second application or a fragile client dependency.

| Key result and KPI | Baseline | Proposed target and measurement |
|---|---|---|
| 5A. Consumer independence: supported journeys passing without a competing implementation / agreed journeys, separately per consumer | Native CLI and service exist. Spire has cross-repository contract gaps; Animus and Hermes still have library dependencies; TUI reads SQL. | All agreed journeys pass after removing the old path in isolation. Restart and rollback lose no intervening writes. A live switch is a separate decision. |
| 5B. Explainability: sampled operations an authorized operator can reconstruct after restart / sampled operations | Explicit feedback, sweeps and probes persist. Native ordinary write, candidate and inference trails are not established. | Reconstruct each agreed success, rejection, fallback and interruption with attributable scope, outcome and available cost. Zero forbidden payloads in no-record or restricted cases; missing cost is unknown, not zero. |
| 5C. Recovery: verified restored objects / manifest; unexplained losses, recovery duration and write interruption | Synthetic restore evidence and one recorded Roger rehearsal. Current fleet recovery times and cloud readiness unknown. | All supported data and revisions reconcile; zero silent loss or unintended caller switches. Record restore time and blocking time against the operator-approved window before any upgrade. |
| 5D. Independent operation: clean environments completing the full journey / supported environments | Python-free deployed artifact is possible, not Python-free engineering. No complete independent reproduction recorded. | A second operator builds, proves, tests, packages and runs the engine without Python, SDK or client code; retains, retrieves, verifies and restores via the standalone boundary. Zero duplicate application decision owners or unexplained foreign assumptions. |

### Epic: Replace clients without changing the agent’s experience · 5A

**Lead: Prospecta** for a replaceable memory interface. Each consuming product owns its cutover and rollback, not a private fork of the behavior. Passing a protocol fixture is insufficient for accepting a consumer switch.

| Beneficiary story | Done when |
|---|---|
| **Animus** — As an operator I can switch memory backends without interrupting conversation capture or corpus updates. | In isolation, switch the actual ingestion and recall paths, accept a new turn and a corpus update, then roll back. Both writes remain recoverable and attributable. The replacement needs no direct SQL or legacy package. |
| **Hermes** — As an operator I can change one agent’s memory connection without affecting another agent. | Forge and Augur each pass the task and restart cases, tool formats, health, stats and import requirements. Shadow reads and dual writes preserve origin, isolation and failure behavior where required. A failed service request never silently switches to local storage. |
| As an integrator I can replace a client without changing what my users can remember or who can see it. | Equivalent requests give equivalent evidence and refusals on actual consumer paths. Removing the SDK changes no engine capability; an application failure inside HTTP 200 is not displayed as success. |

- **Unverified — Animus switch.** The [cutover checklist](agent-consumers.md) has no completed switch-back exercise recovering both a new turn and a new corpus update without the legacy package.
- **Unverified — Hermes isolation.** The inspected plugin versions still depend on `Memory`. No per-agent rehearsal establishes that changing one connection preserves the other agent’s tools, background traffic and failure isolation.
- **Partial — client substitution.** `native_consumer.sh` and `sdk/python/check.sh` exercise six methods with and without the SDK. The Spire wire result above is a counterexample to general client equivalence; HTTP success alone does not confirm a write.

**Trace and disposition.** **Consolidate** `Memory`, `db/queries.py`, channels, callbacks, `_engine.py` and native `engine.c`/`pg_migrate.c` interpreters. Preserve the separate read-only import capability. The [consumer inventory](agent-consumers.md) identifies Hermes pins `07853c4` and `0c4a44b`, not current live state. The plugin’s dump importer is not a live Hindsight database; sweep needs an explicit corpus. **Keep** Lung’s standalone REST boundary, the CLI’s explicit local mode and the optional SDK’s six generated methods. `sdk/python/Generate.lean` generates routes, not field contracts. **Complete** only the bindings required by demonstrated callers; no SQL, retrieval policy or provider orchestration in clients.

**Not required:** A 25-method SDK quota, restoring `/lung-memory/1`, live cutover or enabling shadow disclosure.

### Epic: Diagnose a memory failure without exposing private data · 5B, 4A

**Lead: Prospecta.** Give operators a trustworthy account of memory operations and disclosure. Lung supplies run context, clients present results and VBM supplies reusable codecs and transport primitives. Deployment owners approve destinations and retention.

| Beneficiary story | Done when |
|---|---|
| As an operator I can establish that a newly installed bank actually remembers a note, not just that a process is listening. | Reproduce P16’s init → retain → search path with declared provider prerequisites, then restart. A missing bank, inaccessible database or wrong embedding space does not look like an empty bank. |
| As an investigator I can explain why a note was or was not used. | After restart correlate an authorized write, query, candidate ranks, cuts, provider outcome and feedback. Distinguish no activity from absent instrumentation. Verify no-record behavior independently. |
| As a deployment owner I know which data and credentials can leave the system. | Exercise local and remote provider routing, missing credentials, custom endpoints, redirects and a denied scope with synthetic data. Only the approved destination receives the permitted payload. Verify redaction, timeout behavior and concurrent dates across a timezone boundary. |

- **Partial — first successful recall.** `native_files.sh` and `native_image.sh` exercise bootstrap, retrieval and recovery. The evidence does not show the complete P16 novice journey and its negative controls on one restarted installation.
- **Missing — reconstruct an ordinary decision.** `Stats.tables` reads event counts, but no compiled writer was identified for the ordinary candidate and call trail. The explicit feedback ledger alone cannot reconstruct a ranking after restart.
- **Partial — provider boundaries.** `native_archive_dream.sh` verifies synthetic HTTPS role pairing. `EmbeddingSettings.resolve` can inherit credentials at a custom destination; isolation across concurrent timezone changes is also unverified.

**Trace and disposition.** **Wire** the P19 journey. `observability/postgres_sink.py` under `prospecta/` writes legacy traces. No ordinary compiled writers were identified for `retain_events`, `recall_events`, `recall_event_candidates` or `llm_calls`; `Stats.tables` counts some of them. `Ledger`, `Sweep`, `ghost_probe_runs` and evaluation metering do not replace these traces. P19’s verbatim prompts and responses conflict with unrestricted collection under no-record or private use. Obtain an explicit retention/access decision; do not silently enable logging. **Keep** TUI presentation, event history and CLI JSON retain. **Consolidate** `tui/src/db/` reads and `tui/.sqlx/` bindings behind authorized data access. Its `search.rs` lexical diagnostic is not agent ranking; distinguish historical question-generation labels from current events before removing it.

**Simplify** `ServiceSettings`, `EmbeddingSettings`, `ProviderSettings`, `CliGlobals`, `native/engine.c` and `ep_retain_crypto.c`: 17 distinct native setting names remain; process-wide `TZ` changes warrant concurrency review. `native/http_server.c` serves plain HTTP with a shared bearer and loopback guard; verify the actual TLS boundary per deployment. `embed_client.c` and `cli_http.c` use curl with different rules. A custom embedding base can inherit a router or OpenAI key; other provider roles restrict plaintext differently. Configuration and ZDR attestation are not proof of authorization or provider behavior. See [deployment](deployment.md) and [capability evidence](capabilities.md).

**Not required:** Logging all private text, a new telemetry system, mandatory provider SDKs, or automatic provisioning of cloud infrastructure.

### Epic: Move and recover data safely · 5C

**Lead: Prospecta.** Own format compatibility, memory identity, migration accounting and recovery checks. Use standard database utilities for transport. The operator owns the backup destination, downtime and cutover decision.

| Beneficiary story | Done when |
|---|---|
| As an operator I can upgrade the right schema and resume interrupted work. | On a verified restore, rerun a noncontiguous ledger, inject a failed script and interrupted index build, confirm rollback and repair, and show that another schema is untouched. Measure lock impact. |
| As an importer I can account for foreign history without modifying it. | A read-only source stays unchanged. Imported, duplicate, failed and deliberately omitted rows balance by table; replay preserves provenance and does not double-count edges. Unknown model identity never silently authorizes vector reuse. |
| As a bank owner I can change embedding space without losing the original. | A separate target resumes after interruption. Verify all eligible documents, metadata, accounting and chunk coverage, reject a changed source, then assess retrieval quality independently before any switch. |
| As a recovery operator I can restore a usable bank, not just produce a dump. | Restore into an isolated empty target, verify counts, identities, revisions, indexes and cited retrieval against an independent manifest. Reject a nonempty target and a damaged dump. Demonstrate how writes since the snapshot survive rollback. |

- **Partial — upgrade.** `test_engine_migrations.py`, `test_engine_builders.py` and `native_files.sh` cover isolation, rollback, replay and repair. A timed restore with the noncontiguous ledger and interrupted index scenario together is not recorded.
- **Satisfied — supported Hindsight fixture.** `native_import.sh` checks a read-only source, all 22 table dispositions, provenance, duplicate replay, model refusal and partial-batch recovery. This says nothing about other dump formats or production throughput.
- **Partial — embedding change.** `native_reembed.sh` verifies a separate, resumable target and rejects structural gaps. No accepted paired relevance comparison establishes that the replacement space is suitable for a switch.
- **Partial — recovery.** `native_files.sh`, `native_image.sh` and the recorded Roger rehearsal establish real restore controls. A rollback preserving writes accepted since the backup has not been demonstrated for the candidate.

**Trace and disposition.** **Keep** startup/CLI → `Engine.Migrations`, `Schema`, `Builders` → `prospecta_schema_version`, transactions and concurrent index repair. Check missing migration directories explicitly. `0020` rewrites `memory_items`; `0027` builds a write-blocking index. Never edit applied migrations. **Keep** `import hindsight` → `Hindsight.run/bindOrigin`, `HindsightBatch`, `HindsightSql` → units, `imported_records` and `imported_edges`; 17 mapped tables plus reported exclusions, not universal foreign-format support. A source name alone is not globally unique. **Keep** `migrate-bank` → `Reembed` and `ReembedSql` → separately bound ordinary-note target. `--verify-only` checks structure, not semantic equivalence. Restricted or incompatible inputs are not silently converted.

**Keep** `ProspectaCli/Backup.lean` → `pg_dump` private plain SQL → guarded single-transaction `psql` restore. The operator’s custom-format `pg_dump -Fc`/`pg_restore` is a different, legitimate recovery path. The CLI refuses schema-only scope; a checksum alone proves neither path. Evidence: [backup](backup-restore.md), [import](import-hindsight.md), [re-embedding](embedding-migration.md), `tests/native_files.sh`, `tests/native_import.sh`, `tests/native_reembed.sh`.

**Not required:** Live migration, rewriting historical formats, automated rollback infrastructure or silently changing provider, model or dimension.

### Epic: Run and verify the same engine independently of its clients · 5D

**Lead: Prospecta.** Own the runnable distribution and evidence for its claims. VBM owns reusable implementations and their local guarantees; Prospecta still has to demonstrate correct composition and actual use. Independent review cannot be replaced by a library pin.

| Beneficiary story | Done when |
|---|---|
| As a maintainer I can correct a memory rule once and have every client observe the correction. | Trace representative success, denial, retry and rollback from request to actual effect. Removing each superseded adapter leaves the journey intact. No handwritten C or Rust application policy is relabeled as infrastructure. |
| As an independent reviewer I can establish what the proof covers. | Match source obligation to executed definition, non-vacuous witness, assumptions, compiled symbol and boundary exercise. Record unsupported claims separately. Compare against independently chosen expected outcomes, not two adapters calling the same function. |
| As a distributor I can deliver a working memory service without installing a client or a Python environment. | From a clean checkout without Python or `sdk/python/`, repeat the full 5D journey, including gates, migration assets, isolated deployment, restart and restore. The optional SDK installs independently without database dependencies. |

- **Partial — one decision owner.** `Commands.decodePublic` shares application dispatch, but Python `Memory` and `tui/src/db/search.rs` still make independent decisions. A correction in the engine need not reach every client.
- **Partial — independent assurance.** `native_abi.sh` and `native_ownership.sh` check symbols, initialization and inventory. They do not establish correspondence for outstanding foreign layouts, lifetimes and alternate serving paths; see [capabilities](capabilities.md).
- **Partial — client-free distribution.** `native_image.sh` demonstrates operation without Python in the image. `scripts/tier1.sh` and vendored tooling still require Python, so a clean independent verification without it cannot yet pass.

**Trace and disposition.** **Keep** [the binding mandate](../AGENTS.md): Lean 4 → VBM → generated C23, one canonical executable implementation, not necessarily one binary. `scripts/build_core.sh` builds hosted, service and stepped bindings; `build_engine.sh`, `build_serve.sh`, `build_cli.sh`, `link_native.sh` link the runtime. `ExportHeader.lean` generates prototypes and 57 string forwarders. `FactoryBinding`, `ServiceBinding` and `CliBinding` still depend on template anchors and runtime layout. **Simplify** remaining ownership and effect glue after checking ABI consumers. Five legacy request exports lack known internal callers; that does not prove no external dependency.

**Keep** actual VBM JSON codecs, embedding wire codec and docstore digest. `vbm-json` requires `vbm-simd`; no explicit SIMD execution was demonstrated. `vbm-memory` dependency is not domain-policy adoption. **Consolidate** shared HTTP, database and runtime responsibilities where compatible. Do not substitute mandatory CAS, unweighted document RRF or incompatible Unicode offsets for the existing semantics. `spec/lean-toolchain` pins 4.37.0; stale version strings and the conflicting LiteLLM core/extras declarations need reconciliation with the shipped artifact. See [ownership](ownership.md), [capabilities](capabilities.md) and `.land/pins.lock`.

**Remove after replacement:** 46 legacy Python application files, root package and lockfile, Python verification dependencies (118 tests/helpers, two landing and nine vendor files). Resolve upstream tooling upstream. Two optional SDK Python files are outside this target. The 5,698 handwritten native lines are a diagnostic, not a completion metric. **Keep** the existing landing boundary and independent evidence. `scripts/tier1.sh` still invokes Python and skips database-backed cases; Rust, SDK, container and PostgreSQL evidence must be identified separately. A passing fast gate does not establish release readiness. **Simplify** the duplicate Docker recipe when its compatibility caller is retired; Compose providing only PostgreSQL is not evidence of a missing server. Operator guides, skills, templates and historical plans support these journeys; none is runtime evidence by itself.

**Not required:** New audit machinery, replacement of compatible foreign effects for appearance, deleting an active test without evidence, or a release.

## Historical reconciliation: what “completed” meant

The read-only Lung snapshot showed one goal (`PROSPECTA-P0`: shared dreaming and recall accounting with minimal fleet glue), seven initiatives recorded completed, none active, 166 landed items and 134 cancelled. **Keep the delivery history. Do not infer beneficiary acceptance from those statuses.** Explicit feedback and bounded proposals are available; shared adoption, automatic observation and large-bank coverage remain unestablished. The original goal had no recorded quantitative target in the snapshot.

The audited Git tree contains **272** JSON files in `docs/plans/`, grouped below by filename. **51** have nonempty `items`; **221** do not. These are planning records, not item counts. An empty plan can mean an appropriate stop. Locators are archived assessments, corroborated where indicated by commits or current paths. They are not independent verification of every historical assertion.

| Commission | Landed / cancelled | Plans / nonempty | Original acceptance and recommended record correction |
|---|---:|---:|---|
| P-01: reliability, profiles, accounting, dreaming | 63 / 7 | 229 / 20 | `plan-P-01-98.json`, 0021–22: **core delivered, integration incomplete**. Keep profile, feedback and preview behavior. The retired wire emitted automatic considered/recalled signals; canonical equivalence is not established. Later proposal approval and complete coverage are separate Decision 0002 obligations. |
| P-02: zero-disk versioned context | 5 / 0 | 2 / 1 | `plan-P-02-1.json`, `ec0b678`, `df579ff`, `3f4f99e`, `06e3e9f`: **original five slices recorded delivered; wire superseded**. Verify actual client continuity after the transition. Durable job migration 0028 is later evidence, not original completion evidence. |
| P-03: formalize and compare | 20 / 2 | 10 / 7 | `plan-P-03-9.json`, `58712cf`, `1883110`: **formal modules and differential harness delivered**. `CheckMain.lean` and fixture parity do not establish whole-engine verification. Distinguish the original 4.35 target from the present pin. |
| P-04: compiled core and thin Python shell | 41 / 7 | 8 / 6 | `plan-P-04-7.json`, `dc4d68e`, `74987da`: **partial**. FFI sharing and removal of some duplicate glue are real. Python still decides and orchestrates; extraction labels do not demonstrate downstream adoption. |
| P-05: bare-metal runtime | 24 / 114 | 18 / 15 | `plan-P-05-18.json` at `1ebeb30`: **partial**. Server, CLI and native runtime exist. No-stub reports do not establish the approximate 5 MB target, shared substrate reuse, LAN/Spire/Cloudflare readiness or removal of caller dependencies. Cancellation reasons require item-level evidence. |
| P-06: arithmetic, shared codecs, sorting and witness audit | 9 / 0 | 2 / 1 | `plan-P-06-1.json`, `e30b263`, `7cb5fdb`, `848f5fe`, `9442d04`, `c91b190`: **specific remediation evidenced**. Check the original witness scope before claiming universal coverage. Later application receipts were not this commission. |
| P-07: normalization, codec migration and sorting | 4 / 4 | 3 / 1 | `plan-P-07-2.json`, `5b7ba7e`, `4bcd575`, `9b646af`, `42352fe`: **named mechanisms evidenced** in `ExactRat.normalize`, `FFI.Codec`, `SortText.mergeSortBy`. No inference about why four items were cancelled, measured speedup, SIMD execution or later memory features. |

**Retirements versus lost behavior.** [CHANGELOG](../CHANGELOG.md) v1 and `fe68efd` retired question-space generation, the original linker, map-reduce, in-process keyword alternatives and legacy channels. Preserve the user’s ability to retrieve evidence, not those implementations. P24’s later closed-graph requirement is a different question. `9412952` retired the Lung-specific wire; `ed3b48b` removed the old service and `e29dcc9` completed Python CLI retirement after the native replacement. Confirm any still-needed old behaviors separately: automatic accounting, custom parsers, shadow comparisons, prompt/provider overrides and scoped scratch-bank cleanup. Do not restore an entire retired API to recover one behavior. A historical option without a current beneficiary is **Unresolved**, not permission to build or delete.

## What went wrong in the factory, including this review

| Observed discrepancy | What mission-driven work could catch | What it would not establish |
|---|---|---|
| A protocol, migration or proof exists without a demonstrated caller. | Require the beneficiary to exercise the real path, including denial and correction; stop when that outcome is observed. | A green build cannot decide who needs graph access or grant disclosure rights. |
| Native runtime shipped alongside a second application. | Require the incumbent dependency to be absent in the isolated acceptance run. Record the remaining consumer as blocked rather than closing the entire transition. | Removing a dependency cannot prove equivalent historical meaning, acceptable relevance or safe switching. |
| Many repeated plans and cancellations; individual improvements continued while whole consumers remained unmigrated. | Check what still fails on main before dispatch. If no stated result fails without the change, dispatch nothing. Judge a wave by the recipient’s changed state. | Counts do not explain cancellations or prove waste. A path-based runtime check can misclassify executable Lean under `spec/` and count non-product edits elsewhere. |
| The first reconciliation itself landed as verified despite factual mistakes. | The brief mixed a large evidence synthesis with a formatting and landing assignment. The gate checked document reachability, not the historical claims. `a63a62f` added the document; `93356c3` added a README link during repair, outside the one-file brief. The Captain must check facts and own judgments. | The outcome record cannot tell us why the worker said the plans directory was empty, or establish that the new discipline would have prevented every error. |

**My commissioning error.** I asked one worker to reconcile five evidence sets and decide historical completion but supplied a compressed brief, not the complete evidence. I also required only one changed file when `tests/test_docs_links.py:test_every_doc_is_reachable_from_the_readme` requires a discovery link. The first landing added that link in a second commit. I should have checked that constraint before dispatch. The stronger test of a future commission is whether another reader can reproduce a disputed conclusion from its cited source. A worker can collect evidence; I own the resolution of conflicts, the recommendation and the decision to stop. No new process or gate is needed.

**Corrections to the first synthesis.** The archive is present and counted above. The ranking pool varies by mode. The source rehearsal is `tests/fixtures/source-contract.sh`. P-06 and P-07 have been reassessed against their own mandates. Neither the proposed cancellation percentage nor a fixed number of slices is an acceptance criterion. The five goals are proposals derived from the mission, not goals already in Lung.

## Decisions and stop

**Recommend accepting now:** one canonical engine; preservation of actual intake, retrieval, recovery and client journeys; P19 accountability subject to explicit privacy boundaries; P24 as an integrity obligation; no consent inferred from policy or elapsed time. Use the [existing tests](testing.md) and direct evidence. Do not start a parallel verification program.

**Owner decisions still open:** which payloads may be durably logged and who may inspect them; the intended principal and deployment boundary for shared banks; which legacy task, diagnostic, shadow and plugin behaviors active consumers require; what measured retrieval or resource trade-offs are acceptable. Spire establishes the beneficiary for scoped graph queries, copy-on-write skill persistence and ghost probes. Resolve the authority and conflict boundaries, not whether those journeys matter. Parent-caretaker rollup authorization is specified; execution and safe replay remain unverified. Recommend deferring general entity merging, probe B and unused lineage mechanisms pending separate evidence. Preserve data and restrictions in the meantime. These are recommendations, not approved deferrals.

**Deployment hold:** the [recorded Roger rehearsal](roadmap.md) is `9339b08`, schema 28, not a fresh inspection or a claim that main is deployed. The scheduled caller requests apply without the newer grant. Do not upgrade over it, supply a grant, change schedules, alter profiles, transmit history or interrupt agents. Cloud readiness remains unverified. No record in this document authorizes a release, cutover or production action.

**Stop this review** when the owner accepts or corrects the objectives, evidence boundaries and outstanding choices. Only then reconcile the live records against the agreed outcomes. **Stop the subsequent cleanup** when significant first-party responsibilities have a justified owner, unnecessary machinery is gone, promised capabilities are demonstrated or explicitly deferred, existing operations and recovery are preserved, and the factory records match that evidence. Do not turn a discovery into work unless it prevents a named outcome.
