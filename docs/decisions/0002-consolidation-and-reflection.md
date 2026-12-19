# 0002 — Memory consolidation belongs to Prospecta; reflection belongs to the agent

**Status: Accepted. Plan of record for memory evolution.** The decisions below govern future work. They do not describe capabilities already delivered or authorize a production change.

> Prospecta is responsible for the integrity of an agent's memory. The agent is responsible for the meaning of its experience.

## Preserve current operations and memories

Keep existing agent ingestion, corpus synchronization, conversation capture, recall, authored writes and backups running. In particular, **do not pause an agent's existing memory feed to prevent Prospecta maintenance**. Do not change bank profiles, disable clients, migrate historical content or alter timers on the authority of this plan.

Prospecta must not initiate consolidation or silently change existing memories. No automatic merge, retirement, supersession, promotion, pruning, decay-driven hiding or narrative rewriting. Keep proposals separate from application. A schedule, a permissive profile, a high similarity score or the passage of time is not consent. Require a separately authorized, scoped decision before applying changes. Do not enable fleet-wide dreaming when the coverage work ships.

This is an operating rule and a design requirement, **not a claim that the current engine enforces a universal write guard**. Today `auto_retire` permits a class of actions during an apply; it does not schedule work. Turning it off alone would not prevent merges. A caller can still request `dry_run: false`. Review callers separately from engine policy.

## Ownership boundary

| Memory | Prospecta provides | Agent decides |
|---|---|---|
| Episodic — skeletal epochs | Privacy-scoped archival, probes and attributable passages | Which experiences matter and what to revisit |
| Semantic — ordinary notes | Retention, hybrid recall, feedback and consolidation proposals | Which claims to rely on, challenge or correct |
| Narrative — versioned documents | Historical reconstruction, revision checks and auditable writes | What to author, revise, preserve or conclude |

**Consolidation** is a shared, verified engine capability. Develop deduplication, contradiction and supersession tracking, reinforcement, salience and decay policies. Preserve independent provenance, qualifications, opposing evidence and corrections. Similarity alone establishes neither agreement nor truth. Protect memories against inappropriate retirement. Keep changes reversible and auditable, including downstream effects on recall.

**Reflection** is an agent-owned cognitive process. What happened? What did I learn? Was I wrong? What do I now believe? What remains unresolved? Which experiences changed my understanding? Which stories should continue, change or conclude? Prospecta supplies evidence and safe mutation primitives, not the answers. A background maintenance task has no authority to rewrite a personal narrative.

Keep versioned documents and externally owned source anchors outside ordinary note consolidation. A bank containing only versioned stories can legitimately return `notes_scanned: 0` while its documents remain searchable. Do not copy stories into ordinary notes to make a dream counter increase.

## Why coverage comes first

At `9339b08`, [`Dream.Input.normalize`](../../spec/ProspectaSpec/Dream/Input.lean) defaults to 500 documents and accepts at most 5,000. [`FFI.Dream.snapshotSql`](../../spec/ProspectaSpec/FFI/Dream.lean) selects ordinary documents in ascending `(created_at, id)` order. [`Engine.Dreaming.load`](../../spec/ProspectaSpec/Engine/Dreaming.lean) passes the bank and limit, not a durable cursor. Additional policy filters can further narrow the selected rows.

Illustrative counts from the planning snapshot, not live telemetry or targeting rules:

| Agent | Ordinary documents before policy filters | At most in one default scan |
|---|---:|---:|
| Cookie | 168,463 | 0.30% |
| Forge | 80,300 | 0.62% |
| Augur | 12,003 | 4.17% |

Repeated runs can revisit exactly the same oldest rows. Even a 5,000-row request can miss the rest forever. A batch size may bound work per transaction, never the memory considered over a complete pass.

## Roadmap and release criteria

1. **Complete, resumable dream coverage before activation on large banks.** Start with a proposal-only pass on an invented bank larger than 5,000 notes. Define a finite, bank-scoped pass with stable ordering, a durable checkpoint and explicit treatment of concurrent inserts, updates, deletions and policy changes. Resume after interruption without gaps or double effects. Account for every member as examined, excluded with reason, or pending recheck. Test equal timestamps, concurrent workers, a duplicate pair spanning batches and a qualifying final row. Visiting each row is not proof of cross-batch detection. Keep existing dry runs non-mutating; progress must never authorize application. Report coverage and remaining work independently of proposal counts.
2. **Review Cookie's memory profile.** Distinguish autobiographical experience from task-domain knowledge with the agent and owner. Identify provenance, retention and correction requirements for each, including ambiguous material. Treat unclassified memories conservatively. Deliver a reviewed policy and rollback plan before any reclassification or profile change.
3. **Migrate Animus and Hermes to the shared Lean engine.** Rehearse each actual consumer against isolated data. Demonstrate ingestion continuity, restart recovery, idempotence, retrieval, citations, failure behavior and rollback. Preserve existing capabilities without reimplementing policy in clients. See the [consumer cutover contract](../agent-consumers.md).
4. **Offer episodic archival to Cookie, Forge, Augur and Lumen.** Require explicit per-agent privacy, audience, retention, retraction and provider-disclosure policies. Permission to archive is not permission to transmit. Test denied and revoked access, bank isolation, abstentions and unavailable inference before each opt-in. See [Queryable Memory](../queryable-memory.md).
5. **Develop agent-owned reflection with Lumen and Continuum.** Start with a cited, agent-authored revision to a synthetic `stories/active/*` document and an agent decision about `stories/now_threads.md`. Require expected-revision checks, rejection of stale writes, preserved history and demonstrated recovery. Keep interpretation and scheduling with the agent. Extract reusable evidence, revision and audit primitives into Prospecta where appropriate.

For any future apply path, recheck ownership, visibility, source standing, policy and expected versions at commit. Bind approval to the reviewed proposals, record before/after identity and provenance, and demonstrate undo without overwriting later edits. A failed transaction must not count as a successful change.

Implement engine decisions in **Lean → VBM → generated C23**, backed by PostgreSQL. Prove properties of the functions actually executed and exercise their database and service boundaries independently. Use invented fixtures and counts-only reporting. Completing a test or landing code does not authorize deployment, provider disclosure or historical mutation.
