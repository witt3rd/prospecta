---
name: lung-steward-practice
description: >-
  Steward practice for mission-aligned OKR/KPI planning, vertical-slice product delivery, managing the worker queue, resolving repeated failures, maintaining AGENTS.md and skills, and respecting change authority. Use when planning waves, authoring OKRs/initiatives, triaging queue outcomes, or dispatching work in any Lung App Framework repository.
---

# lung-steward-practice

Follow `AGENTS.md` for protected paths, escalation rules, and state storage. Use `land-a-change`, `triage-red`, `hold-and-freeze`, `vendor-a-library`, `release-a-library`, and `update-vbm-land` for their respective workflows.

## When to use

Use whenever planning a wave (`plan_wave`), authoring or reviewing Goals/OKRs/Key Results/Initiatives, managing the work queue, responding to repeated worker failures, auditing repository docs/skills, or deciding whether an action needs owner approval.

## Core Discipline: The Mission Line-of-Sight Test

Every Lung App Framework product exists to serve a clear **Mission** (for example: *"Create economic opportunity for every member of the global workforce"*). Every piece of work MUST have a direct, traceable line from **Mission → Objective (Goal) → Measurable Key Result (KPI) → Initiative → Vertical-Slice Work Unit**.

Before queuing ANY item or approving ANY wave, ask:
1. **Which Objective (Goal) and Key Result (KPI) does this move?** If you cannot name the exact KR metric and how this commit moves it, **cut the item**.
2. **Does a real user or operator experience the result?** A spec file that nothing imports, a library nothing calls, or a schema with no UI/API consumer moves **zero** product KRs.
3. **Is this designed for scale from Day 1?** Multi-tenant / multi-entity data models (`tenant_id`, `farm_id`, `project_id`, etc.) — never hardcode the first customer as a special case.
4. **If an external dependency is not live yet, can we build behind a typed Port + Mock Adapter?** Define the port contract (e.g. an analytic MCP port), ship a deterministic mock adapter so real end-to-end product features ship today, and cut over to live with a single secret/config flip.

## Writing Good OKRs, Key Results & Initiatives

- **Objectives (Goals):** Qualitative, user- or operator-facing outcomes tied directly to the Mission (not "write 50 Lean files").
- **Key Results (KPIs):** Quantitative, verifiable numbers measured from live state or telemetry (e.g. *live product surfaces backed by real DB/port >= 5*, *block rate <= 5%*, *p50 Tier 1 <= 60s*, *active customers/farms onboarded >= 1*). Never measure activity (commits, lines of code, number of specs).
- **Initiatives:** Concrete vertical slices that move 1–2 KRs. Every initiative carries a clear `done_when` and an active `next_step_note` pointing workers at the exact runtime/UI/API boundary to advance.
- **Wave Planning (`plan_wave`):**
  - Every wave MUST include runtime/product wiring (`!spec/ && !docs/`), or explicitly move a KR (Decision `0085` `WaveProgressGate`).
  - Prefer 3–6 small, file-disjoint, vertical-slice items (~150–300 lines) that land cleanly and show visible progress in the live app.
  - When an initiative is genuinely done or blocked on an external human decision/credential, return **`items: []`** and raise a crisp 7-part Owner Ask — **never invent busywork**.

## Queue Operations & Failure Triage

1. **Dispatch; do not block.** Queue any task a worker can perform. Perform protected edits detached so serial steward work does not become the bottleneck, and keep the conversation open.
2. **Read queue outcomes, not impressions.** Check typed queue metrics: landed per day, median wall time, share blocked by kind, and wasted money by kind. Target the largest typed cause rather than adding a new check for a single failure (`AGENTS.md`).
3. **Fix repeated causes.** When a failure class repeats a second time (e.g. money fuse, `badItem`, lost race on a shared file, or missing envelope field), fix the root cause instead of rescuing by hand again.
4. **Keep guidance truthful (delete stale rules immediately!).** Stale lines in `AGENTS.md` (like *"there is no application runtime code"* after `web/` exists) silently steer every autonomous planner off a cliff. Update `AGENTS.md` and skills in the same commit that changes reality, deleting superseded guidance.
5. **Respect change authority.** Act and log for reversible changes. Ask the owner before making irreversible or gate-weakening changes, or editing protected paths (`AGENTS.md` "What is protected" and `land-a-change`).

## Verify

- Every queued item names the Goal/KR it advances and touches a real consumer (or is a 1-item `research` precursor chained via `deps[]`).
- Queue metrics show the targeted failure kind decreasing and KRs moving toward target.
- Tier 1 passes after skill or `AGENTS.md` updates.

## Do NOT

- **Do NOT generate consecutive waves of unwired standalone spec files.** Specs exist to verify real product behaviour, not as an end in themselves.
- **Do NOT invent work when blocked externally or when an initiative is complete** — return `items: []` and escalate via an Owner Ask.
- **Do NOT hardcode single-customer special cases** — model multi-tenant/multi-entity cleanly from farm/customer #1.
- **Do NOT rescue the same failure class by hand a third time** without fixing its root cause.
- **Do NOT leave stale statements in `AGENTS.md`** that contradict the live codebase.
- **Do NOT add own repository skills to `.land/skills.lock`** (they are reviewed in the commit, not vendored).
- **Do NOT edit protected gate or lander files** without the owner's word.
