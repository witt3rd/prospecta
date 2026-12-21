# From mission to an evidence-backed USER_STORIES.md

Start with two independent accounts: **what people need to accomplish** and **what the product lets them accomplish today**. Write the first before inventorying features. Reconcile them in both directions. Otherwise a mature codebase dictates its own requirements, and a clean-sheet redesign quietly loses the workflows people depend on.

The result is an acceptance record, not a queue. A good review can end with no new code, a smaller product, or a decision for the owner. [Copy the outline](#copyable-outline) or see a [living example](../USER_STORIES.md).

**Before using a retrofit to commission work**, read the [second-product retrospective and reconciliation protocol](product-audit-retrospective.md). Two documents written from the same implementation context are not independent accounts. A passing panel is not a beneficiary outcome.

## 1. Establish purpose and authority

Ask a beneficiary to walk through the last real occasion they needed the product. What triggered it? What did they do before, what did they have to double-check afterwards, and what happened when it failed? Ask an operator how they recover. Ask someone affected by the result what must **not** happen. Include people who abandoned the path or use a workaround. Use synthetic examples in the published record.

Collect prior commissions, promises, incidents, observed workarounds, contracts and owner decisions. Give each a locator, date or revision, audience and disposition. Distinguish an explicit obligation from a request, an inference and a historical choice. Do not silently resolve conflicting promises in favor of the most recent code. State who can decide, which users would be affected and what can proceed without that decision.

Draft the [mission](../MISSION.md) in three parts:

- **Purpose:** For whom, in what recurring situation, what becomes possible, and why does it matter? Remove company names, technologies and delivery channels. Does it still distinguish this product from adjacent ones?
- **Promise and limit:** What must survive failure or substitution? What judgment or authority stays with someone else? For example, preserve the evidence and its corrections; do not decide what an agent ought to believe.
- **Resource test:** Compared with today's workaround, who notices the improvement, at what cost in time, money, operations and attention? Could reuse, simplification or stopping deliver it instead?

Test the draft against one important request it admits and one attractive request it excludes. If it admits everything, sharpen the boundary. Mark inferred goals and thresholds as proposals until accepted. When evidence is unavailable, say so; do not invent an interview or a baseline.

## 2. Make the outcomes measurable

| Element | Question it answers | Common mistake |
|---|---|---|
| Objective | What durable benefit should change for the beneficiary? | Naming a subsystem or project. |
| KPI | What repeatable observation tells us how well it works? | Counting merged changes or available endpoints. |
| Key result | From what baseline to what target, for whom, by which review, subject to what guardrail? | Naming a metric without a commitment. |
| Epic | Which related journeys deliver that benefit? | Grouping by frontend, API and database. |
| Story | In which situation can a particular actor achieve what result? | Prescribing a button, table or library. |
| Acceptance case | What observation would distinguish success from an apparently successful failure? | Equating an acknowledgement with the downstream effect. |
| Initiative | Which bounded intervention addresses an evidenced gap now? | Treating every story as new work. |

An OKR is an objective and its key results. A KPI can outlive many review periods. Give results stable IDs; link each epic to the results it helps and each story to an epic. Keep initiatives replaceable. A changed implementation should not normally require rewriting the story.

For each KPI record the unit, eligible population, numerator and denominator or distribution, window, source, collection cost, owner, exclusions and breakdowns. Define how retries, partial results and unavailable cases count. Show raw counts alongside rates. Unknown is not zero; zero eligible cases is not a pass. When the baseline is unknown, identify the first measurement and who will set the target. Separate a fixed acceptance panel from live telemetry. Report individual consumers and failure modes before aggregates.

Pair a benefit with a countermeasure against gaming: faster completion **and** correct output; improved recall **and** no unauthorized disclosure. A prohibited outcome cannot be averaged away. Zero observed violations in a named panel is not a universal guarantee. Story counts describe coverage, not customer impact.

## 3. Write the journeys before the tasks

Walk the timeline from trigger to useful result, then through correction, retry, handoff, replacement and recovery where material. Include the recipient, operator and person who should be denied, not just the initiating user. Group stories by purpose. Split when beneficiaries, authorities or independently observable outcomes differ, not at process boundaries.

Write **As [actor], when [circumstance], I can [observable result] so [benefit].** In `done_when`, give the starting state, action, observable result, adverse case and what must remain unchanged. Name the actual consumer and operating mode in the test, not necessarily in the story. Ask: could the current implementation pass this test while the person still fails? If so, move the observation farther downstream.

End each epic with **not required this pass**. Preserve material qualifiers from the source. A request for reliable recovery does not imply a dashboard, a new framework or automatic rewriting. Conversely, do not delete recovery from the criterion because the current API stops at acknowledgement.

## 4. Audit the inherited system in both directions

Freeze the comparison, not development: record the source revisions for each component, deployed versions if known, configuration, migrations, fixtures and observation date. Identify concurrent work. A merged change, a deployed change and a rehearsed change are different facts.

1. **Need → behavior.** For every promise, start at the real trigger. Follow the client, dispatch, authority check, decision, effect, durable state, response and next reader. Include caches, background jobs, retries, degraded modes and legacy routes where they can change the result. Locate the first point at which evidence stops.
2. **Behavior → need.** Inventory shipped entry points, scripts, scheduled work, flags, direct data access, exports, integrations, support procedures and old formats. For each, name a beneficiary and obligation, or mark it unexplained. Look for callers outside the repository, rarely used recovery paths and contractual retention duties before proposing removal. No local references is not proof of no users.
3. **Challenge the apparent success.** Run a representative success and the failure most likely to look successful. Change one fact at a time: principal, revision, unavailable dependency, lost reply, cold restart. Observe the recipient's result and prohibited side effects. Use disposable state and authorized fixtures. For replacement, compare incumbent and candidate on the same cases and settings against the requirement, not just each other.
4. **Record the evidence.** Keep the story row short. Link a trace containing requirement passage and locator, revision and path/symbol, exercised boundary, expected versus observed behavior, failures, exclusions and next discriminating check. A mock tests the proposed contract; a pin establishes availability; a proof establishes its stated property under its assumptions. None alone establishes that the deployed consumer receives the result.

Use **two independent judgments**. The story verdict describes acceptance: **Satisfied** at the named boundary, **Partial** with a demonstrated subset, **Missing** on the intended path, **Unverified** where evidence cannot decide, or **Deferred** by explicit owner decision. Record a contradicted criterion as a failure in plain language even when the roll-up is Partial. If nothing works as required, mark the required outcome Missing and describe the incorrect behavior. The engineering diagnosis explains why and can have multiple labels:

| Diagnosis | Evidence to seek | Default response |
|---|---|---|
| Missing | Required outcome has no reachable path in the scoped system. | Check existing shared capabilities before building the smallest complete path. |
| Wrong | A concrete input produces the wrong effect, recipient, interpretation or authority. | Preserve the counterexample. Correct the decision at its owner and retest every affected path. |
| Incomplete | A real subset works; a required step, mode or consumer does not. | Finish the first broken handoff, not another parallel subsystem. |
| Unwired or bypassed | A suitable definition exists but the consumer never calls it or takes a fallback. | Connect it and show that changing its result changes the consumer. |
| Duplicate or misplaced | Two owners decide the same rule or a client enforces a shared guarantee. | Compare semantics, choose one owner, migrate callers and remove the competing decision. |
| Over-engineered | A simpler path meets the same obligations with lower measured cost or fewer failure modes. | Demonstrate equivalence, including recovery and scale, before simplifying. File size alone is not evidence. |
| Obsolete or unwanted | No current obligation explains the behavior, or it conflicts with an accepted non-goal. | Check external dependencies, data obligations, transition and rollback. Obtain removal authority. |
| Unknown | Access, observation or a product decision is missing. | Ask one answerable question or run one bounded check. Do not commission a replacement on suspicion. |

A satisfied story can be over-engineered. A missing story can have thousands of lines of supporting code. Keep the verdict and diagnosis separate so neither hides the other.

## 5. Put each guarantee at the lowest valid level

**Push the reusable decision inward; leave the facts and specialization at the edge.** Lowest means the most general owner with enough information and authority to uphold the guarantee. It does not mean the deepest dependency available. Lung and Prospecta have different responsibilities; neither is a general dumping ground for the other.

| Owner | What remains true when the surrounding product changes? | What stays out? |
|---|---|---|
| Lean `Init` / `Std`, then VBM | General algorithms, representations, laws and proofs that make sense without a particular agent, memory bank or business. | Customer roles, product defaults, deployment choices. |
| Prospecta | Durable memory identity, revisions, provenance, visibility, retrieval, correction and recovery even if the agent runtime changes. | Assigning a worker to a business role or judging the meaning of a memory. |
| Lung | Agent execution, authorized context delivery, tool use, lifecycle and receipt handling even if the consuming application changes. | A second memory store or a customer's approval rules. |
| Spire, Co-opt, Loamis or another leaf | Domain facts, vocabulary, entitlement decisions, workflow, human approvals and presentation specific to that product. | Forks of shared algorithms, worker machinery or memory policy. |

Use substitution tests: change customer, then application, then runtime, then storage mechanism. Which rule is unchanged? Which fact must the caller supply? Who can authoritatively validate it? Separate granting authority from enforcing it. A leaf can determine an assignment; the memory service must still prevent unauthorized disclosure before returning data. Client filtering is not enforcement.

Check the standard library, upstream source and registry, actual pins and production callers in that order. Compare units, identity, precision, ordering, limits, error behavior, concurrency and compatibility with stored data. Reuse a compatible contract; extend a missing reusable primitive upstream. A credible second use is reason to design the shared boundary now; a second consumer should not acquire a fork. Do not build a speculative platform for an unnamed future use. Keep the proof that domain facts map to the shared law at the edge. Give one lead responsibility for the complete journey even when several repositories contribute.

## 6. Worked example: the next specialist

Illustrative proposal, **not** a report of measured results or an approved target. Compare the [actual handoff record](../USER_STORIES.md).

- **Mission boundary:** preserve and recover a team's authorized experience. Do not decide who belongs to the team.
- **Objective O1:** a replacement specialist can continue a task without repeating a corrected mistake.
- **KPI:** eligible fresh assignments using the intended procedure revision on the first attempt / all eligible fresh assignments attempted, once per assignment. A retry does not erase a failed first attempt. Record the selected revision and an observable task result, not private content. Report each client separately.
- **KR 1A:** baseline unknown; measure the incumbent first. Proposed for the next release rehearsal: 12/12 fixed authorized cases per client, with no restricted content in 8 denied cases per client. An unavailable case leaves the panel incomplete. This is not a live adoption rate.
- **Epic:** hand a correction to the next authorized worker. **Story:** as a replacement specialist, I can apply my team's approved correction on a fresh run without changing another team's procedure.
- **Done when:** give two teams procedures with the same name but different synthetic instructions. Approve a revision for one team, start fresh workers and observe the resulting actions. Revoke the assignment and repeat. The former worker gets no restricted content; the other team still follows its original procedure.
- **Audit trap:** an exact revision read can pass while automatic selection picks the wrong team. If a trace ends at the read, selection is unverified. If the wrong action is observed, record a counterexample. Do not prescribe a new store without tracing assignment and selection.
- **Ownership:** the leaf attests the assignment and approval; Lung conveys authorized context and starts the worker; Prospecta enforces scoped retrieval and preserves revisions; VBM supplies any reusable decision law. The consuming product lead demonstrates the final action.
- **Not required:** a new editor, global procedure publication or historical backfill. **Stop** if no one can identify the authority for assignment; ask who issues it, when it expires and how revocation reaches a fresh run.

## Copyable outline

Keep the durable mission in `MISSION.md`, the acceptance record in `USER_STORIES.md` and long traces in a linked evidence document. The roadmap constrains implementation; it is not a competing product backlog.

```markdown
# [Product] user stories and acceptance scorecard
[Mission](MISSION.md) · [Evidence](docs/product-reconciliation.md) · [Engineering constraints](docs/roadmap.md)

## Scorecard — [as of revision/date; assessment scope]
| Objective | Demonstrated benefit | Material gap | Satisfied | Partial | Missing | Unverified | Deferred | Total |
|---|---|---|---:|---:|---:|---:|---:|---:|
| O1 … | … | … | … | … | … | … | … | … |
| Total | | | … | … | … | … | … | … |

## Current delivery brief
[Beneficiary and why now] · [story ID / KR] · [first failed or unobserved handoff]
[Lead and contributing owners] · [next real observation] · [stop or decision needed]

## Reading rules
[Verdicts, evidence boundaries, measurement rules, authority and ownership]

## O1 — [benefit]
| KR / KPI definition | Baseline and evidence | Target, window and guardrail | Measurement owner |
|---|---|---|---|
| 1A … | … | … | … |

### Epic — [journey] · 1A · [lead]
| ID and beneficiary story | Done when, including failure case | Verdict, revision, evidence link and gap |
|---|---|---|
| S1 … | … | … |

Not required this pass: …

## Decisions and stop
[Decision, alternatives, consequence, authority, work safe to continue, review trigger]
```

## 7. Review, deliver and maintain

Read across the whole product before prioritizing. First surface dangerous wrong behavior and preservation obligations. Then compare reach, severity, expected improvement, confidence, dependency cost and reversibility. Prefer the smallest change that closes a real journey, including reuse or deletion. If uncertainty changes the choice, measure first. A foundation task needs a named blocked consumer and a follow-through check. Do not count its landing as the consumer outcome.

Have a beneficiary challenge the purpose and finish lines, an operator challenge failure and recovery, and an independent reviewer reproduce a pass and a failure from the citations. Reconcile every promise to a story or explicit exclusion and every material behavior to a need or disposition. Count each story once even when it serves multiple KRs. Update the row, epic notes, objective counts, totals and current brief together. Preserve old evidence with its revision, reopen regressions and distinguish a changed requirement from a newly passing test. Rebase on concurrent changes before publishing.

Stop the audit when every material claim has evidence or a named uncertainty, unresolved tradeoffs have an owner, and the next decision is clear. Stop delivery when the agreed result is observed. Do not create another wave to keep a queue occupied.

### Existing practice to reuse

- [Lung steward practice](../.agents/skills/lung-steward-practice/SKILL.md): mission-to-KR discipline, bounded initiatives and when not to queue work.
- [Lean specification auditor](../.agents/skills/lean4-spec-auditor/SKILL.md): challenge whether the stated property captures the obligation.
- [VBM system auditor](../.agents/skills/vbm-system-auditor/SKILL.md): follow the effect through the running system.
- [Prospecta reconciliation](product-reconciliation.md) and [P23 checks](p23-story-traces.md): examples of separating historical intent, source traces and proposed acceptance evidence.
