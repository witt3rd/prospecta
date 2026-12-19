#!/usr/bin/env bash
# Optional argument: trusted 8a29e9f service binary to reproduce the pre-upgrade failures.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
stop() {
    if [[ -n ${server:-} ]]; then kill "$server" 2>/dev/null || true; wait "$server" || true; server=; fi
}
cleanup() {
    stop
    if [[ -n ${mock:-} ]]; then kill "$mock" 2>/dev/null || true; fi
    if [[ -n ${pg:-} ]]; then docker rm -fv "$pg" >/dev/null; fi
    rm -r -- "$work"
}
trap cleanup EXIT
pg=$(docker run -d -p 127.0.0.1::5432 -e POSTGRES_HOST_AUTH_METHOD=trust pgvector/pgvector:pg16)
url="postgresql://postgres@$(docker port "$pg" 5432/tcp)/postgres"
for i in {1..60}; do pg_isready -qd "$url" && break; sleep 1; done
sql() { psql -XAt -v ON_ERROR_STOP=1 -d "$url" -c "$1"; }
install -m755 tests/fixtures/provider.sh "$work/provider"
FIXTURE_ROUTES="$work/routes" socat -d -d TCP4-LISTEN:0,bind=127.0.0.1,fork EXEC:"$work/provider" 2>"$work/mock" & mock=$!
for i in {1..100}; do grep -q 'listening on' "$work/mock" && break; sleep .1; done
endpoint=$(awk '/listening on/ {print $NF; exit}' "$work/mock")
[[ $endpoint == 127.0.0.1:* ]]
current=native/build/prospecta-serve
start() {
    stop
    local binary=$1; shift
    : >"$work/server"
    env -i PATH="$PATH" DATABASE_URL="$url" PROSPECTA_SERVICE_PORT=0 PROSPECTA_QUERYABLE_MEMORY=1 \
        PROSPECTA_EMBED_BASE_URL="http://$endpoint/v1" PROSPECTA_EMBED_MODEL=fixture \
        "$@" "$binary" 2>"$work/server" & server=$!
    for i in {1..300}; do grep -q 'listening on' "$work/server" && break; kill -0 "$server" 2>/dev/null || break; sleep .1; done
    addr=$(awk '/listening on/ {print $NF; exit}' "$work/server")
    [[ $addr == 127.0.0.1:* ]] || { tail "$work/server"; exit 1; }
}
post() {
    local code
    code=$(curl --noproxy '*' -sS --max-time 20 --json "$2" "http://$addr/$1" -o "$work/result" -w '%{http_code}')
    [[ $code == "${3:-2}"* ]] || { head "$work/result" >&2; exit 1; }
    jq -ec . "$work/result"
}
mkdir "$work/v26"
cp db/migrations/00{01..26}_*.sql "$work/v26/"
start "${1:-$current}" PROSPECTA_MIGRATIONS_DIR="$work/v26"
[[ $(sql 'SELECT max(version) FROM prospecta_schema_version') == 26 ]]
post banks '{"bank_id":"trial","embedding_dim":3}' >/dev/null
post retain '{"bank":"trial","source":"fixture","content":"Copper lantern"}' | jq -e '.document_id != null'
for i in {0..13}; do
    post epochs/put "$(jq -cn --argjson seq "$i" '{bank:"trial",agent_id:"unit",session_id:"demo",epoch_seq:$seq,raw_wire_uri:"fixture://wire",visibility_scope:"shared",turns:[{role:"user",turn_index:0,content:"Copper lantern"}]}')" >/dev/null
done
ref='{"bank":"trial","agent_id":"unit","session_id":"demo","epoch_seq":0}'
probe='{"bank":"trial","query":"lantern","engine":"auto"}'
dream='{"bank":"trial","dry_run":true}'
post epochs/get "$ref" | jq -e '.epoch.skeletal_text|contains("Copper lantern")'
[[ $(sql "SELECT count(*) FROM skeletal_epochs WHERE bank_id='trial' AND standing='active' AND visibility_scope='shared'") == 14 ]]
if [[ $# -gt 0 ]]; then
    post ghost-probe "$probe" | jq -e '.visible_epoch_count==0'
    post dream "$dream" 500 | jq -e '.error=="failed to load notes for dreaming"'
    echo 'legacy: reproduced inline-only probe and failed dream snapshot'
fi
# Never upgrade the original, even in this disposable rehearsal.
stop
docker exec "$pg" pg_dump -U postgres -Fc postgres >"$work/fixture.dump"
docker exec "$pg" createdb -U postgres rehearsal
docker exec -i "$pg" pg_restore -U postgres --exit-on-error --single-transaction -d rehearsal <"$work/fixture.dump"
url=${url%/*}/rehearsal
[[ $(sql 'SELECT max(version) FROM prospecta_schema_version') == 26 ]]
start "$current"
[[ $(sql 'SELECT count(*) FROM prospecta_schema_version WHERE version IN (27,28)') == 2 ]]
post epochs/get "$ref" | jq -e '.epoch.skeletal_text|contains("Copper lantern")'
post ghost-probe "$probe" | jq -e '.degraded and .reason=="archive_probe_unavailable" and .clues==[]'
start "$current" PROSPECTA_WITNESS_URL="http://$endpoint/witness" PROSPECTA_WITNESS_MODEL=fixture \
    PROSPECTA_PROBE_URL="http://$endpoint/probe" PROSPECTA_PROBE_MODEL=fixture
post ghost-probe "$probe" | jq -e '.degraded==false and .engine=="A" and .visible_epoch_count==14 and
    (.clues|length)==14 and ([.citations[].epoch_seq]|sort)==[range(14)]'
post ghost-probe '{"bank":"trial","query":"absentterm"}' | jq -e '.degraded==false and .visible_epoch_count==0'
post ghost-probe '{"bank":"trial","query":"lantern","questions":[{"id":"q1","prompt":"Copper?","options":["yes","no"]}]}' |
    jq -e '.degraded==false and .engine=="C" and .visible_epoch_count==14 and (.answers|length)==14 and (.citations|length)==14'
[[ $(grep -cx /witness "$work/routes") == 14 && $(grep -cx /probe "$work/routes") == 14 ]]
post dream "$dream" | jq -e '.status=="ok" and .dry_run and .notes_scanned==1 and all(.proposals[]; .applied==false)'
[[ $(sql 'SELECT count(*) FROM recall_feedback') == 0 ]]
post dream '{"bank":"trial","dry_run":false}' | jq -e '.status=="ok" and .dry_run==false and .notes_scanned==1'
echo 'service: persisted epoch discovery, witness configuration, dry run and scheduled dream passed'
