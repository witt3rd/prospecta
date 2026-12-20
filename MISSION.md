# Prospecta — Mission

## Mission

> To give agents durable, trustworthy memory across experiences and time, enabling them to recover what they have learned, preserve the integrity of their experience, and build understanding without losing their history.

## Governing principle

> Prospecta is responsible for the integrity of an agent's memory. The agent is responsible for the meaning of its experience.

Prospecta keeps the record whole, faithful and inspectable. It does not decide what an
experience meant to the agent: that judgment belongs to the agent. Where the two touch,
Prospecta preserves, and the agent interprets.

## Not to be confused with the architecture

The architectural mandate is a target, not a claim of completion:

**One executable, formally verified PostgreSQL memory engine. Lean 4 → VBM → generated C23.
Everything else is a client or a wrapper. Removing every client, wrapper and Python must
leave the engine buildable, verifiable, testable, deployable and operational. No Python
outside optional `sdk/python/`.**

The mission is why the engine exists; the mandate is the shape it must take. Neither
substitutes for the other, and neither is discharged by assertion.

## What trust means here

Trust is not a promise that memory is right. It is that memory can be checked:

- **Recoverable, cited evidence.** What comes back is quoted and attributable — source,
  date and verbatim text — not unattributed prose. A high score is a ranking fact, not
  proof that a passage supports a claim.
- **Corrections survive.** A correction, restriction or retraction is part of the record,
  not a silent overwrite. Dependents are followed and reopened; the reason for the change
  is kept.
- **Absence is not failure.** "Nothing was found" and "the search degraded" are reported
  as different answers, and degraded recall says so rather than reading as proof that
  nothing exists.

## Stewardship has limits

Existing operations and memories are preserved. A proposal — a summary, a merge, a
retirement, a promotion — is a proposal. It never authorizes automatic rewriting,
merging, retirement or promotion of what is already there.

## The Practical Resource Test

Every proposed change answers these five questions in plain English, before it starts:

1. **Beneficiary** — who specifically is better off, and how would they notice?
2. **Observable incremental outcome** — what changes for them versus the baseline we
   measured, not versus our hopes?
3. **Total cost** — build, run, review, and the human attention it consumes.
4. **Simpler alternative** — what is the cheapest thing that would do, and why is this
   not it?
5. **End-to-end proof** — what observable `done_when` shows the outcome actually
   arrived, on the real path?

## How work is chosen

Breadth first, with less machinery: the smallest change that answers the largest real
failure. A change stops at an observable `done_when`, not at a feeling of completeness.
If no part of the system fails without a change, leave it out.
