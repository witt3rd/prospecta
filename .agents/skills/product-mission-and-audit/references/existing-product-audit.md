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
