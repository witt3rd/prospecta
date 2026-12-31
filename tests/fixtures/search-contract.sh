# Only the disposable archive rehearsal and its loopback providers.
[[ ${BASH_SOURCE[0]} != "$0" && $url == postgresql://postgres@127.0.0.1:*/rehearsal ]] || exit 2
# Explicit caller dates bound the writer, including before provider disclosure.
start "$current" PROSPECTA_BANK=period PROSPECTA_RERANK_URL="http://$endpoint/window-rank" PROSPECTA_RERANKER_MODEL=fixture \
    PROSPECTA_QUERY_WRITER_URL="http://$endpoint/window-writer" PROSPECTA_QUERY_WRITER_MODEL=fixture
(
    post banks '{"bank_id":"period","embedding_dim":3}' >/dev/null
    for date in 2023-01-12 2025-02-01 2025-02-04 2025-02-08 2025-03-01; do
        post retain "$(jq -nc --arg d "$date" '{source:$d,content:("lantern day-"+($d|gsub("-";""))),metadata:{created_on:$d}}')" >/dev/null
    done
    window_case() {
        local lo=$1 hi=$2 writer_lo=$3 writer_hi=$4 effective_lo=$5 effective_hi=$6 days=$7
        jq -nc --arg l "$writer_lo" --arg h "$writer_hi" '{searches:[{query:"lantern",date_from:$l,date_to:$h}]}' >"$work/routes.writer"
        : >"$work/routes.days"
        post expand "$(jq -nc --arg l "$lo" --arg h "$hi" '{prompt:"lantern",gate:false,date_from:$l,date_to:$h}|with_entries(select(.value!=""))')" >"$work/window"
        jq -e --arg l "$effective_lo" --arg h "$effective_hi" --argjson days "$days" '
            (.searches|length)==1 and (.searches[0].date_from//"")==$l and (.searches[0].date_to//"")==$h and
            (if $days==[] then .outcome=="empty" and .items==[] and .block==""
             else .outcome=="evidence" and (.items|length)>0 and
               all(.items[]; (.created_on|gsub("-";"")) as $d | ($days|index($d))!=null) end)' "$work/window" >/dev/null
        if [[ $days == '[]' ]]; then [[ ! -s $work/routes.days ]]; else [[ $(<"$work/routes.days") == "$days" ]]; fi
    }
    a=2025-02-01 b=2025-02-08 mid=2025-02-04 early=2023-01-01 late=2025-03-01
    week='["20250201","20250204","20250208"]'
    window_case "$a" "$b" '' '' "$a" "$b" "$week"
    window_case "$a" "$b" "$early" "$late" "$a" "$b" "$week"
    window_case "$a" "$b" 2025-02-03 2025-02-05 2025-02-03 2025-02-05 '["20250204"]'
    window_case "$a" "$b" "$early" "$mid" "$a" "$mid" '["20250201","20250204"]'
    window_case "$a" '' '' "$a" "$a" "$a" '["20250201"]'
    window_case '' "$b" "$mid" '' "$mid" "$b" '["20250204","20250208"]'
    window_case "$a" "$b" "$early" 2023-01-31 "$a" 2023-01-31 '[]'
    window_case "$a" "$b" "$late" '' "$late" "$b" '[]'
    window_case '' '' "$early" 2023-01-31 "$early" 2023-01-31 '["20230112"]'
    window_case '' '' '' '' '' '' '["20230112","20250201","20250204","20250208","20250301"]'
    echo 'expansion: effective date intersection, provider inputs and disjoint windows passed'
)
start "$current" PROSPECTA_BANK=missing_default
before_search=$(wc -l <"$work/routes")
post ask '{"question":"orchid"}' 404 | jq -e '.outcome=="unknown_bank" and (has("answer")|not)' >/dev/null
post search '{"query":"orchid"}' 404 | jq -e '.outcome=="unknown_bank" and (has("results")|not)' >/dev/null
[[ $(wc -l <"$work/routes") == "$before_search" ]]
# Feedback is a service operation. Check both hybrid and date-only retrieval
# against actual stored statuses, not a second ledger in the test client.
(
    post banks '{"bank_id":"signals","embedding_dim":3}' >/dev/null
    for source in active harmful superseded; do
        key=$(post retain "{\"bank\":\"signals\",\"source\":\"$source\",\"content\":\"Harbour lamps $source\"}" | jq -er .document_id)
        if [[ $source == active ]]; then active=$key; continue; fi
        post feedback "{\"bank\":\"signals\",\"document_id\":\"$key\",\"signal\":\"$source\"}" >/dev/null
    done
    for include in false true; do
        request='{"bank":"signals","questions":["harbour lamps","..."],"date_from":"2000-01-01"}'
        if [[ $include == true ]]; then request=$(jq -c '.include_superseded=true' <<<"$request"); fi
        post lookup "$request" |
            jq -e --argjson include "$include" '
                [.results[].mode]==["text","window"] and
                all(.results[]; ([.results[].source]|sort)==
                    (if $include then ["active","harmful","superseded"] else ["active","harmful"] end))' >/dev/null
    done
    # Cross the review threshold, then change status without erasing the counts.
    for step in 'recalled:' 'recalled:' 'recalled:recalled_without_use' 'verified:' 'harmful:harmful_feedback' \
                'unverified:harmful_feedback,recalled_without_use' 'used:harmful_feedback'; do
        post feedback "{\"bank\":\"signals\",\"document_id\":\"$active\",\"signal\":\"${step%%:*}\"}" >/dev/null
        get 'accounting?bank=signals' | jq -e --arg id "$active" --arg expected "${step#*:}" '
            [.accounting.review_candidates[] | select(.document_id==$id) | .reasons[]]==($expected|split(","))' >/dev/null
    done
)
post banks '{"bank_id":"questions","embedding_dim":3}' >/dev/null
post retain '{"bank":"questions","source":"first","content":"Ivory orchid"}' >/dev/null
post retain '{"bank":"questions","source":"second","content":"Azure glacier"}' >/dev/null
before_search=$(wc -l <"$work/routes")
post lookup '{"bank":"questions","questions":["..."],"explain":true}' | jq -e '.outcome=="skipped" and .results[0].channels_run==[]' >/dev/null
post search '{"bank":"questions","query":"...","date_from":"2000-01-01"}' | jq -e '.outcome=="evidence" and .results[0].mode=="window" and .degraded==false' >/dev/null
[[ $(wc -l <"$work/routes") == "$before_search" ]]
start "$current" PROSPECTA_EMBED_BASE_URL="http://$endpoint/mixed/v1" PROSPECTA_RERANK_URL="http://$endpoint/rank" PROSPECTA_RERANKER_MODEL=fixture
# The same passage occurs earlier in frontmatter. Locate the body from the
# returned character range alone, including CRLF and non-ASCII source text.
(
    post banks '{"bank_id":"spans","embedding_dim":3}' >/dev/null
    passage=$(jq -nr '"QZ7429 Café / Cafe\u0301 🌙 only in the dry run; not verified under load."')
    prefix=$(printf '%s\r\nsummary: %s\r\ncreated_on: 2020-08-19\r\n%s\r\n.' --- "$passage" ---)
    prefix=${prefix%.}
    text=$prefix$passage$'\r\n'
    before=$(wc -l <"$work/routes")
    id=$(post retain "$(jq -cn --arg t "$text" '{bank:"spans",source:"field.md",content:$t,metadata:{created_on:"2024-02-29"}}')" | jq -er .document_id)
    [[ $(wc -l <"$work/routes") == $((before+1)) && $(tail -1 "$work/routes") == /mixed/v1/embeddings ]]
    for query in QZ7429 ...; do
        post lookup "$(jq -cn --arg q "$query" '{bank:"spans",questions:[$q],date_from:"2024-02-29",date_to:"2024-02-29"}')" |
            jq -e --arg id "$id" --arg t "$text" --arg pre "$prefix" --arg p "$passage" '
            .degraded==false and (.results[0].results | length==1 and (.[0] |
            .document_id==$id and .source=="field.md" and .created_on=="2024-02-29" and
            .content==$p and .char_start==($pre|length) and .char_end==(($pre+$p)|length) and
            ($t[.char_start:.char_end]==$p)))' >/dev/null
    done
)
mixed='{"bank":"questions","questions":["orchid","glacier","..."],"limit":1}'
post lookup "$mixed" | jq -Se . >"$work/mixed"
jq -e '.outcome=="partial" and .semantic_degraded and .reason=="semantic_unavailable" and
    [.results[].outcome]==["evidence","partial","skipped"] and [.results[].semantic_degraded]==[false,true,false] and
    .results[1].results[0].source=="second" and .results[2].results==[]' "$work/mixed" >/dev/null
env -i ENGINE_FIXTURE_DB="$url" ENGINE_FIXTURE_EMBED_URL="http://$endpoint/mixed/v1" PROSPECTA_RERANK_URL="http://$endpoint/rank" PROSPECTA_RERANKER_MODEL=fixture \
    "$work/client" notes.lookup questions "$mixed" >"$work/direct"
[[ $(head -1 "$work/direct") == 200 ]]
jq -e '.retention=="unattested"' "$work/mixed" >/dev/null
tail -n +2 "$work/direct" | jq -Se . | diff -u <(jq -S 'del(.retention)' "$work/mixed") -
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

# Ordinary evidence: withdraw one provenance key during ranking. Include a
# clean control and verify that supersession opt-in never bypasses withdrawal.
start "$current" PROSPECTA_RERANK_URL="http://$endpoint/retract" PROSPECTA_RERANKER_MODEL=fixture
post banks '{"bank_id":"standing","embedding_dim":3}' >/dev/null
for src in doc_ref chunk_ref disputed withdrawn malformed control; do
    text="RestrictedMarker lantern $src"; if [[ $src == control ]]; then text='Copper lantern'; fi
    key=$(post retain "$(jq -nc --arg s "$src" --arg t "$text" '{bank:"standing",source:$s,content:$t}')" | jq -er .document_id)
    post feedback "{\"bank\":\"standing\",\"document_id\":\"$key\",\"signal\":\"harmful\"}" >/dev/null
done
sql "UPDATE documents SET provenance_refs='[{\"source_key\":\"origin\"}]' WHERE bank_id='standing' AND source='doc_ref';
 UPDATE memory_items m SET provenance_refs='[{\"source_key\":\"origin\"}]' FROM documents d WHERE m.document_id=d.id AND d.bank_id='standing' AND d.source='chunk_ref';
 INSERT INTO retracted_sources(bank_id,source_key) VALUES ('questions','origin')" >/dev/null
post search '{"bank":"standing","query":"lantern"}' 503 | jq -e '.outcome=="withheld" and (has("results")|not)' >/dev/null
sql "UPDATE documents SET standing='disputed' WHERE bank_id='standing' AND source='disputed';
 UPDATE memory_items m SET standing='retracted' FROM documents d WHERE m.document_id=d.id AND d.bank_id='standing' AND d.source='withdrawn';
 UPDATE documents SET provenance_refs='[{}]' WHERE bank_id='standing' AND source='malformed'" >/dev/null
start "$current" PROSPECTA_RERANK_URL="http://$endpoint/active-only" PROSPECTA_RERANKER_MODEL=fixture \
    PROSPECTA_SYNTH_URL="http://$endpoint/answer" PROSPECTA_SYNTH_MODEL=fixture \
    PROSPECTA_QUERY_WRITER_URL="http://$endpoint/writer" PROSPECTA_QUERY_WRITER_MODEL=fixture
post lookup '{"bank":"standing","questions":["lantern","..."],"date_from":"2000-01-01","include_superseded":true}' |
    jq -e '.degraded==false and [.results[].results[].source]==["control","control"]' >/dev/null
post expand '{"bank":"standing","prompt":"lantern","gate":false}' | jq -e '[.items[].source]==["control"]' >/dev/null
post ask '{"bank":"standing","question":"lantern"}' | jq -e '[.citations[].source]==["control"]' >/dev/null
post dream '{"bank":"standing","dry_run":true}' | jq -e '.notes_scanned==1 and .summary.applied_total==0 and [.proposals[].provenance.sources[]]==["control"]' >/dev/null
if grep -Fxq unexpected-evidence "$work/routes"; then exit 1; fi
[[ $(sql "SELECT count(*) FROM documents WHERE bank_id='standing'") == 6 ]]

# KR 4A: restrict the parent or the chunk without changing standing. Keep a
# positive result in each restricted bank so a broken provider cannot pass.
scope_start() {
    start "$current" PROSPECTA_RERANK_URL="http://$endpoint/scope-rank" PROSPECTA_RERANKER_MODEL=fixture \
        PROSPECTA_SYNTH_URL="http://$endpoint/answer" PROSPECTA_SYNTH_MODEL=fixture \
        PROSPECTA_QUERY_WRITER_URL="http://$endpoint/writer" PROSPECTA_QUERY_WRITER_MODEL=fixture
}
scope_state() {
    for table in documents memory_items doc_heads document_revisions; do
        sql "SELECT to_jsonb(t) FROM $table t WHERE bank_id LIKE 'scope-%'" | sort
    done | sha256sum
}
scope_read() {
    local bank=$1 src=$2 sentinel=$3 req channel
    req=$(jq -nc --arg b "$bank" '{bank:$b}')
    post search "$(jq -c '.query="lantern"' <<<"$req")" >"$work/scope.search"
    post expand "$(jq -c '.prompt="lantern"|.gate=false' <<<"$req")" >"$work/scope.expand"
    post ask "$(jq -c '.question="lantern"|.sufficiency=false' <<<"$req")" >"$work/scope.ask"
    post docs/get "$(jq -c --arg s "$src" '.source=$s' <<<"$req")" >"$work/scope.get"
    if [[ $src == control ]]; then
        post docs/get "{\"bank\":\"$bank\",\"source\":\"subject\"}" >"$work/scope.subject"
        for channel in search expand ask subject; do
            if jq -e --arg m "$sentinel" 'any(.. | objects; .source=="subject") or (tostring|contains($m))' "$work/scope.$channel" >/dev/null; then
                printf '%s\n' "$channel" >>"$work/disclosed"
            fi
        done
    fi
    jq -e --arg s "$src" '.outcome=="evidence" and [.results[].results[].source]==[$s]' "$work/scope.search" >/dev/null || return 1
    jq -e --arg s "$src" '.outcome=="evidence" and [.items[].source]==[$s]' "$work/scope.expand" >/dev/null || return 1
    jq -e --arg s "$src" '.answer_outcome=="cited_unverified" and [.citations[].source]==[$s]' "$work/scope.ask" >/dev/null || return 1
    jq -e --arg s "$src" --arg m "$sentinel" '.outcome=="found" and .doc.source==$s and
        .doc.content==(if $s=="subject" then "Copper lantern "+$m else "Copper lantern" end)' "$work/scope.get" >/dev/null
}
marks=(ScopeParentOne ScopeParentTwo ScopeChunkOne ScopeChunkTwo)
scope_start
: >"$work/routes.scope"
for mark in "${marks[@]}"; do
    bank="scope-${mark,,}"
    post banks "{\"bank_id\":\"$bank\",\"embedding_dim\":3}" >/dev/null
    post docs/put "{\"bank\":\"$bank\",\"source\":\"subject\",\"content\":\"Copper lantern $mark\"}" >/dev/null
    scope_read "$bank" subject "$mark"
    grep -Fxq "/scope-rank $mark" "$work/routes.scope"
    grep -Fxq "/answer $mark" "$work/routes.scope"
done
echo 'ordinary scope: four shared markers visible to readers and synthesis'
for i in "${!marks[@]}"; do
    bank="scope-${marks[i],,}"
    table=documents; if ((i >= 2)); then table=memory_items; fi
    scope="visibility_scope='confined',acl_principals=ARRAY['private-reader']"
    if ((i % 2)); then scope="visibility_scope='scoped',scope_id='restricted-group'"; fi
    [[ $(sql "WITH changed AS (UPDATE $table SET $scope WHERE bank_id='$bank' RETURNING 1) SELECT count(*) FROM changed") == 1 ]]
    post docs/put "{\"bank\":\"$bank\",\"source\":\"control\",\"content\":\"Copper lantern\"}" >/dev/null
done
before=$(scope_state)
scope_failed=0
for pass in first restart; do
    : >"$work/disclosed"
    if [[ $pass == restart ]]; then scope_start; fi
    : >"$work/routes.scope"
    for mark in "${marks[@]}"; do
        bank="scope-${mark,,}"
        scope_read "$bank" control "$mark" || scope_failed=1
        jq -e '.outcome=="not_found" and (has("doc")|not)' "$work/scope.subject" >/dev/null || scope_failed=1
    done
    echo "ordinary scope $pass: disclosure counts by endpoint and provider"
    sort "$work/disclosed" | uniq -c
    sort -u "$work/routes.scope" | cut -d' ' -f1 | uniq -c
    [[ ! -s $work/disclosed && ! -s $work/routes.scope && $(scope_state) == "$before" ]] || scope_failed=1
done
[[ $scope_failed == 0 ]]
echo 'ordinary scope: shared controls 4/4; restricted markers 0/4, stored records unchanged'
