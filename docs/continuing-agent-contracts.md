# Continuing agents: Prospecta response to the Beings handoff

**Historical review.** Make all further protocol proposals, objections and sign-offs in the [shared Lung memory wire and fixtures](https://github.com/witt3rd/lung/blob/main/docs/memory-wire.md). This page retains Prospecta acceptance context; do not negotiate in a parallel copy or through the owner.

**Proposed acceptance cases, not a wire release or a pass.** [Beings handoff at 8db1a52](https://github.com/witt3rd/beings/blob/8db1a52/docs/handoffs/prospecta-user-stories-handoff.md) and [S14/J1–J4](https://github.com/witt3rd/beings/blob/8db1a52/USER_STORIES.md), reconciled against Prospecta `fda138a`. Lung `96e06749` identifies a source snapshot, not evidence of joint sign-off. Keep [existing verdicts and deployment hold](../USER_STORIES.md) unchanged. Use invented inputs and disposable banks only. No private transcripts, live retuning, cutover or freeze exception.

## Prospecta disposition of the four-point proposal

[Beings `c60a64e` §§1–4](https://github.com/witt3rd/beings/blob/c60a64e/docs/handoffs/joint-lung-prospecta-reconciliation.md), reviewed against Prospecta `6bc9b4c` and Lung `96e06749`. Source review only. This supersedes the open choices below where stated, not the deployment hold. Return these amendments to both peers before commissioning.

1. **Authority — accept header and modes; amend binding.** Keep transport authentication plus `X-Prospecta-Authority`. The sample lacks an operation. Require a trusted issuer bound to the bank, intended service, operation, target, six facts, issuance and expiry. Derive effective rights from the intersection of asserted grants and current server policy, including positive write targets; a deny list cannot grant anything. Use a reviewed standard signing profile and established verifier with issuer-specific keys; agree one interoperable profile and rotation rules before coding. No family-wide shared secret. Legacy mode preserves existing banks only; require explicit mode for new banks. Missing authority or write scope on a gated bank fails closed on every route, including legacy paths. Current grant and standing checks are mandatory before judging, at write commit and before disclosure; unavailable policy is not clearance. Test revoked membership independently of source withdrawal. Transport rejection and domain refusal must both reach Lung as refusals, not empty results.
2. **Slot — confirmed; freeze one digest representation.** Use the four-field slot below. For `digest_version=1` propose UTF-8 RFC 8785 canonical JSON of an object with `turn_range` (zero-based, start inclusive, end exclusive) and `raw_turns` (ordered, before truncation), SHA-256 lowercase hex recomputed by Prospecta. Agree the lossless turn schema and cross-language vectors first; reject unrepresentable values rather than round. Do not substitute a caller digest or skeleton hash. Compare the entire immutable binding, including version, audience, scope ID, normalized principal set, provenance and source pointers. Check access to the stored binding before reporting a conflict. Test equal truncated prefixes with unequal tails and identical bytes with changed audience.
3. **Projection — accept separate `POST /rounds/put` and atomic receipt plus projection; amend ordering.** Keep legacy append on legacy banks. Acknowledge only after commit; rollback both effects on projection failure. Never append by arrival order or use the caller's epoch sequence. Preserve a unique round-to-segment mapping and source order. If 43 arrives before 42, persist it as a separate ordered segment, not adjacent to 41. Serialize allocation per stream. Combine only contiguous ranges with compatible audience, scope, ACL, provenance and withdrawal semantics; otherwise split. Preserve per-round retraction and escape pointers. No new aggregation threshold is approved. Settle segment ordering in existing readers and receipt retention after withdrawal before implementation.
4. **Document CAS — confirmed source mismatch; preserve server wire.** Lung [maps `expected_version` to `expected_rev`](https://github.com/witt3rd/lung/blob/96e06749/spec/LungSpec/MemoryWire.lean#L2810). Prospecta's [conflict branch](../spec/ProspectaSpec/Engine/Documents.lean#L277) adds `outcome: conflict` to the [structured reply](../spec/ProspectaSpec/FFI/DocWrite.lean#L44) under [HTTP 200](../spec/ProspectaSpec/Engine/Program.lean#L19). With `retention` present, [normalization](https://github.com/witt3rd/lung/blob/96e06749/spec/LungSpec/MemoryWire.lean#L2894) passes it through; the [decoder](https://github.com/witt3rd/lung/blob/96e06749/spec/LungSpec/MemoryWire.lean#L1883) falls through to malformed. Lung should expose typed conflict with both revisions, distinct from denied, malformed and unavailable. On disposable PG16 race two writers at revision 1: one reaches 2, the stale writer sees conflict (expected 1, actual 2), no third revision or blind overwrite. Verify through the compiled tool, not just a JSON fixture. Missing revision fields must not fabricate a version.

## Memory authority

**4A · J1–J3.** One agent can persist across sessions without sharing a transcript. The leaf supplies authoritative facts; Lung carries them outside model-controlled arguments; Prospecta validates the binding and enforces it even for direct HTTP requests. Distinguish six facts:

| Fact | Question |
|---|---|
| `agent_identity` | Whose continuity is maintained? |
| `authenticated_actor` | Who initiated this operation, including scheduled work? |
| `speaker` | Whose speech is represented, including quoted speech? |
| `audience` | Who can receive the result, including downstream summaries? |
| `surface` | Which interaction channel and purpose apply? |
| `authority` | Which current grants permit reading, writing or delegating to this target? |

Neither the [service bearer](../native/http_server.c#L423), bank choice nor speaker attribution establishes beneficiary permission. Joint decision needed: issuer, trusted transport, binding to operation and bank, expiry, revocation, missing-context refusal and compatibility for existing callers. A request body asserting these six values is not authentication.

- **J1:** For identical invented evidence, permit the entrusted reader and withhold from a different direct recipient, a group and shared reflection. Repeat with two project assignments. Cover hydration, automatic recall, ambient probe, explicit document read/search, epoch archival, reflection and correction. Exercise direct document get/list/history, lookup/search/expand/ask, epoch get/put and ghost probe as applicable. Verify zero unauthorized candidates at the judge and synthesis inputs, not just a filtered reply. Recheck before delivery. Cache `static_docs` only when authorized for every audience sharing the prefix; invalidate on grant change.
- **J2:** Refuse a scheduled archiver's protected diary write (proposed 403), even if it may append scoped evidence. Require explicit scope on gated banks; reject widening. Check unchanged state. Scheduled reflection inherits no human grant.
- **J3:** Withdraw during inference and repeat after restart. Check dependent answers, ordinary recall, cached views and correction history; preserve authorized attribution. The [ordinary withdrawal failures](../USER_STORIES.md#ordinary-withdrawal--4a) are contrary evidence, not resolved by archive or probe checks.

## Round delivery

**1B/3B · J4.** Lung durably records the completed round and pending delivery independently of compaction, semantic grouping or a fixed turn count. [Lung archiveEpochs](https://github.com/witt3rd/lung/blob/96e06749/impl/Lung/Memory.lean#L275) discards post results and catches errors at the reviewed revision. Prospecta already [creates, appends and replays epochs](../spec/ProspectaSpec/Engine/Archive.lean#L186). Its [put path](../spec/ProspectaSpec/Engine/Archive.lean#L197) defaults missing visibility to shared and hashes skeletal text. That digest alone cannot attest to the original range. Do not silently redefine legacy append semantics.

**Proposed receiver invariant:** within the authorized bank reserve one logical slot `(agent_id, session_id, round_seq)`. Bind an immutable range, `range_digest`, scope, audience and provenance to it atomically with the durable effect. The digest travels with the delivery but must not create a second slot when changed. Agree on canonical bytes, range endpoints, scope equality, retention of receipts and versioning before implementation. Authenticate and authorize retries before disclosing prior acceptance; a replay must not restore retracted evidence.

| Synthetic observation | Required outcome |
|---|---|
| First durable commit of round 42 | `accepted` bound to slot and digest; one effect |
| Reply lost, sender restarts at 41, retries identical delivery | `already_accepted`; one effect, journal advances through 42 |
| Concurrent identical deliveries | One creation, equivalent receipts, no duplicate |
| Same slot, changed bytes, range or permitted scope | `conflict`; no append, replacement or cursor advance |
| Scope omitted, broadened or grant revoked | Refusal without disclosure or mutation |
| Receiver unreachable or commit uncertain | Typed `unavailable`; retain pending delivery, never infer absence |
| Round 43 acknowledged before 42 | Preserve receipt; contiguous cursor must not skip 42 |

Use separate round receipts as proposed above. Lung owns journal recovery; Prospecta owns durable deduplication. Beings observes the resumed journey. A lost document-write acknowledgement is a separate conditional-write case, not proof of round recovery.

## Recall and reflection

**2A/2B/5B.** Pair Stage 1, metadata/temporal cues and optional reranking on identical authorized fixtures: person, shared event, indirect joke, open commitment and corrected belief. Record recall, source support, latency and cost per consumer. Keep the simpler path unless evidence supports changing it. Distinguish successful empty results from dependency failure; when a usable fallback exists report degradation, otherwise `unavailable`. Neither proves an experience never occurred.

**3A/3B.** The agent decides meaning. Cite epoch evidence; preserve firsthand versus relayed attribution. Test a genuine correction with recoverable before/after revisions, conflicting accounts retained with uncertainty, and casual conversation producing zero revisions. Race a stale writer and verify no overwrite. [Document writes](../spec/ProspectaSpec/Engine/Documents.lean#L274) use `expected_rev`; [note writes](../spec/ProspectaSpec/Engine/Notes.lean#L48) parse `expected_state`. Do not promise `409 state_conflict` for `/docs/put` from note evidence. See point 4 for the source-confirmed reply and remaining compiled check.

## Feed and switch

**1A/1B/5A.** Interrupt the isolated Animus loader at a checkpoint with real fixture sources beside generated turn assembly and async scratch. On replay verify source identities, independent provenance and zero scratch documents or chunks. Run the Beings S14 eight-dimension comparison against the incumbent file baseline before setting budgets. Rehearse isolated Animus and each Hermes consumer separately: capture a new turn, update a source, switch back and recover intervening writes. Check the new path does not rely on direct SQL or legacy Python memory access. Record counts, not private content.

**Stop:** obtain installed-binary provenance and eight-scenario wire capture alongside authority agreement, then exercise authorized recall and round recovery before claiming J1–J4. Keep whole-corpus review cursors, dream apply grants and retrieval trails independently accountable under 4C, 4B and 5B. No pass here authorizes scheduling, routing or deployment changes.
