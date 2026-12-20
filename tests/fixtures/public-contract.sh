# Sourced only by native_consumer.sh after it creates the disposable bank and
# loopback providers. Compare actual replies, not two generated route lists.
[[ ${BASH_SOURCE[0]} != "$0" && $base == http://127.0.0.1:* && $url == postgresql://postgres@127.0.0.1:* ]] || exit 2
(
    export PROSPECTA_CORE_SO=$PWD/native/build/libprospecta_core.so
    source scripts/build_engine.sh "$work/engine.o"
    "$CC_BIN" "${CFLAGS[@]}" -c tests/engine_client.c -o "$work/client.o"
    bash scripts/link_native.sh "$CC_BIN" "$work/client" "$ENGINE_OBJ" "$work/client.o"
)
models=(PROSPECTA_RERANK_URL="http://$endpoint/rank" PROSPECTA_SYNTH_URL="http://$endpoint/answer" PROSPECTA_SYNTH_MODEL=fixture)
compared=0
compare() {
    local op=$1 target=$2 body=$3 status=${4:-200} code
    local -a args=()
    if [[ $target == POST:* ]]; then args=(--json "$body"); fi
    code=$(curl -q --noproxy '*' -sS --max-time 20 -H 'Authorization: Bearer fixture' "${args[@]}" \
        "$base/${target#*:}" -w '%{http_code}' -o "$work/http")
    env -i ENGINE_FIXTURE_DB="$url" ENGINE_FIXTURE_EMBED_URL="http://$endpoint/v1" "${models[@]}" \
        "$work/client" "$op" "${5:-prospecta}" "$body" >"$work/raw"
    if [[ $code != "$status" || $(head -1 "$work/raw") != "$status" ]]; then
        echo "$op: expected $status, HTTP=$code engine=$(head -1 "$work/raw")" >&2; exit 1
    fi
    tail -n +2 "$work/raw" >"$work/engine"
    # Structured refusals pass through directly. HTTP wraps legacy text errors.
    if [[ $status == 200 || $op == banks.change || $op == feedback.record ]]; then jq -Se . "$work/engine" >"$work/direct-json"
    else jq -Rs '{error:rtrimstr("\n")}' "$work/engine" >"$work/direct-json"; fi
    jq -Se . "$work/http" >"$work/http-json"
    diff -u "$work/direct-json" "$work/http-json" || { echo "different $op receipts" >&2; exit 1; }
    compared=$((compared+1))
}
compare banks.list GET:banks '{}'
compare banks.create POST:banks '{"bank_id":"trial","embedding_dim":3}'
jq -e '.outcome=="existing"' "$work/direct-json" >/dev/null
compare banks.profile 'GET:banks/profile?bank=tr%69al' '{}' 200 trial
jq -e '.outcome=="found"' "$work/direct-json" >/dev/null
compare banks.change POST:banks/profile '{"bank_id":"missing","profile":"staging"}' 404
jq -e '.outcome=="not_found"' "$work/direct-json" >/dev/null
compare notes.retain POST:retain "$(jq -c '.explain=true' <<<"$note")"
jq -e '.status=="unchanged" and .outcome=="unchanged"' "$work/direct-json" >/dev/null
compare notes.lookup POST:lookup '{"bank":"trial","questions":["lantern"],"limit":1}'
compare notes.search POST:search '{"bank":"trial","query":"lantern","limit":1}'
compare notes.recall POST:recall '{"bank":"trial","query":"lantern","limit":1}'
compare notes.ask POST:ask '{"bank":"trial","question":"lantern","sufficiency":false}'
compare notes.expand POST:expand '{"bank":"trial","prompt":""}'
compare feedback.record POST:feedback '{"bank":"trial","signal":"used","document_id":"00000000-0000-4000-8000-000000000000"}' 404
jq -e '.outcome=="not_found" and (has("accounting")|not)' "$work/direct-json" >/dev/null
compare accounting.summary 'GET:accounting?bank=trial&limit=1' '{"bank":"trial","limit":"1"}'
jq -e '.outcome=="empty" and .accounting.notes_tracked==0' "$work/direct-json" >/dev/null
compare dream.run POST:dream '{"bank":"trial","dry_run":true}'
compare source.index POST:index '{"kind":"note","record_id":"1"}' 409
compare source.remove POST:remove '{"kind":"note","record_id":"1"}' 409
compare source.reconcile POST:reconcile '{"references":[{"kind":"note","record_id":"1"}]}' 409
compare source.coverage 'GET:coverage?kind=note' '{"bank":null,"kind":"note","project":null}' 409
# Both calls must start from the same state. Otherwise one creates and one replays.
epoch='{"bank":"trial","agent_id":"unit","session_id":"demo","epoch_seq":0,"turns":[{"role":"user","turn_index":0,"content":"Copper lantern"}]}'
post epochs/put "$epoch" | jq -e '.outcome=="created"' >/dev/null
compare epochs.put POST:epochs/put "$epoch"
jq -e '.outcome=="replayed"' "$work/direct-json" >/dev/null
compare epochs.get POST:epochs/get '{"bank":"trial","agent_id":"unit","session_id":"demo","epoch_seq":0}'
compare ghost.probe POST:ghost-probe '{"bank":"trial","query":"lantern"}'
post docs/put '{"bank":"trial","source":"guide","content":"Silver harp"}' | jq -e '.status=="ok"' >/dev/null
compare docs.put POST:docs/put '{"bank":"trial","source":"guide","content":"Stale","expected_rev":0}'
compare docs.get POST:docs/get '{"bank":"trial","source":"guide"}'
compare docs.list POST:docs/list '{"bank":"trial"}'
compare docs.history POST:docs/history '{"bank":"trial","source":"guide"}'
compare docs.index_status POST:docs/index-status '{"bank":"trial","source":"guide"}'
[[ $compared == 25 ]]
echo "public operations: $compared direct/HTTP status and JSON comparisons passed"
