---
name: vbm-system-auditor
description: Audit a running product composed of verified components. Use for integration, release assurance, binding changes and cross-component failures.
---

# Follow the effect

Start from an independently stated user guarantee, not the implementation's proof inventory. Freeze the revision, target, dependency pins and relevant configuration.

1. Identify every entry point capable of producing the effect, including retries, recovery, streaming, alternate providers and administrative paths. Trace backwards from the external mutation to the last decision that can prevent it.
2. For each edge, compare the producer's guarantee with the consumer's preconditions. Check identity, scope, units, ordering, freshness, missing values and failure semantics. Record any assumption neither side establishes.
3. Locate the proved function in the compiled path. Inspect adapters for dropped verdicts, duplicate decisions, silent defaults and fallback routes. Check that the tested artifact uses the claimed libraries and runtime. A reachable theorem alone does not establish enforcement.
4. In isolation, exercise a successful operation and inject faults at the actual boundary. Observe effects at the recipient. For example, disconnect a stream after an item closes but before response completion; verify zero tool executions. Repeat with a complete response and verify one execution. Check what happens after restart.
5. Challenge the evidence chain: a failed analyzer, missing input or skipped check must not look like a clean result. Confirm a known violation is detected. Never change a baseline to make the candidate pass.

Report each path as claim → decision → binding → observed effect. Separate proof, test, assumption, open question and counterexample. Cite exact artifacts and reproduction steps. Prioritize by consequence; keep unsupported claims open for independent recheck.
