#!/usr/bin/env bash
# Synthetic OpenAI-compatible embeddings, ranker, synthesis and judge responses.
IFS=' ' read -r method route version
while IFS= read -r line && [[ $line != $'\r' ]]; do
  if [[ $line == Content-Length:* ]]; then len=${line#*: }; fi
done
LC_ALL=C read -r -N "${len%$'\r'}" payload || exit 1
if [[ -n ${FIXTURE_ROUTES:-} ]]; then printf '%s\n' "$route" >> "$FIXTURE_ROUTES"; fi
case $route in
    /probe) body=$(jq -cn '{choices:[{index:0,finish_reason:"stop",message:{role:"assistant",content:({unlisted_clue:"NONE",answers:[{question_id:"q1",chosen_option:"yes",confidence_pct:100,needs_analysis_pct:0,entropy_pct:0,quote:"Copper lantern"}]}|tojson)}}]}') ;;
    /witness) body=$(jq -cn '{choices:[{index:0,finish_reason:"stop",message:{role:"assistant",content:({summary:"Recorded lantern",quote:"Copper lantern"}|tojson)}}]}') ;;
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
