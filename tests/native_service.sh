#!/usr/bin/env bash
# Native deployment contract. No database, Python package or runtime required.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -r -- "$work"' EXIT
server=$work/prospecta-serve
PROSPECTA_CORE_SO="${PROSPECTA_CORE_SO:-$PWD/native/build/libprospecta_core.so}" bash scripts/build_serve.sh "$server"
[[ -s $server && $(stat -c %s "$server") -lt 16777216 ]]
ldd "$server" > "$work/links"
if grep -Ei 'python|libleanshared|libprospecta_core|not found' "$work/links"; then exit 1; fi
for lib in libcurl.so libpq.so; do grep -Fq "$lib" "$work/links"; done
nm -u "$server" > "$work/imports"
if grep -F 'prospecta_' "$work/imports"; then exit 1; fi

cli=$work/prospecta-cli
PROSPECTA_CORE_SO="${PROSPECTA_CORE_SO:-$PWD/native/build/libprospecta_core.so}" bash scripts/build_cli.sh "$cli"
for op in sync-docs index; do
    [[ $("$cli" --help) == *"$op"* ]]
    [[ $(env -i "$cli" "$op" --help) == *"$op PATH"* ]]
    rc=0
    env -i "$cli" "$op" . >"$work/out" 2>&1 || rc=$?
    [[ $rc == 2 ]]
    grep -Fq DATABASE_URL "$work/out"
done

help=$("$server" --help)
[[ $help == *prospecta-serve* && $help == *DATABASE_URL* ]]
[[ $("$server" --version) == *abi=1*lean_ping=42* ]]
[[ $("$server" --check-core) == *'ok abi=1'*'ping=42'* ]]
refuses() {
    local message=$1 rc=0
    shift
    env -i PATH="$PATH" "$@" "$server" >"$work/out" 2>&1 || rc=$?
    [[ $rc == 2 ]] && grep -Fq "$message" "$work/out"
}
refuses DATABASE_URL
refuses PROSPECTA_SERVICE_TOKEN DATABASE_URL=unused PROSPECTA_SERVICE_HOST=0.0.0.0
refuses PROSPECTA_EMBEDDING_DIM DATABASE_URL=unused PROSPECTA_EMBEDDING_DIM=invalid

src=native/prospecta_serve_main.c
for module in dream_feedback retain_banks lookup parity; do
    grep -Fq "prospecta_ep_${module}_register" "$src"
done
if grep -E 'handle_not_implemented|\.promote_fn' "$src"; then exit 1; fi
grep -Fq 'prospecta_pg_migrate_run' "$src"
grep -Fq build_engine.sh scripts/build_serve.sh
grep -Fq pg_migrate scripts/build_engine.sh
for unit in ep_dream_feedback ep_banks ep_retain ep_lookup; do
    grep -Fq "$unit.c" scripts/build_serve.sh
done
[[ ! -e prospecta/service.py ]]
# BuildKit reads -f separately from the context and cannot follow a symlink outside deploy/.
cmp Dockerfile deploy/Dockerfile.bare
if grep -Ev '^\s*#' Dockerfile | grep -Ei '\b(python3?|pip3?|uv)\b'; then exit 1; fi
for part in 'AS builder' 'AS runtime' scripts/build_core.sh scripts/build_serve.sh scripts/build_cli.sh \
            'COPY db/migrations/' 'ENTRYPOINT ["/usr/local/bin/prospecta-serve"]' /healthz; do
    grep -Fq "$part" Dockerfile
done
echo 'native service: linked engine, startup guards and deployment contract passed'
