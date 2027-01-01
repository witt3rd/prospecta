#!/usr/bin/env bash
# Synthetic OpenAI-compatible embeddings, ranker, synthesis and judge responses.
IFS=' ' read -r method route version
auth=; auth_count=0
while IFS= read -r line && [[ $line != $'\r' ]]; do
  if [[ $line == Content-Length:* ]]; then len=${line#*: }; fi
  if [[ $line == Authorization:* ]]; then auth=${line%$'\r'}; ((auth_count+=1)); fi
done
if [[ $method == POST ]]; then LC_ALL=C read -r -N "${len%$'\r'}" payload || exit 1; fi
if [[ -n ${FIXTURE_ROUTES:-} ]]; then printf '%s\n' "$route" >> "$FIXTURE_ROUTES"; fi
# The isolated TLS fixture terminates a CONNECT tunnel for the canonical origin.
if [[ $route == /api/v1/* ]]; then
    if ! jq -e '.provider=={zdr:true,data_collection:"deny",allow_fallbacks:false}' <<<"$payload" >/dev/null; then
        echo bad-policy >>"$FIXTURE_ROUTES"; exit 1
    fi
    case $route in
        /api/v1/embeddings) if jq -e '.input==["glacier"] or .input=="glacier"' <<<"$payload" >/dev/null; then route=/down/v1/embeddings; fi ;;
        /api/v1/rerank) route=/rank ;;
        /api/v1/systemone)
            jq -e '.model=="typesafe/jev-1.14" and .questions.needs_memory.type=="noul"' <<<"$payload" >/dev/null || { echo bad-route >>"$FIXTURE_ROUTES"; exit 1; }
            route=/decision ;;
        /api/v1/chat/completions) route=/answer ;;
        *) echo bad-route >>"$FIXTURE_ROUTES"; exit 1 ;;
    esac
fi
# CLI wire checks use the same loopback fixture, including non-2xx bodies.
if [[ $route == /cli/* ]]; then
    code=200
    case "$auth_count:$auth:$method:$route" in
        '1:Authorization: Bearer fixture:POST:/cli/banks')
            jq -e '.bank_id=="alpha-1" and .embedding_dim==384 and .profile=="staging" and .profile_config.recall_allowed' <<<"$payload" >/dev/null || exit 1
            body='{"bank_id":"alpha-1","embedding_dim":384,"profile":"staging"}' ;;
        '1:Authorization: Bearer fixture:POST:/cli/banks/profile')
            jq -e '.bank_id=="alpha-1" and .profile=="lived_experience"' <<<"$payload" >/dev/null || exit 1
            body='{"profile":"lived_experience"}' ;;
        '1:Authorization: Bearer fixture:POST:/cli/retain')
            jq -e '.bank=="alpha-1" and .content=="hello from file" and .tags==["tag1","tag2"] and .create==true' <<<"$payload" >/dev/null || exit 1
            body='{"document_id":"doc-42"}' ;;
        '1:Authorization: Bearer fixture:POST:/cli/lookup')
            jq -e '.bank=="alpha-1" and .questions==["alpha query"] and .limit==5 and .depth=="deep" and .include_superseded==true' <<<"$payload" >/dev/null || exit 1
            body='{"results":[{"results":[{"relevance_score":0.9123,"source":"notes/a.md","content":"alpha result"}]}]}' ;;
        '1:Authorization: Bearer fixture:POST:/cli/dream')
            jq -e '.dry_run==true and .include_harmful==false' <<<"$payload" >/dev/null || exit 1
            body='{"dry_run":true,"proposals":[{"kind":"merge_near_duplicate"}]}' ;;
        '1:Authorization: Bearer fixture:GET:/cli/banks') body='{"banks":[{"bank_id":"prospecta"}]}' ;;
        '1:Authorization: Bearer fixture:GET:/cli/accounting?bank=prospecta') body='{"accounting":{"notes_tracked":5}}' ;;
        '0::GET:/cli/banks') code=403; body='{"error":"forbidden bank"}' ;;
        '0::POST:/cli/lookup') code=400; body='{"detail":"bad lookup"}' ;;
        '0::POST:/cli/dream') code=500; body='{"error":"internal failure"}' ;;
        *) exit 1 ;;
    esac
    printf 'HTTP/1.1 %d Fixture\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' "$code" "${#body}" "$body"
    exit 0
fi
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
# Count only the four invented scope sentinels at provider boundaries.
for mark in ScopeParentOne ScopeParentTwo ScopeChunkOne ScopeChunkTwo; do
    if [[ $payload == *"$mark"* ]]; then printf '%s %s\n' "$route" "$mark" >>"${FIXTURE_ROUTES:?}.scope"; fi
done
if [[ $route == /answer && $payload == *RestrictedMarker* ]]; then
    echo unexpected-evidence >>"${FIXTURE_ROUTES:?}"
    exit 1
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
    /window-writer)
        body=$(jq -c '{choices:[{index:0,finish_reason:"stop",message:{role:"assistant",content:tojson}}]}' "${FIXTURE_ROUTES:?}.writer") ;;
    /window-rank)
        # Only synthetic fixture day codes, not request bodies.
        jq -ec '[.documents[] | capture("day-(?<id>[0-9]+)").id] | sort' <<<"$payload" >>"${FIXTURE_ROUTES:?}.days"
        ;&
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
    /scope-rank) body=$(jq -c '{results:[.documents|to_entries[]|{index:.key,relevance_score:(if (.value|contains("Scope")) then 1 else 0.95 end)}]}' <<< "$payload") ;;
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
