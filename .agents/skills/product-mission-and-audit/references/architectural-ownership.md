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
