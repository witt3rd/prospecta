# Only use the disposable routing bank, standalone engine and loopback models
# from native_archive_dream.sh. Check the public reply and the evaluation path.
[[ ${BASH_SOURCE[0]} != "$0" && $endpoint == 127.0.0.1:* && $url == postgresql://postgres@127.0.0.1:* ]] || exit 2
check_answer() {
    local lane=$1 synth=$2 expected=$3 judge=${4:-judge}
    local embed="http://$endpoint/$lane" body='{"bank":"routing","question":"lantern","sufficiency":false}'
    local settings=(PROSPECTA_EMBED_BASE_URL="$embed" PROSPECTA_EMBED_MODEL=fixture
        PROSPECTA_SYNTH_URL="http://$endpoint/$synth" PROSPECTA_SYNTH_MODEL=fixture
        PROSPECTA_JUDGE_URL="http://$endpoint/$judge" PROSPECTA_JUDGE_MODEL=fixture)
    start "$current" "${settings[@]}"
    post ask "$body" | jq -S . >"$work/http-answer"
    env -i ENGINE_FIXTURE_DB="$url" ENGINE_FIXTURE_EMBED_URL="$embed" "${settings[@]}" \
        "$work/client" notes.ask routing "$body" >"$work/direct-answer"
    [[ $(head -1 "$work/direct-answer") == 200 ]]
    tail -n +2 "$work/direct-answer" | jq -S . >"$work/direct-json"
    diff -u "$work/http-answer" "$work/direct-json"
    local before
    before=$(wc -l <"$work/routes")
    env -i PATH="$PATH" DATABASE_URL="$url" "${settings[@]}" "$cli" --bank routing eval \
        "$work/answer-panel" --judge --json | jq -e .synthesis >"$work/synthesis"
    local partial=false
    if [[ $lane == down/v1 ]]; then partial=true; fi
    jq -e --argjson partial "$partial" '(.semantic_degraded // false)==$partial and
        .fallback_reason=="reranker_unavailable"' "$work/http-answer" >/dev/null
    jq -e --argjson partial "$partial" '.questions[0] | .semantic_degraded==$partial and
        .fallback_reason=="reranker_unavailable"' "$work/synthesis" >/dev/null
    case $expected in
        abstained)
            jq -e '.status=="ok" and .answer_outcome=="abstained" and .answer!="not in memory" and
                .rendered==.answer and .citations==[] and .degraded!=true and (has("citation_check")|not) and
                (.results[0].results|length)>0' "$work/http-answer"
            jq -e '.unavailable==0 and .not_in_memory==0 and .abstained_with_evidence==1 and
                .questions[0].answer_outcome=="abstained" and .judged==1' "$work/synthesis" ;;
        cited)
            jq -e '.status=="ok" and .answer_outcome=="cited_unverified" and .answer=="Copper [1]" and .citations[0].snippet=="Copper lantern" and
                .degraded and .reason=="semantic_unavailable"' "$work/http-answer"
            jq -e '.not_in_memory==0 and .unavailable==0 and .questions[0].citations==["lamp"] and
                .questions[0].synthesis_reason=="semantic_unavailable" and .questions[0].reason=="judge_unavailable" and
                .judge_unavailable==1 and .judged==0' "$work/synthesis" ;;
        *)
            jq -e --arg why "$expected" '.status=="unavailable" and .answer_outcome=="unavailable" and .answer==null and .citations==[] and
                .degraded and .reason==$why and (has("rendered")|not)' "$work/http-answer"
            jq -e --arg why "$expected" '.unavailable==1 and .not_in_memory==0 and .judged==0 and
                .questions[0].synthesis_reason==$why and .questions[0].correct==null' "$work/synthesis"
            if tail -n +"$((before+1))" "$work/routes" | grep -Fxq /judge; then exit 1; fi ;;
    esac >/dev/null
}
printf '## Q1 | example\nlantern\ngold: lamp\nanswer: Copper\n' >"$work/answer-panel"
check_answer v1 abstain abstained
check_answer down/v1 abstain semantic_unavailable
check_answer down/v1 answer cited malformed
check_answer v1 failed-answer synthesis_failed
check_answer down/v1 invalid-cite invalid_cited_answer
# No hits after an embedding outage: do not even request synthesis.
before_empty=$(wc -l <"$work/routes")
post ask '{"bank":"routing","question":"absentterm"}' | jq -e '.status=="unavailable" and .reason=="semantic_unavailable"' >/dev/null
[[ $(tail -n +"$((before_empty+1))" "$work/routes") == /down/v1/embeddings ]]
echo 'answer outcomes: abstention, partial retrieval, citation refusal and judge isolation passed'
