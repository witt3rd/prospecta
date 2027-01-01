# Deployment

Prospecta needs one thing from its environment: a Postgres with the `pgvector` extension.
Everything else (the embedder, the models, the service) is configuration. This page covers
what every deployment shares, then the four ways to get the database: Docker, a local
Postgres, Neon and Azure Database for PostgreSQL.

## Upgrade from 2.x

1. Inventory each reader, writer and scheduled job. Move Python `Memory` and `/lung-memory/1` callers to the [public HTTP operations](public-contract.md) or [SDK](../sdk/python/README.md). Use `prospecta-cli` instead of the old Python command or Rust TUI. Review removed C exports in the [changelog](../CHANGELOG.md).
2. [Back up and rehearse a restore](backup-restore.md). Preserve bank IDs, embedding model labels and dimensions. Do **not** run `migrate-bank` for a software upgrade.
3. Extract the Linux x86-64 bundle into a new directory. Verify `bin/prospecta-serve --check-core` and `bin/prospecta-cli --version`. The executables link the Lean runtime directly. Only standalone users of `lib/libprospecta_core.so` need the Lean 4.37 shared libraries on their loader path.
4. Set `DATABASE_URL` from the secret manager, preserve `PROSPECTA_SCHEMA` if used, and set `PROSPECTA_MIGRATIONS_DIR` to the absolute path of the release's `db/migrations`. Run `bin/prospecta-cli migrate` against the intended database. From 0026, the [pending changes](schema.md#migrations) are epoch search (0027), durable document index jobs (0028) and feedback retry IDs (0029). Plan for index-build locks.
5. Verify the provider routes, grants and representative authorized reads and refusals on the new service. Keep one active writer per source. Drain old replicas before relying on `require_zdr` or enabling `revise_capture`. Check scheduled dream callers: previews are not consent to apply.

**Rollback:** old readers can surface historical projections after a source revision. Do not return to a reader or writer that ignores succession links, or restore a backup over newer observations. Rehearse recovery on a separate copy first.

## Binding a service credential to an actor

One HTTP listener authenticates **one** bearer. To restrict that credential, provide a unique secret `PROSPECTA_ACTOR_TOKEN` and trusted `PROSPECTA_AUTHORITY` together, without `PROSPECTA_SERVICE_TOKEN`. Incomplete, malformed or mixed bindings refuse startup. Use an authenticated transport. Never give the owner credential to a delegate. The deployment, not a request field, supplies ownership and owner-approved grants. Holders of the same credential are indistinguishable.

The setting is JSON `[bank, actor, owner, grants]`. Principals are `[kind, naturalNumber]`, with kind `user`, `agent` or `plugin`. Use the same actor and owner for owner access. Example delegate:

```json
["vault", ["plugin",7], ["agent",7], [["write",["account"]], ["read",["unit","turns",0]]]]
```

For [ordinary withdrawal](source-contract.md), use `["withdraw",["<canonical-lowercase-document-uuid>"]]` on a non-procedure listener. This grants neither read nor retain. A document write grant does not authorize withdrawal.

For documents and epochs each grant is `[operation, address]` where the operation is `read` or `write` and the address is `[documentSource]` or `[agentId, sessionId, epochSequence]`. Document reads include history. An epoch write also needs read authority because it returns a verified readback. Archive visibility and retractions still apply independently. Only the bound bank owner may list documents, search, expand or probe. Additional owner operations require the explicit entries below. Other public operations are refused on this listener. `author` is claimed attribution, not the actor. To revoke, remove the grant and restart the listener; this does not withdraw prior disclosures or stop other processes.

For ordinary capture and diagnostics the deployment can add any subset of these entries to the fourth array. Only an explicitly enabled operation on the owner's own bank is available outside procedure mode. A binding enables only the entries it names. A delegate, procedure assignment or nonempty address with one of these verbs fails startup. Never change an existing credential's scope implicitly; provision a distinct credential for the intended scope.

| Entry | Authority |
|---|---|
| `["retain",[]]` | Ordinary `POST /retain` on an existing bank, including refresh and replacement. Retention cannot create a bank or promote a note. `create:true` is refused. Withdrawal is a separate permission. |
| `["profile",[]]` | `GET /banks/profile` for this bank, including configuration. No changes or listing. |
| `["accounting",[]]` | `GET /accounting?bank=…` including review identifiers and sources. All-bank accounting is always denied on a bound listener. |
| `["capture_members",[]]` | Read current attributed origins by exact string metadata. Exposes source names, IDs and digests and permits metadata membership tests across the bank. Only for a trusted bank owner; independent of write permission. |
| `["revise_capture",[]]` | With `retain` only: explicit same-source edits by predecessor ID. Before enabling, retire every reader/writer that ignores `retain_params.capture_successor`, including rollback binaries. Old readers may surface both copies. |
| `["withdraw_head",[]]` | Versioned withdrawal with an exact document ID and `expected_rev`. Ordinary grants do not authorize versioned withdrawal. Use only for explicit decisions, not scheduled ingestion. |
| `["index_status",[]]` | `POST /docs/index-status` requires explicit owner opt-in for the addressed bank. Returns head revision and index coverage, not a reindex permission. |

Example for a new owner listener needing capture, profile and accounting: `["vault",["agent",7],["agent",7],[["retain",[]],["profile",[]],["accounting",[]]]]`. These entries do not make an owner a limited writer: the usual owner read and withdrawal rights still apply. Do not give the owner token to a capture-only client.

This restriction is scoped to that listener. The original service bearer remains an administrative trust boundary, not a restricted client. With neither token, loopback retains unauthenticated operator access. Do not expose another privileged path to the same data to restricted callers. Native clients with direct database access, startup migrations and internal indexing jobs act under database authority, not an HTTP grant.

### One project-local procedure

The host may bind a specialist credential to a single approved procedure by appending `[baseBank,path,projectId,roleId]` to the authority tuple. This is the host's current assignment and explicit permission to inherit that exact base, not an assertion supplied in a request. Use a dedicated credential, a project-specific bank, and a read grant on the local path. Example for an authorized editor:

```json
["team-a",["agent",7],["user",1],[["read",["skills/estimate/SKILL.md"]],["write",["skills/estimate/SKILL.md"]]],["template","skills/estimate/SKILL.md",1,8]]
```

Only full `/docs/get` and conditional `/docs/put` for this path are available to the specialist. GET returns the effective document in the assignment's bank and a `procedure` receipt. `procedure.parent` binds base bank, path, project, role, parent revision and digest. A local revision of zero means inheritance, not a saved copy. Use `procedure.local_rev` as `expected_rev` and echo `procedure.parent` as `metadata.parent` with the complete approved replacement. The service records the authenticated actor in revision metadata separately from `author`. Other metadata and tags are not part of this operation. After an uncertain reply, reread and compare the local revision, lineage and exact content; never bump an expected revision blindly.

Only trusted, reviewed content derived from the base and this project belongs here. No promotion, arbitrary source-scope inference, chained overlays, cross-team sharing or live membership lookup. Reads use one database snapshot; writes hold the document lock and check the parent under row lock. Hidden, malformed or stale heads do not authorize inheritance. A separate trusted administrator can inspect local history. Stop the old listener when revoking a credential; no request argument refreshes deployment authority.

## What every deployment needs

- **Postgres with pgvector 0.8 or newer.** Stage 1 (`hybrid_chunk`) sets `hnsw.iterative_scan`,
  which arrived in pgvector 0.8. The tests and the bundled `docker-compose.yml` run Postgres 16
  (`pgvector/pgvector:pg16`); other versions are expected to work and are not tested here.
  Check what the server has:

  ```sql
  SELECT extversion FROM pg_extension WHERE extname = 'vector';   -- 0.8.x or newer
  SELECT * FROM pg_available_extensions WHERE name = 'vector';    -- what could be installed
  ```

  A provider that ships an older pgvector cannot run Prospecta: Stage 1 needs 0.8
  (`ALTER EXTENSION vector UPDATE;` after the provider offers it).
- **`prospecta-cli` and an embedding endpoint.** Use `PROSPECTA_EMBED_BASE_URL` and
  `PROSPECTA_EMBED_MODEL` with an OpenAI-compatible embedding service. A local service
  can be keyless. Python plugins are not loaded by the native binaries.
- **`DATABASE_URL`**, and the role it names may `CREATE EXTENSION` (or the extension is already
  installed: in shared-database mode, `PROSPECTA_SCHEMA`, Prospecta never creates extensions,
  `docs/source-contract.md`).

### Service processing boundary

For strict `/retain`, `/lookup`, `/index`, `/reconcile` and `/remove`, **upgrade every
reachable replica first**. A server supporting strict note operations may still reject
strict source operations. Older
binaries may silently ignore `require_zdr`. Drain them or isolate upgraded listeners
before use, and ensure the proxy preserves the JSON body. On upgraded replicas send
`"require_zdr":true` on every operation, not a `/docs/list` probe. A replacement
listener or another replica with loopback, mixed, absent or unsupported routes refuses
before processing. This protects onward model transfers, not transport to Prospecta
itself. Keep checking the receipt and never downgrade a refused request.

`prospecta-serve` no longer accepts `PROSPECTA_ZDR_ATTESTED` as evidence. It checks
configured inference destinations before running application commands (including
background indexing). An unsupported destination refuses the service operations
with HTTP 503 `reason: retention`, even if the operation would not use that role.
Check the whole configuration before upgrading. `/healthz` is **not** a policy test.

- Supported external routes are exactly `https://openrouter.ai/api/v1/embeddings`
  (base `https://openrouter.ai/api/v1`), `/api/v1/rerank`, `/api/v1/chat/completions`
  and `/api/v1/systemone` on that same HTTPS origin for their corresponding roles.
  Use `OPENROUTER_API_KEY` for embeddings, not an inherited OpenAI key.
  The [System One request schema](https://openrouter.ai/docs/api/api-reference/systemone/submit-a-system-one-request)
  binds `DecisionsRequest.provider` to `ProviderPreferences` including `zdr`,
  `data_collection` and `allow_fallbacks`. Only the decision role uses this path. No arbitrary
  compatible URL, alternate hostname or direct OpenAI endpoint is admitted.
- Every OpenRouter payload requests `provider.zdr=true`, `data_collection="deny"`
  and `allow_fallbacks=false`. The [routing contract](https://openrouter.ai/docs/guides/routing/provider-selection)
  is enforced by the router, not by a local model list. **`attested` reports enforcement
  of that request contract**, not proof of downstream deletion. [OpenRouter's policy](https://openrouter.ai/docs/guides/features/zdr)
  can allow Safety Retention, implicit caching and exceptions. Before handling strict
  workloads, require ZDR-only guardrails for the actual keys, exclude Safety Retention,
  review BYOK overrides, and disable content logging, shadow routing and optional tools.
  The service does not inspect those settings. Do not use this receipt alone as proof
  of stricter contractual guarantees. Authorization to send content is separate.
- A literal `http[s]://127.0.0.1:PORT/...` with no HTTP(S) or all-proxy setting is
  an **internal** transport, not a verified external route. It can receive payloads;
  the service cannot determine whether a local process logs or relays them. Use only
  controlled local processes inside the deployment boundary. Any configured internal
  route makes the deployment `unattested`; do not use it for strict clients. No
  configured external route also yields `unattested`.

This is a service guarantee. Direct database clients, including `prospecta-cli --local`,
embedded hosts and legacy Python are not protected by the HTTP policy. Do not expose
those paths to restricted consumers. No service setting changes an existing bank's
embedding space.

### Embedding endpoint and credential selection

The service and CLI require a nonempty `PROSPECTA_EMBED_MODEL` to enable embeddings.
With no explicit base URL, a nonempty `OPENROUTER_API_KEY` selects OpenRouter, otherwise a
nonempty `OPENAI_API_KEY` selects OpenAI. With neither, the embedder is disabled.

**An explicit `PROSPECTA_EMBED_BASE_URL` overrides the destination, not credential selection.**
The direct client can send the first nonempty key in that same order even to a custom endpoint.
The HTTP service additionally applies the processing boundary above. The engine
never infers the key from the hostname. For keyless endpoints unset both keys in that process.
For a keyed endpoint use trusted HTTPS and expose only its intended credential. Do not put
secrets in endpoint URLs or model labels; startup diagnostics include both. Do not change a
live deployment's provider settings without reviewing the bank's embedding space.

### Choose the embedding width once

A bank's `embedding_dim` is fixed when it is created and the embedder must produce exactly
that width (`prospecta-cli health` prints `PROSPECTA DOWN` if it does not).

The native engine requests the stored dimension. Choose a model that supports it.
Use a new bank for a different model even when the width is the same.

### Configure, migrate, create the bank

```bash
export DATABASE_URL='postgres://USER:PASSWORD@HOST:5432/prospecta'
export PROSPECTA_BANK=mybank
prospecta-cli migrate
prospecta-cli create-bank --local --id mybank --embedding-dim 1536
```

`create-bank` stores hybrid retrieval and cross-encoder defaults. Set the provider URLs,
models and keys separately (see [recall stages](recall-stages.md)). Without a reranker
Stage 1 order stands. Retain requires embeddings but not chat inference.

### Smoke test

```bash
prospecta-cli retain --local "The beacon uses copper" --source beacon.md
prospecta-cli search --local "beacon material"
```

On a fresh bank, expect one hit with `source` `beacon.md` and the original text.
The following operator query

```sql
SELECT bank_id, channel_config, recall_config, link_config FROM banks;
```

shows the stored config; `channel_config` names `hybrid_chunk`.

### Caveats common to every substrate

- **Per-bank HNSW indexes.** `create_bank` builds three partial indexes
  (`docs/schema.md`). On a populated table the first build takes seconds to minutes; build the
  bank once, load, then query. For a bulk load scale the database up first.
- **Migration `0020` rewrites `memory_items`.** Read `docs/exact-tsv.md` before upgrading a
  database that already holds a bank.
- **Connections.** One service process shares one pool: `PROSPECTA_DB_POOL_MAX` (1–1024, default 10),
  `PROSPECTA_DB_POOL_IDLE_SECONDS` (1–86400, default 60). `PROSPECTA_REQUEST_TIMEOUT` (1–3600 seconds,
  default 30) controls pool acquisition and HTTP reads, not PostgreSQL statement timeout or a total
  request deadline. The service supplies a separate 10-second connection budget. Empty settings use
  defaults; invalid numeric values fail before migration. Put PgBouncer in front only for many processes.
- **Service startup.** An empty `PROSPECTA_SCHEMA` is unscoped; invalid explicit schemas are refused.
  `PROSPECTA_SKIP_MIGRATE=1` is the only skip flag. Otherwise an explicit `PROSPECTA_MIGRATIONS_DIR`
  takes precedence over `db/migrations` then `/usr/local/share/prospecta/migrations`. If neither
  default exists and no path was supplied, startup does not migrate. Check the ledger independently.
- **TLS and secrets.** `DATABASE_URL` holds the password: treat it as a secret. Add
  `?sslmode=require` for any network connection.
- **Backups.** `prospecta-cli backup` / `restore` (`docs/backup-restore.md`), and your provider's.

## Docker (the default)

The repository's `docker-compose.yml` runs `pgvector/pgvector:pg16` with database, user
`prospecta` and the password from `POSTGRES_PASSWORD` (`.env.example`), on port 5432, with a
named volume.

```bash
cp .env.example .env            # set POSTGRES_PASSWORD and the matching DATABASE_URL
export DATABASE_URL=postgresql://prospecta:<POSTGRES_PASSWORD>@localhost:5432/prospecta
prospecta-cli --bank prospecta init --compose --embedding-dim 1536
```

`init` requires `DATABASE_URL`. Only `--compose` starts the `postgres` service from
`$PROSPECTA_HOME/docker-compose.yml` or the current directory. It uses `docker compose up -d
--wait` (`--substrate-timeout` in seconds). Omit `--compose` or use `--no-substrate` with
an external database. Select `--bank` explicitly: for compatibility `init` defaults to
`default`, whereas other commands default to `prospecta`. `PROSPECTA_BANK` sets both.
Width precedence is `--embedding-dim`, `PROSPECTA_EMBEDDING_DIM`, then 1536. Repeating
`init` with a different width fails rather than reconfiguring a bank. Migration commits
before bank creation; retrying runs the normal migration recovery path.

## Local Postgres (no Docker)

1. Install Postgres and pgvector: macOS `brew install postgresql@16 pgvector`; Debian / Ubuntu
   `apt install postgresql-16 postgresql-16-pgvector` (an older distribution may ship an old
   pgvector: check `apt show postgresql-16-pgvector`, or build from source with the server dev
   headers: `git clone https://github.com/pgvector/pgvector && cd pgvector && make && sudo make install`).
2. Create the database and the extension, as a role that may:

   ```bash
   createdb prospecta
   psql -d prospecta -c 'CREATE EXTENSION vector;' -c '\dx vector'
   ```

   "could not open extension control file" means pgvector is not installed where this server
   looks: check `pg_config --sharedir`.
3. `export DATABASE_URL='postgres://localhost:5432/prospecta'`, then
   `prospecta-cli --bank prospecta init --no-substrate --embedding-dim 384` (the sentence-transformers width).

A unix socket or localhost needs no TLS; if you expose the server, add `sslmode=require` and
server certificates.

## Neon

1. Create a project in the Neon console, in the region nearest the application (it cannot be
   changed without a migration).
2. Copy the connection string; keep its `?sslmode=require`:
   `postgres://USER:PASSWORD@ep-<id>.<region>.aws.neon.tech/neondb?sslmode=require`.
3. Enable pgvector: console, Project, Extensions, `vector`; or in the SQL editor
   `CREATE EXTENSION vector;`. Check `extversion` as above.
4. `export DATABASE_URL=...` and `prospecta-cli --bank prospecta init --no-substrate --embedding-dim 1536`.
   Prospecta creates its tables inside the database Neon provisioned (`neondb`); create another
   database in the console first if you want a separate one.

Neon suspends an idle project: the first query after a pause waits 5 to 15 seconds for the
compute (paid tiers reduce this). Index builds on a small compute are slow: scale up before a
bulk load. Network distance to the region is paid on every query: co-locate.

## Azure Database for PostgreSQL, Flexible Server

```bash
az login && az account set --subscription <SUBSCRIPTION_ID>

az postgres flexible-server create --name prospecta-pg --resource-group <RG> --location <REGION> \
  --tier Burstable --sku-name Standard_B1ms --version 16 --storage-size 32 \
  --admin-user prospecta --admin-password '<STRONG_PASSWORD>' --public-access 0.0.0.0
```

`--public-access 0.0.0.0` opens the firewall to the internet: for anything real restrict it
(`az postgres flexible-server firewall-rule create --resource-group <RG> --name prospecta-pg
--rule-name allow-app --start-ip-address <IP> --end-ip-address <IP>`) or use VNet
integration. Creation takes 5 to 10 minutes.

Allow the extension (the parameter change needs a restart), then create the database and the
extension:

```bash
az postgres flexible-server parameter set --resource-group <RG> --server-name prospecta-pg \
  --name azure.extensions --value VECTOR
az postgres flexible-server restart --resource-group <RG> --name prospecta-pg

psql "host=prospecta-pg.postgres.database.azure.com port=5432 dbname=postgres user=prospecta sslmode=require" \
  -c 'CREATE DATABASE prospecta'
psql "host=prospecta-pg.postgres.database.azure.com port=5432 dbname=prospecta user=prospecta sslmode=require" \
  -c 'CREATE EXTENSION vector'
```

Then `export DATABASE_URL='postgres://prospecta:<STRONG_PASSWORD>@prospecta-pg.postgres.database.azure.com:5432/prospecta?sslmode=require'`
and `prospecta-cli --bank prospecta init --no-substrate --embedding-dim 1536`.

Check the pgvector version your region and server version offer (`pg_available_extensions`,
above) before committing: it varies, and `hybrid_chunk` needs 0.8. TLS is enforced, so
`sslmode=require` is mandatory. Burstable `Standard_B1ms` is for development; a large bank's
HNSW build wants a memory-optimised SKU for the build, which you can scale down afterwards.
Backups are automatic; high availability is chosen at creation or with
`az postgres flexible-server update`.

None of the provisioning commands above are exercised by the test suite; they are the
provider's documented steps as last written.
