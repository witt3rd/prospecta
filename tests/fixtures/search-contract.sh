# Only the disposable archive rehearsal and its loopback providers.
[[ ${BASH_SOURCE[0]} != "$0" && $url == postgresql://postgres@127.0.0.1:*/rehearsal ]] || exit 2
start "$current" PROSPECTA_BANK=missing_default
before_search=$(wc -l <"$work/routes")
post ask '{"question":"orchid"}' 404 | jq -e '.outcome=="unknown_bank" and (has("answer")|not)' >/dev/null
post search '{"query":"orchid"}' 404 | jq -e '.outcome=="unknown_bank" and (has("results")|not)' >/dev/null
[[ $(wc -l <"$work/routes") == "$before_search" ]]
post banks '{"bank_id":"questions","embedding_dim":3}' >/dev/null
post retain '{"bank":"questions","source":"first","content":"Ivory orchid"}' >/dev/null
post retain '{"bank":"questions","source":"second","content":"Azure glacier"}' >/dev/null
before_search=$(wc -l <"$work/routes")
post lookup '{"bank":"questions","questions":["..."],"explain":true}' | jq -e '.outcome=="skipped" and .results[0].channels_run==[]' >/dev/null
post search '{"bank":"questions","query":"...","date_from":"2000-01-01"}' | jq -e '.outcome=="evidence" and .results[0].mode=="window" and .degraded==false' >/dev/null
[[ $(wc -l <"$work/routes") == "$before_search" ]]
start "$current" PROSPECTA_EMBED_BASE_URL="http://$endpoint/mixed/v1" PROSPECTA_RERANK_URL="http://$endpoint/rank" PROSPECTA_RERANKER_MODEL=fixture
mixed='{"bank":"questions","questions":["orchid","glacier","..."],"limit":1}'
post lookup "$mixed" | jq -Se . >"$work/mixed"
jq -e '.outcome=="partial" and .semantic_degraded and .reason=="semantic_unavailable" and
    [.results[].outcome]==["evidence","partial","skipped"] and [.results[].semantic_degraded]==[false,true,false] and
    .results[1].results[0].source=="second" and .results[2].results==[]' "$work/mixed" >/dev/null
env -i ENGINE_FIXTURE_DB="$url" ENGINE_FIXTURE_EMBED_URL="http://$endpoint/mixed/v1" PROSPECTA_RERANK_URL="http://$endpoint/rank" PROSPECTA_RERANKER_MODEL=fixture \
    "$work/client" notes.lookup questions "$mixed" >"$work/direct"
[[ $(head -1 "$work/direct") == 200 ]]
tail -n +2 "$work/direct" | jq -Se . | diff -u "$work/mixed" -
start "$current" PROSPECTA_EMBED_BASE_URL="http://$endpoint/down/v1"
post recall '{"bank":"questions","query":"glacier","excluded_sources":["second"]}' | jq -e '.outcome=="incomplete" and .results[0].degraded and .results[0].results==[]' >/dev/null
post search '{"bank":"questions","query":"glacier"}' | jq -e '.outcome=="partial" and .semantic_degraded and .results[0].fallback_reason=="reranker_unavailable"' >/dev/null
post lookup '{"bank":"questions","task":{"title":"glacier","ask":"glacier"}}' | jq -e '.outcome=="partial" and .task.fallbacks==["semantic_unavailable"]' >/dev/null
# Revoke the first question's only hit while ranking the second. Neither result
# may escape. Lexical-only queries keep the two candidate sets disjoint.
start "$current" PROSPECTA_EMBED_BASE_URL="http://$endpoint/down/v1" PROSPECTA_RERANK_URL="http://$endpoint/withdraw" PROSPECTA_RERANKER_MODEL=fixture
post lookup "$mixed" 503 | jq -e '.outcome=="withheld" and (has("results")|not) and (tostring|contains("orchid")|not)' >/dev/null
[[ $(sql "SELECT count(*) FROM note_accounting WHERE bank_id='questions' AND verification_status='superseded'") == 1 ]]
echo 'explicit search: mixed lanes, no-call paths, lexical fallback and prior-hit withdrawal passed'
