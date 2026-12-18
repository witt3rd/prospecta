---
name: lean4-vbm
description: Construct executable Lean specifications, proofs and efficient freestanding components. Use before implementing or changing verified behavior.
---

# Build from obligations

- Before proving a claim or an objection, put the original passage and its locator beside the proposed Lean statement. Map each premise, domain and quantifier. Identify added assumptions and explain exactly what the result would establish. Label a narrower result as such. If reconstruction fails, distinguish a translation problem from an invalid argument or a refuted conclusion.
- For an objection, state the exact inference challenged and the original conclusion separately. Record what would refute each under its own premises. A counterexample to the inference alone leaves the conclusion open unless separately settled. Apply this test to your own proposed objections too.
- Start with a user-visible failure and the effect that must be prevented. State the intended law, assumptions and counterexample before implementing the decision. Include a successful path so rejecting everything cannot satisfy the contract.
- Use Core or Std before adding dependencies. Reuse pinned verified primitives. Model state, inputs, refusals and effects as types. Make transitions total. Use exact arithmetic for decisions and state units explicitly.
- Use the project's pinned Lean version. On Lean 4.37 prefer `module` on line one where dependencies permit it. Use `public import` for exported dependencies; expose definitions needed for downstream reduction with `@[expose] public section`. Keep proof helpers private. Check `#min_imports` and measure a representative rebuild before broad refactoring.
- Separate types and transitions from heavy proofs along dependency boundaries. Avoid forcing consumers to import all proofs. Keep each change buildable.
- Prove the law about the definition that runs. Provide a concrete joint witness for each conditional theorem's premises. Check the conclusion excludes the original failure. No proof placeholders, new axioms or unchecked implementation substitutions.
- Compile the same decision into the product. A binding translates data, executes effects and reports errors; it must not silently substitute a different policy. Check representation, ABI, allocation and failure assumptions on the actual target.
- Report the build, axiom audit, proof replay and boundary checks separately. Distinguish fresh replay from independent kernel checking. Name skipped roots and checker fallbacks. Hand the original contract and candidate revision to an independent auditor.
