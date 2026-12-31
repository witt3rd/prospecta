# Sourced by native_consumer.sh. One success and one refusal per actual
# method/path/operation, each compared against an independent expectation.
[[ ${BASH_SOURCE[0]} != "$0" && $base == http://127.0.0.1:* && $url == postgresql://postgres@127.0.0.1:* ]] || exit 2
(
    export PROSPECTA_CORE_SO=$PWD/native/build/libprospecta_core.so
    source scripts/build_engine.sh "$work/engine.o"
    "$CC_BIN" "${CFLAGS[@]}" -c tests/engine_client.c -o "$work/client.o"
    bash scripts/link_native.sh "$CC_BIN" "$work/client" "$ENGINE_OBJ" "$work/client.o"
)
export LC_ALL=C
(cd spec && PATH="$(bash ../scripts/lean_bin.sh):$PATH" lake env lean --run ../tests/ServiceRoutes.lean --inventory) | sort >"$work/expected"
models=(PROSPECTA_RERANK_URL="http://$endpoint/rank" PROSPECTA_SYNTH_URL="http://$endpoint/answer" PROSPECTA_SYNTH_MODEL=fixture)
contract_sql() { psql -XAtq -v ON_ERROR_STOP=1 -d "$url" -c "$1"; }
compare() {
    local op=$1 target=$2 body=$3 test=$4 status=${5:-200} code method=${2%%:*} path=${2#*:} filter=.
    local -a args=()
    if [[ $method == POST ]]; then args=(--json "$body"); fi
    if [[ -n $client ]]; then
        env -i PATH="$PATH" "$client" "$base" fixture "$target" "$body" >"$work/sdk"
        code=$(tail -1 "$work/sdk")
        head -n-1 "$work/sdk" >"$work/http"
    else
        code=$(curl -q --noproxy '*' -sS --max-time 20 -H 'Authorization: Bearer fixture' "${args[@]}" \
            "$base/$path" -w '%{http_code}' -o "$work/http")
    fi
    env -i ENGINE_FIXTURE_DB="$url" ENGINE_FIXTURE_EMBED_URL="http://$endpoint/v1" "${models[@]}" "${host[@]}" \
        "$work/client" "$op" "${6:-trial}" "$body" >"$work/raw"
    if [[ $code != "$status" || $(head -1 "$work/raw") != "$status" ]]; then
        echo "$op: expected $status, HTTP=$code engine=$(head -1 "$work/raw")" >&2; exit 1
    fi
    tail -n +2 "$work/raw" >"$work/engine"
    # HTTP wraps legacy plain refusals; structured errors already carry JSON.
    if [[ $status != 200 ]] && ! jq -e 'type=="object"' "$work/engine" >/dev/null 2>&1; then
        jq -Rs '{error:rtrimstr("\n")}' "$work/engine" >"$work/direct"
    else cp "$work/engine" "$work/direct"; fi
    for side in http direct; do
        jq -e --arg id "$id" "$test" "$work/$side" >/dev/null || { echo "$op $side: failed predicate $test" >&2; exit 1; }
    done
    # Two real writes have distinct clocks and feedback IDs. Validate those
    # fields independently before removing just them from the equality check.
    if [[ $status == 200 && $op == feedback.record ]]; then
        local events
        events=$(contract_sql "SELECT json_agg(id ORDER BY id) FROM recall_feedback WHERE document_id='$id' AND bank_id='trial' AND signal='verified'")
        jq -es --argjson ids "$events" 'map(.accounting.feedback_id)==$ids and ($ids|unique|length)==2' "$work/http" "$work/direct" >/dev/null
        filter='del(.accounting.feedback_id,.accounting.feedback_at,.accounting.last_feedback_at)'
    elif [[ $status == 200 && $op == docs.put ]]; then filter='del(.doc.updated_at)'; fi
    # Service-only egress receipts have no equivalent on the direct host.
    if [[ $op == notes.retain || $op == notes.lookup || ($status != 200 && $(jq -r 'has("retention")' "$work/http") == true) ]]; then
        jq -e '.retention=="unattested"' "$work/http" >/dev/null
        filter='del(.retention)'
    fi
    jq -Se "$filter" "$work/direct" >"$work/direct-json"
    jq -Se "$filter" "$work/http" >"$work/http-json"
    diff -u "$work/direct-json" "$work/http-json" || { echo "different $op receipts" >&2; exit 1; }
    printf '/%s/%s %s\n' "$method" "${path%%\?*}" "$op" >>"$work/$phase"
}
phase=positive
compare banks.list GET:banks '{}' '[.banks[].bank_id]|index("trial")!=null'
compare banks.create POST:banks '{"bank_id":"trial","embedding_dim":3}' '.outcome=="existing" and .bank.bank_id=="trial"'
compare banks.profile 'GET:banks/profile?bank=tr%69al' '{}' '.outcome=="found" and .bank_id=="trial"'
compare banks.change POST:banks/profile '{"bank_id":"trial","profile":"task_domain"}' '.outcome=="unchanged" and .bank.profile=="task_domain"'
compare notes.retain POST:retain "$(jq -c '.explain=true' <<<"$note")" '.outcome=="unchanged" and .document_id==$id'
hit='.outcome=="evidence" and .results[0].results[0].document_id==$id'
compare notes.lookup POST:lookup '{"bank":"trial","questions":["lantern"],"limit":1}' "$hit"
compare notes.search POST:search '{"bank":"trial","query":"lantern","limit":1}' "$hit"
compare notes.recall POST:recall '{"bank":"trial","query":"lantern","limit":1}' "$hit"
compare notes.ask POST:ask '{"bank":"trial","question":"lantern","sufficiency":false}' '.status=="ok" and .citations[0].document_id==$id'
compare notes.expand POST:expand '{"bank":"trial","prompt":""}' '.outcome=="skipped" and .items==[]'
compare accounting.summary 'GET:accounting?bank=trial&limit=1' '{"bank":"trial","limit":"1"}' '.outcome=="empty" and .accounting.notes_tracked==0'
compare feedback.record POST:feedback "{\"bank\":\"trial\",\"signal\":\"verified\",\"document_id\":\"$id\"}" \
    '.outcome=="recorded" and .accounting.document_id==$id and .accounting.verification_status=="verified" and (.accounting.feedback_at|type)=="string" and .accounting.feedback_at==.accounting.last_feedback_at'
compare dream.run POST:dream '{"bank":"trial","dry_run":true}' '.transaction=="rolled_back" and .notes_scanned==1 and .summary.applied_total==0'
post index '{"kind":"note","record_id":"1"}' | jq -e '.status=="indexed"' >/dev/null
compare source.index POST:index '{"kind":"note","record_id":"1"}' '.status=="unchanged" and .revision=="v1"'
compare source.remove POST:remove '{"kind":"note","record_id":"missing"}' '.status=="absent"'
compare source.reconcile POST:reconcile '{"references":[{"kind":"note","record_id":"1"}]}' '.outcome=="complete" and .unchanged==1'
compare source.coverage 'GET:coverage?kind=note' '{"bank":null,"kind":"note","project":null}' '.outcome=="reported" and .coverage[0].indexed==1'
epoch='{"bank":"trial","agent_id":"unit","session_id":"demo","epoch_seq":0,"turns":[{"role":"user","turn_index":0,"content":"Copper lantern"}]}'
post epochs/put "$epoch" | jq -e '.outcome=="created"' >/dev/null
compare epochs.put POST:epochs/put "$epoch" '.outcome=="replayed"'
compare epochs.get POST:epochs/get '{"bank":"trial","agent_id":"unit","session_id":"demo","epoch_seq":0}' '.outcome=="found" and .epoch.session_id=="demo"'
compare ghost.probe POST:ghost-probe '{"bank":"trial","query":"absentterm"}' '.outcome=="empty" and .count_source=="archive" and .visible_epoch_count==0'
doc='{"bank":"trial","source":"guide","content":"Prelude\nSilver harp\nFinale"}'
post docs/put "$doc" | jq -e '.outcome=="created"' >/dev/null
compare docs.put POST:docs/put "$doc" '.outcome=="unchanged" and .result.rev==1 and (.doc.updated_at|type)=="string"'
compare docs.get POST:docs/get '{"bank":"trial","source":"guide","offset":2,"limit":1}' '.outcome=="found" and .doc.content=="Silver harp\n" and .doc.total_lines==3 and .doc.lines_returned==1 and .doc.truncated'
compare docs.list POST:docs/list '{"bank":"trial"}' '.outcome=="page" and .docs[0].source=="guide"'
compare docs.history POST:docs/history '{"bank":"trial","source":"guide"}' '.outcome=="page" and .history[0].rev==1'
compare docs.index_status POST:docs/index-status '{"bank":"trial","source":"guide"}' '.status=="covered" and .rev==1'
phase=negative
calls=$(wc -l <"$work/routes")
err='(.error|type)=="string" and (has("results") or has("accounting") or has("proposals") or has("bank")|not)'
compare banks.create POST:banks '{"bank_id":"trial","embedding_dim":4}' '.outcome=="dimension_mismatch"' 409
compare banks.profile 'GET:banks/profile?bank=missing' '{}' '.outcome=="not_found"' 404 missing
compare banks.change POST:banks/profile '{"bank_id":"missing","profile":"staging"}' '.outcome=="not_found"' 404
phase=withdrawal compare notes.retain POST:retain "$(jq -cn --arg id "$id" '{action:"withdraw",bank:"trial",source:"turn:demo:1",document_id:$id}')" '.outcome=="denied"' 403
compare notes.retain POST:retain "${note/demo:1/demo:2}" '.outcome=="source_conflict"' 409
compare notes.lookup POST:lookup '{"bank":"missing","questions":["lantern"]}' '.outcome=="unknown_bank"' 404
compare notes.search POST:search '{"bank":"missing","query":"lantern"}' '.outcome=="unknown_bank"' 404
compare notes.recall POST:recall '{"bank":"missing","query":"lantern"}' '.outcome=="unknown_bank"' 404
compare notes.ask POST:ask '{"bank":"missing","question":"lantern"}' '.outcome=="unknown_bank" and (has("answer")|not)' 404
compare notes.expand POST:expand '{"prompt":"lantern","gate":1}' "$err" 400
compare feedback.record POST:feedback '{"bank":"trial","signal":"used","document_id":"00000000-0000-4000-8000-000000000000"}' '.outcome=="not_found"' 404
compare accounting.summary 'GET:accounting?bank=missing' '{"bank":"missing","limit":null}' '.outcome=="unknown_bank"' 404
compare dream.run POST:dream '{"bank":"trial","dry_run":false}' '.outcome=="denied" and (has("proposals")|not)' 403
compare source.index POST:index '{"bank":"other","kind":"note","record_id":"1"}' "$err" 400
compare source.remove POST:remove '{"bank":"other","kind":"note","record_id":"1"}' "$err" 400
compare source.reconcile POST:reconcile '{"references":[]}' "$err" 400
compare source.coverage 'GET:coverage?bank=other' '{"bank":"other"}' "$err" 400
compare epochs.put POST:epochs/put "${epoch/Copper/Silver}" '.outcome=="conflict"' 409
compare epochs.get POST:epochs/get '{"bank":"trial","agent_id":"unit","session_id":"missing","epoch_seq":0}' '.outcome=="not_found"' 404
compare ghost.probe POST:ghost-probe '{"bank":"trial","query":"lantern"}' '.outcome=="provider_unavailable" and .degraded and .citations==[]'
compare docs.put POST:docs/put '{"bank":"trial","source":"guide","content":"Stale","expected_rev":0}' '.outcome=="conflict" and .actual_rev==1'
compare docs.get POST:docs/get '{"bank":"trial","source":"missing"}' '.outcome=="not_found" and (has("doc")|not)'
compare docs.list POST:docs/list '{"bank":"missing"}' '.outcome=="unknown_bank" and (has("docs")|not)'
compare docs.history POST:docs/history '{"bank":"trial","source":"missing"}' '.outcome=="not_found" and (has("history")|not)'
compare docs.index_status POST:docs/index-status '{"bank":"trial","source":"missing"}' "$err" 404
# GET /banks intentionally ignores query input. Exercise a real catalog failure.
contract_sql 'ALTER TABLE banks RENAME COLUMN mission TO unavailable_mission'
compare banks.list GET:banks '{}' '.outcome=="unavailable" and (has("banks")|not)' 500
contract_sql 'ALTER TABLE banks RENAME COLUMN unavailable_mission TO mission'
[[ $(wc -l <"$work/routes") == "$calls" ]]
for phase in positive negative; do
    sort "$work/$phase" | diff -u "$work/expected" -
done
echo 'public operations: 25 distinct direct/HTTP pairs, success and refusal or degradation for each passed'
