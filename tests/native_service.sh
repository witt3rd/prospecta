#!/usr/bin/env bash
# Native deployment contract. No database, Python package or runtime required.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -r -- "$work"' EXIT
server=$work/prospecta-serve
# Tier 1 separately checks the legacy shared ABI. Native builds no longer
# produce this artifact as a side effect. Do not test an older library.
core=${PROSPECTA_CORE_SO:-$PWD/native/build/libprospecta_core.so}
if [[ ! -f $core || ${core%.so}.service.o -nt $core || VERSION -nt $core ||
      spec/lean-toolchain -nt $core || spec/ExportHeader.lean -nt $core ]]; then
    bash scripts/build_core.sh "$core"
fi
PROSPECTA_CORE_SO="$core" bash scripts/build_serve.sh "$server"
bash tests/native_ownership.sh "$work/libprospecta_service_engine.o"
bash tests/native_abi.sh
# Check route drift when the optional client is present. Never invoke Python.
if [[ -d sdk/python ]]; then
    bash sdk/python/generate.sh | cmp - sdk/python/prospecta_client/_routes.py
fi
(cd spec && PATH="$(bash ../scripts/lean_bin.sh):$PATH" lake env lean --run ../tests/BankContract.lean)
(cd spec && PATH="$(bash ../scripts/lean_bin.sh):$PATH" lake env lean --run ../tests/RetainContract.lean)
(cd spec && PATH="$(bash ../scripts/lean_bin.sh):$PATH" lake env lean --run ../tests/LedgerContract.lean)
(cd spec && PATH="$(bash ../scripts/lean_bin.sh):$PATH" lake env lean --run ../tests/DreamContract.lean)
(cd spec && PATH="$(bash ../scripts/lean_bin.sh):$PATH" lake env lean --run ../tests/ArchiveSettings.lean)
(cd spec && PATH="$(bash ../scripts/lean_bin.sh):$PATH" lake env lean --run ../tests/AnswerContract.lean)
(cd spec && PATH="$(bash ../scripts/lean_bin.sh):$PATH" lake env lean --run ../tests/RecallContract.lean)
(cd spec && PATH="$(bash ../scripts/lean_bin.sh):$PATH" lake env lean --run ../tests/SearchContract.lean)
(cd spec && PATH="$(bash ../scripts/lean_bin.sh):$PATH" PROSPECTA_SOURCE_SCHEMA=host_app \
    PROSPECTA_SOURCE_VIEWS=' records , extra ' PROSPECTA_INDEX_CONCURRENCY=3 lake env lean --run ../tests/SourceSettings.lean)
(cd spec && PATH="$(bash ../scripts/lean_bin.sh):$PATH" lake env lean --run ../tests/SourceContract.lean)
bash tests/native_source_settings.sh "$server"
(
    cd spec
    export PATH="$(bash ../scripts/lean_bin.sh):$PATH"
    export PROSPECTA_EMBED_BASE_URL=https://fixture.invalid/v1 PROSPECTA_EMBED_MODEL=openrouter/openai/fixture
    export OPENROUTER_API_KEY=router-fixture OPENAI_API_KEY=openai-fixture
    lake env lean --run ../tests/EmbeddingSettings.lean
    # The adapter must not read configuration at build time, or accept ABI drift.
    lake env lean --run FactoryBinding.lean .lake/build/ir/ProspectaSpec/FFI/Embeddings.c >"$work/adapter"
    cmp "$work/adapter" "$work/.engine_obj/factory.c"
    printf '%s\n' 'LEAN_EXPORT lean_object* prospecta_lean_embed_config(uint32_t);' >"$work/wrong-abi"
    if lake env lean --run FactoryBinding.lean "$work/wrong-abi" >"$work/out" 2>&1; then exit 1; fi
    grep -q 'unexpected Lean factory ABI' "$work/out"
    PROSPECTA_QUERY_WRITER_API_KEY=fixture PROSPECTA_SYNTH_URL=fixture \
        lake env lean --run EngineBinding.lean ../native/engine.c .lake/build/ir/ProspectaSpec/FFI/Engine.c >"$work/engine"
    cmp "$work/engine" "$work/.engine_obj/engine.c"
    grep -Fq 'switch (kind)' "$work/engine"
    if grep -Eq 'strcmp\(kind|"op"|engine_inspect\(p\)' "$work/engine"; then exit 1; fi
    # A foreign arm must be bound exactly once; no silent default on drift.
    for fault in incomplete duplicate; do
        awk -v fault="$fault" '/strcmp\(kind, "elapsed"/ {
            if (fault == "incomplete") next
            sub(/"elapsed"/, "\"sleep\"")
        } { print }' ../native/engine.c >"$work/bad-engine"
        if lake env lean --run EngineBinding.lean "$work/bad-engine" \
            .lake/build/ir/ProspectaSpec/FFI/Engine.c >"$work/out" 2>&1; then exit 1; fi
        grep -q "$fault effect handler" "$work/out"
    done
    if lake env lean --run EngineBinding.lean ../native/engine.c "$work/wrong-abi" >"$work/out" 2>&1; then exit 1; fi
    grep -q 'unexpected provider binding ABI' "$work/out"
    lake env lean --run ../tests/ServiceSettings.lean
    unset PROSPECTA_EMBED_BASE_URL PROSPECTA_EMBED_MODEL OPENROUTER_API_KEY OPENAI_API_KEY
    lake env lean --run ../tests/ServiceRoutes.lean --inventory | LC_ALL=C sort >"$work/registered"
    awk '$2=="GET" || $2=="POST" {print "/" $2 $3, $5}' ../docs/public-contract.md | LC_ALL=C sort >"$work/documented"
    diff -u "$work/registered" "$work/documented"
    echo 'HTTP inventory: method, path, command, public audit and duplicate refusal checks passed'
    DATABASE_URL=private-marker PROSPECTA_SCHEMA=private-marker PROSPECTA_SERVICE_TOKEN=private-marker \
        lake env lean --run ServiceBinding.lean ../native/prospecta_serve_main.c \
        .lake/build/ir/ProspectaSpec/FFI/Engine.c >"$work/service-binding"
    cmp "$work/service-binding" "$work/.serve_obj/prospecta_serve_main.c"
    if lake env lean --run ServiceBinding.lean ../native/prospecta_serve_main.c "$work/wrong-abi" >"$work/out" 2>&1; then exit 1; fi
    grep -q 'unexpected service configuration ABI' "$work/out"
)
(cd spec && env -u PROSPECTA_PROBE_MODEL PATH="$(bash ../scripts/lean_bin.sh):$PATH" \
    PROSPECTA_RERANKER_MODEL=rerank PROSPECTA_RERANK_MODEL=wrong PROSPECTA_DECISION_MODEL=decision \
    PROSPECTA_QUERY_WRITER_MODEL=writer PROSPECTA_SYNTH_MODEL=synth PROSPECTA_JUDGE_MODEL=judge \
    PROSPECTA_WITNESS_MODEL=witness PROSPECTA_EMBED_MODEL=wrong lake env lean --run ../tests/ProviderSettings.lean)
(cd spec && PATH="$(bash ../scripts/lean_bin.sh):$PATH" PROSPECTA_ZDR_ATTESTED=1 \
    PROSPECTA_DOCS_REINDEX_MODE=async lake env lean --run ../tests/DocumentSettings.lean)
grep -Fq 'CREATE TABLE IF NOT EXISTS skeletal_epochs' db/migrations/0025_queryable_epochs.sql
grep -Fq 'escape_pointers JSONB' db/migrations/0025_queryable_epochs.sql
grep -Fq 'ALTER TABLE memory_items' db/migrations/0025_queryable_epochs.sql
grep -Fq 'idx_memory_items_lineage' db/migrations/0025_queryable_epochs.sql
grep -Fq 'USING gin' db/migrations/0027_epoch_search.sql
[[ -s $server && $(stat -c %s "$server") -lt 16777216 ]]
ldd "$server" > "$work/links"
if grep -Ei 'python|libleanshared|libprospecta_core|not found' "$work/links"; then exit 1; fi
for lib in libcurl.so libpq.so; do grep -Fq "$lib" "$work/links"; done
nm -u "$server" > "$work/imports"
if grep -F 'prospecta_' "$work/imports"; then exit 1; fi

cli=$work/prospecta-cli
PROSPECTA_CORE_SO="$core" bash scripts/build_cli.sh "$cli" 2>&1 | tee "$work/cli-build"
if grep -qi 'warning:' "$work/cli-build"; then exit 1; fi
(
    cd spec
    export PATH="$(bash ../scripts/lean_bin.sh):$PATH"
    lake env lean --run ../tests/CliGlobals.lean
    DATABASE_URL=private-marker PROSPECTA_SERVICE_TOKEN=private-marker lake env lean --run CliBinding.lean \
        ../native/prospecta_cli_main.c .lake/build/ir/ProspectaCli.c >"$work/cli-binding"
    cmp "$work/cli-binding" "$work/.cli_obj/prospecta_cli_main.c"
    if lake env lean --run CliBinding.lean ../native/prospecta_cli_main.c "$work/wrong-abi" >"$work/out" 2>&1; then exit 1; fi
    grep -q 'unexpected CLI preparation ABI' "$work/out"
)
if grep -Eq 'getenv\(|parse_global_opt|strcmp\(argv' native/{prospecta_cli_main,cli_http}.c; then exit 1; fi
# Exercise the CLI already built above, without a second build or Python HTTP server.
[[ -s $cli && $(stat -c %s "$cli") -lt $((16*1024*1024)) ]]
ldd "$cli" >"$work/cli-links"
if grep -Ei 'python|libleanshared|libprospecta_core' "$work/cli-links"; then exit 1; fi
for lib in libcurl.so libpq.so; do grep -Fq "$lib" "$work/cli-links"; done
pin=$(<spec/lean-toolchain)
label="$(<VERSION)-lean${pin##*:v}"
[[ $(env -i "$cli" --version) == "prospecta-cli $label (abi=1, lean_ping=42)" ]]
[[ $(env -i "$cli" --check-core) == "ok abi=1 version=$label ping=42" ]]
cli_error() {
    local expected=$1 message=$2 rc=0; shift 2
    env -i "$cli" "$@" >"$work/out" 2>&1 || rc=$?
    [[ $rc == "$expected" ]] && grep -Fq "$message" "$work/out" || { echo "expected $expected: $message, got $rc" >&2; exit 1; }
}
[[ $(env -i "$cli" --help) == *prospecta-cli* ]]
cli_error 2 'Usage: prospecta-cli'
cli_error 2 'unknown option' --not-an-option
cli_error 2 'unknown command' not-a-command
cli_error 2 DATABASE_URL migrate
cli_error 2 'invalid schema' --database-url unused --schema 'bad;schema' migrate
cli_error 1 'PROSPECTA DOWN:' health
cli_error 1 'database_ok' health --json
jq -e '.ok==false and .database_ok==false and .embedder_ok==false' "$work/out" >/dev/null
cli_error 4 'invalid bank id' --bank ../bad retain hello
cli_error 4 '1..4096' create-bank --id good-bank --embedding-dim 99999
cli_error 4 'invalid --profile' create-bank --id good-bank --embedding-dim 384 --profile bogus
cli_error 4 'JSON object' set-profile --profile-config '[]'
report=$(env -i "$cli" config)
[[ $report == *'database_url:  (unset)'*'service_token: (unset)'* ]]
report=$(env -i DATABASE_URL=postgresql://unit:private-marker@db.example:5432/prospecta PROSPECTA_SERVICE_TOKEN=private-marker "$cli" config)
[[ $report == *'postgresql://unit:****@db.example:5432/prospecta'*'service_token: ****'* && $report != *private-marker* ]]
(
    install -m755 tests/fixtures/provider.sh "$work/provider"
    FIXTURE_ROUTES="$work/cli-routes" socat -d -d TCP4-LISTEN:0,bind=127.0.0.1,fork EXEC:"$work/provider" 2>"$work/listen" & mock=$!
    trap 'kill "$mock" 2>/dev/null || :' EXIT
    for i in {1..100}; do grep -q 'listening on' "$work/listen" && break; sleep .05; done
    endpoint=$(awk '/listening on/ {print $NF;exit}' "$work/listen"); [[ $endpoint == 127.0.0.1:* ]]
    remote=(--service-url "http://$endpoint/cli")
    call() { env -i "$cli" "${remote[@]}" --token fixture "$@"; }
    call create-bank --id alpha-1 --embedding-dim 384 --profile staging --mission verify --profile-config '{"recall_allowed":true}' | grep -F "Bank 'alpha-1' ready" >/dev/null
    call --bank alpha-1 set-profile --profile lived_experience | grep -F '"lived_experience"'
    printf 'hello from file' >"$work/note"
    [[ $(call --bank alpha-1 retain "@$work/note" --tags 'tag1, tag2' --create) == doc-42 ]]
    hit=$(call --bank alpha-1 search 'alpha query' --limit 5 --depth deep --include-superseded)
    [[ $hit == *score=0.9123* && $hit == *notes/a.md* ]]
    preview=$(call --bank alpha-1 dream --no-include-harmful)
    [[ $preview == *'dream [dry-run] bank=alpha-1'*merge_near_duplicate* ]]
    call stats | grep -F prospecta
    call stats --accounting | grep -F 'notes_tracked     5'
    [[ $(grep -cx /cli/retain "$work/cli-routes") == 1 && $(grep -cx /cli/lookup "$work/cli-routes") == 1 ]]
    cli_error 3 'forbidden bank' "${remote[@]}" stats
    cli_error 4 'bad lookup' "${remote[@]}" search hello
    cli_error 2 'internal failure' "${remote[@]}" dream
)
report=$(env -i PROSPECTA_BANK=env PROSPECTA_SCHEMA=env PROSPECTA_SERVICE_URL=http://env.invalid \
    PROSPECTA_SERVICE_TOKEN=private-marker DATABASE_URL=private-marker "$cli" --bank=first --bank last \
    --schema=example --service-url=https://api.invalid/private-marker --token=private-marker -- config)
[[ $report == *'bank:          last'* && $report == *'schema:        example'* && $report == *'https://api.invalid'* ]]
[[ $report != *private-marker* && $report != *env.invalid* ]]
for bad in --token-typo=private-marker private-marker; do
    rc=0; env -i "$cli" "$bad" >"$work/out" 2>&1 || rc=$?
    [[ $rc == 2 ]] && grep -q 'unknown' "$work/out" || exit 1
    if grep -q private-marker "$work/out"; then exit 1; fi
done
for op in sync-docs index sweep; do
    [[ $("$cli" --help) == *"$op"* ]]
    [[ $(env -i "$cli" "$op" --help) == *"$op PATH"* ]]
    rc=0
    env -i "$cli" "$op" . >"$work/out" 2>&1 || rc=$?
    [[ $rc == 2 ]]
    grep -Fq DATABASE_URL "$work/out"
done

for bad in 0 -1 nan 0.0001 4294967.296; do
    rc=0
    env -i DATABASE_URL=unused "$cli" sweep "$work" --interval "$bad" >"$work/out" 2>&1 || rc=$?
    [[ $rc == 2 ]]
    grep -Fq -- '--interval' "$work/out"
done
[[ $(env -i "$cli" eval --help) == *'--ablate'* ]]
# Invalid panels must fail before touching PostgreSQL or a provider.
for invalid_panel in '' '## Q1\nmissing gold' '## Q1\ngold: only.md' '## A\nx\ngold: a\n## A\ny\ngold: b' '### Q2\nquestion: x'; do
    printf '%b\n' "$invalid_panel" > "$work/questions"
    rc=0
    env -i DATABASE_URL=unused "$cli" eval "$work/questions" >"$work/out" 2>&1 || rc=$?
    [[ $rc == 4 ]]
done
[[ $(env -i "$cli" import hindsight --help) == *'--source-model'* ]]
for bad in '--batch 0' '--all-banks --hindsight-bank sample'; do
    rc=0
    env -i DATABASE_URL=unused "$cli" import hindsight --source-model sample $bad >"$work/out" 2>&1 || rc=$?
    [[ $rc == 1 ]]
    grep -Eq 'invalid batch|choose one source' "$work/out"
done
for op in init backup restore; do
    [[ $(env -i "$cli" "$op" --help) == *"prospecta-cli $op"* ]]
    rc=0
    env -i PATH=/nonexistent "$cli" "$op" >"$work/out" 2>&1 || rc=$?
    [[ $rc == 1 ]]
    grep -q DATABASE_URL "$work/out"
done
for op in create-bank set-profile feedback stats retain search dream; do
    [[ $(env -i "$cli" --help) == *"$op"* ]]
    [[ $(env -i "$cli" "$op" --help) == *'--local'* ]]
done
# Check rejection before opening a database or contacting a service.
invalid() {
    local rc=0
    env -i "$cli" "$@" >"$work/out" 2>&1 || rc=$?
    [[ $rc == 4 ]]
}
invalid search text --depth shallow
invalid search text --mode semantic
invalid search text --limit 0
invalid search text --limit 500
invalid set-profile
invalid dream --cosine-threshold 1.5
invalid dream --promote-used-min 0
invalid dream --as-of-date 2026-02-29
invalid dream --target-bank prospecta
invalid dream --jaccard-threshold 1.01
invalid dream --include-harmful --no-include-harmful
invalid retain text --index-text obsolete
invalid retain text --stdin
invalid create-bank --local --id 'bad bank' --embedding-dim 3
invalid create-bank --id trial --embedding-dim 3 --profile bogus
invalid create-bank --id trial --embedding-dim 3 --profile-config '[]'
invalid set-profile --profile-config 'not-json'
invalid create-bank --id trial --embedding-dim 3 --mission --local
invalid set-profile --profile-config '{"window":-1}'
invalid set-profile --profile ''
invalid --bank '' set-profile --profile staging
invalid --bank '' stats --local --bank-only
invalid --bank '  ' feedback --document-id 11111111-2222-3333-4444-555555555555 --signal used
invalid feedback --document-id bad --signal recalled
invalid feedback --document-id 11111111-2222-3333-4444-555555555555 --signal bogus
invalid feedback --document-id 11111111-2222-3333-4444-555555555555 --signal harmful --context '[]'

for url in 'postgresql://example:private-marker@localhost/db?password=private-marker' 'host=localhost password=private-marker'; do
    report=$(env -i DATABASE_URL="$url" PROSPECTA_SERVICE_URL='https://localhost/private-marker?token=private-marker' "$cli" config)
    [[ $report != *private-marker* ]]
done
help=$(env -i PROSPECTA_DREAM_GRANTS=private-marker PROSPECTA_SERVICE_TOKEN=private-marker \
    PROSPECTA_SYNTH_API_KEY=private-marker PROSPECTA_SYNTH_MODEL=private-marker "$server" --help)
for role in RERANK DECISION QUERY_WRITER SYNTH PROBE WITNESS JUDGE; do
    model=$role
    if [[ $role == RERANK ]]; then model=RERANKER; fi
    for key in "${role}_URL" "${role}_API_KEY" "${model}_MODEL"; do
        [[ $(grep -c "^  PROSPECTA_$key " <<<"$help") == 1 ]]
    done
    if grep -Fq "PROSPECTA_${model}_MODEL" native/engine.c; then exit 1; fi
done
[[ $help == *prospecta-serve* && $help == *DATABASE_URL* && $help != *private-marker* ]]
[[ $help == *'PROSPECTA_DREAM_GRANTS'*'default deny'* && $help == "$(env -i "$server" -h)" ]]
[[ $(grep -c PROSPECTA_DREAM_GRANTS <<<"$help") == 1 ]]
for key in PROSPECTA_QUERYABLE_MEMORY PROSPECTA_ARCHIVE_ACL PROSPECTA_SOURCE_SCHEMA PROSPECTA_SOURCE_VIEWS PROSPECTA_INDEX_CONCURRENCY PROSPECTA_DOCS_REINDEX_MODE; do
    [[ $(grep -c "$key" <<<"$help") == 1 ]]
done
if grep -E 'PROSPECTA_DREAM_GRANTS|PROSPECTA_QUERYABLE_MEMORY|PROSPECTA_ARCHIVE_ACL|"dream_grants"' native/*.[ch]; then exit 1; fi
if grep -F 'PROSPECTA_ZDR_ATTESTED' native/*.c; then exit 1; fi
[[ $("$server" --version) == "prospecta-serve $label (abi=1, lean_ping=42)" ]]
[[ $("$server" --check-core) == "ok abi=1 version=$label ping=42" ]]
refuses() {
    local message=$1 rc=0
    shift
    env -i PATH="$PATH" "$@" "$server" >"$work/out" 2>&1 || rc=$?
    [[ $rc == 2 ]] && grep -Fq "$message" "$work/out"
}
refuses DATABASE_URL
refuses PROSPECTA_SERVICE_TOKEN DATABASE_URL=unused PROSPECTA_SERVICE_HOST=0.0.0.0
refuses 'expected exclusive actor' DATABASE_URL=unused PROSPECTA_ACTOR_TOKEN=private-marker
refuses 'expected exclusive actor' DATABASE_URL=unused PROSPECTA_AUTHORITY='[]'
refuses 'expected exclusive actor' DATABASE_URL=unused PROSPECTA_ACTOR_TOKEN=private-marker PROSPECTA_AUTHORITY='[]' PROSPECTA_SERVICE_TOKEN=private-marker
refuses 'invalid service authority' DATABASE_URL=unused PROSPECTA_ACTOR_TOKEN=private-marker PROSPECTA_AUTHORITY='["bank",["agent",1],["agent",1],[["unknown",["x"]]]]'
for policy in '["bank",["plugin",1],["agent",1],[["retain",[]]]]' \
              '["bank",["agent",1],["agent",1],[["profile",[]]],["base","path",1,1]]' \
              '["bank",["agent",1],["agent",1],[["accounting",["other"]]]]'; do
    refuses 'invalid service authority' DATABASE_URL=unused PROSPECTA_ACTOR_TOKEN=private-marker PROSPECTA_AUTHORITY="$policy"
done
if grep -q private-marker "$work/out"; then exit 1; fi
refuses PROSPECTA_EMBEDDING_DIM DATABASE_URL=unused PROSPECTA_EMBEDDING_DIM=invalid
refuses PROSPECTA_SERVICE_PORT DATABASE_URL=unused PROSPECTA_SERVICE_PORT=65536
refuses PROSPECTA_BANK DATABASE_URL=private-marker PROSPECTA_BANK=private-marker:invalid
if grep -q private-marker "$work/out"; then exit 1; fi
for schema in public pg_catalog information_schema MixedCase private-marker; do
    refuses PROSPECTA_SCHEMA DATABASE_URL=private-marker PROSPECTA_SCHEMA="$schema"
    if grep -q private-marker "$work/out"; then exit 1; fi
done
for arg in PROSPECTA_DB_POOL_MAX=0 PROSPECTA_DB_POOL_MAX=1025 PROSPECTA_DB_POOL_IDLE_SECONDS=86401 \
    PROSPECTA_REQUEST_TIMEOUT=3601 PROSPECTA_REQUEST_TIMEOUT=+3 'PROSPECTA_DB_POOL_MAX= 3' \
    PROSPECTA_DB_POOL_MAX=18446744073709551616; do
    refuses 'invalid pool/timeout' DATABASE_URL=unused "$arg"
done
if grep -Fq 'getenv(' native/prospecta_serve_main.c; then exit 1; fi
rc=0
env -i DATABASE_URL=unused PROSPECTA_SKIP_MIGRATE=1 PROSPECTA_EMBED_BASE_URL=/// PROSPECTA_EMBED_MODEL=fixture \
    OPENROUTER_API_KEY=private-marker timeout 5 "$server" >"$work/out" 2>&1 || rc=$?
[[ $rc == 1 ]] && grep -q 'failed to initialize embed client' "$work/out" || exit 1
if grep -q private-marker "$work/out"; then exit 1; fi

src=native/prospecta_serve_main.c
# Check generated registrations, not the obsolete C endpoint modules.
[[ $(grep -c 'prospecta_http_server_route_ex(srv,' "$work/.serve_obj/prospecta_serve_main.c") == 25 ]]
if grep -E 'prospecta_ep_.*register|strcmp\(argv' "$src"; then exit 1; fi
rc=0
env -i "$server" --unknown=private-marker >"$work/out" 2>&1 || rc=$?
[[ $rc == 2 && $(<"$work/out") == 'prospecta-serve: unknown argument' ]]
[[ $(env -i "$server" -V --unknown) == "$(env -i "$server" --version)" ]]
if grep -E 'handle_not_implemented|\.promote_fn' "$src"; then exit 1; fi
grep -Fq 'prospecta_pg_migrate_run' "$src"
grep -Fq build_engine.sh scripts/build_serve.sh
grep -Fq pg_migrate scripts/build_engine.sh
if grep -E '/ep_(dream_feedback|banks|retain|lookup|parity)\.c' scripts/build_serve.sh; then exit 1; fi
[[ ! -e prospecta/service.py && ! -e prospecta/cli/__main__.py ]]
if grep -Fq 'prospecta.cli.__main__' pyproject.toml; then exit 1; fi
[[ $(env -i "$cli" migrate-bank --help) == *'--verify-only'* ]]
for bad in '--target-bank old' '--batch-size 0' '--max-documents 0' '--embedding-dim 2001' '--embedding-model-id wrong' '--verify-only'; do
    rc=0
    env -i DATABASE_URL=unused PROSPECTA_EMBED_MODEL=fixture "$cli" migrate-bank --source-bank old \
        --confirm-backup $bad >"$work/out" 2>&1 || rc=$?
    [[ $rc == 4 ]]
done
for removed in link-pass drop-links keyword-index; do
    rc=0
    env -i "$cli" "$removed" >"$work/out" 2>&1 || rc=$?
    [[ $rc == 2 ]]
done
# BuildKit reads -f separately from the context and cannot follow a symlink outside deploy/.
cmp Dockerfile deploy/Dockerfile.bare
if grep -Ev '^\s*#' Dockerfile | grep -Ei '\b(python3?|pip3?|uv)\b'; then exit 1; fi
for part in 'AS builder' 'AS runtime' 'COPY VERSION VERSION' 'scripts/build_core.sh --native' scripts/build_serve.sh scripts/build_cli.sh \
            'COPY db/migrations/' 'ENTRYPOINT ["/usr/local/bin/prospecta-serve"]' /healthz; do
    grep -Fq "$part" Dockerfile
done
echo 'native service: linked engine, startup guards and deployment contract passed'
