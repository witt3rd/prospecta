# Testing without Docker

**Ranking evidence.** `tests/native_abi.sh` uses Ruby with Fiddle and JSON (test only) to load the shared library with eager symbol resolution. Fixed expected scalar, JSON, Unicode, cutoff and batch receipts replace the Python scorecut adapter calling the same Lean exports on both sides. `tests/SearchContract.lean` checks intact oversized evidence and fallback after a malformed later response. `tests/RecallContract.lean` checks exact decimal boundaries at the reranker request and the fallback worker receipt. `tests/native_ownership.sh` checks both compiled paths reference the shared relative cut and the reranker references the shared batcher; neither symbol presence nor a proof about estimated costs certifies a provider's token count.

`tests/native_archive_dream.sh` separately exercises PostgreSQL on three invented notes. With reranking unavailable, it checks semantic, stemmed and exact contributions and final order against independently calculated scores. This is a boundary example, not a proof of SQL equivalence or a relevance benchmark.

The suite normally starts a `pgvector/pgvector:pg16` testcontainer. Where Docker
is unavailable, point it at any throwaway Postgres with pgvector instead:

```
uv venv -p 3.12 /tmp/pgv && uv pip install --python /tmp/pgv/bin/python pgserver
/tmp/pgv/bin/python -c "import pgserver; print(pgserver.get_server('/tmp/pgdata', cleanup_mode=None).get_uri())"
PROSPECTA_TEST_PG_URL='postgresql://postgres:@/postgres?host=/tmp/pgdata' \
    uv run --extra dev python -m pytest -q
```

`pgserver` ships Postgres and pgvector in a wheel (use Python 3.12; there is no
3.13 wheel). `PROSPECTA_TEST_PG_URL` makes `tests/conftest.py` skip the
container; each test still gets its own fresh database. Stop the server when
done (`get_server(..., cleanup_mode='stop').cleanup()`). Never point it at a
live bank's database.

**Historical failure:** the retired `tests/test_stage1_hybrid.py::test_the_scan_settings_are_set_for_the_query_transaction_only`
expected `hnsw.iterative_scan` to return to `off`. On the disposable PostgreSQL 16.16 / pgvector
1.0.0 fixture it started at `strict_order`, changed to `relaxed_order` inside the transaction
and returned to `strict_order` on rollback. The fixed-default assertion fails there. The
invariant is restoration of the original setting, not a particular cluster default.

## Retirement of the in-process application

The root uv environment is for verification only. Install only `sdk/python` as a client.
The removed tests at `8a3e313` exercised a different Python application, not the engine
shipped by `prospecta-serve`. Their retirement is not a claim of equivalent behavior.

- **Existing data:** `tests/native_archive_dream.sh` reads a mixed question/chunk bank
  with empty channel configuration, checks source, text, date and citation, verifies
  unchanged row identities and versions and challenges the embedding dimension trigger.
  Keep populated backfills, index repair, schema isolation and lock ordering in
  `tests/test_item_kind_chunks.py`, `tests/test_filters.py`, `tests/test_exact_tsv.py`,
  `tests/test_shared_schema.py` and `tests/db/`. Applied SQL and historical event tables stay.
- **Retrieval and writing:** the obsolete Python SQL plans, Python-only ranking snapshots,
  prompt mocks, pool, parser plugins, shadow writes and event sink are not production paths.
  `tests/fixtures/search-contract.sh`, `tests/fixtures/answer-contract.sh`, `tests/native_files.sh`
  and `tests/native_consumer.sh` exercise real queries, exclusions, provider payloads,
  fallbacks, file drift, citations and replay. The archived golden data is not a native
  ranking oracle. No equivalent latency, query plan or durable recall log is inferred.
- **ABI:** remove comparisons requiring the deleted implementation. Keep independent
  symbol, invalid-input, receipt, ownership and transaction checks. The stepped Python
  host remains only for tests, including database initialization. It is not an SDK.

## Native checks without Python

On a build host, `cd spec && lake build` checks the executable definitions and proofs.
The retired `prospecta-check` executable was a test JSON adapter, not the proof checker.
Its Python comparisons often reached the same Lean implementation on both sides.
`Stages.rerankCut_accounts_for_scores` accounts for every score occurrence across the
floor, collapse, top-N and output counts; it does not establish correct provider indices
or ranking. Keep independent checks for provider order and fallback, exact source slices,
revision reconstruction and migration retries in `tests/native_archive_dream.sh` and
`tests/native_reembed.sh`. The remaining `tests/test_prospecta_spec_differential.py`
exercises the shared C ABI, including initialization, exports and receipts.

For a native-only build, run `bash scripts/build_core.sh --native` then
`bash scripts/build_serve.sh && bash scripts/build_cli.sh`. In a clean output directory
neither `libprospecta_core.so` nor `.obj/stepped.o` should exist. The Docker builder
checks both absences before running the binaries. This mode does not delete existing
compatibility artifacts.

Tier 1 also checks the optional shared library. After `bash scripts/build_core.sh`,
`bash tests/native_abi.sh` compares the generated FFI header
with dynamic symbol names in the shared core and follows initializer calls in compiler output
from the shim's root. `Codec`, `EpochSkeletal`, `Extensions` and `GhostProbe` supply
internal codecs rather than standalone C exports. `tests/ArchiveSettings.lean` checks
malformed turns and exact escape pointers through the actual `epochs.put` command.
A disconnected root, a missing prototype and a duplicate prototype must
all fail. These checks run under `tests/native_service.sh`. They check the pinned compiler's
output format, not arbitrary C syntax or semantic compatibility of ownership conventions.

On a build host, `bash tests/native_service.sh` builds the service and CLI and checks linkage,
startup guards and the image recipe without a database. It uses curl, jq and socat. The CLI
checks exercise the built binary against the loopback fixture, including request fields,
redaction and error exits, without the Python application. To exercise the actual image:

```sh
docker build -t prospecta-local:check .
bash tests/native_image.sh prospecta-local:check
```

The second check needs Docker, Git and jq. It starts a disposable pgvector database on an
isolated network, waits for the native health check, checks the migration ledger and replays
the native CLI against that database. It never takes a database URL from the caller.

`bash scripts/build_cli.sh && bash tests/native_files.sh` checks bank creation, profile changes, feedback, scoped accounting, paired retrieval evaluation, synthesis and judging with local fixtures, `sync-docs`, `index`, one-shot and watched sweeps, repeatable initialization, backup, guarded restore and retrieval from the restored bank
against disposable pgvector with an offline loopback embedding fixture. It needs Bash, Docker,
PostgreSQL client tools (including `pg_dump` and `psql`), jq and socat. The compiled
CLI checks include literal stdin handling. The direct/HTTP matrix covers the catalog,
accounting, retain and search without relying on a terminal renderer.

`tests/CliGlobals.lean` exercises all five global keys, the option terminator, repeated and empty
values, every command's default bank and preservation of the subcommand tail. The native service
gate also checks the compiled CLI's redaction and binding drift. `tests/native_files.sh` supplies
a working local database and embedder while the requested HTTP transport fails, then verifies
that the attempted retain did not write locally.

`tests/ServiceRoutes.lean` compares the executed resolver against an independent list of 25
method/path and command pairs. It checks empty bodies, body-size exceptions and local-only
refusals. `tests/native_service.sh` also counts generated registrations, rejects legacy endpoint
objects in the service build and runs the compiled binary against invalid selectors and methods.
`tests/native_archive_dream.sh` checks actual profile and accounting queries on populated banks.
The old endpoint adapters and mock PostgreSQL servers have been removed. `tests/test_native_ep_lookup.py` retains only shared loopback test helpers. Run the service and consumer tests against the actual generated bindings.
The SDK check is separate: `bash sdk/python/check.sh` verifies generated method paths and
exercises the wheel against a disposable instance after building the service.

`tests/ServiceSettings.lean` exercises startup defaults and numeric boundaries. The service gate
also checks invalid configuration exits, redaction, generated binding stability under different
environments, and rejection of a changed compiler signature. `tests/native_archive_dream.sh`
checks that invalid pool settings and the explicit skip flag leave a restored version-26 ledger
untouched. It then migrates a separate schema and writes through its pool without changing the
public ledger or inserting a public document, before upgrading the default schema.

`tests/SourceContract.lean` replaces the Python stepped source-read test and the coverage
self-comparison. Its seven-row coverage fixture checks exact membership, including a grouped
document revision computed independently with `sha256sum`. It checks the real
lock and lookup receipts, parameter binding, failed and wrong-identity reads, a successful
zero-row removal control and malformed or misattributed worker replies. `unconfirmed_read_stops`,
`accepted_bound` and `complete_iff` cover the decision functions, assuming truthful PostgreSQL
and worker receipts. `tests/fixtures/source-contract.sh` runs inside the disposable archive
rehearsal: it makes the host unreadable, checks the prior anchor and chunk, changes an opaque
revision and audience, breaks the binding, then confirms removal after a real tombstone.

`tests/native_service.sh` runs `tests/SourceSettings.lean` with intentionally different process
and per-instance settings. It checks catalog selectors, interleaving, malformed receipts, worker
bounds and fixed banks. `tests/native_source_settings.sh` uses curl and jq against the built
service on loopback with an unavailable database. It replaces the Python-built mock parity
server, checking invalid startup, unconfigured source routes, input validation, inline previews
and storage failures. `tests/fixtures/source-contract.sh` compares serial and parallel
projections and checks allowed audiences, blank keys, empty lists and project intersections
on the compiled service. Run `tests/test_engine_source.py` for concurrent binding,
mid-embedding changes and the direct and HTTP source commands.

`tests/EmbeddingSettings.lean` checks all 16 combinations of explicit base URL, model and
key presence using invented values. It distinguishes the configured identity from the wire
label. `tests/native_service.sh` compares generated bindings under different environments,
rejects a changed compiler prototype and checks failed construction. The optional HTTPS
rehearsal below also validates embedding authorization and label selection on both the
service and CLI paths. It does not call a commercial endpoint.

For the service retention contract the same HTTPS rehearsal runs an isolated CONNECT
proxy that can only tunnel to the fixture. It checks the actual embedding, rerank and
chat request bodies for mandatory routing preferences, including a failed dense lane,
and checks full, skipped, empty, partial and invalid response receipts. An unsupported
origin must produce no receiver calls and no note. The literal loopback control is an
internal transport with no positive attestation. These observations do not verify any
real account, private proxy or provider. See [the trust boundary](deployment.md#service-processing-boundary).

`tests/ProviderSettings.lean` exercises the hosted and stepped model receipts under the service
gate. The archive rehearsal checks that a keyed provider cannot use plain HTTP, even on loopback.
For the seven-role model and credential test, run `PROSPECTA_TEST_PROVIDER_TLS=1 bash tests/native_archive_dream.sh`
after building the current service and CLI. This additional Linux check needs OpenSSL, TLS-enabled
socat, bubblewrap, user namespaces and a readable `curl-config --ca` bundle. The service and CLI
see an ephemeral loopback certificate only in private mount namespaces. The host trust store is
not modified. The receiving fixture checks the model and synthetic bearer for every role, rejects
an intentionally mismatched credential, and records only route names and rejection markers.
This checks transport wiring, not provider identity in production or model quality.

`tests/DocumentSettings.lean` runs under the service gate with explicit deployment attestation
and async mode. It checks both values of the embedded caller's own flag, local sync defaults
and idle worker decisions. `tests/native_archive_dream.sh` also checks the linked service and
independent engine against PostgreSQL: forged request fields, CAS conflict, synchronous chunks,
disabled indexing, invalid mode rollback and asynchronous publication. It exercises successful
historical reads before injecting a missing intermediate row, malformed delta and wrong document
binding in the disposable restore. `DocumentSettings.lean` injects missing, rolled-back and malformed
commit receipts, a valid queued control, inconsistent SELECT counts and pending jobs with matching
chunk counts. `Documents.confirmed_requires_commit` and `DocIndex.covered_iff` concern those Lean
decisions, not database durability or index content. `DocsStore.Read.replay_verified` covers the
reconstructed bytes before line slicing, given the stored facts and digest function.

For `docs.list` and `docs.history`, `DocumentSettings.lean` drives the actual page continuation
with malformed receipts, wrong scope, mismatched identities, nonconsecutive revisions and an
invalid lookahead. `Documents.continuation_iff` and `missing_not_exhausted` cover the Lean
decisions given those receipts. `tests/native_archive_dream.sh` checks literal prefix matching,
exactly-full final pages, exhaustion and missing heads, then moves a middle revision above HEAD
without changing the row count. It checks both direct and HTTP refusals at an intact tail page
and beyond the end. These are structural checks, not an audit of the historical contents.

`tests/SearchContract.lean` drives explicit lookup continuations with malformed bank, query,
revalidation and transaction receipts. `tests/fixtures/search-contract.sh` runs on the isolated
restore, compares mixed question outcomes through direct and HTTP interfaces, checks no-call
paths and supersedes the first hit during a later reranker call. `Search.clean_empty_iff`,
`Search.degradation_survives` and `Search.release_requires_close` cover Lean decisions on those
receipts, not provider quality or PostgreSQL snapshot semantics.

`tests/DreamContract.lean` drives the production planner and transaction continuations with
valid and malformed snapshots, a lookahead sentinel, a preview with an actionable proposal,
a synthetic retirement and missing, contradictory or malformed transaction receipts.
`Dreaming.truncated_miss`, `Dreaming.applied_requires_effect` and
`Dreaming.publication_requires_confirmation` cover the decisions on those receipts, not
PostgreSQL durability. `tests/native_archive_dream.sh` checks exact and truncated scan limits,
the CLI warning, mixed and fully blocked plans, and a deferred trigger rejecting the commit
after annotation and feedback. It checks the original row fingerprints before retrying the
synthetic positive control. This is not a live apply or an authorization to perform one.

`tests/LedgerContract.lean` injects wrong-bank, wrong-document, signal, timestamp and commit
faults into feedback continuations. It distinguishes a healthy zero from tracked notes without
review candidates and rejects partial candidates or inconsistent totals. `tests/native_files.sh`
uses PostgreSQL triggers in a disposable bank to suppress each insert separately and reject a
deferred commit, checking both tables after each attempt. It writes every migration 0022 signal
through the compiled CLI. `tests/fixtures/search-contract.sh` checks review reasons across
successive updates and the superseded default and opt-in for hybrid and date-only queries on
PostgreSQL. These exercise the compiled engine rather than the retired Python SQL and fake cursor.
The signal proofs in `Dream/Feedback.lean`
cover the deltas passed to SQL, not the full behavior of triggers, provider data or durable storage.

`tests/RetainContract.lean` injects malformed lock, lookup, mutation, vector and commit receipts
into the compiled application's Lean continuations. `tests/native_archive_dream.sh` exercises
creation, ordered replay, duplicate-source refusal, metadata refresh, content replacement,
deferred commit refusal and deliberate digest damage in the isolated schema. `tests/native_consumer.sh`
compares an explained replay through the engine and HTTP. `Notes.publication_requires_commit`
assumes truthful host receipts, not durable storage; `Retain.creation_does_not_prune` concerns
the actual plan given a vacant target, not a proof of concurrent SQL isolation.

`tests/native_service.sh` runs `tests/BankContract.lean` against the real bank continuations.
Synthetic SQL receipts cover a concurrent insert winner, wrong bank, wrong model or width,
failed concurrent DDL, changed profile readback and rollback instead of commit. The
`Banks.explicit_model_required` and `Banks.publication_requires_commit` lemmas describe Lean
checks on those inputs, not provider authentication or PostgreSQL durability. The disposable
`tests/native_archive_dream.sh` rehearsal forces deferred constraint failure after readback;
`tests/native_files.sh` checks the returned CLI profile and unchanged row version.

`tests/native_service.sh` runs `tests/ArchiveSettings.lean` with the pinned toolchain against
the engine command decoder and continuations. It injects synthetic receipts for forbidden
rows and expired deadlines, checks opt-in and ACL narrowing, and compares the projection
against an independently computed digest. The compiled service test below separately checks
real environment reads, malformed configuration, cross-bank isolation and provider counts.
For epoch storage the Lean checks inject failed or inconsistent database receipts, a
wrong-coordinate row, and the same damaged projection under granted and denied ACLs.
`tests/native_archive_dream.sh` independently checks PostgreSQL row versions, a Unicode
append, forbidden pointer, URI, provenance and text edits, competing continuations with one
winner, and corruption versus withdrawal.
The direct/HTTP comparison pre-seeds a row so both operations exercise replay, not one insert
followed by one replay.

The receipt matrix crosses successful, failed, invalid, late and abstaining witnesses with
current, changed, missing, truncated, wrong-command and inconsistent trace replies. The
PostgreSQL rehearsal distinguishes 14 confirmed matches without a provider from zero matches,
forces an insert failure with a disposable constraint, and checks direct decisions, escalation,
witness abstention and cited clues. These fixtures do not measure inference quality.

`bash scripts/build_serve.sh && bash tests/native_archive_dream.sh` seeds 14 shared epochs and a note
in disposable PostgreSQL at schema 26. It upgrades a dump restored into another database, tests
missing and configured archive providers, and exercises both dry-run and apply requests over HTTP.
An optional argument pointing to a trusted `8a29e9f` service binary also reproduces its inline-only
probe and dream HTTP 500 before the restore. This synthetic check does not qualify a live upgrade.

The same script links `tests/engine_client.c` and exercises actionable merge, retirement and
staging promotion previews via the independent engine, HTTP and local CLI. It fingerprints all
bank, document, chunk, feedback and accounting rows, counts provider calls and rejects ambiguous
requests. A disposable view attempts a permanent-table insert during the snapshot query: the
server must fail and PostgreSQL must report a read-only violation, not just undo the insert at
rollback. A writable control fires the same insert. Explicit apply controls must then change the
expected rows, including the promotion target. No configured database or live provider is used.

The same test denies apply without host authority through the standalone client, local CLI,
remote CLI and HTTP. It checks malformed grants, wrong source, partial action sets and wrong
promotion destinations. In a mixed staging plan, the first proposal is a permitted promotion
and the last is a denied retirement. Neither a provider call nor a database mutation is allowed.
A separate control blocks retirement by profile and successfully promotes only the eligible note.

`bash scripts/build_serve.sh && bash tests/native_consumer.sh` runs the [agent wire contract](agent-consumers.md)
against a disposable pgvector database and synthetic loopback providers. It uses curl, jq, Docker,
pg_isready and socat, with no SDK or Python dependency. The default curl run also links the
standalone engine client and runs [all 25 public operations](../tests/fixtures/public-contract.sh)
through both entry points, once for success and once for refusal or degradation. Each set of
method/path/command triples must equal the [audited inventory](public-contract.md), not merely
have the same size. Both replies must pass the case predicate and agree on status and canonical
JSON after wrapping plain engine errors. The test separately checks volatile feedback IDs and
timestamps and the document write timestamp. Configured source views, probes and a bank catalog
fault use only the disposable database. These are representative cases, not all inputs or
an independent ranking oracle. The installed SDK run repeats the same matrix through the
wheel, including encoded GET selectors. Both transports must preserve strict `require_zdr`
refusals on retain and lookup without adding any requests to the loopback provider.

`bash scripts/build_cli.sh && bash tests/native_import.sh` checks the Hindsight adapter against
synthetic pgvector databases and a loopback embedding fixture. It uses the same tools as
`tests/native_files.sh`. The reader cannot read the webhook payload column. The test covers
row accounting, duplicate text, timestamps, edges, embedding fallback, rollback, concurrent
bank binding and replay. `tests/native_image.sh` also imports without Python or a provider.

`bash scripts/build_cli.sh && bash tests/native_reembed.sh` exercises `migrate-bank` only
on a restored scratch database with a synthetic embedding endpoint. The test checks
retry, resume, verification without a provider, target conflicts, rollback after a
chunk failure, a visibility change during embedding and source isolation. It uses
the same tools as `tests/native_files.sh`.

`tests/RecallContract.lean` drives the real parallel join with synthetic receipts. The same
payload must be accepted on success and rejected on failure. It checks mixed completion,
deadline attribution, unknown issue codes, missing batches and publication refusal after
policy or evidence changes. `tests/native_consumer.sh` exercises skipped, partial and incomplete
replies; the HTTPS archive rehearsal distinguishes successful evidence from a clean empty result.

`tests/AnswerContract.lean` runs under the service gate. It checks healthy and degraded
abstention, invalid claims mixed with valid ones, and no model effect for empty evidence.
`tests/native_archive_dream.sh` also runs `tests/fixtures/answer-contract.sh` against a
throwaway bank. Compare direct and HTTP JSON, then verify evaluation counts and independent
judge and retrieval failures against the calls actually observed by the loopback fixture.

## Read-only document integrity check

With the target connection and schema search path set, run `psql -X -f scripts/audit_docs.sql`.
It reports counts only and exits nonzero on head binding, byte length, digest, revision-count,
missing-index or chunk offset/vector-width discrepancies. Missing chunks can be intentional when
indexing is disabled. This does not replay historical deltas or prove complete semantic coverage.
