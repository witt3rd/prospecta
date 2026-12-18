---
name: lean4-spec-auditor
description: Independently audit Lean specifications for missing obligations, vacuity, contradictions and weak claims. Use when reviewing a library or formal development.
---

# Challenge the specification

Trace premises to original evidence and revisions. Distinguish reviewer independence from independent interpretation, data, implementation and toolchain. Name shared failure modes. Reopen transitive dependents of changed premises; document why each survives or remains unchecked. Separate structural completeness from substantive judgment. A passed replay cannot promote a premise into a fact.

Work independently of the author. Preserve the original acceptance criteria. Report findings before proposing repairs.

Give each consequential claim and each objection its own row. Identify the exact inference or conclusion the objection targets. Record three independent judgments per row: reconstruction (faithful, mismatched, unresolved), argument (valid, gap, unresolved), original conclusion (established, refuted, open). Justify each with evidence. If the reconstruction is wrong, do not transfer a verdict from it to the source. Preserve the correction alongside the superseded finding.

| Source passage and locator | Lean declaration with binders and hypotheses | Added assumptions or changed scope | What follows, what remains open |
|---|---|---|---|

Compare domains, definitions, quantifiers, direction of implication and exceptions. If the source is unavailable or ambiguous, say so. Separate a translation error from a gap in the author's reasoning. Neither a failed tactic nor a gap refutes the conclusion. For a refutation, show a counterexample satisfying the original premises or a proof of the original claim's negation. State exactly which claim fell.

1. Before reading the theorem list, derive obligations from the public contract, exported operations and consequences of failure. Include progress as well as safety. What must succeed? What must never happen?
2. For each obligation, locate the actual declaration and inspect its quantifiers, premises, units, bounds and dependencies. Check for circular assumptions, contradictory premises, empty domains and conclusions already assumed. Require a concrete witness satisfying all premises together.
3. Ask what could still go wrong if every theorem held. Try an implementation that always refuses, forgets history or returns a default. Would the stated laws reject it? Distinguish a finite example from a universal result.
4. Check the pinned build, proof roots, imported axioms and kernel replay. Cite what you ran; mark static inspection separately. Flag duplicate machinery, unnecessary assumptions and costly proof dependencies after correctness findings.
5. Trace each decision to its exposed API. Refer unresolved execution or composition questions to `vbm-system-auditor`.

Return a prioritized report with revision, scope, sampled versus fully examined modules, claim, declaration, evidence, counterexample or gap, consequence and proposed repair. Classify evidence as proved under named assumptions, tested, assumed, open or refuted. Do not weaken a claim to close a finding.
