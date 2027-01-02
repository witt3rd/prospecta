# Reuse audit and first configuration cut

Read with the [execution inventory](ownership.md). Baseline: Prospecta `5576f49`, Lean 4.37.0 (`8ace68f13a4e`), `witt3rd/vbm` `dc460d1`. The [older family assessment](vbm-family-extractions.md) is historical, not current adoption evidence. Recheck upstream before each cut. No runtime or pin changes are implied by this audit.

## A05: use Init, not a new C effect

`Init/System/IO.lean:958` provides `IO.getEnv : String → BaseIO (Option String)`. It is already used by `ProspectaCli.Database` and `ProspectaCli.Import`. On the pinned compiler an exported `String → BaseIO String` probe produced a single-argument C export calling `lean_io_getenv` directly. This is evidence for that probe, not a general ABI promise. No general-purpose setting registry is needed upstream to read a variable.

At baseline, `Program.dreamGrants` traveled via `FFI.Engine.instruction` to `native/engine.c:drive`; `native/prospecta_serve_main.c:print_usage` repeated the name. Both are now removed. [Configuration.dream](../spec/ProspectaSpec/Engine/Configuration.lean) supplies the name, description and decoder. `Engine.Commands.start` runs in `BaseIO`; only a decoded dream requesting apply reads grants. `Engine.Dreaming.openSnapshot` receives typed authority, never a string from the C effect interpreter. [ServiceOptions](../spec/ProspectaSpec/Engine/ServiceOptions.lean) now renders help after runtime initialization but before configuration reads. The build generates the startup ABI binding described below. Build via `scripts/build_serve.sh`, not the bare bootstrap.

**Cut:** define a closed Lean setting vocabulary with canonical names, help, defaults and sensitivity. Resolve trusted host data with `IO.getEnv` in the compiled Lean adapter, never from request fields. Pass typed values into pure decisions. Never expose an arbitrary environment lookup to an HTTP caller. Generate help from the same declarations. Remove the corresponding C branch, manual help entry and obsolete wire effect. Do not hide handwritten C in a generator. If a change requires adding native code, stop at the [boundary rule](roadmap.md); do not weaken it.

**Evidence required:** compare emitted signatures and ownership, link the standalone client and both binaries, test unset/empty/malformed/mixed and valid scope settings, CLI vs server environment isolation, invalid destination and no grant leakage to help/errors/logs. Re-run actionable previews and denied mixed batches. A process-wide grant still does not identify the caller. Do not change live grants or timers.

### A05: archive settings

`Configuration.queryable` and `Configuration.archiveAcl` now supply the help and runtime decoders. `Engine.Commands.settingsFor` reads the flag for probes only. Epoch reads and enabled probes select a ceiling for the **resolved** bank. Absence preserves the shared-only default; decoding errors cannot construct a reader. The `archive` receipt no longer exists, so an ABI client cannot substitute a synthetic deployment grant through that instruction. The process environment remains trusted. Inline previews do not access stored evidence.

### A05: source settings

`Configuration.sourceInputs` is the common decoder. Native executables use the process binding; the stepped ABI still accepts per-instance schema, views and concurrency through a `sources` receipt. The Python indexer and its parallel driver have been retired. The binding is selected at link time, not by JSON, an ambient switch, dimension or provider availability. The same command decoder checks the bank before either path. A missing instance receipt is not a request to consult the environment. See [binding selection](source-contract.md#source-host-bindings).

### A05: document settings

The service reads `Configuration.reindex` and uses [Retention.admit](../spec/ProspectaSpec/Engine/Retention.lean) for provider routing and receipts. No service boolean confers attestation. The native library and stepped entry keep per-call attestation; neither infers it from an ambient deployment flag. All three use `FiltersIgnore.resolveReindexMode` and pass the typed result, including errors, to write planning. Local file sync still defaults to no embedding. Only async ticks dispatch durable work. The service attests request enforcement within the [provider trust boundary](deployment.md#service-processing-boundary); this is not independent evidence of provider retention.

Remaining C debt: `engine.c` forwards raw mode beside the caller's attestation in the embedded `settings` receipt. The service now starts a polling thread only for a resolved async setting. Retire the remaining raw read with the generated host ABI (A08); do not conflate attestation with mode or change the public `run_ex` contract.

### A09: native effect dispatch

`FFI.Engine.instruction` exhaustively projects `Program` to a typed `Op` and payload.
The service and CLI drive loop receives `inspectHost`'s private tag and payload together.
`EngineBinding.lean` resolves the existing C template guards as symbolic labels at build
time, rejecting missing, unknown or duplicate bindings. Generated C switches on the
Lean tag without looking up an `op` key. Rebuild the core and host together; these
indices are not a stable ABI. `Op.coverage` and `Op.roundtrip` establish coverage and
tag recovery, not C handler correctness or memory ownership. `tests/native_service.sh`
checks the lowered artifact and two damaged templates. The separate migration loop and
stepped clients still receive the string `op` from `inspectCommand`. Payload fields,
foreign calls, cancellation and resource cleanup remain outside this proof.

### A05: provider models

[ProviderSettings](../spec/ProspectaSpec/Engine/ProviderSettings.lean) names seven closed roles and generates their help. For service and native process clients the transport reports endpoint presence. `FFI.Engine.advanceHosted` uses the original typed role, not the receipt tag, to read the process model. No endpoint means unavailable; an endpoint with no model yields an empty label for existing role-specific defaults or refusal. Request and bank choices retain precedence. The stepped entry still accepts its own host's model receipt. No endpoint URL or credential values enter this effect ABI.

`FFI.Engine.providerNames` selects `Provider.urlName` and `Provider.keyName` from the original typed model or POST continuation, not the JSON role string. This is the same URL setting used by `Retention.policy`. [EngineBinding](../spec/EngineBinding.lean) checks the compiler prototype and generates the borrowed-program and owned-array bridge in the build directory. Only the host reads the two named variables. This relies on an immutable environment, Lean reference ownership and the generated field layout. Build through `scripts/build_engine.sh`, not the bare `engine.c` template. Embedding uses a separate constructor.

### A05: embedding selection and constructor binding

[EmbeddingSettings.resolve](../spec/ProspectaSpec/Engine/EmbeddingSettings.lean) replaces the handwritten `prospecta_embed_from_env` decision. It preserves the [existing destination and key precedence](deployment.md#embedding-endpoint-and-credential-selection), including the risk with custom endpoints. The compiled service and CLI consume the same resolver. The configured model is distinct from its wire alias: `FFI.Embeddings.encode` passes the exact OpenRouter endpoint test to `VbmLlm.OpenAI.Embeddings.request`. No change to persisted bank labels or widths.

`vbm-llm` supplies the codec, not a constructor for a libcurl client. The checked VBM runtime tools do not generate this hosted binding without Python. [FactoryBinding](../spec/FactoryBinding.lean) lowers one ABI shape at build time. It checks the compiler-exported prototype and uses the producer's ordered field projections to emit borrowed C string assignments. The constructor declaration comes from `embed_client.h`. No URL, environment key, model, credential, width or provider-selection branch belongs in the generator. Revisit generalization upstream before a second consumer.

Trust assumptions: the pinned Lean runtime's `Option` and array representations, UTF-8 environment strings, and `prospecta_embed_client_create` copying the strings before the Lean owner is released. The direct C constructor still normalizes the endpoint path and supplies numeric defaults, transport, batching and float assembly. The environment factory now links with the engine, not with `embed_client.c` alone. No secrets are written to build artifacts by the generator.

### A05: PostgreSQL and service startup

[ServiceSettings](../spec/ProspectaSpec/Engine/ServiceSettings.lean) reads a fixed list of settings with `IO.getEnv`, uses `System.FilePath.isDir` for migration discovery and reuses `Schema.valid`, bank validation and document mode resolution. The compiled service validates settings before opening the migration session. The CLI shares migration directory precedence but reports a missing installed path rather than silently skipping an explicit migration. CLI global arguments and environment precedence are now resolved separately in Lean, as described below.

`FFI.Engine.serviceEntry` handles informational arguments or exports a typed startup result. The build checks its Lean shape and generated prototype, then binds ordered projections to the host template. The host borrows strings from one retained owner until it returns, including through worker shutdown. The generator does not read deployment values. Trust assumptions include UTF-8 environment data, the pinned runtime's `Except`, `Option`, array and boxed integer layout, and no host use after return. The compiler prototype alone cannot check the inner layout. The separate embedding constructor has a different shape and lifetime. Coordinate shared lowering upstream before extending these bindings to another application.

No independent PostgreSQL stack was introduced. `pg_session.h` still serializes validated search paths and statement timeouts and drives libpq polling. Connection pools, thread mechanics, host signals and the remaining startup execution sequence are still foreign code. See [deployment](deployment.md) for bounds and skip behavior.

### A05: CLI globals and command selection

[CliGlobals](../spec/ProspectaCli/Globals.lean) shares setting names with `ServiceSettings`, but not service startup requirements. For example, an HTTP client need not have `DATABASE_URL`. CLI options override the environment, including explicit empty values. A closed command list supplies recognition and top-level help. The compiled Lean entry chooses the bank, subcommand arguments and command-specific settings. Unknown global inputs no longer get reflected into diagnostics. The bearer remains available to the HTTP adapter, not the command settings array. Only the config renderer receives the database URL in that array; only backup/restore request libpq child settings.

[CliBinding](../spec/CliBinding.lean) checks the compiler symbol and result shape and lowers the host record in key order, keeping the owner alive through cleanup. `native/prospecta_cli_main.c` is an adapter template, not a standalone translation unit. Build through `scripts/build_cli.sh`. Trust assumptions include argument encoding, borrowed string and array lifetimes, libpq parameter decoding and the callback host. `ExportHeader.lean` generates the static `prospecta_core_version()` label from `VERSION` and the running compiler's `Lean.versionString`. The CLI and server report this same label. ABI revision is separate. A release label does not identify a particular commit or establish feature availability; check the deployed artifact digest. The host still implements engine vs HTTP invocation, Hindsight input sessions and migration effects; A06–A09 must retire remaining handwritten dispatch and consolidate the build-only bindings upstream.

### A06: service declarations

[Engine.Routes](../spec/ProspectaSpec/Engine/Routes.lean) is the production table. [ServiceBinding](../spec/ServiceBinding.lean) lowers the table to static registrations and request-buffer adapters. The generated host passes a fixed key, not an engine operation chosen by the caller. The compiled Lean resolver selects the command, decodes whitelisted query fields and handles empty input. `registered_only` proves lookup membership and command binding, not correctness of the transport, generated code or the allowlist itself. The SDK generator uses the same declarations. `GET /healthz` remains a transport-specific unauthenticated check.

Only `http_server.c` and the generated host are added to the engine by the service link. Keep the generated callback context alive until workers stop.

### A07: typed operation identity

`Routes.Route` is a closed type, not a free-form command string. Each constructor maps to a descriptor. `complete`, `wire_round_trip` and `command_round_trip` check registration and both identifiers for every constructor. [Engine.Commands](../spec/ProspectaSpec/Engine/Commands.lean) matches the operation exhaustively in `decodePublic`. `shared_decoder` and `FFI.Engine.service_dispatch` relate the decoded direct name and a successfully translated wire call under the **same** host, bytes and bank. These do not equate different hosts' authority, model responses or database state.

The CLI uses the lookup operation for both forms of `search`, because it builds a questions array. Local `banks.set` and `banks.stats` retain their different response contracts. The SDK generator iterates `Routes.table` for all HTTP operations, including GET selectors. Request keyword arguments and response dictionaries are not yet field-typed. The retired standalone JSON document helpers are not an alternate API.

### A08: compiler-derived FFI declarations

[ExportHeader](../spec/ExportHeader.lean) reads the current FFI module list and the pinned compiler's generated prototypes and initializer definitions. Source annotations determine expected symbol names, **not C types**. The generated `engine_exports.h` serves both `prospecta_core_shim.c` and `json_view.c`. `FFI.Engine` is the single module root initialized by the shim. Its private compatibility imports keep the remaining legacy exports initialized through the compiler's import graph. Keep declarations and ownership distinct: this does not generate `prospecta_core.h`, prove reference counting, or replace foreign runtime initialization.

The five internal request adapters and two digest wrappers listed in the [changelog](../CHANGELOG.md) were removed after the HTTP/SDK cutover. Against `698f789`, the rebuilt service and CLI matched byte-for-byte. The shared library lost only those seven names, none declared in the distributed `prospecta_core.h`. No direct references were found in the first-party consumers checked; that does not rule out external callers using private headers or dynamic lookup. The underlying Lean decoders and digest exports remain. [Native ABI tests](../tests/native_abi.sh) check declarations, linked names and initializer reachability, including negative controls.

### JSON ownership

The parser and compact printer already use `vbm-json`. `FFI.NativeJson.project` keeps an indexed view for borrowed strings and children; its preservation theorem concerns the underlying Lean value, not the C layout or lifetime. `FFI.Engine.inspectHost` also builds these views directly from typed effects. The host still checks finite numeric representation and migration receipts still use `jmin_serialize`. Private object iteration, pretty printing and separate string quoting were retired. `tests/native_abi.sh` checks the compact serializer after releasing the original view, including duplicate keys, UTF-8 and all control bytes.

The remaining `jmin_sb_*` buffers are **not** a second JSON encoder: `native/cli_http.c` assembles URLs, error messages and curl response bytes, and `native/pg_vector.h` formats PostgreSQL vector literals. Replacing these needs transport and vector evidence, not just JSON round trips. The upstream tape uses offsets and lengths rather than borrowed C strings; its [header](../vendor/vbm-json/include/vbm_json.h) does not promise concurrent calls. Do not substitute it without resolving ownership, depth and concurrency differences.

### A11: HTTP reuse decision

Prospecta `159d9bb` and Lung `d16f1628` already share Lean 4.37's `Std.Http.Protocol.H1`, **not** a socket implementation. Do not commission another HTTP parser. The [VBM roadmap](https://github.com/witt3rd/vbm/blob/9dd238f/ROADMAP.md) also calls for checking Std first.

- **Inbound:** [Engine.Http](../spec/ProspectaSpec/Engine/Http.lean) uses Std request parsing, framing and response encoding. `native/http_server.c` still owns connection I/O, scheduling, bearer checks and dispatch. In a scratch build, `Std.Http.Server` linked with `scripts/link_native.sh` and served a Unicode echo to 16 concurrent Lung client processes with eight connection permits, then shut down cleanly. This did not exercise the database engine. Connection permits do not bound blocking PostgreSQL or provider work independently of idle sockets.
- **Outbound:** the CLI and provider transports both use libcurl. Lung's `HttpExchange` drives the Std client machine over a cancellable TCP/TLS port. Its 64 MiB raw response budget, progress-renewed silence deadline and handling of non-2xx bodies are not drop-in replacements for Prospecta's total timeouts, proxy support and receipt handling. Any shared outbound interface should preserve status and complete bytes separately from transport failure. Keep credentials, retention, retries and interpretation with each caller.
- **Observed boundary:** a compiled harness using Lung's `Http` and `MemoryWire.nativeRefusal` against the real Prospecta server on disposable PostgreSQL exercised authenticated GET/POST, wrong-bearer refusal, replay with one embedding, matching Unicode evidence through both clients and a typed strict-retention refusal with no send or write. Separate loopback fixtures checked split chunk delivery, truncated response refusal, cancellation and SSE comments not renewing the deadline. This was not a full Lung session, TLS interoperability test or equivalence proof.

**Next substitution to test:** drive the existing engine through a Std handler on a build host. Preserve fixed-length framing, authentication before body consumption, [route-specific limits](../spec/ProspectaSpec/Engine/Routes.lean), `HEAD`/204 behavior, bounded work, keep-alive and graceful shutdown. Require the existing direct/HTTP matrix and failure controls before retiring the C server. Keep native transport changes out of production until then.

### Current native setting reads

Names only, no values. `tests/native_ownership.sh` compares this list to literal reads in tracked C and the setting names returned by the Lean provider binding. It does not infer other indirect keys, shell defaults, provider libraries' own environment or separate clients.

| Entry point | Keys still read in C | Compatibility obligation |
|---|---|---|
| Date | PROSPECTA_TIMEZONE TZ | Verify local date semantics without mutating the whole process environment. |
| Engine | PROSPECTA_DOCS_REINDEX_MODE | Preserve caller attestation. Check missing vs empty settings and worker activation. |
| Reranking | PROSPECTA_RERANK_URL PROSPECTA_RERANK_API_KEY | Note the different model prefix. |
| Expansion | PROSPECTA_QUERY_WRITER_URL PROSPECTA_QUERY_WRITER_API_KEY PROSPECTA_DECISION_URL PROSPECTA_DECISION_API_KEY | Distinguish gate and writer failures. |
| Answer and evaluation | PROSPECTA_SYNTH_URL PROSPECTA_SYNTH_API_KEY PROSPECTA_JUDGE_URL PROSPECTA_JUDGE_API_KEY | Keep judging separate from answer production. |
| Archive | PROSPECTA_PROBE_URL PROSPECTA_PROBE_API_KEY PROSPECTA_WITNESS_URL PROSPECTA_WITNESS_API_KEY | Do not inherit other models or grant disclosure implicitly. |

## A03: capability decisions

| Boundary | What is present | Decision and missing evidence |
|---|---|---|
| JSON and SIMD | `vbm-json/v0.2.4`, `vbm-simd/v0.2.2` pinned. `FFI.NativeJson.parseView` uses `LeanJson.parseFast`; rendering uses `printBytes`. `scripts/build_core.sh` selects `LeanJson` units. The inspected engine object contains those symbols and relocations, **not** the separate `LeanJsonSimd`/`VbmSimd` path. | Correct the earlier assumption that a SIMD pin meant SIMD execution. This does not rule out compiler vectorization. Before changing paths, test tape vs value semantics, duplicate keys, UTF-8, error handling, concurrency, target support and measured performance. `LeanJsonSimd/ParseSimd.lean` and `VbmSimd/Shims.lean` require separate adoption evidence including native shims. |
| HTTP | Lean `Std.Http.Protocol.H1` parsing, message and URI code is called from `Engine.Http`. `Std.Http.Server` and transport abstractions exist. `registry/witt3rd__vbm-http1.toml` says planned. | [A11 evidence and next substitution](#a11-http-reuse-decision). Separate standard framing from socket ownership, execution limits and TLS. |
| Providers | `vbm-llm/v0.4.1` supplies OpenAI request/response and embedding codecs, not HTTP. `FFI.Embeddings` uses them; transport still uses curl. | A13: retain codecs, compare batch boundaries, model/width, partial replies and cost/degradation semantics. Keep product configuration in Lean. |
| Database | `PQexecParams` remains an external engine reference. No PostgreSQL client implementation identified in the audited VBM library tree or Lean Std. | A12: upstream reusable typed effects with libpq as the foreign boundary. Verify NULL, vector serialization, contention, search path, receipts, rollback and pool cleanup. Product SQL and ownership remain Prospecta decisions. |
| Time, concurrency and files | Init has IO, processes and files. Std provides Time, Sync and Async. Their presence does not certify local timezone behavior or bounded worker cancellation. | A14: test replacement against clock, DST, path ownership, signal and deadline behavior. Use standard primitives first; share only gaps with a second consumer. |
| ABI and runtime | `vbm-rt` has freestanding extraction and Python ABI tools. Both core adapters use the compiler's FFI prototypes. Public C wrappers and runtime lifecycle calls remain manual. | A08/A09: verify hosted runtime initialization, consuming vs borrowing and symbol closure. Do not import Python tooling. Coordinate missing reusable generation upstream. |
| Digest, history and scope | `vbm-docstore/v0.2.0` and transitive `vbm-memory` pinned. `FFI.Digest.digestBytes` calls `VbmDocstore.sha256`. `Engine.Authority` and `Engine.Procedure` consume shared policy and procedure primitives, not every domain ACL. | A15: preserve optional CAS, existing reverse-delta format, exact bytes, history identity, ACLs and retractions. `VbmDocstore.Store.put` takes a required revision. Check migration compatibility before replacing any path. |
| Retrieval and chunking | `vbm-rank/v0.3.0` supplies relative cuts for rerank and fallback pools, plus lossless rerank batching. Prospecta supplies exact score operations and thresholds. Its document RRF is not the weighted SQL in `Lookup.Postgres`. Unpinned `VbmChunk.Paragraph` partitions contiguous byte ranges. | A15: preserve weighted per-chunk ranking, tie order, relative cuts, overlapping character offsets and Unicode slice identity. Extend compatible primitives with proofs upstream, then consume and retire local equivalents. |

Reproduce on a build host with `bash scripts/build_core.sh`, `bash scripts/build_serve.sh`, then `bash tests/native_ownership.sh native/build/libprospecta_service_engine.o`. Object inspection is pre-link evidence. It is not a runtime trace, speed measurement, independent proof replay or proof that every symbol survives final linking.
