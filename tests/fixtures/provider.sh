#!/usr/bin/env bash
# Synthetic OpenAI-compatible embeddings, ranker, synthesis and judge responses.
IFS=' ' read -r method route version
auth=; auth_count=0
while IFS= read -r line && [[ $line != $'\r' ]]; do
  if [[ $line == Content-Length:* ]]; then len=${line#*: }; fi
  if [[ $line == Authorization:* ]]; then auth=${line%$'\r'}; ((auth_count+=1)); fi
done
LC_ALL=C read -r -N "${len%$'\r'}" payload || exit 1
if [[ -n ${FIXTURE_ROUTES:-} ]]; then printf '%s\n' "$route" >> "$FIXTURE_ROUTES"; fi
# For the checked routes admit only the role's synthetic label and key.
# Never record headers, payloads or model values, even on failure.
if [[ $route == /checked/* ]]; then
    role=${route#/checked/}
    role=${role%/v1/embeddings}
    if [[ $auth_count != 1 || $auth != "Authorization: Bearer key-$role" ]] ||
       ! jq -e --arg label "label-$role" '.model==$label' <<<"$payload" >/dev/null 2>&1; then
        printf 'rejected\n' >>"${FIXTURE_ROUTES:?}"
        printf 'HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'
        exit 0
    fi
    route=/$role
fi
case $route in
    /mixed/v1/embeddings)
        if [[ $payload == *glacier* ]]; then body='{"data":[]}'
        else body='{"model":"fixture","data":[{"index":0,"embedding":[1,0,0]}]}'; fi ;;
    /down/v1/embeddings|/failed-answer)
        printf 'HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'
        exit 0 ;;
    /abstain) body=$(jq -cn '{choices:[{index:0,finish_reason:"stop",message:{role:"assistant",content:({claims:[]}|tojson)}}]}') ;;
    /invalid-cite) body=$(jq -cn '{choices:[{index:0,finish_reason:"stop",message:{role:"assistant",content:({claims:[{text:"Copper",n:1,quote:"Copper lantern"},{text:"Other",n:1,quote:"unrelated text"}]}|tojson)}}]}') ;;
    /decision) body='{"answers":{"needs_memory":{"noul":1}}}' ;;
    /writer) body=$(jq -cn '{choices:[{index:0,finish_reason:"stop",message:{role:"assistant",content:({searches:[{query:"lantern"}]}|tojson)}}]}') ;;
    /probe) body=$(jq -cn '{choices:[{index:0,finish_reason:"stop",message:{role:"assistant",content:({unlisted_clue:"NONE",answers:[{question_id:"q1",chosen_option:"yes",confidence_pct:100,needs_analysis_pct:0,entropy_pct:0,quote:"Copper lantern"}]}|tojson)}}]}') ;;
    /no-clue) body=$(jq -cn '{choices:[{index:0,finish_reason:"stop",message:{role:"assistant",content:({mentioned:false}|tojson)}}]}') ;;
    /witness) body=$(jq -cn '{choices:[{index:0,finish_reason:"stop",message:{role:"assistant",content:({summary:"Recorded lantern",quote:"Copper lantern"}|tojson)}}]}') ;;
    /retract|/active-only|/withdraw)
        if [[ $route == /retract && $payload == *RestrictedMarker* ]]; then
            [[ ${FIXTURE_DB:?} == postgresql://postgres@127.0.0.1:*/rehearsal ]] || exit 2
            psql -Xq -v ON_ERROR_STOP=1 -d "$FIXTURE_DB" -c "INSERT INTO retracted_sources(bank_id,source_key) VALUES ('standing','origin')" >&2 || exit 1
        elif [[ $route == /active-only && $payload == *RestrictedMarker* ]]; then
            echo unexpected-evidence >>"${FIXTURE_ROUTES:?}"
            exit 1
        elif [[ $route == /withdraw && $payload == *glacier* ]]; then
            [[ ${FIXTURE_DB:?} == postgresql://postgres@127.0.0.1:*/rehearsal ]] || exit 2
            psql -Xq -v ON_ERROR_STOP=1 -d "$FIXTURE_DB" -c "INSERT INTO note_accounting(bank_id,document_id,verification_status) SELECT bank_id,id,'superseded' FROM documents WHERE bank_id='questions' AND source='first'" >&2
        fi
        ;&
    /rank) body=$(jq -c '{usage:{cost:0.002},results:[.documents|to_entries[]|{index:.key,relevance_score:(if (.value|contains("Copper lantern")) then 0.99 else 0.6 end)}]}' <<< "$payload") ;;
    /answer) body=$(jq -cn '{choices:[{index:0,finish_reason:"stop",message:{role:"assistant",content:({claims:[{text:"Copper",n:1,quote:"Copper lantern"}]}|tojson)}}]}') ;;
    /malformed) body=$(jq -cn '{choices:[{index:0,finish_reason:"stop",message:{role:"assistant",content:({correct:"false"}|tojson)}}]}') ;;
    /revoke)
        # Simulate a policy change during judge latency. No panel may escape.
        psql -Xq -v ON_ERROR_STOP=1 -d "${FIXTURE_DB:?}" -c "UPDATE banks SET profile='staging' WHERE bank_id='trial'" >&2
        ;&
    /judge) body=$(jq -cn '{usage:{cost:0.0005},choices:[{index:0,finish_reason:"stop",message:{role:"assistant",content:({correct:true}|tojson)}}]}') ;;
    *) body='{"model":"fixture","data":[{"index":0,"embedding":[1,0,0]}]}' ;;
esac
printf 'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' "${#body}" "$body"
