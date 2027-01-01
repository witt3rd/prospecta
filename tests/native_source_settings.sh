#!/usr/bin/env bash
# The actual statically linked service, not a second server linked to the
# stepped FFI. An absent source must be refused even without a database.
set -euo pipefail
server=${1:?service binary required}
work=$(mktemp -d)
cleanup() {
    if [[ -n ${pid:-} ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" || true; fi
    if [[ -n ${mock:-} ]]; then kill "$mock" 2>/dev/null || true; wait "$mock" || true; fi
    rm -r -- "$work"
}
trap cleanup EXIT
# A configured but invalid schema must fail before trying the unavailable database.
rc=0
env -i DATABASE_URL="host=$work dbname=unused" PROSPECTA_SKIP_MIGRATE=1 PROSPECTA_SERVICE_PORT=0 \
    PROSPECTA_SOURCE_SCHEMA=bad.schema timeout 5 "$server" >"$work/invalid" 2>&1 || rc=$?
[[ $rc == 1 ]]
grep -q 'invalid source schema' "$work/invalid"
# Observe TCP accepts even when a caller never finishes its HTTP request.
install -m755 tests/fixtures/provider.sh "$work/provider"
FIXTURE_ROUTES="$work/routes" socat -d -d TCP4-LISTEN:0,bind=127.0.0.1,fork EXEC:"$work/provider" 2>"$work/mock" & mock=$!
for i in {1..100}; do grep -q 'listening on' "$work/mock" && break; sleep .05; done
endpoint=$(awk '/listening on/ {print $NF; exit}' "$work/mock")
[[ $endpoint == 127.0.0.1:* ]]
env -i DATABASE_URL="host=$work dbname=unused" PROSPECTA_SKIP_MIGRATE=1 \
    PROSPECTA_EMBED_BASE_URL="http://$endpoint/v1" PROSPECTA_EMBED_MODEL=fixture \
    PROSPECTA_SERVICE_PORT=0 PROSPECTA_SOURCE_VIEWS=records PROSPECTA_INDEX_CONCURRENCY=8 PROSPECTA_QUERYABLE_MEMORY=1 \
    "$server" 2>"$work/log" & pid=$!
for i in {1..100}; do grep -q 'listening on' "$work/log" && break; sleep .05; done
addr=$(awk '/listening on/ {print $NF;exit}' "$work/log")
[[ $addr == 127.0.0.1:* ]]
request() {
    local code
    local -a args=()
    if [[ -n ${3:-} ]]; then args=(--json "$3"); fi
    code=$(curl -q --noproxy '*' --max-time 5 -sS "${args[@]}" "http://$addr/$1" -o "$work/reply" -w '%{http_code}')
    [[ $code == "$2" ]] || { echo "$1: expected $2, got $code" >&2; exit 1; }
    if [[ $code == 409 ]]; then grep -q PROSPECTA_SOURCE_SCHEMA "$work/reply"; fi
}
for op in index reconcile remove; do
    fields='"kind":"library_passage","record_id":"psg_gh_2"'
    if [[ $op == reconcile ]]; then fields="\"references\":[{$fields}]"; fi
    request "$op" 503 "{$fields,\"require_zdr\":true}"
    jq -e '.outcome=="unavailable" and .reason=="retention" and .retention=="unattested"' "$work/reply" >/dev/null
    request "$op" 400 "{$fields,\"require_zdr\":1}"
    request "$op" 400 "{$fields,\"require_zdr\":false,\"require_zdr\":true}"
    request "$op" 409 "{$fields,\"require_zdr\":false}"
done
[[ ! -s $work/routes ]] && ! grep -q 'accepting connection' "$work/mock" || exit 1
curl -q --noproxy '*' -fsS --max-time 5 --json '{}' "http://$endpoint/v1/embeddings" >/dev/null
grep -Fxq '/v1/embeddings' "$work/routes"
echo 'strict source operations: 503 before source configuration, malformed flags 400, zero embedder connections'
request index 409 '{"kind":"doc","record_id":"1"}'
request remove 409 '{"kind":"doc","record_id":"1"}'
request reconcile 409 '{"references":[{"kind":"doc","record_id":"1"}]}'
request coverage 409
request 'coverage?bank=' 400
request 'coverage?project=%00' 400
request 'accounting?limit=%00' 400
request 'accounting?bank=%FF' 400
request 'accounting?limit=501' 400
request 'banks/profile?bank=' 400
request 'banks/profile?bank=%00' 400
for route in 'accounting?bank=&b%61nk=trial' 'accounting?limit=1&limit=2' 'coverage?project=a&project=b' 'banks/profile?bank=a&bank=b'; do
    request "$route" 400
    jq -e '.error=="invalid query parameter"' "$work/reply" >/dev/null
done
request retain 400 '{"source":"fixture","content":"trial","bank":"a","b\u0061nk":"b"}'
jq -e '.error=="duplicate request field"' "$work/reply" >/dev/null
request epochs/get 400 '{"agent_id":"a","session_id":"s","epoch_seq":0,"acl":{"principal":"a","principal":"b"}}'
jq -e '.error=="duplicate request field"' "$work/reply" >/dev/null
for route in docs/work docs/reindex docs/sync banks/migrate schema.migrate files/index; do
    request "$route" 404 '{"op":"schema.migrate"}'
done
request retain 404
request accounting 404 '{}'
# Exercise the real generated callbacks, without a mock PostgreSQL protocol.
request banks 400 '{"bank_id":"trial","embedding_dim":true}'
request banks/profile 400 '{"bank":"one","bank_id":"other","profile":"staging"}'
request retain 400 '{"source":"n","content":"x","metadata":{"created_on":"2026-02-30"}}'
request feedback 400 '{"document_id":"invalid","signal":"used"}'
request dream 400 '{"limit":5001}'
request lookup 400 '{"questions":["q"],"allowed_projects":["a\u0000b"]}'
request lookup 400 '{"task":{"title":"t","ask":"q"},"limit":5}'
request docs/get 400 '{"source":"guide","offset":0}'
request docs/put 400 '{"source":"guide","content":"x","expected_rev":-1}'
request docs/list 400 '{"prefix":12}'
request docs/history 400 '{"source":"guide","limit":501}'
request index 400 '{}'
request reconcile 400 '{"references":[]}'
request index 400 '{"bank":"other","kind":"note","record_id":"one"}'
request index 409 '{"kind":"note","record_id":"one","schema":"bogus","views":["override"],"host":"stepped"}'
# Replace the old Python-compiled, null-pool server with the actual service.
request missing 404 '{}'
jq -e '.error=="not found" and .retention=="unattested"' "$work/reply" >/dev/null
[[ $(curl -q --noproxy '*' -sS --max-time 5 -o "$work/reply" -w '%{http_code}' -H 'Content-Length: 2000000' --data '' "http://$addr/lookup") == 413 ]]
jq -e '.error=="body too large" and .retention=="unattested"' "$work/reply" >/dev/null
request healthz 200
jq -e '.status=="ok"' "$work/reply" >/dev/null
for route in search recall ask; do request "$route" 400 '{}'; done
request epochs/put 503 '{"agent_id":"unit","session_id":"demo","epoch_seq":0,"raw_wire_uri":"fixture://wire","max_tool_chars":100,"turns":[{"role":"user","turn_index":0,"content":"Check status"},{"role":"assistant","turn_index":1,"content":"All green"}]}'
jq -e '.=={"error":"epoch storage unavailable","outcome":"unavailable"}' "$work/reply" >/dev/null
request epochs/get 503 '{"agent_id":"unit","session_id":"demo","epoch_seq":0}'
jq -e '.outcome=="unavailable" and (has("epoch")|not)' "$work/reply" >/dev/null
request ghost-probe 200 '{"query":"status"}'
jq -e '.degraded and .reason=="archive_probe_unavailable" and .outcome=="unavailable" and .count_source=="unknown" and (has("visible_epoch_count")|not)' "$work/reply" >/dev/null
request ghost-probe 200 '{"acl":{"principal":"reader","authorized_scopes":["s1"],"allow_shared":true},
  "retracted_sources":["bad-src"],"epochs":[
  {"visibility_scope":"shared","standing":"active","provenance_refs":[]},
  {"visibility_scope":"private","acl_principals":["other"],"standing":"active","provenance_refs":[]},
  {"visibility_scope":"shared","standing":"retracted","provenance_refs":[]}],
  "questions":[{"id":"q1","prompt":"Did tests pass?","options":["yes","no"]}]}'
jq -e '.outcome=="preview" and .count_source=="inline" and .engine=="C" and .visible_epoch_count==1 and .degraded==false and .compiled_probe.status=="ok"' "$work/reply" >/dev/null
echo 'native routes: source isolation, validation and storage failure checks passed'
