# Second-product retrospective: what to change before sharing the audit method

**Status: design input, not a completed audit or a work authorization.** This records the practitioner's account of applying the [Prospecta guide](product-audit.md) to Loamis. No Loamis revision, customer observation, independent formal review or running-system assessment was verified here. Preserve the first-pass mission, stories and reconciliation as a dated baseline. Do not derive autonomous initiatives from that assessment pending independent reconciliation and owner review. This is a recommendation, not an installed Lung control.

## What changed the decision

The reviewer reported that tracing beneficiary need → required outcome → available evidence → demonstrated gap interrupted a cycle of pursuing further allocation mathematics because the next problem was interesting. Existing mathematical work can be valuable without justifying another module. Ask **which decision would be less trustworthy if we stopped here?** If none is identified, stop. If the gap is evidence, investigate it before commissioning implementation.

The reported library example illustrates three independent findings: an allocation capability with proofs and an external exercise; no demonstrated wiring into the intended product (reported absent); no established grower outcome. Do not combine them into a completion percentage. Likewise, mapping 60 historical feature identities to 15 stories reportedly preserved the inventory, not necessarily every obligation. These counts describe the first pass, not targets for another product.

## Reconcile without letting the implementation write the requirements

1. **Preserve the baseline.** Record revisions, decision dates and who has already seen the implementation. Keep the first assessment out of the discovery packet. Retain disagreements and superseded findings rather than overwriting them.
2. **A — beneficiary account.** Use a fresh context with authorized commitments, interviews, observed workarounds, domain evidence, external constraints and owner decisions. Withhold feature inventories, route names, proposed story groups and implementation progress. For mixed sources, excerpt the obligation with its qualifications and locator. Record actor, trigger, intended decision, harm if wrong, evidence needed, authority and non-goals. Freeze the account before comparison.
3. **B — system account.** In a separate context, without A's proposed journeys or verdicts, inventory actual entry points, authorizations, integrations, formal claims, data transformations, background effects, persistence, failures and recovery. Trace consumer to result. Distinguish source, exercised build and observed deployment. Freeze the account with its revisions and observation limits.
4. **C — reconciliation.** Prefer a third reviewer. Compare A and B, then bring back the historical feature map, progress ledger and first-pass stories. Record what each missed. If one reviewer had prior exposure, disclose anchoring risk; call it a separated pass, not independent validation. Never manufacture beneficiary testimony to fill a gap.

Use one row per **material obligation**, allowing many-to-many links:

| Source ID and locator | Beneficiary decision and required distinction | Story / case | Actual reader and revision | Evidence or counterexample | Disposition, owner, open question |
|---|---|---|---|---|---|
| Synthetic F7a | Compare estimates as known on the decision date, not a later revision | S2 / vintage | Not traced | Original and revised fixtures needed | Unverified; domain owner to specify cutoff |
| Synthetic F7b | Distinguish a missing estimate from zero | S2 / absent | Not traced | Withhold a source in the comparison | Unverified; define qualified result |

Split cases when sources, authority, time basis, units, failure consequences or permissible conclusions differ. Split the story when the user decision changes. Check both directions: every obligation has a case or reviewed disposition; every capability has a purpose or an explicit question. Preserve orphaned obligations and unexplained behavior. A complete ID crosswalk is a structural check, not substantive coverage.

## Keep three measurement records

| Record | Example for the same objective | What it cannot establish |
|---|---|---|
| Product outcome KPI | Eligible active farms reconciling without manual repair / all eligible active farms in the month; report unknowns and non-observation separately | Correctness of every position |
| Acceptance measure | Independently reconciled synthetic positions matching the expected amount or justified refusal / fixed cases attempted, with skipped cases listed | Adoption or reduced real-world effort |
| Engineering health | Age of the oldest unprocessed correction and time to recover after interruption | A correct interpretation or useful customer result |

Record population, observation method, privacy authority, baseline, target, window, owner and exclusions separately for each. An unknown live baseline stays unknown. A rehearsal goal can gate release without masquerading as a product outcome KR. Use representative observation for comprehension; a page view does not demonstrate understanding.

## Evidence is a profile, not a ladder

For each consequential claim mark each relevant kind **required or not applicable (why)**, then **supported, contradicted or unknown**, with locator, revision, environment, assumptions and reviewer independence. Keep the story verdict and engineering diagnosis separate. Never total the marks.

| Kind | Question answered |
|---|---|
| Intent | Who authorized the obligation and its scope? |
| Specification | Does the representation preserve the claim and distinctions? |
| Proof | What property follows under which assumptions? |
| Implementation | What executable behavior exists? |
| Integration | Does the intended consumer invoke it with the right inputs? |
| Deployment | Which assessed build and configuration are running? |
| Observation | What actually happened at the relevant boundary? |
| Independent validation | What separate reference or reviewer checked the result, without sharing the same error source? |
| Beneficiary acceptance | Did a representative person accomplish the intended task? |

For a label, a representative usability observation may suffice. For money, identity, privacy, authority or irreversible effects, trace the conclusion below. Invoke the [specification auditor](../.agents/skills/lean4-spec-auditor/SKILL.md) and [system auditor](../.agents/skills/vbm-system-auditor/SKILL.md) where required; record whether either actually ran. A reference to a skill is not a review.

### Synthetic example: what quantity remains available?

- **Claim and authority:** an authorized grower asks what can still be physically committed for one enterprise, crop and season at a stated time. Establish current access to the underlying records. The grower decides whether to sell.
- **Facts and representation:** identify ownership, measured production, physical commitments, deliveries, losses and adjustments, including source, units, effective dates and revision vintage. Pricing is not physical commitment; settlement is not delivery; unknown is not zero.
- **Independent control:** assume 100 owned units, no losses or adjustments, one binding commitment for 40, of which 15 have been delivered. Reconcile 85 physically held less 25 still owed = 60 available. Subtracting the full 40 from 85 counts delivery twice. Compare against an independently prepared ledger, not a second call to the same routine.
- **Challenge:** introduce a duplicate commitment, missing delivery evidence, oversale, stale revision or revoked access separately. Specify in advance when to flag a deficit, qualify or withhold the amount, or deny access. Check the actual reader after correction, including derived views and caches. Observe whether the person can explain the distinction.
- **Report separately:** fidelity of facts to representation, validity of the calculation, support for the economic conclusion, and observed delivery. A conservation proof alone cannot establish ownership or source completeness. A failed reconstruction does not disprove the underlying claim.

A shared domain library such as AgEconomics can own reusable agricultural calculations without deciding which observations a product accepts. Lean/Std or VBM owns general laws; the leaf owns business facts and entitlements; Lung owns delegated execution and Prospecta durable memory. Check authority to share across commercial boundaries as well as technical reuse. Use invented examples only.

## Authority, upkeep and release to execution

| Record | Governs |
|---|---|
| Owner decisions | Approved changes to scope, targets, authority and deferrals |
| `MISSION.md` | Durable purpose, limits and trust obligations |
| `USER_STORIES.md` | Reviewed acceptance contract, evidence boundaries and verdicts |
| Reconciliation and historical sources | Traceability, competing interpretations and preserved prior obligations |
| Lung | Attributable execution history, initiatives and queue state |
| Prospecta | Attributed experience, evidence references and procedures |
| Runtime observations | Behavior actually observed at a named revision and boundary |

A failing observation can reopen a verdict but cannot change the promise. An owner decision can change the promise but cannot turn a failed run into a pass. On conflict, preserve both records, identify the deciding authority and suspend only the affected inference. Before automation, agree on stable IDs, source revision, permitted writers, conflict handling and review of corrections. Do not enable automatic bidirectional updates by default.

**Release criterion for planning:** both accounts and their independence limits are recorded; material obligations have dispositions; consequential claims name missing evidence; the owner has reviewed scope, thresholds and unresolved risks. Only then propose work against an accepted story and a demonstrated gap, with a consumer, expected observation and stop condition. A decision to do nothing is valid. Follow [steward practice](../.agents/skills/lung-steward-practice/SKILL.md) for execution, not for inventing demand.

Keep updates inexpensive. Review versioned Markdown through normal landing controls. Check links, stable references, counts and scope of changed verdicts. Measure the cost of a document-only edit; avoid unrelated rebuilds through approved area rules, never by bypassing required checks. Rehearse behavior when a claim requires new evidence. Link the run rather than treating document validation as that evidence.

**Before family distribution:** trial the protocol on a stateful handoff, a synthetic agricultural position and a reusable library with a named consumer. For the library, specify a law, its preconditions, a counterexample outside them and an independent caller; do not infer downstream product acceptance. Package the discovery instructions, evidence profile and authority rules with mission, story and reconciliation templates. Reference specialist skills rather than copying them. Keep the first-pass artifacts and unresolved differences available for review.
