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
