#!/usr/bin/env bash
# Exercise the public wire contract with curl or an independently installed client.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
cleanup() {
    for pid in "${server:-}" "${mock:-}"; do
        if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" || true; fi
    done
    if [[ -n ${pg:-} ]]; then docker rm -fv "$pg" >/dev/null; fi
    rm -r -- "$work"
}
trap cleanup EXIT
pg=$(docker run -d -p 127.0.0.1::5432 -e POSTGRES_HOST_AUTH_METHOD=trust pgvector/pgvector:pg16)
url="postgresql://postgres@$(docker port "$pg" 5432/tcp)/postgres"
for i in {1..60}; do pg_isready -qd "$url" && break; sleep 1; done
install -m755 tests/fixtures/provider.sh "$work/provider"
FIXTURE_ROUTES="$work/routes" socat -d -d TCP4-LISTEN:0,bind=127.0.0.1,fork EXEC:"$work/provider" 2>"$work/mock" & mock=$!
for i in {1..100}; do grep -q 'listening on' "$work/mock" && break; sleep .1; done
endpoint=$(awk '/listening on/ {print $NF; exit}' "$work/mock")
[[ $endpoint == 127.0.0.1:* ]]
# Give curl and the installed SDK the same disposable view and bank.
psql -Xq -v ON_ERROR_STOP=1 -d "$url" -c "CREATE SCHEMA host_app;
      CREATE VIEW host_app.records AS SELECT 'note'::text kind,'1'::text record_id,'v1'::text revision,
      NULL::text title,'Synthetic prism'::text AS text,NULL::text person,'lab'::text project,
      DATE '2024-01-02' created_date,NULL::text audience_key,NULL::timestamptz deleted_at"
host=(PROSPECTA_BANK=trial PROSPECTA_SOURCE_SCHEMA=host_app PROSPECTA_SOURCE_VIEWS=records PROSPECTA_QUERYABLE_MEMORY=1)
env -i PATH="$PATH" DATABASE_URL="$url" PROSPECTA_SERVICE_TOKEN=fixture PROSPECTA_SERVICE_PORT=0 "${host[@]}" \
    PROSPECTA_EMBED_BASE_URL="http://$endpoint/v1" PROSPECTA_EMBED_MODEL=fixture \
    PROSPECTA_RERANK_URL="http://$endpoint/rank" PROSPECTA_SYNTH_URL="http://$endpoint/answer" \
    PROSPECTA_SYNTH_MODEL=fixture native/build/prospecta-serve 2>"$work/server" & server=$!
for i in {1..300}; do grep -q 'listening on' "$work/server" && break; sleep .1; done
addr=$(awk '/listening on/ {print $NF; exit}' "$work/server")
[[ $addr == 127.0.0.1:* ]] || { tail "$work/server"; exit 1; }
base=http://$addr
client=${1:-}
post() {
    if [[ -n $client ]]; then
        env -i PATH="$PATH" "$client" "$base" "${3:-fixture}" "POST:$1" "$2"
    else
        curl --noproxy '*' -sS -H "Authorization: Bearer ${3:-fixture}" --json "$2" "$base/$1" -w '\n%{http_code}\n'
    fi >"$work/out"
    code=$(tail -1 "$work/out")
    [[ $code == "${4:-2}"* ]] || { head "$work/out" >&2; exit 1; }
    head -n-1 "$work/out"
}
post banks '{"bank_id":"trial","embedding_dim":3}' wrong 401 >/dev/null
for bank in trial other; do
    post banks "{\"bank_id\":\"$bank\",\"embedding_dim\":3}" | jq -e --arg bank "$bank" '.outcome=="created" and .bank.bank_id==$bank and .bank.embedding_dim==3'
done
note='{"bank":"trial","source":"turn:demo:1","content":"Copper lantern — 雪","tags":["conversation"]}'
id=$(post retain "$note" | jq -er .document_id)
[[ $(post retain "$note" | jq -er .document_id) == "$id" ]]
post retain "${note/demo:1/demo:2}" fixture 409 >/dev/null
post retain '{"bank":"trial","source":"strict","content":"iris","require_zdr":true}' fixture 503 |
    jq -e '.retention=="unattested" and .reason=="retention"'
post lookup '{"bank":"trial","questions":["iris"],"require_zdr":true}' fixture 503 |
    jq -e '.retention=="unattested" and .reason=="retention"'
for op in index remove reconcile; do
    strict='{"kind":"note","record_id":"1","require_zdr":true}'
    if [[ $op == reconcile ]]; then strict='{"references":[{"kind":"note","record_id":"1"}],"require_zdr":true}'; fi
    post "$op" "$strict" fixture 503 | jq -e '.retention=="unattested" and .reason=="retention"'
done
[[ $(wc -l < "$work/routes") == 1 ]] # Neither replay, conflict nor strict refusal may re-embed.
post search '{"bank":"trial","query":"lantern","limit":1}' | jq -e --arg id "$id" '
    .outcome=="evidence" and .degraded==false and .results[0].outcome=="evidence" and .results[0].mode=="text" and
    (.results[0].results | length==1 and (.[0] | .document_id==$id and .content=="Copper lantern — 雪" and
    .relevance_score==0.99 and .kind=="chunk" and (.exact_snippet|contains("lantern"))))'
post search '{"bank":"trial","query":"lantern","date_to":"2000-01-01"}' | jq -e '.results[0].results==[]'
post recall '{"bank":"other","query":"lantern","limit":1}' | jq -e '.outcome=="empty" and .degraded==false and .results[0].results==[]'
post ask '{"bank":"trial","question":"lantern","sufficiency":false}' | jq -e --arg id "$id" '
    .status=="ok" and .answer=="Copper [1]" and .retried==false and .citations[0].document_id==$id and
    .citations[0].snippet=="Copper lantern" and .answer_outcome=="cited_unverified" and
    (.rendered|startswith("Generated interpretation. Quotes matched; claim support was not verified.\nCopper [1]\n") and contains("turn:demo:1"))'
post expand '{"bank":"trial","prompt":"Which lantern?","gate":false}' | jq -e --arg id "$id" '
    .outcome=="partial" and .items[0].document_id==$id and (.block|contains("Copper lantern")) and .degraded and
    (.fallbacks | index("writer_fallback") != null)'
post expand '{"bank":"trial","prompt":"Which lantern?","gate":false,"excluded_sources":["turn:demo:1"]}' |
    jq -e '.outcome=="incomplete" and .items==[] and .block=="" and .skipped==false'
post expand '{"bank":"trial","prompt":""}' | jq -e '.outcome=="skipped" and .skipped_reason=="empty_prompt"'
echo 'consumer contract: authentication, replay, scoped retrieval, citations and expansion passed'
source tests/fixtures/public-contract.sh
