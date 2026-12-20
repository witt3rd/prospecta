# Prospecta — Mission

> To give agents durable, trustworthy memory across experiences and time, enabling them to recover what they have learned, preserve the integrity of their experience, and build understanding without losing their history.

> Prospecta is responsible for the integrity of an agent's memory. The agent is responsible for the meaning of its experience.

## Architectural mandate

A target, not a claim of completion: **one executable, formally verified PostgreSQL memory
engine. Lean 4 → VBM → generated C23. Everything else is a client or a wrapper. Removing
every client, wrapper and Python must leave the engine buildable, verifiable, testable,
deployable and operational. No Python outside optional `sdk/python/`.**

## Trust obligations

- Return cited, recoverable evidence: the source, the date and the verbatim text. Treat a
  score as a ranking fact, not as proof that a passage supports a claim.
- Carry qualifications with what you carry forward, and keep inherited memory attributed
  as testimony rather than firsthand observation.
- Keep corrections and retractions in the record. Follow them through every serving path
  rather than overwriting what they correct.
- Report absence and failure as different answers. Never let a degraded search read as
  evidence that nothing exists.

## Stewardship obligations

- Preserve existing operations and existing memories.
- Change nothing automatically. Do not rewrite, merge, retire or promote stored memory
  without explicit authority from the owner of that memory; a proposal is not authority.

## The Practical Resource Test

1. **Who benefits**, specifically, and how would they notice?
2. **What changes for them**, against the baseline we measured?
3. **What does it cost** in money, time, maintenance and human attention, end to end?
4. **Could we deliver the same outcome by reusing or removing something?**
5. **What observable `done_when` proves the outcome arrived** on the real path?

Work breadth first. Prefer less machinery. Stop when the stated `done_when` is met. If no
part of that outcome would fail without a change, leave it out.
