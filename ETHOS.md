# The VBM engineering ethos

**VBM is an open engineering standard for building, auditing and evolving verified bare-metal software with agents.** This repository is the canonical home of the discipline as well as the libraries. Our test of success is whether an independent team can build a system, challenge its guarantees and maintain it without ever having a conversation with us.

The [manifesto](https://github.com/witt3rd/vbm/blob/4194167/MANIFESTO.md) defines the standard. The [guidelines](https://github.com/witt3rd/vbm/blob/4194167/guidelines/INDEX.md) explain the engineering choices. The [skills](https://github.com/witt3rd/vbm/tree/4194167/skills/) turn those choices into repeatable practices for humans and agents. The [libraries](https://github.com/witt3rd/vbm/tree/4194167/lib/) supply reusable implementations and evidence. The scorecard reports what it can measure and where it falls short. None of these substitutes for the others.

## Preserve meaning across boundaries

**Never allow the authority of the machinery to exceed the authority of the evidence.** Follow intent through interpretation, representation, execution, observation and reporting. Every component can meet its local contract while the system misses its purpose.

- **Conserve evidentiary status.** Promotion requires new qualifying evidence. Carry sources, uncertainty, scope and assumptions through summaries and handoffs. Inherited memory is testimony, not firsthand observation. A theorem about a model does not establish that reality instantiates it.
- **Establish independence.** Name shared inputs and failure modes. Five agents citing one observation still have one observation. Permission, signatures and consensus cannot establish correctness.
- **Maintain assurance.** Corrections reopen dependent justifications, not necessarily conclusions. Preserve material failures and reasons for revision. A passing retry does not explain a failing first attempt.
- **Challenge the nearest wrong system.** What is the cheapest way to satisfy the specification while violating intent? Check required success, refusal, progress and ambiguity at the actual effect.
- **Know when to stop.** Define success, failure, uncertainty and stopping conditions before a substantial investigation. Demonstrated infeasibility can complete the mission.

## Local audit obligation

Distinguish the source graph (derived from) from the evidence graph (supports, contradicts, qualifies, contextualizes, reports, offers an alternative or is irrelevant). Ranking proves neither support nor truth. Follow revision, visibility, time and verification status beyond the pure policy through storage, caches, summaries and downstream recall. Identify trusted adapters. Correct, restrict or retract a source and inspect every serving path plus an unaffected control. Mark untraceable dependents unchecked; preserve the reason for correction without disclosing restricted material.

## First principle for formal work: prove the right claim

**Audit the correspondence between the original claim and the mathematical theorem as rigorously as you audit the proof.** Put the source passage beside the Lean declaration. What did the author say, what did we assume, what did we actually prove?

Apply the same scrutiny to objections. A failed reconstruction may expose a mistake in our translation, a gap in the argument, or a false conclusion. Distinguish them. A counterexample to an intermediate step may leave the conclusion true. To call the conclusion false, refute it under the original assumptions.

## Intellectual symmetry

**The aim is to determine exactly what follows.** A proposed result and an objection to it carry the same burden of correspondence. Audit each independently.

```text
Original claim or objection
    |  Correspondence: have we represented it faithfully?
    v
Formal statement with explicit assumptions
    |  Mathematical proof: what follows from those assumptions?
    v
Proof term
    |  Kernel checking: does this term establish this statement?
    v
Machine-checked result
```

A flawless proof and kernel check cannot repair a mistranslation. Suppose an author claims that every component has a distinct mirror partner. We prove that the component count is even. Four components with no pairing relation satisfy our count, so our reconstruction lost the very property at issue. That example refutes the inference from parity alone. It does not refute the author's claim about a particular system, which may supply additional structure.

Record three judgments separately: fidelity of the reconstruction, validity of the argument, status of the conclusion. An invalid argument and a true conclusion can coexist. If neither the conclusion nor its negation has been established, say **open**.

## Build for an independent team

Write down the assumptions a new team would otherwise have to ask us about. Keep the method independent of our infrastructure, credentials, agent harness and model provider. A downstream project can use its own tools and deployment environment. It must still show how it meets the claims it makes. Publish reusable practices here; local deployments distribute them and keep their own operational details downstream.

## Separate construction from challenge

The author starts with the intended behavior, states the obligations before implementation, builds the executable specification and supplies evidence. The auditor starts independently from what the user needs and what the running system can do, before reading the author's theorem list. If the audit starts and ends with that list, the author has chosen the questions the auditor will never ask.

## What we mean by verified

Start with the failure a user cannot afford. Work backwards from the point where the system could cause it. A green build answers a narrower question.

Consider a connection that drops after a model emits a tool call but before it finishes the response. Proving that a completion event sets a terminal bit says nothing about whether a caller can execute that tool when the event never arrives. The property we need is that an unfinished stream cannot authorize execution. Follow that claim through the decoder, the adapter and the consumer that invokes the tool.

For each consequential claim, ask four questions:

1. **Proof validity.** What exactly did the kernel check, and on which assumptions? Show a concrete case that satisfies the hypotheses. Try to construct a counterexample to the intended claim, not just to its formal wording.
2. **Coverage.** What could still go wrong if every theorem were true? Include interruption, replay, missing evidence and refusal. Record omissions as open obligations. A theorem count is not a measure of safety.
3. **Runtime fidelity.** Which production entry point uses the proved decision? Trace the actual values and effects. A parallel implementation, a discarded verdict or a permissive fallback breaks the argument. Check the compiled boundary where the proof ends.
4. **Boundary integrity.** Name what we trust outside the proof. Show that the system refuses the prohibited effect when evidence is absent, malformed or stale. Plant a fault and demonstrate that the check catches it. A failed analyzer is not an empty finding.

Audit in order of consequence. A change that protects every consumer belongs in the shared library. A consumer still owes evidence that its integration preserves the property. Distinguish what is proved, what was observed and what remains assumed.

Spend verification resources deliberately. Share work across identical inputs, isolate independent checks and bind release evidence to the exact candidate. Never improve a score by moving the boundary, dropping a failure or weakening the claim.
