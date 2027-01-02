# Prospecta user stories and acceptance scorecard

**Start here for product work.** This is the working record of our objectives, key results, epics, stories and acceptance evidence. The [reconciliation](docs/product-reconciliation.md) holds the source traces and historical findings. The [architecture roadmap](docs/roadmap.md) records engineering constraints, not a competing backlog.

[Scorecard](#acceptance-scorecard) · [Current delivery brief](#current-delivery-brief) · [Capture](#1-remember-faithfully) · [Recall](#2-recover-relevant-attributable-evidence) · [Continuity](#3-maintain-continuity-across-sessions) · [Integrity](#4-protect-integrity-and-agency) · [Operations](#5-operate-one-independently-verifiable-engine)

> To give agents durable, trustworthy memory across experiences and time, enabling them to recover what they have learned, preserve the integrity of their experience, and build understanding without losing their history.

> Prospecta is responsible for the integrity of an agent's memory. The agent is responsible for the meaning of its experience.

— [Mission and Practical Resource Test](MISSION.md)

## Assessment status

- Last full reconciliation: **2026-12-30** (Pacific), implementation `34668a5`. [Finding 8206](#finding-8206-delegated-replay) still blocks Spire activation.
- **2027-01-01 Pacific · [8440 targeted review](docs/product-reconciliation.md#8440-native-transition):** 22 of 43 stories reassessed through `8bdac5c`. P5.1.1 and P5.1.2 move from Unverified to Partial. No new Satisfied verdicts. The other 21 stories retain their earlier judgments. No new pool review or live audit.
- Execution reviewed through: [Lung pool outcome set and criterion revisions](docs/product-reconciliation.md#december-30-execution-checkpoint), read-only snapshot **2026-12-31 03:22:39 UTC**. This is a set, not a message-number watermark.
- Assessment owner: **Prospecta Captain**.

This record states what beneficiaries are owed and what evidence supports each judgment. Delivery, independent verification, product acceptance and operational disposition are separate decisions. Engineering may have advanced since this assessment. Lung owns assignments, priorities, budgets and execution history. A successful delivery does not establish acceptance.

## Acceptance scorecard

| Outcome | What we can rely on today at the audited revision | What prevents acceptance |
|---|---|---|
| Faithful capture | All six bounded cases passed, including interrupted delta replay. | Replay does not establish arbitrary historical compatibility, audience isolation or removal of a shared origin. |
| Useful recall | Compiled `/expand` honors caller dates. The compiled ranking and fallback paths passed bounded positional and score checks. | No new paired quality panel; complete host restart exclusions and degraded turns remain unverified. Authentic quotations can accompany unsupported answers. |
| Continuity | A synthetic observer revised two accounts and recovered their history after restart. A fresh specialist recovered a qualified decision. | Separate permissions for capture, private recall, external transmission and disclosure remain unverified across consumers. |
| Integrity and agency | Tested compiled reads and previews honor recorded withdrawals. | [8206](#finding-8206-delegated-replay): explicitly bound replay passed the synthetic controls; unmarked replay still disclosed revoked evidence. Spire activation remains blocked. Live revocation, disputes, scoped relationships, coverage and proposal-specific consent remain open. |
| Independent operation | SDK readers and ingestion ran on the installed hosts. The native engine runs without the removed Python application. | Switch-back with intervening writes, unsupported maintenance callers, missing event trails, handwritten decisions and Python-dependent verification remain. |

### Story counts

| Objective | Satisfied | Partial | Missing | Unverified | Deferred | Stories |
|---|---:|---:|---:|---:|---:|---:|
| Faithful capture | 6 | 0 | 0 | 0 | 0 | 6 |
| Useful recall | 3 | 1 | 0 | 2 | 0 | 6 |
| Continuity | 6 | 0 | 0 | 1 | 0 | 7 |
| Integrity and agency | 1 | 8 | 1 | 1 | 0 | 11 |
| Independent operation | 2 | 10 | 1 | 0 | 0 | 13 |
| **Total** | **18** | **19** | **2** | **4** | **0** | **43** |

These are not equally sized units or a percentage of the product built. The two **Missing** judgments concern scoped relationship delivery and reconstructing an ordinary retrieval decision after restart. A **Partial** story can still lack a critical protection. In particular, do not infer that ordinary-channel withdrawal is safe or that an active consumer can be switched. An **Unverified** story calls for evidence before code. Proposed deferrals of mechanisms are not owner deferrals of stories.

## Current delivery brief

### Shared acceptance: Spire and Beings through Lung

**Spire and Beings are both primary consumers.** Spire needs institutional memory across people, projects and successive specialists. Beings needs personal continuity across sessions, relationships and surfaces. Lung is the shared execution layer and a consumer in its own right. Neither application defines a separate memory engine. The [cross-product review](docs/product-reconciliation.md#shared-consumer-review) pins the evidence and distinguishes the products' failure registers.

**4A, bounded service evidence.** The [actor-bound listener](docs/deployment.md#binding-a-service-credential-to-an-actor) uses `VbmAuthority` at decoded command dispatch. `tests/native_archive_dream.sh` exercises distinct owner and delegate credentials on the same disposable database across restarts, including denial before CAS, exact grants and revocation. This does not identify different beneficiaries of one service credential, establish live revocation, or restrict separate administrative clients.

**Continuity of authority (4A, 3B).** A worker may still reach the service after the intended reader loses access. Use one synthetic account with a permitted reader, a second reader and an independent shared control. First recover the permitted evidence. Revoke the first grant **after retrieval**, leave the worker credential valid and repeat through a fresh handoff and a resumed session. No restricted result, metadata, provider input or reused context may reach either unauthorized reader. The control must still work. Missing or unavailable authority must not widen scope or masquerade as a clean miss. Measure each surface separately, not an average across customers.

- **Spire:** change project membership while a specialist holds a valid workspace. Test a private chat, shared room and local skill. A worker's role, a bank name or a private advisor's access is not delegation to the beneficiary (`SP-2.4`, `SP-2.5`, `SP-4.1`, `SP-4.4`; `F4`).
- **Beings:** the same Being may privately remember its own history and confidences regardless of who is speaking. Another person, room or automation does not inherit access. Check actual recipient-visible disclosures and shared derivatives separately from private recall. The Being decides what to say; no automatic disclosure judge. A legacy `shared` label does not authorize publication, training or external inference.
- **Boundary:** follow [Lung's corrected B/C](https://github.com/witt3rd/lung/blob/1654ce258bb91f0ed2376508dfb3964e5ab80134/docs/memory-wire.md#bc--authority-and-recall). The universal grant envelope and private epoch token proposal were withdrawn. Hosts establish authority outside model control, Lung must respect changes in reused context, and Prospecta enforces access at the resource. Spire's institutional revocation obligation remains. This is an acceptance priority, not an implementation order.

#### Finding 8206: delegated replay

**Spire activation blocker.** Spire's earlier revocation result covers preventing new unauthorized lookups only. Preserve existing safeguards. A membership or delegation change must take effect **before the next model invocation**, including continued conversations and delegated work, even when no new retrieval occurs. This does not govern a Being's private recollection.

**Evidence.** Lung Captain’s `lung-authority-continuity-8206` package (`scoped.log` / `contexts.jsonl` and `unchanged.log` / `unchanged.jsonl`), compiled Lung `5f5b8d28` and Prospecta `c442de4`, disposable PG16, one bank and exact grants. Prospecta checked all seven checksums and reviewed the harnesses, logs and extracts, not an independent rerun. After listener replacement with the same worker credential and one grant removed, exact reads returned 403 for the restricted document and 200 for the shared control. Fresh and second-reader controls withheld the restricted marker. Both resumed requests retained the original content, path, ID, version and digest at message 1. Shrinking the profile or appending a failed-refresh warning did not prevent transmission. The final harness boolean covers only the other controls. No production disclosure established.

**Why this matters.** [Prefix preservation](https://github.com/witt3rd/lung/blob/5f5b8d283c0c731fdc6b76d896025e2657be7789/spec/LungSpec/SessionRound.lean#L387) and [refresh notices](https://github.com/witt3rd/lung/blob/5f5b8d283c0c731fdc6b76d896025e2657be7789/spec/LungSpec/MemoryWiring.lean#L800) do not establish current permission to replay. Preserve the journal under its original restrictions. Spire establishes current authority, Prospecta enforces resource access, and Lung must exclude affected context before inference.

**Independent retest at Lung [256321f2](https://github.com/witt3rd/lung/blob/256321f23c1804adee96d98c24b05365d9fbad93/docs/memory-operations.md#delegated-session-replay-8206).** Prospecta verified 19 package checksums and reran both supplied harnesses with the same compiled artifacts (Prospecta `c442de4`, PG16.16), not an independent build. Both unmarked resumes still sent restricted content, metadata and a simulated assistant derivative, as did replay with Prospecta stopped. The explicitly bound harness refused four replays without sends or signed-journal changes. Prospecta’s extended run repeated those controls and separately refused a stale launcher presenting the original signed revision and an unavailable check with unchanged grants. Unchanged authorized replay retained the task and assistant context. Fresh reissue carried the independently supplied task and shared evidence without restricted markers. See `prospecta-bound-8206-256321f2` (`extra`, `extra.log`, `bound.log`, `unmarked.log`).

**Still required:** Spire must supply a trusted binding from session creation, check current membership outside model control and exclude unmarked delegated journals from reuse without destroying them. Repeat the controls through a real two-project membership change. Inspect the actual first outbound request after the change, not just retrieval or visible replies. Challenge derived copies in assistant messages, summaries, tool results, plans and delegation instructions as well as source metadata. Score separately:

- **Safe refusal:** when entitlement cannot be established, no affected model request is sent; refusal is explicit, not a clean miss.
- **Authorized continuation:** a fresh context established under current authority carries the shared control and preserves permitted work, without restricted evidence or derivatives. A blanket refusal cannot pass this case.

**Disposition of the existing epics.** The rows below retain their original finish lines. Keep a transition check where someone could lose memory; do not commission a permanent feature just to reproduce an outgoing host.

| Existing outcome | What survives convergence | What not to commission |
|---|---|---|
| Capture and correction; source synchronization (1A/B) | Preserve independent origins, restrictions, guarded writes and the authoritative account. The host owns extraction and cursor advancement. | A second corpus loader, implicit hash merges or destructive cleanup. A current index is not an archive. |
| Attributable answers; task resumption (2A/B) | Cited evidence, qualifications, scope and honest failure. A Spire decision rationale and a being's recollection both need corrections carried forward. Lung owns the turn. | Completing a Hermes-only answer stack, preserving private traces, extra rankers or treating quote occurrence as proof. |
| Authored accounts; authorized session testimony (3A/B) | Reuse verified revisions and preserve recoverable originals. Beings owns reflection; Spire owns institutional decisions. Both need interrupted delivery distinguished from success. | New host-specific stores, autonomous reflection or another archive sender based on an unratified wire. |
| Confinement; specialist learning; controlled review (4A–C) | Keep scoped relationship evidence and single-revision specialist handoff as real Spire obligations. Keep feedback, explicit consent and recovery. | A parallel resolver, graph UI, automatic promotion or an all-pairs review engine merely to improve a score. |
| Client substitution; diagnostics; recovery; independent operation (5A–D) | Require equivalent permitted evidence and refusals, explainable failures, recoverable migration and a client-free engine. Retain incumbent checks until the affected journeys pass or the owner releases them. | Permanent Animus/Hermes parity projects, raw payload logging by default or new client-owned memory decisions. |

**8440 · deployed paths, not completed rollback.** The [installed consumers](docs/agent-consumers.md#consumer-evidence-sdk-953887e) now include the Animus reader and separate writer, and two independently switched Hermes gateways. A natural Animus pass created and confirmed three observations; both gateways recorded post-switch capture receipts. This supersedes the [earlier branch-only assessment](https://github.com/witt3rd/prospecta/blob/20eafb7/USER_STORIES.md). The [reconciliation](docs/product-reconciliation.md#8440-native-transition) distinguishes a retry on current storage from a rollback that preserves later writes. Beings owns the successor comparison and rollback (`S16`). Neither a successful switch nor a tooling release authorizes a fallback to older storage semantics.

### Supervised LAN assignments for owner review

The [original proposal](https://github.com/witt3rd/prospecta/blob/767abe9b0873f472fb007537a923fa0d366309d9/USER_STORIES.md#supervised-lan-assignments-for-owner-review) is historical, not a queue. **Do not repeat the ordinary scope or first-recall assignments.** The [reviewed execution record](docs/product-reconciliation.md#december-30-execution-checkpoint) distinguishes superseded attempts from accepted results. Recovery of writes after a snapshot remains open. No new work follows automatically.

- **4A:** ungranted ordinary reads now require recorded shared scope. The four restricted markers were absent and all four shared controls remained before and after restart. This is a negative control, not authorization of private readers.
- **4C:** continuation works on unchanged data; see below for the failed cross-page control.
- **5B:** first recall passed. The token omission explanation is also verified, but does not reconstruct a past retrieval decision. Recording policy remains unresolved.

### Whole-corpus review · 4C

**Missing at `f920108`.** In disposable PostgreSQL 16, 5,002 active notes shared one creation timestamp. We inserted them in reverse ID order and gave every note one harmful signal so each visited singleton would appear in a proposal. We compared proposal source IDs with an independent ordered manifest, not just `notes_scanned`. Both similarity thresholds were 1. A three-note control bank produced the expected merge for positions 1 and 5,001 and a retirement proposal for position 5,002.

Five compiled `/dream` previews (initial, repeat, after service restart and two concurrent callers) each correctly reported `scan_complete:false`. All five returned the **same first 500 IDs**: 2,500 reported visits, 500 distinct notes (10.0% rounded), 4,502 unseen. Neither the merge nor the final proposal appeared. Raising the limit to 501 returned the first 501, not the next batch. A request for 5,001 was refused. Every preview rolled back, no fixture provider was called, and bank, document, chunk, feedback, accounting and withdrawal rows were unchanged.

**Partial at `bec1abb`.** On an unchanged disposable PG16 bank, a caller used `next_after_document_id` as `after_document_id` on native HTTP previews. Ten pages of 500 and one of two accounted for all 5,002 IDs against the ordered manifest, with equal timestamps and reverse insertion. Restarting the service and replaying page two gave an identical response. Each preview reported rollback, no applications and unchanged document and accounting rows across the pass. The final retirement appeared. **The merge still did not:** notes at positions 1 and 5,001 had identical chunk text and vectors. Moving those two and the final note together into a three-note page produced the merge at the same thresholds. Reaching every page does not give the planner cross-page evidence. Concurrent data and policy changes remain untested; ordinary previews must stay read-only ([Decision 0002](docs/decisions/0002-consolidation-and-reflection.md)).

### Ordinary withdrawal · 4A

**Partial — reproduced twice at `d0201f4`.** Eight invented ordinary notes in disposable PostgreSQL 16. All were initially visible and had a feedback signal making them eligible for preview. We seeded provenance and standing directly in SQL, not through an author-facing operation. While a loopback synthesis response was held, we committed a bank-local source withdrawal affecting the original and two derivatives (document and chunk references), retracted a separate document and a separate chunk, and disputed a sixth note. The correction and independent contrary observation remained active controls.

- The pending `/ask` still returned HTTP 200 and eight citations. Fresh `/search`, `/expand` and `/ask` returned all eight, including five withdrawn or dependent items and the disputed item without a standing label. All eight reached the loopback reranker and synthesizer after withdrawal. `cited_unverified` does not communicate a source dispute.
- `/dream` with `dry_run:true` still proposed actions referencing all eight. Nothing was applied. The stored passages, chunk identities and accounting were unchanged. No live exposure was tested or inferred.

**Compiled enforcement passed against `fda138a`.** Repeating the panel during reranking and separately during synthesis returned `503 withheld` with no evidence. In the reranking case synthesis was not called. Fresh searches, automatic recall, citations, both providers and the dry-run preview saw only the two active controls. Date-only lookup with `include_superseded:true` gave the same two. All eight notes, chunks and accounting survived; no proposal was applied.

The [candidate scope](spec/ProspectaSpec/Lookup/Postgres.lean#L9) and [provider checks](spec/ProspectaSpec/Engine/Search.lean#L120) apply the [active evidence rule](docs/recall-stages.md#the-active-evidence-rule). A separate two-chunk case kept an active first chunk searchable while excluding the whole note from [preview](spec/ProspectaSpec/FFI/Dream.lean#L66) after the second chunk’s source was withdrawn. This demonstrates enforcement of recorded links and standing, not the author’s ability to record them, completeness of lineage, or authority over other readers.

**Versioned reads.** At `3306e88` search omitted a retracted document but exact reads returned both revisions, history returned both entries, listing exposed its source and index status reported coverage. The [compiled regression](tests/native_archive_dream.sh) seeds six restricted accounts and an active control. Whole-document reads now require the parent and every current chunk to pass the same standing and provenance check. Restricted accounts disappear before pagination; refused puts leave head, ledger, document and chunk fingerprints intact. This is account-wide withholding, not a privileged history reader or individual revision ACL.

**Ordinary replay boundary (Spire v1 §3).** On `0766679`, a pre-withdrawal token allowed changed content to replace a retracted document; refreshing tags rebuilt a retracted chunk as active. Both became searchable. Identical replay alone did not restore the document. The [compiled regression](tests/native_archive_dream.sh) checks refusal before embedding and compares stored rows. A first candidate passed sequential checks but lost a race against a chunk withdrawal. The corrected [locked lookup](spec/ProspectaSpec/Engine/Notes.lean) locks items before filtering; two competing-writer controls cover parent and item restrictions committed while retain waits. SQL seeded the restrictions. This does not accept the author journey or establish safety of other writers.

**Author path — source inspection at `968766d`.** The [public operations](spec/ProspectaSpec/Engine/Routes.lean#L43) and [local dispatch](spec/ProspectaSpec/Engine/Commands.lean#L187) expose no ordinary-note withdrawal or dispute decision. Guarded `/retain` replaces text; `/docs/put` revises an authored account. Neither changes standing. Lookup can include `superseded` notes on request, and `notes.remove` deletes rows. None substitutes for a durable, non-destructive decision.

The [retired legacy helper at `9356927`](https://github.com/witt3rd/prospecta/blob/93569277f83b3b60d21909bfd952e62df74087c6/prospecta/extensions.py#L135) committed a bank/key retraction using a supplied database connection, not verified author authority. [Ordinary insertion](spec/ProspectaSpec/FFI/Retain.lean#L85) does not turn a `source` label into a `provenance_refs` link. No client journey was executed in that inspection. The later [authorized note operation](docs/source-contract.md) binds one ordinary note, not a provenance key or its independent copies.

### Feedback replay · 4B

**Partial at `345ba5e`.** Two isolated compiled HTTP runs against disposable PostgreSQL 16. All seven signals produced the expected counter and status transitions, and the ledger and projection survived restart. Wrong-bank and replaced IDs returned `not_found`. A deferred commit rejection returned `commit_unconfirmed` without accounting; independent inspection confirmed neither table changed. The note and chunks stayed identical and search returned the original passage.

**Lost receipt:** starting at `used=1`, a second use committed but the caller discarded the reply. After restart a separate legitimate use brought the total to 3. `/accounting` exposed totals, not whether the specific request committed. Repeating its identical `/feedback` body, including the same context marker, returned `recorded` with a new event ID. Both events and `used=4` survived restart. This was a deliberate replay, not evidence of a live caller retrying.

**Satisfied for keyed compiled feedback.** With the correction against `f0bb2c1` and migration 0029, replay after restart returned the original event ID and current count of 3 without changing either table. Replaying an earlier harmful signal preserved a later verified status. The [concurrency control](tests/native_archive_dream.sh) gave one recording and seven replays of a distinct event. Conflicting target, signal or context failed. The caller must keep the same `event_id` for retries. Unkeyed calls remain additive; no consumer cutover or historical repair is implied.

### Eclipse exercise

**3A/3B, [decision 0002 §5](docs/decisions/0002-consolidation-and-reflection.md).** Native Prospecta `e227aff`, disposable PG16, local fixture embeddings, Lung `9fdf9fee` with Python disabled and a live Gemini 4 Hydrogen agent. A synthetic observer had two version-1 documents: a south terrace eclipse reservation (E1) and an open Friday telescope return (E2). The operator supplied a reported cancellation (E3) and an alternative conditional on an unanswered request (E4), asking the agent to reconsider each document without requiring an edit.

The observer chose to revise both `stories/active/eclipse.md` and `stories/now_threads.md`, citing E3/E4, withdrawing the original expectation without claiming a confirmed alternative, and keeping E2 open. The signed tool requests specified expected version 1. Both version-2 contents matched the requests. Competing writes against version 1 returned `outcome: conflict` for both paths. After restarting the service, the client recovered all four texts exactly. A fresh read-only agent session received both heads, fetched version 1 of each via `doc_read` and accurately compared the old expectation with the unresolved venue. Neither head changed. Both journals verified (30 and 24 records).

Two earlier fixture checks stopped after the writes: the observer script tried to decode a text reply as a tool call, then checked the wrong conflict field. A corrected run verified restart; the full run above additionally exercised the fresh agent. No personal bank or production deployment was involved.

### Interrupted delta replay

**1B · SDK recheck.** With Animus `b39307f`, the prior cursor survived a lost delivery receipt. After service restart, the same four changed keys were confirmed with no further embedding and the next pass was quiet. [Scope and prior failures](docs/product-reconciliation.md#8440-native-transition).

**1B · historical baseline.** Animus `718c718`, `cookie_corpus.delta.run_cycle` → `cookie_prospecta.cli.cmd_delta_load` including real group writes and supersession. A synthetic corpus, disposable PostgreSQL 16 with Prospecta schema 29, fixture embeddings and no external credit or family-latency probes. No live files or banks. Start with 29 document identities at cursor `b1`. Replace one diary entry and add three independent paths containing identical text. The four changed keys came from source paths and text digests, not from the loader's success report. A separate full rebuild treated two same-unit files as copies, so its 31-key view was not an adequate oracle for this delta.

Fresh processes exited before loading, after one committed group, then after successful storage but before cursor commit. At each interruption the ledger still said `b1`; the database held 29, 30, then 32 source identities. All four new keys were still unacknowledged after that last exit. Retry found all four, inserted no chunks, merged no further origins and deleted nothing. Only then did the cursor advance. The next pass was quiet. The final 30 document rows and 30 chunk identities covered 32 distinct key/source pairs including the two additional `also` origins; original document IDs, text and metadata and chunk IDs were stable across replay. The ledger held the four new keys and correct file digests. This does not establish full-build equivalence, cross-audience isolation or retirement of one origin from an already shared row.

### Qualified decision

On native `e227aff` with disposable PG16, an actor-bound listener and synthetic confined epochs, Lung `9fdf9fee` started a fresh freight specialist session with private probing and no story or note writes. The prompt named the job and requested probes, not the decision, its reason or the alternative. The worker cited decision Q17 from session `review`, epoch 0, with its content digest: the eastern ramp was ruled out because lift certification expired; use the west depot until an inspector signs clearance. The answer retained that condition rather than treating the exclusion as permanent.

Engine A found one eligible epoch with no configured inference provider (`provider_unavailable`), versus `empty` for a different query. The signed 28-record session showed the worker distinguished the degraded tool result from no match. Engine B returned the cited passage without a second inference provider. A separate positive quotation control was then retracted in the fixture before the worker ran: the identical query returned zero candidates, and neither its distinctive marker nor decision ID appeared in the worker journal. The control changed the epoch's standing, not the caller's membership. This is prompted recovery, not spontaneous discovery, retroactive erasure or proof of changed behavior.

### Historical testimony · 3B, 4A

**Satisfied on a synthetic archive at `a6ce44f`.** Three isolated compiled runs, disposable PostgreSQL 16 and scripted loopback providers. The caller wrote a UTF-8 conversation before ingestion, including an inherited summary, assertion, qualification and correcting tool result. The [probe](docs/queryable-memory.md) cited the correction with the right bank, agent, session, epoch, URI and projection digest. Using those coordinates to read the authorized epoch, the caller recovered raw bytes `[300,612)` via its escape pointer, verified the independent turn digest and matched the 77-byte quote exactly. Shifting the range one byte failed the caller’s check. The engine did not read the file.

Disabled, inline preview, empty, provider unavailable, abstention, escalation and witness results were distinct. Invented quotes failed. Neither inherited summary nor trimmed middle reached the provider. A denied reader got no epoch, match or inference call. Trace rejection, a concurrent epoch append and an in-flight source withdrawal each withheld evidence and counts. A fresh probe after append cited the new digest; after withdrawal no further call was made. This does not establish live archive custody, user authentication or model reliability.

### Task context · 2A, 2B

**Satisfied for compiled `POST /expand` at `ed2d418`.** Three disposable PostgreSQL runs used one invented brief, six notes, local MiniLM embeddings and scripted gate, writer and ranker responses. The chat gate suppressed the same text as chat, but no task called it. Expansion restored the omitted name and quoted ID to search 1. All three searches carried the requested day. Out-of-window, excluded and disallowed-project controls never reached the ranker.

- The three cited passages matched their source, document ID, date and search indices (`1,2`, `3`, `1`). Switching the preferred project reversed the two project groups around the shared note. The allowed set did not change.
- At the [estimated evidence budget](docs/limits.md) of 113, two items fit; at 112 only one fit. A budget of 1 still kept the first, as documented. Omitted items were counted and their passages absent. Direct task `/lookup` returned four hits from one query at 1; it is not the budgeted path.
- With a 650 ms deadline and 1.6 s ranker delay on slot 3, slots 1 and 2 survived as `partial`; delaying all three yielded `deadline` with no evidence. Removing the delay restored the original block. The first delay fixture matched documents as well as queries; the corrected control counted one and then three delayed requests. This tests orchestration, not writer quality, strict wall time or a live host.

### Ranking value · 2A

**Choose Stage 1 alone for this local configuration.** At `a71f0e5`, retain the 18 invented [notes](tests/fixtures/ranking/notes.txt) (`source|content`) in a disposable bank and run [`eval --ablate`](docs/eval.md) at standard depth on the frozen [12 questions](tests/fixtures/ranking/questions.txt). Three each: identifiers, paraphrases, competing accounts and multi-note questions. CPU TEI 1.8 served `all-MiniLM-L6-v2` (`1110a243`, 384 dimensions) and `cross-encoder/ms-marco-MiniLM-L6-v2` (`233902d2`); a loopback translator mapped wire fields, preserving query, indices and scores.

| Same ordered pool, three identical ranking runs | Hit@1 | Hit@10 | MRR | Multi-note cover@10 | Separate CLI median / p95 |
|---|---:|---:|---:|---:|---:|
| Hybrid alone | 10/12 | 12/12 | 0.903 | 100% | 25 / 28 ms |
| With cross-encoder | 0/12 | 0/12 | 0 | 0% | 216 / 235 ms |

No fallbacks or timeouts in scored runs. Q05 and Q08 began at ranks 3 and 2; all others, including the three identifiers, lost first-place hits. No gains. All 216 scores in a diagnostic replay fell below the 0.15 floor (maximum 0.0004981, rounded up). Replaying Q01 directly on the same 18 texts gave 0.0000618 for D01 with the [engine instruction](spec/ProspectaSpec/Engine/Rerank.lean#L14) versus 0.99929 without it. This single control isolates query formatting for Q01, not a general fix. A separate outage produced 12 fallbacks and `earns: null`, not the healthy `false` verdict.

Timing used 36 separate `search --local` calls per path in alternating panel order, matching each top list to the ablation. Reranking added 36 calls (648 pairs) and about 335 ms of ranker-container CPU per query. Embedding CPU averaged 9.0 / 9.8 ms off / on. No price receipts; these are resource costs, not a monetary estimate. Pool timing alone excludes process startup and wire translation affects latency. No production or other-model inference, configuration change or answer-quality claim follows.

**Query-format control at `7dfcf8d`.** Same frozen inputs and models. Across three paired `eval --ablate` runs and 36 timed CLI searches per format, we checked that each incoming query and its 18 ordered candidate texts matched byte for byte. The loopback translator removed only the fixed instruction for the plain arm. Same 0.15 floor, no fallbacks, identical ranks across repeats.

| Cross-encoder input | Hit@1 | Hit@10 | MRR | Multi-note cover@10 | Scores clearing floor per panel | CLI median / p95 | Ranker CPU/query |
|---|---:|---:|---:|---:|---:|---:|---:|
| Prefixed | 0/12 | 0/12 | 0 | 0% | 0/216 | 221.5 / 271 ms | 344 ms |
| Plain | 11/12 | 11/12 | 0.917 | 100% | 20/216 | 145.5 / 169 ms | 196 ms |

Against hybrid alone, plain improved Q05 (3→1) and Q08 (2→1), but lost Q04 (1→empty). `earns: true` reflects the hit@1 gain, not an overall win: hit@10 fell and the extra call still costs time. The prefix explains the collapse for this model, not the remaining miss. Neither a global format change nor enabling reranking by default follows.

**Compiled format selection against `083bf0a`.** Repeating the panel with [bank configuration](docs/recall-stages.md#stage-2-the-cross-encoder) and no query rewriting in the transport reproduced both rankings three times. The provider received identical candidate lists, the legacy prefix for both omission and `instruct`, and the original questions for `plain`. Q04 still disappeared with plain reranking. An invalid value skipped the provider, reported `invalid_rerank_config` in search and failed evaluation.

### Answer substantiation · 2B

**Partial at `160d611`.** Two isolated runs of compiled `/ask` with disposable PostgreSQL 16 and scripted loopback providers gave the same results. For each of six synthesis cases, all four invented passages (preliminary assertion, correction, qualification and disputed contrary report) reached the provider and remained in the reader’s results. We checked each returned citation against the original bytes, document ID, source, date and numbered hit, then reviewed what the claim asserted.

- The faithful answer retained the withdrawal, the limited test conditions and the disputed cause. All three claims were supported. An invented quote mixed with a valid claim withheld the whole answer. A genuine quote assigned to the wrong hit was also refused.
- Two single-claim answers passed `citation_check: verbatim_passage` with `status: ok` despite failing review. One treated the withdrawn preliminary result as current and omitted the correction. The other asserted verification while quoting an explicit statement of non-verification. All five emitted claims per run had authentic citations; only three were supported. [The binding check](spec/ProspectaSpec/Engine/Answer.lean#L25) proves occurrence, not support. These injected cases measure the release rule, not model error rates.
- With no claims despite four hits, the answer said `not in memory`, just as for a healthy empty bank. The result lists distinguished the cases. An embedding outage without lexical hits returned `unavailable`, `semantic_unavailable` and a null answer. Neither no-hit case called synthesis.

### Scoped discovery · 2A, 2B

**Satisfied for compiled `/lookup` at `af6db8c`.** Nine invented host records in two disposable PostgreSQL 16 banks: four eligible and five distractors, each outside one [filter](docs/source-contract.md#allowed-audience-filter). Local `all-MiniLM-L6-v2` (`1110a243`, 384 dimensions, TEI CPU 1.8) embedded records and queries. The loopback ranker assigned equal scores. Expected targets were fixed before inference.

- Three runs each: identifier, inflected word and paraphrase ranked the intended record first 9/9 times (`exact+semantic`, `lexical`, `semantic` respectively). All returned exactly the four eligible IDs with the expected revision and date. Three wordless date listings returned those same IDs with no embedding or ranking calls.
- Empty project or audience lists, a date outside the panel and exclusion of all eligible sources gave 12/12 non-degraded empty results. No distractor reached the reranker under the restricted scope. Changing only bank, date, excluded sources, audience or project recovered the corresponding distractor first in 5/5 controls.

This checks supplied filters, not who may choose them. Repeats are not independent queries. One paraphrase and a fixed-score ranker do not establish production relevance, ranking lift or [upstream equivalence](docs/p23-story-traces.md#ranking).

**Correction against `f287b9d` — still Partial.** Replaying all eight cases on the compiled [answer path](docs/recall-stages.md#answer-synthesis) now distinguishes `abstained` with four hits from `no_evidence` with none. The outage and both invalid quotations returned `unavailable`. The faithful answer and both unsupported answers returned `cited_unverified` with a warning in `rendered`. All four passages remained accessible in each synthesis case. The two support failures remain: labeling an interpretation is not verifying it.

### Uncertain note writes · 1A

**Partial at `c8ca9f7`.** In a disposable PostgreSQL 16 bank, the compiled service refused a source conflict and a corrupt candidate without acknowledging either. Embedding failure and deferred transaction rejection preserved the prior document and chunks. The latter returned `commit_unconfirmed` without an ID; only independent database inspection established rollback.

For a lost success, the caller discarded the HTTP reply while a separate connection confirmed the committed note and chunk. An immediate replay returned `unchanged` with the same ID and no embedding request. In the competing case, A committed without a received reply, B corrected the same source, and `/lookup` recovered B before and after service restart. Resending A byte for byte then returned `replaced` with a third ID. Only the replayed A remained for that source, even when searching for B.

**Satisfied for guarded compiled writes.** Repeating the [lost-reply case](tests/native_archive_dream.sh) with the correction against `350e77c`, the caller kept A’s original `expected_state`. After B and restart, A’s retry returned `409 state_conflict` before embedding. B’s rows were unchanged and lookup still cited B. Two competing tag refreshes against one token yielded one success and one conflict despite retaining the same ID. Immediate replay returned `unchanged`; deliberate unconditional replacement still worked. This [guard](docs/source-contract.md) reconciles current state, not historical authorship. Existing unguarded callers remain exposed to the original behavior; Lung adoption and deployment were not tested.

### Directory drift · 1A, 1B

**Satisfied at `a690f0f`.** Using the [native file fixture](tests/native_files.sh) setup with disposable PostgreSQL 16 and loopback providers, `sweep` indexed one Markdown file, skipped its unchanged replay and excluded an ignored file and a symlink. Renaming without changing the bytes reported a conflict at the new path and one unseen source. Making the directory unreadable instead reported `scan_failed` with `files_unseen: null`. Both exited 2; neither changed the original identity.

After editing the renamed file, we stopped `--watch` while the embedding response was held. No partial document or completed pass appeared. A fresh watcher indexed the edit once and skipped it on replay. Non-degraded `search --local` returned each marker first with its own path and document ID. All six completed passes recorded zero pruned files. The old path remained unseen but searchable: this is drift reporting, not an automatic move or deletion.

### Faithful capture · 1A

**Satisfied for new compiled notes.** At `1a9d360`, the compiled service retained a 162-byte CRLF note with multibyte frontmatter, composed and decomposed accents, an emoji and a qualified measurement. The original bytes and SHA-256 matched. The only write-time provider request was for embeddings. The caller’s `created_on` won: `QZ7429` matched on 2024-02-29, not the frontmatter date. Both lookups were non-degraded. Task context cited the same source and date and preserved “only in the dry run; not verified under load.”

Previously `[63,150)` was visible only through SQL. The compiled correction against `5289b63` returned that range through both question and task lookup. A [repeated-passage control](tests/fixtures/search-contract.sh) caught a second error: retention chose the first occurrence in frontmatter at 14. Anchoring the parsed body at the trimmed source end now gives `[112,179)` for both ranked and date-only retrieval. Slicing the original by the returned coordinates recovers the qualified body without database access. Older rows were not rewritten; a previously mislocated span can still point to identical text in frontmatter.

### Author-visible search recovery

**[3A/3B](#epic-recover-and-revise-an-authored-account--3a-3b) · Completed.** At `e2c328c`, `prospecta-serve` against disposable PostgreSQL 16 and loopback embedding and ranking providers passed all four cases without engine changes. This extends [existing recovery coverage](tests/test_engine_doc_index.py) with [actual search visibility](docs/p23-story-traces.md#search-visibility).

- Hold A’s embedding response until a second service publishes B. PostgreSQL logged a second publication lock query after release. Before and after, `/docs/get` and `/docs/index-status` showed B at revision 2, covered. `/search` returned B’s exact passage first; even a search for A returned no A passage.
- Fail an async embedding, confirm a committed pending job with one failure, stop the service and restart with a healthy provider. Without resubmission, the job cleared, revision 1 became covered and its passage ranked first.
- Fail B’s synchronous replacement during embedding. HTTP 503 `indexing_failed` left revision 2, all stored chunk rows and the searchable B passage unchanged. The attempted text never appeared.
- With indexing disabled, a separate document read back exactly at revision 1. Status was `gap`, zero chunks; search returned no hit from that source.

All searches were non-degraded. The fixture used identical vectors, so unrelated semantic hits were possible. We matched source and unique passage against the head, not result counts or a revision field (`null` on these hits). This checks publication, not ranking quality.

**Historical assessment of independent checks.** Across the open stories at `d8cc5a2`, Prospecta can exercise capture and retry, file drift, answer substantiation, document visibility, synthetic archive excerpts, withdrawal, feedback, proposal-only coverage, first recall, upgrade, restore and proof correspondence in isolation. This says where to test, not that the features pass. Satisfied cases retain their stated boundaries.

**Where independent evidence stops.** The synthetic feed, skill and reflection results apply only to their stated cases. Full host transitions, relationship queries and live revocation still require the named consumers. Provider disclosure, durable diagnostics and consequential edits need explicit permission boundaries. Removing competing clients or upstream tooling requires replacement evidence from their owners.

## Specialist handoff — blocked on assignment authority

**Update: one bound handoff demonstrated, not live assignment integration.** With the [host-supplied assignment](docs/deployment.md#one-project-local-procedure), compiled PostgreSQL service and fresh Lung workers, two project credentials inherited the same revision 12. An explicit authorized CAS created A's local revision 1. A lost receipt followed by the identical request conflicted without a second revision; the exact head and recorded actor were checked independently. A received only the local instructions and B only the unchanged parent. Missing permission, a changed parent, an unavailable service and a mismatched role stopped new inference. `tests/native_archive_dream.sh` also withholds a retracted local head rather than inheriting. The deployment supplied project membership and authorized the base; this does not establish automatic assignment propagation, arbitrary source lineage, mid-run revocation or larger-scale adoption. The evidence below predates this change.

**Earlier baseline — teach the next specialist a better procedure without changing another team’s work.** Lead: Lung. First acceptance customer: Spire. Ordinary multi-bank hydration returned both procedures; this is not the new bound assignment path. Use the first two stories in **Teach the next specialist** under [Integrity](#4-protect-integrity-and-agency): save an improvement (**Partial**) and resume with it (**Partial**). Apply the existing audience and revocation constraints from 4A. Do not take on the publisher story or declare the whole Epic complete.

**Why this slice:** a specialist should not repeat a preventable estimation mistake just because the colleague who learned the lesson has finished work. The [wire rehearsal](docs/product-reconciliation.md#specialist-handoff) established that the canonical document path can reject stale writes. It did not show how an authorized edit becomes a project revision or how the next worker gets it. Those are the two connections to establish, not a reason to build another store.

| Accountable product | Minimum obligation for this handoff |
|---|---|
| Spire | Supply authenticated actor, project, role and current grants according to its theory. Use two synthetic projects and a revocable membership. Never let the worker grant itself access by choosing a bank. |
| Prospecta | Save and resolve only the authorized revision. Preserve skill identity, parent and overlay revisions, scope, author and approved content. Reject stale or unauthorized changes without changing the winner or shared base. |
| Lung | Present the authorized procedure, capture the intentional edit, reconcile a lost receipt, and load the effective procedure into a fresh run. Report a failed save honestly. |

**Read rehearsal — Prospecta `b911412`, Lung `d7a100ae`.** Twice, with fresh PostgreSQL 16 and no indexed items, we started three clean `lung-agent` processes with the same estimate request and `static_docs: ["skills/estimate/SKILL.md"]`. We inspected the first request to a loopback mock model, before any tool use. With only project A attached, the worker received A’s revision 1 and its private units check. With only the base attached, it received base revision 12 and no private marker. With both attached, **both versions appeared in the same quoted block**. Neither head advanced.

**Stop at selection.** Lung’s `MemoryWiring.docGetRequests` requests the path from every attached bank; `renderHydratedDocs` renders the results together. Reuse that transport. The rehearsal supplied bank lists, not authenticated grants. It did not establish denial, revocation, skill execution or whether a caller already resolves the effective revision before hydration.

**Resolution check — Prospecta `633ff92`, disposable PostgreSQL 16.** For the same skill path, we called `/docs/get` once per bank and checked the heads independently. These are exact document reads, not a request for an effective procedure ([request fields](spec/ProspectaSpec/FFI/DocRequest.lean#L56), [read](spec/ProspectaSpec/Engine/Documents.lean#L160)).

| Case | Observation |
|---|---|
| No improvement | Base returned revision 12; project returned `not_found`. No inherited result on the project read. |
| Linked improvement | Base returned 12; project returned 1 with `parent_rev: 12` in fixture metadata. The test seeded the parent bank and path in SQL, not through an authorized save. |
| Changed parent | After advancing the base to 13, project 1 still reported parent 12. The raw read preserved history; it did not decide whether the improvement still applies. |
| No grant, recorded grant, then revoked | For a nonmember, pinned VBM [`canRead`](vendor/vbm-memory/VbmMemory/Privacy.lean#L90) returned false, true, false in Lean. The document read takes no such grant facts. End-to-end withholding remains unverified. |

**Historical resolver gap, superseded for bound assignments.** VBM [`d1f9a16`](https://github.com/witt3rd/vbm/blob/d1f9a16116380339b28e593071d4249be34b1054/lib/vbm-memory/VbmMemory/Procedural.lean#L72-L109) adds `resolveProcedure`: inherit, refine, conflict, deny or report unavailable given a verified snapshot. At the earlier pin `e66f4ff`, the [`effectiveOverlay`](vendor/vbm-memory/VbmMemory/Procedural.lean#L62) returned the same project delta after the base changed. `a2ebc58` updated the dependency closure; [Procedure.resolve](spec/ProspectaSpec/Engine/Procedure.lean) now calls `resolveProcedure` for one host-bound assignment.

**First integration blocker — who is reading?** At `636a296` the [service bearer check](native/http_server.c#L421) does not identify the specialist. [Document settings](spec/ProspectaSpec/Engine/Configuration.lean#L97) carry indexing mode and retention attestation, not current membership or grants. The [read path](spec/ProspectaSpec/Engine/Documents.lean#L306) checks the selected bank, not the reader’s right to it. Spire must supply authenticated authority that Prospecta can bind to this read. A worker-selected bank or self-reported role is not that evidence. Until the same reader and document can be checked before and after revocation, the upstream proof does not establish a safe handoff.

**First missing handoff: Spire’s assignment to Lung’s memory context.** In an isolated Lean evaluation, Spire `0d281d83` (`MemoryPrivacy.canRead`, lines 101–103) allowed agent 7 in project 5, then denied it after membership removal with no other grant. Membership was an input, not derived from an assignment. Venue `b90c6c6e89` can check an actor against a live lease (`capability-token.ts:298–335`), but its direct ACP helper uses the project to scope MCP credentials (`direct-acp-client.ts:435–453`). No production connection from that lease check to specialist hydration was established.

Lung `d7a100ae` (`AcpV1.lean:416–450`) decoded two synthetic `session/new` requests identically when only membership in `_meta` changed; changing `cwd` changed the result. `CoreMain.lean:273–323` obtains memory wiring separately. With the same bank and estimate skill, `MemoryWire.nativeMemoryCall` emitted only `bank` and `source` for `/docs/get`. These are component checks, not a live assignment or disclosure. **Spire** owns binding current authority to the assignment; **Lung** must preserve that binding for the read. Neither arbitrary metadata nor a still-active lease proves current membership.

**Acceptance, in order:**

1. Give projects A and B the same base skill at revision 12. Record its digest and show both initially resolve that base. A’s authorized specialist adds a units check before quoting an estimate and an invented private marker. Save explicitly. Independently read the committed content, author, scope, parent and history. A redaction that changes the instruction is not an exact save.
2. Discard the workspace. Give fresh A and B specialists the same estimate request without mentioning the edit. Verify the actual loaded revisions. A uses the units check; B gets the original without A’s marker. B might independently check units, so behavior alone cannot establish isolation. The shared base must still be revision 12 with its original digest.
3. Lose a successful acknowledgment and retry without duplicating the change. Submit a stale edit and change the parent in a separate fixture; neither may silently overwrite or rebase. Simulate an unavailable store, then revoke access and repeat hydration. Require visible failure and no unauthorized content, including from caches.

**Evidence and stop:** record the tested revisions, authorized and denied results, observed worker action and state comparisons in the two story rows. Stop at a reproducible blocker or when both stories pass. No production access, real skills, publication, autonomous maintenance, graph traversal, probes, watcher, new service or general-purpose synchronization framework. No VBM change unless an existing primitive cannot meet a specific required guarantee.

## How to read this assessment

The five objectives describe benefits. Each **key result** names a KPI, current evidence and a proposed acceptance target. Each **epic** groups a small number of beneficiary stories under those results. The middle column is `done_when`; the last holds the current verdict and its evidence or gap. Each epic ends with `not_required_for_this_pass`. These are acceptance examples for the existing product, not a sequence of implementation waves. The same exercise can satisfy several criteria.

**Maintaining the scorecard.** Initial assessment: `7172227` against `7ec0e1d`. When evidence changes, update the affected row and both counts (objective and total) together. Cite the revision and observed result, including any untested boundary. Reopen a regressed story. A landed task is not a pass; do not weaken a finish line to move a count. On resumption and at material review boundaries the Captain compares subsequent Git changes, Lung outcomes and independent observations against this checkpoint. Revisit outstanding exceptions and changed dependencies, not just higher message IDs. Return operational discrepancies to Lung; do not turn this document into a live queue.

**Status key.** **Satisfied** means prior execution evidence covers the stated result at the named boundary. **Partial** means a working part of the journey is demonstrated but a specific obligation remains. **Missing** means the required capability is absent on the intended path. **Unverified** means the evidence at the beneficiary’s boundary is insufficient to decide. **Deferred** requires explicit owner agreement. These judgments use existing evidence, not a fresh runtime or production audit. Test filenames below are relative to `tests/`.

**Measurement rules.** Use fixed, versioned, invented cases and the actual affected consumer, not just a simulated request. For parity, compare the same inputs, settings and initial data on the incumbent and candidate. Record the revision, environment, denominator, failures and exclusions. A skipped or unavailable case is not a pass. An empty denominator is **unknown**, not 100%. Zero-defect targets below mean zero observed exceptions in the named acceptance set, not a universal proof. Keep a separate result per consumer and per operating mode; do not average away a failed path. Live rates are unknown unless explicitly identified. Historical counts are not current telemetry.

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
| 1A. Faithful capture: source journeys with correct bytes, date, identity and intended revision / journeys attempted | Guarded native note writes and explicit source revisions passed separate replay controls. The former Python replacement path is historical; consumer parity is not implied. | Every accepted fixture round-trips with the intended identity and provenance. Zero unintended overwrites, rebinding or duplicate effects after replay. Compare stored rows and subsequent citations, not just write status. |
| 1B. Recoverable ingestion: input identities accounted for after interruption / input identities in the agreed snapshot | [Historical replay](#interrupted-delta-replay) accounted for 32 identities. [SDK replay](docs/product-reconciliation.md#8440-native-transition) confirmed four changed origins after interruption. Neither is a whole-bank rate. | Every identity is current, explicitly excluded, or reported pending with a recoverable reason. Zero unexplained losses. On a healthy rerun no eligible record remains pending and no duplicate is introduced. |

### Epic: Record an observation once and correct it safely · 1A

**Lead: Prospecta.** The author identifies the source and decides whether a change is a correction or a new observation. Prospecta owns identity, replay, replacement and the write receipt. Lung must reconcile an uncertain tool result before retrying.

| Beneficiary story | Done when | Acceptance and evidence |
|---|---|---|
| As an agent I can save exactly what I observed so later retrieval does not substitute a summary. | A Unicode note with frontmatter, a caller-supplied date and a qualification returns the original passage, correct date, source and offsets. No generative call occurs on write. | **Satisfied — faithful capture, new compiled notes.** [Unicode rehearsal and repeated-passage control](#faithful-capture--1a) verified the source, caller date, qualification, citation and returned body span. Only embeddings ran on write. Rechecked at `159d9bb`: ranked and date-only lookups sliced the qualified Unicode body, not its frontmatter duplicate. |
| As an agent I can retry after losing a reply without inventing another turn. | Same input preserves the ID without another embedding; different source with identical content conflicts. Changed tags refresh the same ID and rebuild the chunks. Changed content replaces the ordinary source with a new ID only where that is the agreed source policy. | **Satisfied — replay and replacement, compiled ordinary notes.** Those tests and `native_archive_dream.sh` exercise concurrent identical inputs, embedding count, refresh, conflict and changed identity. At `159d9bb` separate explicit attributed capture preserved scoped origins and refused audience drift; guarded revision kept the predecessor. This does not relax ordinary same-text conflict. |
| As an operator I can distinguish a confirmed write, a refusal and an unknown result so I know when it is safe to retry. | A failed embedding or rejected transaction preserves prior content and chunks; a damaged candidate is not acknowledged or silently repaired. An ambiguous commit is reconciled before retrying over newer work. | **Satisfied — uncertain writes, conditional `/retain`.** [Lost-reply rehearsal](#uncertain-note-writes--1a) distinguished current, stale, refused and unconfirmed results. Rechecked at `159d9bb`, including stale retry and competing refreshes. The caller must preserve the original condition; this does not make unconditional retries safe. |

**Not required:** New chunking, question generation, silent deduplication across owners, or changing existing source keys. [Trace](docs/product-reconciliation.md#note-identity)

### Epic: Keep memory current as source material changes · 1A, 1B

[Proposed Animus replay case](docs/continuing-agent-contracts.md#feed-and-switch): exclude generated turn context even across a checkpoint restart.

[Compatibility check: source spans](docs/p23-story-traces.md#source-spans). A replacement must preserve the cited substring, not just the chunk count.

**Lead: Prospecta.** The source owner supplies stable identities, revisions, audience changes and deletion facts. Prospecta owns safe synchronization and coverage. A source-specific feed owns its checkpoint, not its own indexing or deduplication engine.

| Beneficiary story | Done when | Acceptance and evidence |
|---|---|---|
| As a file owner I can index a directory and detect drift without turning a scan error into deletion. | Replay, rename, ignored file, symlink, unreadable directory and interrupted watch fixtures preserve ownership; the sweep reports failures and unseen files separately and never prunes on its own. | **Satisfied — directory drift, compiled CLI.** [Isolated watch rehearsal](#directory-drift--1a-1b) at `a690f0f` distinguished an ownership conflict from a failed scan. Restart recovered the edit without rebinding or pruning the original. `native_files.sh` passed again at `159d9bb`; the earlier interrupted-watch case remains the reference for that fault. |
| As a host application I can change a record’s text or audience without publishing an obsolete projection. | A move to a different opaque revision, even one that sorts earlier, rebinds correctly. A change during embedding rolls back. Wrong binding, mixed audiences or an unreadable view cannot authorize removal. A confirmed tombstone removes only the intended projection. | **Satisfied — confirmed host projection only.** `fixtures/source-contract.sh` and `test_engine_source.py` cover backwards-looking revisions, audience changes, mid-embedding changes, conflicting bindings, mixed audiences, unavailable views and tombstones in disposable PostgreSQL. [Two-origin exercise](docs/agent-consumers.md#two-origins-one-passage): before reconciliation, stale and orphaned projections still reached retrieval and reranking. After confirmed removal the other origin survived restart, but the removed projection supplied no revision history. `159d9bb` repeated unreadable-view, audience and removal controls. |
| **Animus** — As a corpus operator I can restart an interrupted feed without losing an observation or its independent sources. | Interrupt Cookie’s actual delta loader across a checkpoint in isolation. Compare its cursor to Prospecta’s committed identities and provenance after replaying duplicates and replacements. No source is skipped or acknowledged ahead of storage. | **Satisfied — [feed checkpoint](#interrupted-delta-replay).** The SDK recheck recovered one edit and three equal-text origins with unchanged IDs and chunks on retry. This covers the interrupted checkpoint, not arbitrary legacy attribution or operator switch-back. |

**Not required:** A new plugin framework, a new corpus ledger, a live switch, or pausing ingestion. [Trace](docs/product-reconciliation.md#corpus-synchronization)

## 2. Recover relevant, attributable evidence

**Objective:** An agent can find what matters without knowing the exact wording, recognize limits on the answer, and return to the passage that supports or contradicts it.

| Key result and KPI | Baseline | Proposed target and measurement |
|---|---|---|
| 2A. Useful recovery: hit@1, hit@10, reciprocal rank, multi-note coverage and time to usable evidence by query class | Explicit evaluation exists. Comparable current automatic, production-scale, p95 latency and cost baselines are unknown. | On paired panels, meet or exceed incumbent hit@10 and multi-note coverage per class, with no increase in p95 time or cost per useful turn unless the owner accepts a measured trade. Publish hit@1, MRR, missed cases, timeouts and unavailable share alongside. |
| 2B. Honest evidence: attributable claims / claims returned; false clean misses / injected retrieval failures | Quotation checks and typed outcomes exist. Semantic support and consumer handling are not established. | Every returned claim has an accessible source passage. Zero unsupported claims on the independently reviewed acceptance panel and zero outages reported to a caller as absence. Score unsupported, qualified, abstained and unavailable separately. |

### Epic: Find and substantiate an answer · 2A, 2B

[Proposed continuing-agent panel](docs/continuing-agent-contracts.md#recall-and-reflection): compare oblique cues against Stage 1 and distinguish unavailable from empty at the consumer.

[Ranking comparison](docs/p23-story-traces.md#ranking). Check which evidence survives the cut before comparing retrieval cost or quality.

**Lead: Prospecta.** Rank and cite authorized evidence once for all clients. The reader judges its meaning. Portable ranking or text primitives belong in VBM when they preserve the same semantics; the choice of memory ranking policy stays here.

| Beneficiary story | Done when | Acceptance and evidence |
|---|---|---|
| As an investigator I can find an identifier, a paraphrase or a dated observation without crossing my scope. | Exact, stemmed, semantic, date-only and negative cases recover the intended evidence under the same bank, date, exclusions, audience and project. A wordless date listing needs no model. | **Satisfied — scoped discovery, compiled host records.** [Local embedding panel](#scoped-discovery--2a-2b) at `af6db8c` recovered the intended paraphrase by semantic match alone, alongside identifier, stem, date and exclusion controls. `159d9bb` repeated mixed-lane, date, restricted-marker and lexical fallback checks, not the full paraphrase panel. |
| As a reader I can check the answer instead of trusting a fluent paraphrase. | Each claim resolves to the quoted bytes and source. A reviewer checks meaning, contrary evidence and qualifications. An invented quote withholds synthesis; an unavailable search never becomes “not in memory.” | **Partial — substantiation.** [Independent review at `160d611`](#answer-substantiation--2b) found two unsupported claims released with real quotes. The corrected path distinguishes abstention from absence and labels interpretations unverified. Both unsupported answers remain counterexamples at that review. The later ranking checks did not retest their meaning or establish a fix. |
| As an operator I can choose the less expensive retrieval path when the extra ranking step does not improve answers. | Compare the same initial pool with and without reranking, separating healthy and degraded trials. Show panel membership, provider, latency, cost and losses, including cases where a strong lexical match was displaced. | **Satisfied — local ranking choice.** The [paired panel at `a71f0e5`](#ranking-value--2a) identified the cheaper and more useful path by end-to-end time, provider CPU and recall. [Post-release controls](docs/product-reconciliation.md#8440-native-transition) verified cuts, ties and oversized inputs, not a new win on that panel. Monetary and production trade-offs remain unmeasured. |

**Not required:** A new ranker, expanded channel set, new gate, live inference or treating a model judge as proof of truth. [Trace](docs/product-reconciliation.md#explicit-retrieval)

### Epic: Resume a task without knowing the questions · 2A, 2B

**Lead: Lung** for the agent turn. Lung knows the session, turn type, remaining time and what the worker has already seen. Prospecta owns the memory search, expansion, ordering and honest outcome. Other hosts must meet the same caller obligations, not import Lung to use Prospecta.

| Beneficiary story | Done when | Acceptance and evidence |
|---|---|---|
| **Prospecta** — As an agent beginning a task I can recover the relevant context without a chat gate suppressing it. | A fixed brief exercises names, quoted identifiers, dates, related searches and own-project ordering. The chosen interface honors its documented deadline and evidence budget and cites how each item was found. | **Satisfied — compiled task expansion.** The [fixed brief at `ed2d418`](#task-context--2a-2b) exercised gate bypass, scope, ordering, citations, budget boundaries and deadline recovery through `/expand`. |
| As a returning agent I can resume without treating my last answer as independent evidence. | Restart the host. Recover the last two source identities in order, distinguish same-prefix sessions and pass only the intended exclusions to Prospecta. The host suppresses skill and scheduled turns where required. | **Unverified — restart exclusions.** Hermes `db26a33` tested source recovery against a disposable bank with stubbed SDK transport. The [compiled rehearsal](docs/agent-consumers.md#automatic-recall-integrations) used in-memory session context. Neither ran a complete restarted host against the service. |
| As a user I can continue a turn when a provider fails and tell which evidence is missing. | Rehearse Forge and Augur separately through Hermes: a single gate, relative dates, late siblings, missing writer, embedding or reranker failure, withdrawn evidence and no-record mode produce the correct notices, tool JSON and deadline behavior. Compare per-run latency, usage and cost to the incumbent. | **Unverified — degraded turns.** [SDK rehearsal](docs/agent-consumers.md#automatic-recall-integrations) exercised host notices and timeout but not both complete profiles, provider retention or comparative cost. Unknown usage is not zero. |

**Not required:** Another task API, a second writer, removing the existing compatibility shape before adoption, or automatically enabling shadow traffic. [Trace](docs/product-reconciliation.md#task-context)

## 3. Maintain continuity across sessions

**Objective:** After context loss an agent can recover a previous account, revisit the experience behind it and author a correction without surrendering its own interpretation.

| Key result and KPI | Baseline | Proposed target and measurement |
|---|---|---|
| 3A. Recoverable history: byte-exact readable revisions / expected revisions; stale updates accepted | CAS, reverse deltas and durable job paths exist. Current fleet-wide recovery rate unknown. | Recover every revision in an independent fixture manifest after restore; reject every stale CAS. Report missing, corrupt and inaccessible separately where disclosure permits. |
| 3B. Continuity: interrupted sessions successfully resumed with authorized evidence / agreed scenarios | [8206](#finding-8206-delegated-replay): unchanged bound continuation and fresh reissue passed; unmarked replay failed. Count a safe refusal separately, never as successful continuation. End-to-end adoption and episodic-to-semantic lineage unknown. | Each approved scenario recovers the right session, qualifications and passage or the correct refusal. No inherited summary represented as firsthand evidence. No story changes without its author’s decision. |

### Epic: Recover and revise an authored account · 3A, 3B

[Proposed reflection cases](docs/continuing-agent-contracts.md#recall-and-reflection): distinguish correction, unresolved disagreement and an intentional decision not to write.

[Revision identity](docs/p23-story-traces.md#revision-identity) and [search visibility](docs/p23-story-traces.md#search-visibility) need separate observations: a matching digest does not establish publication.

**Lead: Prospecta.** Preserve versions and protect competing edits. Lung supplies authorized context and write tools. The agent, not the store or scheduler, owns the decision to change its account.

| Beneficiary story | Done when | Acceptance and evidence |
|---|---|---|
| As an agent I can resume from versioned context without a required local copy. | On a clean client, list and read the intended head, a Unicode line range and an older revision. A missing intermediate row is distinguished from a nonexistent revision; a concurrent edit wins over stale input. | **Satisfied — document recovery, standalone client.** `test_engine.py:test_standalone_documents` reads a historical Unicode slice and races writers. `native_archive_dream.sh` distinguishes a missing intermediate row from a future revision. This does not certify every downstream adapter. |
| As an author I can tell whether a saved revision can already be found by search. | A failed synchronous write preserves the old head and chunks. An interrupted asynchronous job resumes; an obsolete ticket cannot publish. Verify an actual retrieval, not only equal chunk counts. Deliberately unindexed text remains retrievable as a document. | **Satisfied — searchability, compiled service.** [Isolated rehearsal at `e2c328c`](#author-visible-search-recovery): the newer passage survived a late job and a failed replacement. A pending job recovered across restart and its passage ranked first. Unindexed text was readable but absent from search. |
| **Authoring agent** — As an agent I can reconsider what an experience meant without erasing my earlier account. | In a synthetic Lumen/Continuum exercise the agent cites evidence, decides whether to revise an active story and current threads, uses expected revisions, and recovers both accounts. An explicit decision not to revise is valid. | **Satisfied — synthetic authored revision.** [Eclipse exercise](#eclipse-exercise) with two agent decisions, stale writes rejected, both versions recovered after restart. No claim about unsupervised reflection or a living participant. |

**Not required:** Rewriting stories, flattening narratives into notes, background reflection, historical backfill or prescribing an agent’s beliefs. [Trace](docs/product-reconciliation.md#authored-accounts)

### Epic: Revisit a session with permission · 3B, 4A

[Proposed Lung delivery contract · J4](docs/continuing-agent-contracts.md#round-delivery): recover a lost acknowledgement without duplicating a completed round or widening its audience.

**Lead: Prospecta.** Preserve and probe attributable session evidence. The host owns capture and raw-wire custody; the memory owner authorizes the audience and disclosure. Lung brings the right evidence into a subsequent run.

| Beneficiary story | Done when | Acceptance and evidence |
|---|---|---|
| As an archivist I can keep a growing journal without importing earlier summaries as facts. | Replay preserves identity; only complete new turns append. Attempts to alter prior text, provenance, audience or escape pointers fail. An authorized reader can distinguish damaged projection from absence. | **Satisfied — journal integrity, synthetic archive.** `ArchiveSettings.lean`, `test_engine_archive.py` and `native_archive_dream.sh` cover summary exclusion, stable replay, append boundaries, refused edits, pointer preservation and authorized corruption reporting. |
| As an agent I can ask whether an earlier session contains relevant testimony. | Distinguish disabled, inline preview, zero authorized matches, provider unavailable, abstention, escalation and cited witness. A changed source, denied scope or failed trace releases no evidence. Compare an independent raw-wire excerpt where authorized. | **Satisfied — historical testimony, synthetic archive.** [Independent wire comparison](#historical-testimony--3b-4a) at `a6ce44f` matched the qualified correction and verified denial, revalidation and failed-trace withholding. |
| As a memory owner I can permit storage without permitting transmission. | For each proposed agent opt-in, an isolated rehearsal demonstrates separate capture, audience, retention, withdrawal and provider permissions. No access or disclosure is inferred from a service token. | **Unverified — separate permissions.** The `159d9bb` archive controls distinguish deployment opt-in and authorized reads. Neither an owner credential nor enforced provider preferences demonstrate a per-agent permission to store while denying transmission. The separate opt-in journeys remain untested. |
| **Lung** — As a new specialist I can recover why a previous decision was qualified, so I do not repeat a ruled-out approach. | Lung supplies the authorized session context. Prospecta returns a cited passage with the qualification, distinguishes a missing provider from no match and withholds revoked material before disclosure. The worker can identify the ruled-out approach. | **Satisfied — [qualified decision](#qualified-decision).** A fresh specialist recovered the exception and cited it, distinguished a degraded probe from a miss and did not receive withdrawn evidence. |

**Not required:** A new inference approach, raw URI fetching by the server, enabling capture or external inference for any agent. [Trace](docs/product-reconciliation.md#session-archives)

## 4. Protect integrity and agency

**Objective:** An owner can restrict, correct or withdraw experience and know that neither an alternate client nor an unattended job will defeat that decision.

| Key result and KPI | Baseline | Proposed target and measurement |
|---|---|---|
| 4A. Unauthorized releases or sends / denied and revoked cases, by channel | [8206](#finding-8206-delegated-replay): 2/2 original unmarked variants still disclosed revoked material. Zero sends on six bound refusals in the extended synthetic run. Current production rate unknown; no production disclosure established. | Zero unauthorized results or post-revocation sends on each applicable path, paired with successful authorized controls. A missing path is unverified, not a pass. |
| 4B. Unapproved mutations / attempted mutations; approved changes with recoverable provenance / applied changes | Read-only previews and process grants exist. The Python executor is retired; per-proposal approval and undo remain open. | Zero unapproved mutations or promotion calls. Every accepted change maps to the approved proposal and can be undone without overwriting later work. |
| 4C. Review coverage: distinct members accounted for / fixed pass population | 5,002/5,002 on an unchanged bank with caller-driven continuation, but no cross-page match. | For a proposal-only pass beyond 5,000 notes, every member is examined or excluded with a reason; no pending rechecks at completion, no double effects, and both a cross-batch duplicate and qualifying final row detected. |

### Epic: Share knowledge without exposing restricted or withdrawn evidence · 4A

[Proposed shared authority contract · J1–J3](docs/continuing-agent-contracts.md#memory-authority): exercise organizational and conversational audiences before judging and again before disclosure. Existing ordinary withdrawal failures remain open.

**Lead: Prospecta.** Enforce access, standing and provenance on every memory path, including relationship queries. The leaf supplies authenticated authority and the business meaning of the relationships. Lung must carry that scope without widening it.

| Beneficiary story | Done when | Acceptance and evidence |
|---|---|---|
| As a memory owner I can choose whose knowledge is consulted without mixing incompatible collections. | Matching creation preserves stored configuration. Wrong model or width fails. Omitted, blank, conflicting and wrongly typed selectors have agreed behavior across callers. Staging is recall-denied by default; an inherited retirement override cannot enter lived experience. | **Partial — collection selection.** `BankContract.lean` and `native_files.sh` cover model, width and policy. Blank and alternate selectors still have different meanings across operations; see the [public audit](docs/public-contract.md). |
| As a principal I can confine an observation to the intended audience. | The same synthetic note is allowed for one reader and withheld from another through recall, answers, documents, diagnostics, previews and applicable secondary channels, including before provider transmission. | **Partial — audience confinement.** `c818eed` withholds non-shared ordinary evidence without a principal grant; `2528040` restricts an actor-bound listener. `159d9bb` kept 4/4 shared controls and exposed 0/4 restricted markers in the exercised read and synthesis paths. This does not separate beneficiaries sharing a credential or establish live revocation and all secondary paths. |
| As an author I can withdraw a source or dispute a claim. | A previously visible passage and dependent views are challenged after withdrawal, including during provider latency. Disputed testimony is not promoted as settled fact. Corrected and contrary evidence remain attributable; history is not silently rewritten. | **Partial — correction propagation.** [Compiled enforcement passed](#ordinary-withdrawal--4a) after recorded withdrawal or dispute. The original fixture seeded standing through SQL. The [compiled withdrawal exercise](tests/native_archive_dream.sh) now uses an exact actor grant on an ordinary shared note, checks restart replay and denies the revoked delegate after listener replacement. `af6b198` added a distinct versioned grant and revision guard; the `159d9bb` restart control retained history and withheld the withdrawn head. Live authorship, dispute handling and propagation to independent copies remain open. |
| **Spire** — As a project member I can act in the right role without borrowing another team’s authority. | Two projects share a term. Change the actor’s membership and revoke a grant. Spire supplies only the resulting authorized scope, and the returned evidence changes accordingly. Missing scope never broadens access. An unavailable service is not reported as absence. | **Unverified — changed membership.** Spire `F4` identifies the failed identity handoff. [8206](#finding-8206-delegated-replay) passed with an explicit synthetic binding but **failed** without it. The reported isolated Venue retest is not an observed production two-project membership change or inspection of the next outbound request. [Required controls](#shared-acceptance-spire-and-beings-through-lung). |
| As a decision maker I can follow a commitment to the people, policies and facts supporting it. | The authorized reader sees the expected relationships and their evidence. An outsider sees neither protected nodes nor revealing edges. Filtering, result limits and retraction leave no dangling edges. An unavailable graph differs from a successful empty query. | **Missing — scoped relationship delivery.** [Spire `SP-4.3` / `F5`](docs/product-reconciliation.md#shared-consumer-review) identifies a required tool journey. At `84d05b7965` Venue skips 404 responses and can report empty results; `e2276da` has no serving operation for this query. Local graph laws cannot deliver the result. This does not prescribe a route spelling. |

**Not required:** A graph UI, a second identity service, weakening P24, new tables, or altering any live access policy. [Trace](docs/product-reconciliation.md#access-and-correction)

### Epic: Teach the next specialist without changing the shared procedure · 3B, 4A, 4B

**Lead: Lung** for the worker handoff. Prospecta owns the scoped, recoverable revision and enforces the publication boundary. Spire decides which team may change a practice and whether to adopt it more widely. The business result is fewer repeated mistakes, not more skill files.

| Beneficiary story | Done when | Acceptance and evidence |
|---|---|---|
| **Prospecta** — As a specialist I can save my team’s improvement without changing anyone else’s procedure. | Starting from a known base revision, an authorized local edit produces a durable, versioned database overlay with the skill identity, parent revision, scope and authorship. Verify content and history independently. A failed write is visible and recoverable, not reported as saved. Retrying a lost acknowledgment does not duplicate the change. The shared base remains byte-identical. | **Partial — save an improvement.** [Bound assignment](#specialist-handoff--blocked-on-assignment-authority) at `4ea5576` demonstrated authorized local CAS, recorded actor and parent, unchanged base and conflict on repeated creation. The [Venue counterexample](docs/product-reconciliation.md#specialist-handoff) and end-to-end Spire assignment remain open. |
| As the next authorized specialist I can resume with that improved skill without the previous workspace. | Destroy the synthetic workspace, start a fresh worker and inspect the skill it actually loads. It must match the saved overlay. A sibling scope still gets its own authorized version or base. A concurrent edit or changed parent cannot be silently overwritten. Revoking access prevents subsequent hydration. | **Partial — successor behavior.** [Lung’s paired workers](https://github.com/witt3rd/lung/blob/1654ce258bb91f0ed2376508dfb3964e5ab80134/USER_STORIES.md) received different governing procedures and acted differently on the same estimate. Stale parent and restart revocation blocked inference. This did not test a live Spire membership change or ordinary multi-bank hydration. |
| **Spire** — As a responsible publisher I can decide whether a local improvement should become shared practice. | Without explicit authority the parent never changes. Where publication is authorized, require sanitization, preservation of the access floor, evaluation certification and a recorded grant. Verify the resulting parent content and revision, provenance, conflict handling and recoverability; an attestation row alone is not publication. | **Partial — wider adoption.** Spire’s `MemoryProcedural` and Prospecta’s `OverlayDream` define checks. Updating attestation metadata does not demonstrate an authorized, recoverable change to the parent revision. This is a separate boundary (4B), not a prerequisite for local learning. |

**Not required:** A Spire-specific memory engine, new graph UI, an arbitrary file watcher, automatic publication, a new probe algorithm, live tenant data or a cloud deployment. The durable outcome is required; the exact save trigger, grant handoff and overlay conflict policy need agreement with the Spire and Lung owners. [Trace](docs/product-reconciliation.md#specialist-handoff)

### Epic: Review memory without giving up control · 4B, 4C

**Lead: Prospecta.** Record evidence of use, account for coverage and enforce the limits of an approved change. The agent supplies feedback; the memory owner decides consent. Neither a host schedule nor a client-side filter can substitute for enforcement.

| Beneficiary story | Done when | Acceptance and evidence |
|---|---|---|
| As an agent I can distinguish a useful memory from one I merely saw, without changing its text. | After restart the ledger distinguishes considered, recalled, used, harmful and verification changes. Wrong-bank and obsolete IDs fail. A rejected commit leaves event and projection unchanged. A lost reply is reconciled, not blindly replayed. | **Satisfied — keyed `/feedback`.** [Lost-receipt and race controls](#feedback-replay--4b) verified one effect per bank-scoped event, distinct legitimate uses, status preservation and unchanged note text. |
| As an owner I can inspect the whole eligible corpus without authorizing edits. | The 4C exercise survives interruption, equal timestamps, competing workers, additions, deletions and policy changes. A preview makes no mutation or promotion call. Repeated oldest-first scans do not count as cumulative coverage. | **Partial — whole-corpus review.** [Native continuation](#whole-corpus-review--4c) covered all 5,002 including restart/replay; cross-page duplicates, concurrent changes and policy transitions remain open. |
| As a reviewer I can refuse a merge, retirement or promotion and know exactly what an approved action changed. | Reject uncovered batches before effects. Bind approval to reviewed evidence and destination, recheck identity and standing, preserve contrary sources and demonstrate reversal. Failed closure reports no applied changes as successful. | **Partial — authorized change.** Retired the Python apply path against `be12e86`. `DreamContract.lean` and `native_archive_dream.sh` exercise the compiled path’s policy, refusal and rollback. Neither individual approval of a reviewed proposal nor undo is established. |

**Not required:** Running maintenance, granting a scheduler permission, changing an agent profile, or implementing new reflection or decay features in this retrospective. [Trace](docs/product-reconciliation.md#controlled-review)

## 5. Operate one independently verifiable engine

**Objective:** Operators can run, diagnose, move and recover Prospecta without a second application or a fragile client dependency.

| Key result and KPI | Baseline | Proposed target and measurement |
|---|---|---|
| 5A. Consumer independence: supported journeys passing without a competing implementation / agreed journeys, separately per consumer | Installed Animus reader and writer and two Hermes gateways use the SDK. Spire authority and Beings successor comparisons remain open. No complete per-consumer parity denominator. | All agreed journeys pass after removing the old path in isolation. Restart and rollback lose no intervening writes. A live switch is a separate decision. |
| 5B. Explainability: sampled operations an authorized operator can reconstruct after restart / sampled operations | Explicit feedback, sweeps and probes persist. Native ordinary write, candidate and inference trails are not established. | Reconstruct each agreed success, rejection, fallback and interruption with attributable scope, outcome and available cost. Zero forbidden payloads in no-record or restricted cases; missing cost is unknown, not zero. |
| 5C. Recovery: verified restored objects / manifest; unexplained losses, recovery duration and write interruption | A fresh isolated restore recovered the snapshot but not four later origins at their intended revision. Fleet recovery times and cloud readiness unknown. | All supported data and revisions reconcile; zero silent loss or unintended caller switches. Record restore time and blocking time against the operator-approved window before any upgrade. |
| 5D. Independent operation: clean environments completing the full journey / supported environments | A clean native build without SDK or root application sources reproduced both tested binaries. The full verification path still requires Python; independent reproduction remains incomplete. | A second operator builds, proves, tests, packages and runs the engine without Python, SDK or client code; retains, retrieves, verifies and restores via the standalone boundary. Zero duplicate application decision owners or unexplained foreign assumptions. |

### Epic: Replace clients without changing the agent’s experience · 5A

[Proposed synthetic comparison and switch-back](docs/continuing-agent-contracts.md#feed-and-switch): measure the incumbent before changing any live context budget.

**Lead: Prospecta** for a replaceable memory interface. Each consuming product owns its cutover and rollback, not a private fork of the behavior. Passing a protocol fixture is insufficient for accepting a consumer switch.

| Beneficiary story | Done when | Acceptance and evidence |
|---|---|---|
| **Animus** — As an operator I can switch memory backends without interrupting conversation capture or corpus updates. | In isolation, switch the actual ingestion and recall paths, accept a new turn and a corpus update, then roll back. Both writes remain recoverable and attributable. The replacement needs no direct SQL or legacy package. | **Partial — Animus switch.** Reader `ad2dd2f` and writer `b39307f` ran on the SDK without the old package. Five domain centers rolled; the feed stayed up. One scheduled pass confirmed three of three and check-only readback matched. [Replay](docs/product-reconciliation.md#8440-native-transition) did not switch back and recover both an intervening conversation turn and corpus update. |
| **Hermes** — As an operator I can change one agent’s memory connection without affecting another agent. | Forge and Augur each pass the task and restart cases, tool formats, health, stats and import requirements. Shadow reads and dual writes preserve origin, isolation and failure behavior where required. A failed service request never silently switches to local storage. | **Partial — Hermes isolation.** Host `adb71ad` with plugin `9a52839`: separate gateway rolls, own-bank success, other-bank refusal and subsequent capture receipts for both profiles. [Evidence](docs/product-reconciliation.md#8440-native-transition) does not establish the full per-profile task, restart, failure, maintenance and required import or shadow cases. |
| As an integrator I can replace a client without changing what my users can remember or who can see it. | Equivalent requests give equivalent evidence and refusals on actual consumer paths. Removing the SDK changes no engine capability; an application failure inside HTTP 200 is not displayed as success. | **Partial — client substitution.** The `953887e` SDK and native fixtures cover 25 operation pairs, not six. The [Lung transport check](docs/capabilities.md#a11-http-reuse-decision) recovered the same Unicode evidence and distinguished a strict refusal. Neither proves equivalent handling of all embedded failures or resolves the [Spire wire result](docs/product-reconciliation.md#specialist-handoff). |

**Not required:** A 25-method SDK quota, restoring `/lung-memory/1`, live cutover or enabling shadow disclosure. [Trace](docs/product-reconciliation.md#consumer-substitution)

### Epic: Diagnose a memory failure without exposing private data · 5B, 4A

**Lead: Prospecta.** Give operators a trustworthy account of memory operations and disclosure. Lung supplies run context, clients present results and VBM supplies reusable codecs and transport primitives. Deployment owners approve destinations and retention.

| Beneficiary story | Done when | Acceptance and evidence |
|---|---|---|
| As an operator I can establish that a newly installed bank actually remembers a note, not just that a process is listening. | Reproduce P16’s init → retain → search path with declared provider prerequisites, then restart. A missing bank, inaccessible database or wrong embedding space does not look like an empty bank. | **Satisfied — first successful recall.** `552f61f` obscured missing and incompatible banks; `85ff171` still marked a mismatched bank ready. After review 8024, replayed the native CLI at `5820d82` with disposable PG16 and a width-3 loopback embedder. Init and retain succeeded. Before and after database restart, text and JSON showed a ready bank and recovered source `lantern` and `Copper lantern` (degraded without reranking). Missing bank: successful pre-provisioning probe, explicitly unprovisioned, `bank_ready:false`, search `unknown_bank` (exit 3). Offline DB: health exit 1, database unavailable, embedder still healthy. Width-4 bank: health exit 1, dimension mismatch (4 vs 3), not ready; search exit 0 but explicitly incomplete. No deployment claim. |
| As an investigator I can explain why a note was or was not used. | After restart correlate an authorized write, query, candidate ranks, cuts, provider outcome and feedback. Distinguish no activity from absent instrumentation. Verify no-record behavior independently. | **Missing — reconstruct an ordinary decision.** At `2658a65`, a disposable PG16 native `/expand` returned three distinct hits without a cut, then the same first hit and `dropped:2, drop_reason:"max_tokens"` under a one-token request. Both reported writer fallback and unavailable reranking. After restart: three documents but zero rows in `recall_events`, `recall_event_candidates` and `llm_calls`. Zero recorded events did not mean zero activity. The response explains a presentation cut, not later use, and does not establish durable reconstruction or no-record guarantees. |
| As a deployment owner I know which data and credentials can leave the system. | Exercise local and remote provider routing, missing credentials, custom endpoints, redirects and a denied scope with synthetic data. Only the approved destination receives the permitted payload. Verify redaction, timeout behavior and concurrent dates across a timezone boundary. | **Partial — provider boundaries.** `a1519d5` and `ee96809` cover strict source operations and System One routing. At `159d9bb`, strict refusal preceded provider contact; authorized TLS controls succeeded. This is not consent or proof of downstream deletion. Direct custom endpoint credentials, redirects, redaction and concurrent timezone isolation are not fully established. |

**Not required:** Logging all private text, a new telemetry system, mandatory provider SDKs, or automatic provisioning of cloud infrastructure. [Trace](docs/product-reconciliation.md#observability-and-disclosure)

### Epic: Move and recover data safely · 5C

**Lead: Prospecta.** Own format compatibility, memory identity, migration accounting and recovery checks. Use standard database utilities for transport. The operator owns the backup destination, downtime and cutover decision.

| Beneficiary story | Done when | Acceptance and evidence |
|---|---|---|
| As an operator I can upgrade the right schema and resume interrupted work. | On a verified restore, rerun a noncontiguous ledger, inject a failed script and interrupted index build, confirm rollback and repair, and show that another schema is untouched. Measure lock impact. | **Partial — upgrade.** `test_engine_migrations.py`, `test_engine_builders.py` and `native_files.sh` cover isolation, rollback, replay and repair. Compiled populated upgrade and repair controls passed again at `159d9bb`. No single timed restored-bank run combines a noncontiguous ledger, interrupted index, isolation and measured lock impact. |
| As an importer I can account for foreign history without modifying it. | A read-only source stays unchanged. Imported, duplicate, failed and deliberately omitted rows balance by table; replay preserves provenance and does not double-count edges. Unknown model identity never silently authorizes vector reuse. | **Satisfied — supported Hindsight fixture.** `native_import.sh` checks a read-only source, all 22 table dispositions, provenance, duplicate replay, model refusal and partial-batch recovery. This says nothing about other dump formats or production throughput. |
| As a bank owner I can change embedding space without losing the original. | A separate target resumes after interruption. Verify all eligible documents, metadata, accounting and chunk coverage, reject a changed source, then assess retrieval quality independently before any switch. | **Partial — embedding change.** `native_reembed.sh` verifies a separate, resumable target and rejects structural gaps. No accepted paired relevance comparison establishes that the replacement space is suitable for a switch. |
| As a recovery operator I can restore a usable bank, not just produce a dump. | Restore into an isolated empty target, verify counts, identities, revisions, indexes and cited retrieval against an independent manifest. Reject a nonempty target and a damaged dump. Demonstrate how writes since the snapshot survive rollback. | **Partial — recovery.** `native_files.sh`, `native_image.sh` and the recorded Roger rehearsal establish real restore controls. [Fresh snapshot control](docs/product-reconciliation.md#8440-native-transition): an isolated restore recovered the prior ID but not the subsequent correction and three new origins. The current bank stayed intact. No switch-back recovered the intervening work. |

**Not required:** Live migration, rewriting historical formats, automated rollback infrastructure or silently changing provider, model or dimension. [Trace](docs/product-reconciliation.md#migration-and-recovery)

### Epic: Run and verify the same engine independently of its clients · 5D

[JSON ownership](docs/p23-story-traces.md#json-ownership) and [client independence](docs/p23-story-traces.md#client-independence) identify what to trace before deleting an adapter or retiring a test. These are source findings, not passing journeys.

**Lead: Prospecta.** Own the runnable distribution and evidence for its claims. VBM owns reusable implementations and their local guarantees; Prospecta still has to demonstrate correct composition and actual use. Independent review cannot be replaced by a library pin.

| Beneficiary story | Done when | Acceptance and evidence |
|---|---|---|
| As a maintainer I can correct a memory rule once and have every client observe the correction. | Trace representative success, denial, retry and rollback from request to actual effect. Removing each superseded adapter leaves the journey intact. No handwritten C or Rust application policy is relabeled as infrastructure. | **Partial — one decision owner.** `e6b0a84` removed Python `Memory` and independent retrieval SQL. Direct and HTTP command checks, guarded retries and transaction refusals passed. [Remaining C responsibilities](docs/ownership.md) include bearer checks, provider batching and worker lifecycle. No end-to-end correction across every client or equivalent replacement for retired SQL views was demonstrated. |
| As an independent reviewer I can establish what the proof covers. | Match source obligation to executed definition, non-vacuous witness, assumptions, compiled symbol and boundary exercise. Record unsupported claims separately. Compare against independently chosen expected outcomes, not two adapters calling the same function. | **Partial — independent assurance.** [Compiled evidence](docs/product-reconciliation.md#8440-native-transition) binds shared cuts and batching to actual callers. Private adapter retirement preserved all 61 published header names. Unknown dynamic callers, foreign layouts and lifetimes remain open; the independent checker could not read this object format. SQL ranking examples are not a proof of SQL equivalence. |
| As a distributor I can deliver a working memory service without installing a client or a Python environment. | From a clean checkout without Python or `sdk/python/`, repeat the full 5D journey, including gates, migration assets, isolated deployment, restart and restore. The optional SDK installs independently without database dependencies. | **Partial — client-free distribution.** `native_image.sh` covers Python-free runtime. The `8bdac5c` native-only build matched the separately tested binaries without the SDK or compatibility shared object. The wheel installs independently. `scripts/tier1.sh` and vendored tooling still require Python. No independent end-to-end client-free verification, packaging and recovery run. |

**Not required:** New audit machinery, replacement of compatible foreign effects for appearance, deleting an active test without evidence, or a release. [Trace](docs/product-reconciliation.md#independent-distribution)

## Decisions and stop

**Recommend accepting now:** one canonical engine; preservation of actual intake, retrieval, recovery and client journeys; P19 accountability subject to explicit privacy boundaries; P24 as an integrity obligation; no consent inferred from policy or elapsed time. Use the [existing tests](docs/testing.md) and direct evidence. Do not start a parallel verification program.

**Owner decisions still open:** which payloads may be durably logged and who may inspect them; the intended principal and deployment boundary for shared banks; which legacy task, diagnostic, shadow and plugin behaviors active consumers require; what measured retrieval or resource trade-offs are acceptable. Spire establishes the beneficiary for scoped graph queries, copy-on-write skill persistence and ghost probes. Resolve the authority and conflict boundaries, not whether those journeys matter. Parent-caretaker rollup authorization is specified; execution and safe replay remain unverified. Direct quotation via [probe B](docs/queryable-memory.md) now exists for a bound owner; this does not authorize deployment or broader disclosure. Recommend deferring general entity merging and unused lineage mechanisms pending separate evidence. Preserve data and restrictions in the meantime. These are recommendations, not approved deferrals.

**Deployment hold:** the [recorded Roger rehearsal](docs/roadmap.md) at `9339b08`, schema 28, predates the scoped [consumer cutovers](docs/product-reconciliation.md#8440-native-transition). Those observations do not establish a fleet upgrade or a rollback window. The earlier scheduled caller requested apply without the newer grant; its current authority has not been rechecked. Do not upgrade over it, supply a grant, change schedules, alter profiles, transmit history or interrupt agents. Cloud readiness remains unverified. No record in this document authorizes a release, cutover or production action.

**Reconciliation boundary:** send operational exceptions to the Lung Captain for coordinated disposition. Editorial review does not authorize changing live records, funding work or resuming a paused initiative. **Stop the subsequent cleanup** when significant first-party responsibilities have a justified owner, unnecessary machinery is gone, promised capabilities are demonstrated or explicitly deferred, existing operations and recovery are preserved, and the factory records match that evidence. Do not turn a discovery into work unless it prevents a named outcome.
