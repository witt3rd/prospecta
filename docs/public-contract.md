# A07 public contract audit

**Finding: operation identity is shared; a complete typed field and error contract is not yet shared.**
The original parity fixture counted 25 comparisons. Four of those only exercised unconfigured
source refusals, the probe was disabled, and two different mistakes could cancel in a count.
The current test compares the exact set of method, path and command triples twice, with separate
expected results. A successful smoke test does not prove every branch or consumer is compatible.

## Checked inventory

The owner column names Lean modules under [Engine](../spec/ProspectaSpec/Engine). Examples are
specific [executable fixtures](../tests/fixtures/public-contract.sh), not exhaustive enumerations.
`tests/native_service.sh` diffs this table against the independently reviewed inventory checked by
[ServiceRoutes.lean](../tests/ServiceRoutes.lean). `/healthz` is transport-only; local maintenance
commands do not belong in this table.

| Method and path | Command | Owner | Success witness | Refusal or degradation witness |
|---|---|---|---|---|
| GET /banks | banks.list | Banks | contains trial | catalog unavailable |
| POST /banks | banks.create | Banks | existing bank | dimension mismatch |
| GET /banks/profile | banks.profile | Banks | decoded bank selector | missing bank |
| POST /banks/profile | banks.change | Banks | unchanged profile | missing bank |
| POST /retain | notes.retain | Notes | explained replay; actor-bound withdrawal (HTTP fixture) | source conflict; unbound withdrawal |
| POST /lookup | notes.lookup | Search | correct document | unknown bank |
| POST /search | notes.search | Search | correct document | unknown bank |
| POST /recall | notes.recall | Search | correct document | unknown bank |
| POST /ask | notes.ask | Search, Answer | cited answer | unknown bank, no answer |
| POST /expand | notes.expand | Expansion, Recall | intentional skip | malformed gate |
| POST /feedback | feedback.record | Ledger | verified event | unknown document |
| GET /accounting | accounting.summary | Ledger | confirmed empty | missing bank |
| POST /dream | dream.run | Dreaming | preview rollback | ungranted apply |
| POST /index | source.index | Sources, SourceSync | anchored replay | wrong host bank |
| POST /remove | source.remove | Sources, SourceSync | confirmed absence | wrong host bank |
| POST /reconcile | source.reconcile | Sources | complete batch | empty input |
| GET /coverage | source.coverage | SourceCoverage | confirmed indexed row | wrong host bank |
| POST /epochs/put | epochs.put | Archive | replay | incompatible edit |
| POST /epochs/get | epochs.get | Archive | found | not found |
| POST /ghost-probe | ghost.probe | Probe | confirmed zero | matching archive, no provider |
| POST /docs/put | docs.put | Documents | unchanged | stale revision |
| POST /docs/get | docs.get | Documents | verified text | missing head |
| POST /docs/list | docs.list | Documents | populated page | missing bank |
| POST /docs/history | docs.history | Documents | revision page | missing head |
| POST /docs/index-status | docs.index_status | DocIndex | covered | missing head |

## What is checked

- [Routes.lean](../spec/ProspectaSpec/Engine/Routes.lean) defines the closed route set and
  translation. `complete`, `command_round_trip` and `wire_round_trip` concern identifiers.
  `registered_only` and `bound_command` constrain dispatch. The generator uses the same table.
- [Commands.lean](../spec/ProspectaSpec/Engine/Commands.lean) owns `decodePublic`, `execute` and
  `settingsFor`. `shared_decoder` and [service_dispatch](../spec/ProspectaSpec/FFI/Engine.lean)
  compare dispatch **after** HTTP translation with the same host capabilities. Service attestation,
  source settings and caller-supplied settings are not interchangeable.
- VBM JSON preserves ordered duplicate keys. `unambiguous` checks each object's decoded names
  before lookup or conversion to a map. `ambiguous_request_refused` proves that a failed check
  stops the public decoder. Tests cover all POSTs with repeated fields, escaped spellings and
  nested scopes; repeated array elements are legal. Public GET selectors use `Std.Http`'s
  `findAll` to reject repeated recognized names. The legacy single-parameter ABI remains a
  first-value lookup. It is not the public route binder.
- The [native consumer](../tests/native_consumer.sh) uses separate HTTP and engine processes,
  the same disposable PostgreSQL database and matched fixture settings. It compares application
  status and canonical JSON, not raw transport bytes. Plain errors are wrapped for HTTP.
  The local service fixture checks its additional `unattested` receipt before comparing the
  remaining fields with the direct command. Two
  feedback submissions intentionally create two events; the fixture checks their IDs against
  SQL and checks timestamps before excluding volatile fields. The unchanged document write
  also has a per-call timestamp. No provider request is expected during the negative pass.

## Remaining work, in order

1. **Request scope.** Duplicate keys are rejected, but aliases and unknown keys differ by
   operation. `Commands.update` handles `bank` and `bank_id` together; `Search.decode` and
   `Notes.decode` use `bank`. A caller supplying only the wrong spelling can hit a default.
   `Ledger.scope` accepts a blank selector as all banks, while `Sources.decode` refuses a blank
   bank. Inventory real callers before changing compatibility. Test omitted, null, blank,
   conflicting and wrongly typed selectors without silently widening access.
2. **Failure and field typing.** `Program.done` carries a status and string, `structured`
   carries encoded JSON. Some storage failures still use plain text; `/ask`, `/docs/*`, probes
   and reconciliation can report application failure inside HTTP 200. `Command.builder` can
   hold a prebuilt program and several decoders retain raw JSON fields. Enumerate the remaining
   branches and move their decisions into the executed typed contract, not a parallel schema.
3. **Adapters.** The [Lean CLI](../spec/ProspectaCli/Memory.lean) reads response fields and maps
   exit codes, while [the TUI](../tui/src/shell.rs) decodes the CLI's JSON retain receipt
   and uses the service CLI for all operations. The [optional SDK](../sdk/python/prospecta_client/__init__.py)
   exposes six generated route bindings but sends keyword dictionaries and returns JSON objects.
   The matrix is not proof of generated field-level clients (A16), TUI convergence or external
   consumer adoption. Explicit task lookup still needs the compatibility review in the roadmap.

No conclusion here changes the [operating limits](source-contract.md) or authorizes deployment,
provider activation, maintenance or a consumer switch.
