#!/usr/bin/env bash
# Optional argument: trusted 8a29e9f service binary to reproduce the pre-upgrade failures.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
stop() {
    if [[ -n ${server:-} ]]; then kill "$server" 2>/dev/null || true; wait "$server" || true; server=; fi
}
cleanup() {
    if [[ $? != 0 && -e $work/routes ]]; then
        tail -12 "$work/routes" >&2
        jq -c '{status,degraded,fallbacks,reason}' "$work/result" >&2 || :
    fi
    stop
    if [[ -n ${proxy_pid:-} ]]; then kill "$proxy_pid" 2>/dev/null || true; fi
    if [[ -n ${tls_mock:-} ]]; then kill "$tls_mock" 2>/dev/null || true; fi
    if [[ -n ${mock:-} ]]; then kill "$mock" 2>/dev/null || true; fi
    if [[ -n ${pg:-} ]]; then docker rm -fv "$pg" >/dev/null; fi
    rm -r -- "$work"
}
trap cleanup EXIT
pg=$(docker run -d -p 127.0.0.1::5432 -e POSTGRES_HOST_AUTH_METHOD=trust pgvector/pgvector:pg16)
url="postgresql://postgres@$(docker port "$pg" 5432/tcp)/postgres"
for i in {1..60}; do pg_isready -qd "$url" && break; sleep 1; done
sql() { psql -XAt -v ON_ERROR_STOP=1 -d "$url" -c "$1"; }
install -m755 tests/fixtures/provider.sh "$work/provider"
FIXTURE_DB="${url%/*}/rehearsal" FIXTURE_ROUTES="$work/routes" socat -d -d TCP4-LISTEN:0,bind=127.0.0.1,fork EXEC:"$work/provider" 2>"$work/mock" & mock=$!
for i in {1..100}; do grep -q 'listening on' "$work/mock" && break; sleep .1; done
endpoint=$(awk '/listening on/ {print $NF; exit}' "$work/mock")
[[ $endpoint == 127.0.0.1:* ]]
current=native/build/prospecta-serve
start() {
    stop
    local binary=$1; shift
    : >"$work/server"
    env -i PATH="$PATH" DATABASE_URL="$url" PROSPECTA_SERVICE_PORT=0 PROSPECTA_QUERYABLE_MEMORY=1 \
        PROSPECTA_EMBED_BASE_URL="http://$endpoint/v1" PROSPECTA_EMBED_MODEL=fixture \
        "$@" "$binary" 2>"$work/server" & server=$!
    for i in {1..300}; do grep -q 'listening on' "$work/server" && break; kill -0 "$server" 2>/dev/null || break; sleep .1; done
    addr=$(awk '/listening on/ {print $NF; exit}' "$work/server")
    [[ $addr == 127.0.0.1:* ]] || { tail "$work/server"; exit 1; }
}
get() { curl -q --noproxy '*' -fsS --max-time 10 "http://$addr/$1"; }
post() {
    local code
    code=$(curl --noproxy '*' -sS --max-time 20 --json "$2" "http://$addr/$1" -o "$work/result" -w '%{http_code}')
    [[ $code == "${3:-2}"* ]] || { head "$work/result" >&2; exit 1; }
    jq -ec . "$work/result"
}
mkdir "$work/v26"
cp db/migrations/00{01..26}_*.sql "$work/v26/"
start "${1:-$current}" PROSPECTA_MIGRATIONS_DIR="$work/v26"
[[ $(sql 'SELECT max(version) FROM prospecta_schema_version') == 26 ]]
post banks '{"bank_id":"trial","embedding_dim":3}' >/dev/null
post retain '{"bank":"trial","source":"fixture","content":"Copper lantern"}' | jq -e '.document_id != null'
for i in {0..13}; do
    post epochs/put "$(jq -cn --argjson seq "$i" '{bank:"trial",agent_id:"unit",session_id:"demo",epoch_seq:$seq,raw_wire_uri:"fixture://wire",visibility_scope:"shared",turns:[{role:"user",turn_index:0,content:"Copper lantern"}]}')" >/dev/null
done
ref='{"bank":"trial","agent_id":"unit","session_id":"demo","epoch_seq":0}'
probe='{"bank":"trial","query":"lantern","engine":"auto"}'
dream='{"bank":"trial","dry_run":true}'
post epochs/get "$ref" | jq -e '.epoch.skeletal_text|contains("Copper lantern")'
[[ $(sql "SELECT count(*) FROM skeletal_epochs WHERE bank_id='trial' AND standing='active' AND visibility_scope='shared'") == 14 ]]
if [[ $# -gt 0 ]]; then
    post ghost-probe "$probe" | jq -e '.visible_epoch_count==0'
    post dream "$dream" 500 | jq -e '.error=="failed to load notes for dreaming"'
    echo 'legacy: reproduced inline-only probe and failed dream snapshot'
fi
# Never upgrade the original, even in this disposable rehearsal.
stop
docker exec "$pg" pg_dump -U postgres -Fc postgres >"$work/fixture.dump"
docker exec "$pg" createdb -U postgres rehearsal
docker exec -i "$pg" pg_restore -U postgres --exit-on-error --single-transaction -d rehearsal <"$work/fixture.dump"
url=${url%/*}/rehearsal
[[ $(sql 'SELECT max(version) FROM prospecta_schema_version') == 26 ]]
# Invalid pool settings must fail before a single pending migration runs.
rc=0
env -i DATABASE_URL="$url" PROSPECTA_DB_POOL_MAX=1025 PROSPECTA_SERVICE_PORT=0 \
    timeout 10 "$current" >"$work/invalid" 2>&1 || rc=$?
[[ $rc == 2 && $(sql 'SELECT max(version) FROM public.prospecta_schema_version') == 26 ]]
# Only literal 1 skips migration. A second schema must not consume the
# existing public ledger or write through the default public search path.
start "$current" PROSPECTA_SKIP_MIGRATE=1 PROSPECTA_MIGRATIONS_DIR="$work/missing"
[[ $(sql 'SELECT max(version) FROM public.prospecta_schema_version') == 26 ]]
start "$current" PROSPECTA_SKIP_MIGRATE=true PROSPECTA_SCHEMA=isolated PROSPECTA_DB_POOL_MAX=1 \
    PROSPECTA_DB_POOL_IDLE_SECONDS=1 PROSPECTA_REQUEST_TIMEOUT=2 PROSPECTA_BANK=isolated_trial
[[ $(sql 'SELECT count(*) FROM isolated.prospecta_schema_version') == 29 ]]
[[ $(sql 'SELECT max(version) FROM public.prospecta_schema_version') == 26 ]]
post banks '{"bank_id":"isolated_trial","embedding_dim":3}' | jq -e '.outcome=="created"' >/dev/null
post banks '{"bank_id":"identity","embedding_dim":3,"embedding_model_id":"fixture-a","profile":"staging"}' |
    jq -e '.outcome=="created" and .bank.profile=="staging"' >/dev/null
post banks '{"bank_id":"identity","embedding_dim":3,"embedding_model_id":"fixture-a","profile":"task_domain"}' |
    jq -e '.outcome=="existing" and .bank.profile=="staging"' >/dev/null
post banks '{"bank_id":"identity","embedding_dim":3,"embedding_model_id":"fixture-b"}' 409 | jq -e '.outcome=="model_mismatch" and (has("bank")|not)' >/dev/null
post banks '{"bank_id":"identity","embedding_dim":4}' 409 | jq -e '.outcome=="dimension_mismatch"' >/dev/null
post banks/profile '{"bank":"identity","profile_config":{"auto_retire":true}}' | jq -e '.outcome=="updated"' >/dev/null
post banks/profile '{"bank":"identity","profile":"lived_experience"}' 400 | jq -e '.outcome=="rejected"' >/dev/null
sql 'CREATE FUNCTION isolated.reject_change() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION $msg$fixture refusal$msg$; END $$;
    CREATE CONSTRAINT TRIGGER reject_change AFTER UPDATE ON isolated.banks DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION isolated.reject_change()' >/dev/null
post banks/profile '{"bank":"identity","profile":"task_domain"}' 500 | jq -e '.outcome=="commit_unconfirmed" and (has("bank")|not)' >/dev/null
get 'banks/profile?bank=identity' | jq -e '.outcome=="found" and .profile=="staging" and .profile_config.auto_retire' >/dev/null
sql 'DROP TRIGGER reject_change ON isolated.banks' >/dev/null
echo 'bank receipts: model and dimension conflicts, locked validation and deferred refusal passed'

# Read a pre-existing bank through the compiled service, not a Python ranking oracle.
# The old question is a stronger textual match than its parent chunk, but is not evidence.
post banks '{"bank_id":"prior","embedding_dim":3}' >/dev/null
sql "SET search_path=isolated,public;
 UPDATE banks SET channel_config='[]' WHERE bank_id='prior';
 WITH d AS (INSERT INTO documents(bank_id,source,original_text,content_hash,created_on)
 VALUES ('prior','original','Copper beacon',encode(sha256(convert_to('Copper beacon','UTF8')),'hex'),'2024-04-03') RETURNING id)
 INSERT INTO memory_items(bank_id,document_id,kind,content,original_chunk,embedding,llm_generated)
 SELECT 'prior',id,k,t,t,'[1,0,0]',k='question' FROM d CROSS JOIN
 (VALUES ('chunk','Copper beacon'),('question','Synthetic obsolete marker beacon')) AS seed(k,t)" >/dev/null
prior_rows() {
    sql "SELECT b.xmin,d.xmin,m.xmin,d.id,m.id,m.kind,m.original_chunk,m.embedding FROM isolated.banks b
         JOIN isolated.documents d USING(bank_id) JOIN isolated.memory_items m ON m.document_id=d.id
         WHERE b.bank_id='prior' ORDER BY m.kind"
}
prior_before=$(prior_rows)
[[ $(wc -l <<<"$prior_before") == 2 ]]
if sql "SET search_path=isolated,public; UPDATE memory_items SET embedding='[1,0]' WHERE bank_id='prior'" 2>"$work/dimension-error"; then exit 1; fi
grep -q 'embedding dim mismatch' "$work/dimension-error"
post search '{"bank":"prior","query":"beacon"}' | jq -e '
  [.results[].results[]] | length==1 and (.[0] | .source=="original" and .kind=="chunk" and
    .content=="Copper beacon" and .created_on=="2024-04-03" and (.exact_snippet|contains("beacon")))' >/dev/null
[[ $(prior_rows) == "$prior_before" ]]
echo 'prior bank: dimension trigger, mixed-kind retrieval, citations and unchanged rows passed'
note='{"source":"isolated","content":"Synthetic isolated entry","explain":true,"metadata":{"created_on":"2025-07-04"}}'
original=$(post retain "$note" | jq -er 'select(.status=="created" and .outcome=="created")|.document_id')
before=$(wc -l <"$work/routes")
post retain "$note" | jq -e --arg id "$original" '.document_id==$id and .outcome=="unchanged"' >/dev/null
post retain "$(jq -c '.source="other"' <<<"$note")" 409 | jq -e '.outcome=="source_conflict" and (has("document_id")|not)' >/dev/null
post retain "$(jq -c '.explain=1' <<<"$note")" 400 >/dev/null
[[ $(wc -l <"$work/routes") == "$before" ]]
refresh=$(jq -c '.tags=["fresh"]|.metadata.person="unit"' <<<"$note")
post retain "$(jq -c 'del(.explain)' <<<"$refresh")" |
    jq -e --arg id "$original" '.=={status:"replaced",document_id:$id,retention:"unattested"}' >/dev/null
post retain "$(jq -c '.tags=["prior"]' <<<"$refresh")" >/dev/null
post retain "$refresh" | jq -e --arg id "$original" '.status=="replaced" and .outcome=="refreshed" and .document_id==$id' >/dev/null
[[ $(sql "SELECT count(*) FROM isolated.documents WHERE id='$original' AND created_on='2025-07-04' AND person='unit' AND tags=ARRAY['fresh']") == 1 ]]
replacement=$(jq -c '.content="Revised entry"' <<<"$refresh")
# Deferred rejection happens after document replacement and chunk insertion.
sql 'CREATE CONSTRAINT TRIGGER reject_note AFTER INSERT ON isolated.documents DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION isolated.reject_change()' >/dev/null
post retain "$replacement" 500 | jq -e '.outcome=="commit_unconfirmed" and (has("document_id")|not)' >/dev/null
[[ $(sql "SELECT count(*) FROM isolated.memory_items WHERE document_id='$original' AND content='Synthetic isolated entry'") == 1 ]]
sql 'DROP TRIGGER reject_note ON isolated.documents' >/dev/null
changed=$(post retain "$replacement" | jq -er 'select(.outcome=="replaced" and .status=="replaced")|.document_id')
[[ $changed != "$original" ]]
sql "UPDATE isolated.documents SET original_text='damaged' WHERE id='$changed'" >/dev/null
before=$(wc -l <"$work/routes")
for input in "$replacement" "$note"; do
    post retain "$input" 500 | jq -e '.outcome=="corrupt" and (has("document_id")|not)' >/dev/null
done
[[ $(wc -l <"$work/routes") == "$before" ]]
[[ $(sql "SELECT count(*) FROM isolated.documents WHERE id='$changed' AND original_text='damaged'") == 1 ]]
echo 'retain receipts: replay, conflict, refresh, replacement, deferred failure and corruption passed'
[[ $(sql "SELECT count(*) FROM isolated.documents WHERE bank_id='isolated_trial'") == 1 ]]
[[ $(sql "SELECT count(*) FROM public.documents WHERE bank_id='isolated_trial'") == 0 ]]
source tests/fixtures/source-contract.sh
start "$current" PROSPECTA_SCHEMA=''
[[ $(sql 'SELECT count(*) FROM prospecta_schema_version WHERE version IN (27,28,29)') == 3 ]]
post epochs/get "$ref" | jq -e '.epoch.skeletal_text|contains("Copper lantern")'
post ghost-probe "$probe" | jq -e '.degraded and .outcome=="provider_unavailable" and
    .reason=="archive_probe_unavailable" and .count_source=="archive" and .visible_epoch_count==14 and
    .clues==[] and .citations==[] and .answers==[]'
# Refuse the same trace in PostgreSQL. No count may escape even if discovery succeeded.
sql 'ALTER TABLE ghost_probe_runs ADD CONSTRAINT refuse_trace CHECK (false) NOT VALID'
post ghost-probe "$probe" | jq -e '.outcome=="trace_unavailable" and .count_source=="unknown" and
    (has("visible_epoch_count")|not) and .degraded and .clues==[]'
sql 'ALTER TABLE ghost_probe_runs DROP CONSTRAINT refuse_trace'
start "$current" PROSPECTA_WITNESS_URL="http://$endpoint/witness" PROSPECTA_WITNESS_MODEL=fixture \
    PROSPECTA_PROBE_URL="http://$endpoint/probe" PROSPECTA_PROBE_MODEL=fixture
post ghost-probe "$probe" | jq -e '.outcome=="witnessed" and .degraded==false and .engine=="A" and .visible_epoch_count==14 and
    (.clues|length)==14 and ([.citations[].epoch_seq]|sort)==[range(14)]'
post ghost-probe '{"bank":"trial","query":"absentterm"}' | jq -e '.outcome=="empty" and .count_source=="archive" and .degraded==false and .visible_epoch_count==0'
post ghost-probe '{"bank":"trial","query":"lantern","questions":[{"id":"q1","prompt":"Copper?","options":["yes","no"]}]}' |
    jq -e '.outcome=="decided" and .degraded==false and .engine=="C" and .visible_epoch_count==14 and (.answers|length)==14 and (.citations|length)==14'
[[ $(grep -cx /witness "$work/routes") == 14 && $(grep -cx /probe "$work/routes") == 14 ]]
start "$current" PROSPECTA_WITNESS_URL="http://$endpoint/no-clue" PROSPECTA_WITNESS_MODEL=fixture \
    PROSPECTA_PROBE_URL="http://$endpoint/probe" PROSPECTA_PROBE_MODEL=fixture
# Allow process startup for 14 loopback shell providers per pass; deadlines
# are tested separately against the actual continuation in ArchiveSettings.
post ghost-probe '{"bank":"trial","query":"lantern","deadline_ms":15000}' | jq -e '.outcome=="no_clue" and .visible_epoch_count==14 and .citations==[] and .degraded==false'
post ghost-probe '{"bank":"trial","query":"lantern","deadline_ms":15000,"needs_analysis_threshold_pct":0,"questions":[{"id":"q1","prompt":"Copper?","options":["yes","no"]}]}' |
    jq -e '.outcome=="escalated" and (.escalated|length)==14 and (.citations|length)==14 and .clues==[]'
post dream "$dream" | jq -e '.status=="ok" and .dry_run and .notes_scanned==1 and .notes_eligible==1 and .outcome=="no_proposals" and .transaction=="rolled_back" and .scan_complete and .proposals==[]'
[[ $(sql 'SELECT count(*) FROM recall_feedback') == 0 ]]
# An empty plan is still an apply request. The service has no grant.
post dream '{"bank":"trial","dry_run":false}' 403 | jq -e '.error=="dream apply not authorized" and .outcome=="denied" and (has("summary") or has("proposals")|not)'
echo 'service: persisted epoch discovery, witness configuration, dry run and scheduled dream passed'

# docs/postgres-hybrid.md: verify the actual SQL, not the separate Fusion ABI.
# The fixture returns [1,0,0]. Semantic ranks are 1,2,3; 'walking' matches
# only the stem lane, and the repeated exact word leads both lexical lanes.
post banks '{"bank_id":"lanes","embedding_dim":3}' >/dev/null
post retain '{"bank":"lanes","source":"semantic","content":"copper beacon"}' >/dev/null
post retain '{"bank":"lanes","source":"stem","content":"walking"}' >/dev/null
post retain '{"bank":"lanes","source":"all","content":"walk walk walk"}' >/dev/null
sql "UPDATE memory_items i SET embedding=CASE d.source WHEN 'semantic' THEN '[1,0,0]'::vector
     WHEN 'stem' THEN '[0,1,0]'::vector ELSE '[-1,0,0]'::vector END
     FROM documents d WHERE d.id=i.document_id AND d.bank_id='lanes'" >/dev/null
post search '{"bank":"lanes","query":"walk"}' >"$work/lanes"
jq -e 'def near($n): (.-$n|fabs)<1e-10;
  .results[0].results as $r | .degraded and .reason=="reranker_unavailable" and
  ([$r[].source]==["all","stem","semantic"]) and
  ($r[0].relevance_score|near(0.45/63+0.25/61+0.30/61)) and
  ($r[1].relevance_score|near(0.45/62+0.25/62)) and
  ($r[2].relevance_score|near(0.45/61))' "$work/lanes" >/dev/null
echo 'ranking: independent weighted three-lane scores and fallback order passed'

# The PostgreSQL snapshot must preserve both edges: A–B via pgvector
# (decimal cosine exactly at the threshold), B–C only via exact_tsv.
post banks '{"bank_id":"hybrid","embedding_dim":3}' >/dev/null
post retain '{"bank":"hybrid","source":"a","content":"Solo"}' >/dev/null
hybrid_id=$(post retain '{"bank":"hybrid","source":"b","content":"Cabinet amber"}' | jq -er .document_id)
post feedback "{\"bank\":\"hybrid\",\"document_id\":\"$hybrid_id\",\"signal\":\"verified\"}" >/dev/null
post retain '{"bank":"hybrid","source":"c","content":"Amber cabinet"}' >/dev/null
sql "UPDATE memory_items m SET embedding=(CASE d.source WHEN 'a' THEN '[1e-7,0,0]'
    WHEN 'b' THEN '[0.3,-0.4,0]' ELSE '[0,0,1]' END)::vector
    FROM documents d WHERE d.id=m.document_id AND d.bank_id='hybrid'" >/dev/null
post dream '{"bank":"hybrid","cosine_threshold":0.6}' | jq -e --arg id "$hybrid_id" '
    .outcome=="preview" and .summary.merge==1 and .proposals[0].provenance.canonical_document_id==$id and
    (.proposals[0].evidence | .cluster_size==3 and .max_cosine==0.6 and .max_exact_jaccard==1
      and (.match_signals|sort)==["exact_tsv","pgvector"])' >/dev/null

# P01: all three front doors must agree on nonempty, actionable previews.
cli=$PWD/native/build/prospecta-cli
[[ -x $cli ]] || bash scripts/build_cli.sh
(
    export PROSPECTA_CORE_SO=$PWD/native/build/libprospecta_core.so
    source scripts/build_engine.sh "$work/engine.o"
    "$CC_BIN" "${CFLAGS[@]}" -c tests/engine_client.c -o "$work/client.o"
    bash scripts/link_native.sh "$CC_BIN" "$work/client" "$ENGINE_OBJ" "$work/client.o"
)
engine() { env -i ENGINE_FIXTURE_DB="$url" "$work/client" dream.run "$1" "$2" >"$work/direct"
    [[ $(head -1 "$work/direct") == 200 ]] && tail -n +2 "$work/direct"; }
local_dream() { env -i PATH="$PATH" DATABASE_URL="$url" "$cli" --bank "$1" dream --local --json; }
state() {
    # Hash complete rows, not just counts (an annotation changes no row count).
    for table in banks documents memory_items recall_feedback note_accounting; do
        sql "SELECT to_jsonb(t)::text FROM $table t ORDER BY to_jsonb(t)::text"
    done | sha256sum
}
post banks '{"bank_id":"inbox","embedding_dim":3,"profile":"staging","profile_config":{"promote_to":"target"}}' >/dev/null
get 'banks/profile?bank=in%62ox' | jq -e '.bank_id=="inbox" and .profile=="staging"' >/dev/null
post expand '{"bank":"inbox","prompt":"Which lantern?"}' 403 |
    jq -e '.outcome=="withheld" and .error=="recall not allowed" and .items==[] and .block=="" and (has("queries")|not)' >/dev/null
get banks | jq -e '.banks|any(.bank_id=="inbox")' >/dev/null
post banks '{"bank_id":"target","embedding_dim":3}' >/dev/null
post retain '{"bank":"trial","source":"second","content":"Copper lamp"}' >/dev/null
bad=$(post retain '{"bank":"trial","source":"stale","content":"Unrelated obsolete instruction"}' | jq -er .document_id)
sql "UPDATE memory_items SET embedding='[0,1,0]' WHERE document_id='$bad'" >/dev/null
post feedback "{\"bank\":\"trial\",\"document_id\":\"$bad\",\"signal\":\"harmful\"}" >/dev/null
key=$(post retain '{"bank":"inbox","source":"verified","content":"Amber switch"}' | jq -er .document_id)
post feedback "{\"bank\":\"inbox\",\"document_id\":\"$key\",\"signal\":\"verified\"}" >/dev/null
# Sort the promotion first. A per-item guard would leak it to the provider
# before learning that retirement of the later item is not authorized.
late=$(post retain '{"bank":"inbox","source":"zzz","content":"Expired guidance"}' | jq -er .document_id)
sql "UPDATE memory_items SET embedding='[0,0,1]' WHERE document_id='$late'" >/dev/null
post feedback "{\"bank\":\"inbox\",\"document_id\":\"$late\",\"signal\":\"harmful\"}" >/dev/null
get 'accounting?bank=inbox&limit=1' | jq -e '.outcome=="tracked" and .accounting.notes_tracked==2 and (.accounting.review_candidates|length)==1' >/dev/null
get 'accounting?bank=target' | jq -e '.outcome=="empty" and .accounting.notes_tracked==0' >/dev/null
# One verified hybrid note, one trial note and two inbox notes.
get 'accounting?limit=1' | jq -e '.accounting.notes_tracked==4' >/dev/null
# Keep the ordinary fixture's chronology intact. Make each tied row observable
# as a singleton retirement proposal, including the final page without a cursor.
post banks '{"bank_id":"ties","embedding_dim":3}' >/dev/null
for n in a b c; do
    id=$(post retain "{\"bank\":\"ties\",\"source\":\"$n\",\"content\":\"Note $n\"}" | jq -er .document_id)
    post feedback "{\"bank\":\"ties\",\"document_id\":\"$id\",\"signal\":\"harmful\"}" >/dev/null
done
sql "UPDATE documents SET created_at='2026-01-01T00:00:00Z' WHERE bank_id='ties'" >/dev/null
mapfile -t ordered < <(sql "SELECT id FROM documents WHERE bank_id='ties' ORDER BY id")
[[ ${#ordered[@]} == 3 ]]
before=$(state)
calls=$(wc -l <"$work/routes")
post dream '{"bank":"target"}' | jq -e '.outcome=="empty" and .scan_complete and .notes_scanned==0' >/dev/null
page1=$(post dream '{"bank":"trial","limit":1}')
jq -e '.outcome=="incomplete" and .scan_complete==false and .notes_scanned==1 and .scan_limit==1 and .proposals==[] and (.next_after_document_id|type=="string" and length>0)' <<<"$page1" >/dev/null
cur1=$(jq -er .next_after_document_id <<<"$page1")
page2=$(post dream "{\"bank\":\"trial\",\"limit\":1,\"after_document_id\":\"$cur1\"}")
jq -e --arg c "$cur1" '.outcome=="incomplete" and .scan_complete==false and .notes_scanned==1 and .next_after_document_id!=$c' <<<"$page2" >/dev/null
cur2=$(jq -er .next_after_document_id <<<"$page2")
# Replay of page 2 yields the same page and continuation cursor.
post dream "{\"bank\":\"trial\",\"limit\":1,\"after_document_id\":\"$cur1\"}" | jq -e --arg c2 "$cur2" '.outcome=="incomplete" and .scan_complete==false and .notes_scanned==1 and .next_after_document_id==$c2' >/dev/null
# Page 3 is the final note (scan_complete==true, no next_after_document_id).
post dream "{\"bank\":\"trial\",\"limit\":1,\"after_document_id\":\"$cur2\"}" | jq -e --arg id "$bad" '.outcome=="preview" and .summary.retire==1 and .proposals[0].provenance.source_document_ids==[$id] and .scan_complete==true and .notes_scanned==1 and (has("next_after_document_id")|not)' >/dev/null
# Boundary cases: invalid cursor, foreign-bank cursor, and cursor outside preview (dry_run=false).
post dream '{"bank":"trial","limit":1,"after_document_id":"not-a-uuid"}' 400 >/dev/null
post dream "{\"bank\":\"trial\",\"limit\":1,\"after_document_id\":\"$key\"}" 400 >/dev/null
post dream "{\"bank\":\"trial\",\"limit\":1,\"dry_run\":false,\"after_document_id\":\"$cur1\"}" 400 >/dev/null
# Equal-timestamp traversal beyond page one without omission or repetition.
request='{"bank":"ties","limit":1}'
for i in 0 1 2; do
    page=$(post dream "$request")
    jq -e --arg id "${ordered[i]}" '.notes_scanned==1 and .transaction=="rolled_back" and
        [.proposals[].provenance.source_document_ids[]]==[$id]' <<<"$page" >/dev/null
    if ((i < 2)); then
        jq -e --arg id "${ordered[i]}" '.scan_complete==false and .next_after_document_id==$id' <<<"$page" >/dev/null
        request=$(jq -c '{bank:"ties",limit:1,after_document_id:.next_after_document_id}' <<<"$page")
    else
        jq -e '.scan_complete==true and (has("next_after_document_id")|not)' <<<"$page" >/dev/null
    fi
done
post dream '{"bank":"trial","limit":2}' | jq -e '.outcome=="preview" and .scan_complete==false and .summary.merge==1 and .summary.retire==0' >/dev/null
post dream '{"bank":"trial","limit":3}' | jq -e '.scan_complete and .notes_scanned==3 and .summary.retire==1' >/dev/null
env -i PATH="$PATH" DATABASE_URL="$url" "$cli" --bank trial dream --local --limit 1 >"$work/page" 2>"$work/warning"
grep -q 'outcome=incomplete' "$work/page"
grep -q 'incomplete scan' "$work/warning"
for bank in trial inbox; do
    for via in http cli direct; do
        case $via in
            http) post dream "{\"bank\":\"$bank\"}" ;;
            cli) local_dream "$bank" ;;
            direct) engine "$bank" '{"dry_run":true}' ;;
        esac | jq -e --arg bank "$bank" '.dry_run and .outcome=="preview" and .transaction=="rolled_back" and .scan_complete and .summary.applied_total==0 and
            all(.proposals[]; .applied==false) and (if $bank=="trial" then .summary.merge==1 and .summary.retire==1
            else .summary.promote_from_staging==1 end)' >/dev/null
        [[ $(state) == "$before" ]]
    done
done
for body in '{"bank":"trial","dry_run":false,"dry_run":true}' '{"bank":"trial","dry_run":true,"dry_run":false}' \
    '{"bank":"trial","bank":"inbox","dry_run":false}' '{"bank":"trial","dry_run":"false"}'; do
    post dream "$body" 400 >/dev/null
done
post dream '{"bank":"trial","dry_run":null}' | jq -e '.dry_run and .summary.applied_total==0' >/dev/null
[[ $(state) == "$before" && $(wc -l <"$work/routes") == "$calls" ]]

# Probe the database transaction itself. A rollback alone would hide a write.
# The view injects an attempted permanent-table INSERT during the snapshot read.
sql 'CREATE TABLE attempted (n int); ALTER TABLE documents RENAME TO original_documents;
    CREATE FUNCTION inject() RETURNS boolean LANGUAGE plpgsql VOLATILE AS $$
    BEGIN INSERT INTO attempted VALUES(1); RETURN true; END $$;
    CREATE VIEW documents AS SELECT * FROM original_documents WHERE inject()' >/dev/null
post dream "$dream" 500 | jq -e '.error=="failed to load notes for dreaming"' >/dev/null
docker logs "$pg" >"$work/pg-log" 2>&1
grep -Fq 'cannot execute INSERT in a read-only transaction' "$work/pg-log"
[[ $(sql 'SELECT count(*) FROM attempted') == 0 ]]
sql 'SELECT count(*) FROM documents' >/dev/null
[[ $(sql 'SELECT count(*) FROM attempted') -gt 0 ]]
sql 'DROP VIEW documents; ALTER TABLE original_documents RENAME TO documents' >/dev/null
[[ $(state) == "$before" ]]

# Intent is not authority. Neither JSON nor the HTTP client's environment
# can grant privileges to the service. A local process needs its own ceiling.
apply='{"bank":"trial","dry_run":false}'
all='[["trial","merge"],["trial","retire"],["inbox","promote_from_staging","target"]]'
post dream '{"bank":"trial","dry_run":false,"grants":[["trial","merge"],["trial","retire"]]}' 403 >/dev/null
rc=0
env -i PATH="$PATH" DATABASE_URL="$url" "$cli" --bank trial dream --local --apply >"$work/refusal" 2>&1 || rc=$?
[[ $rc == 3 ]] && grep -q 'dream apply not authorized' "$work/refusal" || exit 1
rc=0
env -i PATH="$PATH" PROSPECTA_DREAM_GRANTS="$all" "$cli" --service-url "http://$addr" --bank trial dream --apply >"$work/refusal" 2>&1 || rc=$?
[[ $rc == 3 ]] && grep -q 'dream apply not authorized' "$work/refusal" || exit 1
for grant in '' 'broken' '[["trial","merge"],["trial","retire"],["*","merge"]]' \
    '[["other","merge"],["other","retire"]]' '[["trial","merge"]]' '[["trial","retire"]]'; do
    env -i ENGINE_FIXTURE_DB="$url" PROSPECTA_DREAM_GRANTS="$grant" "$work/client" dream.run trial "$apply" >"$work/direct"
    [[ $(head -1 "$work/direct") == 403 ]]
done
# Fail the *whole* mixed batch, and reject both a stored and an overridden destination.
start "$current" PROSPECTA_DREAM_GRANTS='[["trial","merge"],["inbox","promote_from_staging","other"]]'
post dream "$apply" 403 >/dev/null
post dream '{"bank":"inbox","dry_run":false}' 403 >/dev/null
post dream '{"bank":"inbox","target_bank":"trial","dry_run":false}' 403 >/dev/null
[[ $(state) == "$before" && $(wc -l <"$work/routes") == "$calls" ]]

# Positive controls: synthetic apply changes the rows the detector protects.
start "$current" PROSPECTA_DREAM_GRANTS="$all"
post dream '{"bank":"inbox","target_bank":"trial","dry_run":false}' 403 >/dev/null
post dream '{"bank":"inbox"}' | jq -e '.dry_run and .summary.applied_total==0 and
    [.proposals[].kind]==["promote_from_staging","retire"]' >/dev/null
post dream '{"bank":"inbox","dry_run":false}' 403 >/dev/null
[[ $(state) == "$before" && $(wc -l <"$work/routes") == "$calls" ]]
# Reject a synthetic apply on COMMIT, after both annotation and feedback.
sql 'CREATE CONSTRAINT TRIGGER reject_dream AFTER INSERT ON recall_feedback DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION isolated.reject_change()' >/dev/null
post dream "$apply" 500 | jq -e '.outcome=="commit_unconfirmed" and (has("summary") or has("proposals") or has("transaction")|not)' >/dev/null
[[ $(state) == "$before" ]]
sql 'DROP TRIGGER reject_dream ON recall_feedback' >/dev/null
post dream "$apply" | jq -e '.outcome=="applied" and .transaction=="committed" and .summary.applied_merge==1 and .summary.applied_retire==1' >/dev/null
[[ $(state) != "$before" && $(sql "SELECT count(*) FROM recall_feedback WHERE signal='superseded'") == 2 ]]
[[ $(sql "SELECT count(*) FROM documents WHERE document_metadata ? 'merged_from_ids'") == 1 ]]
[[ $(sql "SELECT count(*) FROM documents WHERE bank_id='target'") == 0 ]]
# When bank policy independently blocks retirement it needs no write grant.
sql "UPDATE banks SET profile_config=profile_config || '{\"auto_retire\":false}'::jsonb WHERE bank_id='inbox'" >/dev/null
post dream '{"bank":"inbox","dry_run":false}' | jq -e '.outcome=="applied" and .summary.blocked==1 and .summary.applied_promote_from_staging==1 and .summary.applied_total==1' >/dev/null
post dream '{"bank":"inbox","dry_run":false}' | jq -e '.outcome=="blocked" and .transaction=="committed" and .summary.blocked==1 and .summary.applied_total==0' >/dev/null
post dream '{"bank":"inbox","include_harmful":false}' | jq -e '.outcome=="no_eligible" and .notes_scanned==2 and .notes_eligible==0 and .scan_complete' >/dev/null
[[ $(sql "SELECT count(*) FROM recall_feedback WHERE signal='superseded' AND document_id='$late'") == 0 ]]
[[ $(sql "SELECT count(*) FROM documents WHERE bank_id='target'") == 1 ]]
[[ $(sql "SELECT count(*) FROM memory_items WHERE bank_id='target'") == 1 ]]
[[ $(sql "SELECT count(*) FROM recall_feedback WHERE signal='superseded' AND document_id='$key'") == 1 ]]
echo 'dream guard: isolated previews, scoped grants, mixed-batch refusal and apply controls passed'

# The host controls opt-in and the ACL for the resolved bank. Even an allowed
# principal cannot opt in, cross banks, or bypass a malformed configuration.
deposit='{"bank":"trial","agent_id":"unit","session_id":"private","epoch_seq":0,"visibility_scope":"confined","acl_principals":["reader"],"turns":[{"turn_index":0,"role":"user","content":"Copper lantern"}]}'
owned=$(jq -c '.+{acl:{principal:"reader",allow_shared:false,authorized_scopes:[]},epoch_seq:1}' <<<"$deposit")
post epochs/put "$owned" 403 | jq -e '.outcome=="denied" and (has("skeletal_text")|not)' >/dev/null
[[ $(sql "SELECT count(*) FROM skeletal_epochs WHERE session_id='private'") == 0 ]]
post epochs/put "$deposit" | jq -e '.outcome=="stored_only" and (has("readback")|not)' >/dev/null
restricted='{"bank":"trial","agent_id":"unit","session_id":"private","epoch_seq":0,"acl":{"principal":"reader"}}'
ask='{"bank":"trial","query":"lantern","session_id":"private","ambient_ghost":{"enabled":true},"acl":{"principal":"reader"}}'
calls=$(wc -l <"$work/routes")
post epochs/get "$restricted" 404 >/dev/null
for flag in '' unknown off; do
    env -i PROSPECTA_QUERYABLE_MEMORY="$flag" "$work/client" ghost.probe trial "$ask" >"$work/direct"
    tail -n +2 "$work/direct" | jq -e '.reason=="feature_disabled" and .outcome=="disabled" and (has("visible_epoch_count")|not)' >/dev/null
done
start "$current" PROSPECTA_ARCHIVE_ACL=broken
post epochs/get "$ref" 400 >/dev/null
post ghost-probe "$ask" 400 >/dev/null
start "$current" PROSPECTA_ARCHIVE_ACL='{"other":{"principal":"reader"}}'
post epochs/get "$restricted" 404 >/dev/null
post ghost-probe "$ask" | jq -e '.visible_epoch_count==0 and .degraded==false' >/dev/null
[[ $(wc -l <"$work/routes") == "$calls" ]]
start "$current" PROSPECTA_QUERYABLE_MEMORY=TRUE PROSPECTA_ARCHIVE_ACL='{"trial":{"principal":"reader","allow_shared":false}}' \
    PROSPECTA_WITNESS_URL="http://$endpoint/witness" PROSPECTA_WITNESS_MODEL=fixture
post epochs/get "$ref" 404 >/dev/null
post epochs/get "$restricted" | jq -e '.epoch.session_id=="private"' >/dev/null
post ghost-probe "$ask" | jq -e '.visible_epoch_count==1 and .citations[0].session_id=="private"' >/dev/null
[[ $(wc -l <"$work/routes") == $((calls+1)) ]]
post epochs/put "$(jq -c '.acl.principal="other" | .author="reader"' <<<"$owned")" 403 >/dev/null
post epochs/put "$owned" | jq -e '.readback and .outcome=="created" and .skeletal_text=="[user#0] Copper lantern"' >/dev/null
post epochs/put "$owned" | jq -e '.readback and .outcome=="replayed"' >/dev/null
post epochs/get "$owned" | jq -e '.outcome=="found" and .epoch.skeletal_text=="[user#0] Copper lantern"' >/dev/null
post epochs/get "$(jq -c '.acl.principal="other"' <<<"$owned")" 404 >/dev/null
echo 'archive configuration: default denial, bad config, bank and principal scope, same-reader round trip passed'

# A growing projection is not a rewrite. Check stored versions independently
# of response labels and keep fault injection confined to the rehearsal DB.
start "$current"
coordinate='{"bank":"trial","agent_id":"unit","session_id":"growth","epoch_seq":0}'
first=$(jq -c '.+{raw_wire_uri:"fixture://wire",provenance_refs:[{source_key:"growth"}],max_tool_chars:2,
    turns:[{role:"user",turn_index:0,content:"Café 🌙"},
           {role:"tool",turn_index:1,content:"abcdef",wire_uri:"fixture://wire",byte_start:4,byte_end:10,sha256:"fixture"}]}' <<<"$coordinate")
extended=$(jq -c '.turns+=[{role:"assistant",turn_index:2,content:"new turn"}]' <<<"$first")
version() { sql "SELECT xmin::text FROM skeletal_epochs WHERE bank_id='trial' AND session_id='growth'"; }
post epochs/put "$first" | jq -e '.outcome=="created" and (.escape_pointers|length)==1' >/dev/null
original=$(version)
post epochs/put "$first" | jq -e '.outcome=="replayed"' >/dev/null
[[ -n $original && $(version) == "$original" ]]
for change in '.raw_wire_uri="fixture://different"' '.turns[1].byte_start=2' '.turns[0].content+=" edited"' '.provenance_refs=[]'; do
    post epochs/put "$(jq -c "$change" <<<"$extended")" 409 | jq -e '.outcome=="conflict" and (has("skeletal_text")|not)' >/dev/null
done
[[ $(version) == "$original" ]]
post epochs/put "$extended" | jq -e '.outcome=="appended"' >/dev/null
[[ $(version) != "$original" ]]
post epochs/put "$first" 409 | jq -e '.outcome=="conflict"' >/dev/null
post epochs/get "$coordinate" | jq -e '.outcome=="found" and .epoch.raw_wire_uri=="fixture://wire" and
    .epoch.provenance_refs[0].source_key=="growth" and (.epoch.skeletal_text|endswith("new turn"))' >/dev/null
# Two incompatible continuations: exactly one wins, regardless of ordering.
for candidate in east west; do
    next=$(jq -c --arg c "$candidate" '.turns+=[{role:"user",turn_index:3,content:$c}]' <<<"$extended")
    curl --noproxy '*' -sS --max-time 20 --json "$next" "http://$addr/epochs/put" \
        -o "$work/$candidate.json" -w '%{http_code}' >"$work/$candidate.code" &
    if [[ $candidate == east ]]; then east=$!; else west=$!; fi
done
wait "$east"; wait "$west"
winner=east
if [[ $(<"$work/east.code") == 409 ]]; then winner=west; fi
for candidate in east west; do
    if [[ $winner == "$candidate" ]]; then code=200; expected=appended; else code=409; expected=conflict; fi
    [[ $(<"$work/$candidate.code") == "$code" ]]
    jq -e --arg expected "$expected" '.outcome==$expected' "$work/$candidate.json" >/dev/null
done
post epochs/get "$coordinate" | jq -e --arg winner "$winner" '.epoch.skeletal_text|endswith($winner)' >/dev/null
sql "UPDATE skeletal_epochs SET skeletal_text='changed' WHERE session_id='growth'" >/dev/null
post epochs/get "$coordinate" 503 | jq -e '.outcome=="corrupt" and (has("epoch")|not)' >/dev/null
missing=$(post epochs/get "$(jq -c '.epoch_seq=1' <<<"$coordinate")" 404)
withdrawn=$(post epochs/get "$(jq -c '.retracted_sources=["growth"]' <<<"$coordinate")" 404)
[[ $withdrawn == "$missing" ]]
jq -e '.outcome=="not_found"' <<<"$missing" >/dev/null
echo 'epoch contract: created, replayed, appended, conflicting, corrupt and inaccessible projections passed'

# Same database; deployment credentials are distinct, never taken from JSON.
post banks '{"bank_id":"vault","embedding_dim":3}' >/dev/null
as_actor() {
    local code
    code=$(curl -q --noproxy '*' -sS --max-time 20 -H "Authorization: Bearer $1" --json "$3" "http://$addr/$2" -o "$work/result" -w '%{http_code}')
    [[ $code == "$4" ]] || { head "$work/result" >&2; return 1; }
}
owner='["vault",["agent",7],["agent",7],[]]'
worker='["vault",["plugin",7],["agent",7],[]]'
start "$current" PROSPECTA_ACTOR_TOKEN=owner-fixture PROSPECTA_AUTHORITY="$owner"
address='{"bank":"vault","source":"account"}'
as_actor owner-fixture docs/put '{"bank":"vault","source":"account","author":"someone else","content":"first"}' 200
as_actor owner-fixture docs/get "$address" 200
jq -e '.doc.version==1 and .doc.content=="first"' "$work/result" >/dev/null
as_actor owner-fixture docs/get '{"bank":"trial","source":"fixture.md"}' 403
start "$current" PROSPECTA_ACTOR_TOKEN=worker-fixture PROSPECTA_AUTHORITY="$worker"
update='{"bank":"vault","source":"account","content":"second","expected_rev":1,"author":"agent:7","actor":["agent",7]}'
as_actor owner-fixture docs/get "$address" 401
as_actor worker-fixture docs/get "$address" 403
as_actor worker-fixture docs/put "$update" 403
as_actor worker-fixture docs/put "$(jq -c '.author="another"|.expected_rev=0' <<<"$update")" 403
jq -e '.outcome=="denied" and (has("actual_rev")|not)' "$work/result" >/dev/null
[[ $(sql "SELECT head_rev FROM doc_heads WHERE bank_id='vault' AND source='account'") == 1 ]]
granted='["vault",["plugin",7],["agent",7],[["write",["account"]],["read",["unit","turns",0]],["write",["unit","turns",0]]]]'
start "$current" PROSPECTA_ACTOR_TOKEN=worker-fixture PROSPECTA_AUTHORITY="$granted"
as_actor worker-fixture docs/put "$update" 200
as_actor worker-fixture docs/get "$address" 403
as_actor worker-fixture docs/history "$address" 403
as_actor worker-fixture docs/put "$(jq -c '.source="another"' <<<"$update")" 403
as_actor worker-fixture lookup '{"bank":"vault","questions":["second"]}' 403
epoch='{"bank":"vault","agent_id":"unit","session_id":"turns","epoch_seq":0,"turns":[{"turn_index":0,"role":"user","content":"first"}]}'
as_actor worker-fixture epochs/put "$epoch" 200
jq -e '.readback and .outcome=="created"' "$work/result" >/dev/null
as_actor worker-fixture epochs/get "$epoch" 200
jq -e '.epoch.skeletal_text=="[user#0] first"' "$work/result" >/dev/null
as_actor worker-fixture epochs/get "$(jq -c '.epoch_seq=1' <<<"$epoch")" 403
start "$current" PROSPECTA_ACTOR_TOKEN=worker-fixture PROSPECTA_AUTHORITY="$worker"
as_actor worker-fixture epochs/get "$epoch" 403
as_actor worker-fixture docs/put "$(jq -c '.expected_rev=2|.content="third"' <<<"$update")" 403
direct='{"bank":"vault","agent_id":"unit","query":"lighthouse","engine":"B","acl":{"principal":"keeper","allow_shared":false}}'
as_actor worker-fixture ghost-probe "$direct" 403
start "$current" PROSPECTA_ACTOR_TOKEN=owner-fixture PROSPECTA_AUTHORITY="$owner" PROSPECTA_ARCHIVE_ACL='{"vault":{"principal":"keeper","allow_shared":false}}' PROSPECTA_WITNESS_URL="http://$endpoint/witness" PROSPECTA_WITNESS_MODEL=fixture
as_actor owner-fixture epochs/put '{"bank":"vault","agent_id":"unit","session_id":"first","epoch_seq":0,"visibility_scope":"confined","acl_principals":["keeper"],"acl":{"principal":"keeper"},"turns":[{"turn_index":0,"role":"user","content":"lighthouse"}]}' 200
calls=$(wc -l <"$work/routes")
as_actor owner-fixture ghost-probe "$direct" 200
jq -e '.outcome=="quoted" and .citations[0].quote=="[user#0] lighthouse" and .citations[0].session_id=="first" and (.citations[0]|has("raw_wire_uri")|not)' "$work/result" >/dev/null
as_actor owner-fixture ghost-probe "$(jq -c '.acl.principal="other"' <<<"$direct")" 403
as_actor owner-fixture ghost-probe "$(jq -c '.agent_id="other"' <<<"$direct")" 200
jq -e '.outcome=="empty" and .citations==[]' "$work/result" >/dev/null
[[ $(wc -l <"$work/routes") == "$calls" ]]
as_actor owner-fixture docs/get "$address" 200
jq -e '.doc.version==2 and .doc.content=="second"' "$work/result" >/dev/null
echo 'actor: credential binding, ownership, attribution independence, exact grants and restart revocation passed'

owner_get() {
    local code
    code=$(curl -q --noproxy '*' -sS --max-time 10 -H 'Authorization: Bearer owner-fixture' \
        "http://$addr/$1" -o "$work/result" -w '%{http_code}')
    [[ $code == "$2" ]] || { echo "$1: expected $2, got $code" >&2; return 1; }
}
capture='{"bank":"vault","source":"turn:fixture:1","content":"Indigo compass","expected_state":"absent"}'
as_actor owner-fixture retain "$capture" 403
owner_get 'banks/profile?bank=vault' 403
owner_get 'accounting?bank=vault' 403
calls=$(wc -l <"$work/routes")
start "$current" PROSPECTA_ACTOR_TOKEN=owner-fixture PROSPECTA_AUTHORITY="$(jq -c '.[3]=[["retain",[]]]' <<<"$owner")"
owner_get 'banks/profile?bank=vault' 403
owner_get 'accounting?bank=vault' 403
as_actor owner-fixture retain "$(jq -c '.create=true' <<<"$capture")" 403
as_actor owner-fixture retain "$(jq -c '.bank="trial"' <<<"$capture")" 403
[[ $(wc -l <"$work/routes") == "$calls" ]]
as_actor owner-fixture retain "$capture" 200
jq -e '.status=="created" and .document_id' "$work/result" >/dev/null
as_actor owner-fixture retain "$(jq -c '.content="changed"' <<<"$capture")" 409
# An ordinary note and chunk in the existing loader's shape. No head or
# revision and no provider work required to recognize it in place.
observed='{"bank":"vault","action":"capture","source":"fixture:original","content":"Copper prism","tags":["note"],"created_on":"2024-01-01","metadata":{"audience_key":"east","kind":"note","revision":"a"}}'
old=$(sql "WITH d AS (INSERT INTO documents(bank_id,source,original_text,content_hash,tags,created_on,source_kind,document_metadata)
 VALUES ('vault','fixture:original','Copper prism',encode(sha256(convert_to('Copper prism','UTF8')),'hex'),'{note}','2024-01-01','note',
 '{\"audience_key\":\"east\",\"kind\":\"note\",\"revision\":\"a\",\"also\":[{\"source\":\"other\"}]}') RETURNING id),
 i AS (INSERT INTO memory_items(bank_id,document_id,content,original_chunk,embedding,metadata,tags,update_mode,llm_generated,kind,ordinal,char_start,char_end)
 SELECT 'vault',id,'Copper prism','Copper prism','[1,0,0]','{\"audience_key\":\"east\",\"kind\":\"note\"}','{note}','append',false,'chunk',0,0,12 FROM d)
 SELECT id FROM d")
original_rows() { sql "SELECT d.xmin,m.xmin,d.id,m.id,d.document_metadata,m.embedding FROM documents d JOIN memory_items m ON m.document_id=d.id WHERE d.id='$old'"; }
prior=$(original_rows)
calls=$(wc -l <"$work/routes")
as_actor owner-fixture retain "$observed" 200
jq -e --arg id "$old" '.status=="unchanged" and .document_id==$id' "$work/result" >/dev/null
as_actor owner-fixture retain "$(jq -c '.metadata.audience_key="west"' <<<"$observed")" 409
as_actor owner-fixture retain "$(jq -c '.source="independent"' <<<"$observed")" 409
as_actor owner-fixture retain "$(jq -c '.content="changed"' <<<"$observed")" 409
as_actor owner-fixture retain "$(jq -c 'del(.metadata.audience_key)' <<<"$observed")" 400
as_actor owner-fixture retain "$(jq -c '.bank="trial"' <<<"$observed")" 403
fresh=$(jq -c '.source="fixture:fresh"|.content="Amber prism"|.metadata.audience_key="west"|.metadata.author={type:"agent",id:"unit"}' <<<"$observed")
as_actor owner-fixture retain "$(jq -c '.check_only=true' <<<"$fresh")" 409
sql "UPDATE banks SET embedding_model_id='other@3' WHERE bank_id='vault'" >/dev/null
as_actor owner-fixture retain "$fresh" 409
as_actor owner-fixture retain "$(jq -c '.action="preview_capture"' <<<"$fresh")" 409
sql "UPDATE banks SET embedding_model_id='fixture@3' WHERE bank_id='vault'" >/dev/null
as_actor owner-fixture retain "$(jq -c '.action="preview_capture"' <<<"$observed")" 200
jq -e --arg id "$old" '.status=="unchanged" and .document_id==$id' "$work/result" >/dev/null
as_actor owner-fixture retain "$(jq -c '.action="preview_capture"|.content="changed"' <<<"$observed")" 409
as_actor owner-fixture retain "$(jq -c '.action="preview_capture"|.check_only=true' <<<"$fresh")" 409
as_actor owner-fixture retain "$(jq -c '.action="preview_capture"|.content="雪 prism"' <<<"$fresh")" 200
jq -e '.status=="would_create" and .chunks==1 and .embedding_chars==7 and (has("document_id")|not)' "$work/result" >/dev/null
[[ $(sql "SELECT count(*) FROM documents WHERE bank_id='vault' AND source='fixture:fresh'") == 0 ]]
[[ $(wc -l <"$work/routes") == "$calls" ]]
as_actor owner-fixture retain "$fresh" 200
jq -e '.status=="created"' "$work/result" >/dev/null
as_actor owner-fixture retain "$fresh" 200
[[ $(wc -l <"$work/routes") == $((calls+1)) && $(original_rows) == "$prior" ]]
[[ $(sql "SELECT count(*) FROM documents WHERE bank_id='vault' AND source='fixture:fresh' AND NOT versioned") == 1 ]]
for pair in east:original west:fresh; do
    as_actor owner-fixture search "$(jq -cn --arg key "${pair%:*}" '{bank:"vault",query:"prism",kind:"note",allowed_audience_keys:[$key],date_to:"2024-01-01"}')" 200
    jq -e --arg src "fixture:${pair#*:}" '[.results[].results[].source]==[$src]' "$work/result" >/dev/null
done
# Source-authorized edit. Preserve the prior identity, evidence and chunk.
prior_id=$(sql "SELECT id FROM documents WHERE bank_id='vault' AND source='fixture:fresh'")
previous() { sql "SELECT to_jsonb(d)-'retain_params',m.xmin,to_jsonb(m) FROM documents d JOIN memory_items m ON m.document_id=d.id WHERE d.id='$prior_id'"; }
prior_rows=$(previous)
edit=$(jq -c --arg id "$prior_id" '.action="revise_capture"|.revises=$id|.content="Ochre prism"|.metadata.revision="b"' <<<"$fresh")
revision_owner=$(jq -c '.[3]=[["retain",[]],["revise_capture",[]]]' <<<"$owner")
as_actor owner-fixture retain "$edit" 403
start "$current" PROSPECTA_ACTOR_TOKEN=owner-fixture PROSPECTA_AUTHORITY="$revision_owner"
calls=$(wc -l <"$work/routes")
as_actor owner-fixture retain "$(jq -c '.action="preview_revision"' <<<"$edit")" 200
jq -e '.status=="would_revise" and .embedding_chars==11' "$work/result" >/dev/null
for change in '.metadata.audience_key="east"' '.metadata.project="other"' '.source="absent"' '.content="Copper prism"' '.revises="00000000-0000-4000-8000-000000000000"'; do
    as_actor owner-fixture retain "$(jq -c "$change" <<<"$edit")" 409
done
as_actor owner-fixture retain "$(jq -c --arg id "$old" '.action="revise_capture"|.revises=$id|.content="Other prism"' <<<"$observed")" 409
[[ $(wc -l <"$work/routes") == "$calls" && $(previous) == "$prior_rows" ]]
start "$current" PROSPECTA_ACTOR_TOKEN=owner-fixture PROSPECTA_AUTHORITY="$revision_owner" PROSPECTA_EMBED_BASE_URL="http://$endpoint/down/v1"
as_actor owner-fixture retain "$edit" 503
[[ $(previous) == "$prior_rows" && $(sql "SELECT count(*) FROM documents WHERE source='fixture:fresh'") == 1 ]]
start "$current" PROSPECTA_ACTOR_TOKEN=owner-fixture PROSPECTA_AUTHORITY="$revision_owner"
sql 'CREATE CONSTRAINT TRIGGER reject_edit AFTER UPDATE ON documents DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION isolated.reject_change()' >/dev/null
as_actor owner-fixture retain "$edit" 500
sql 'DROP TRIGGER reject_edit ON documents' >/dev/null
[[ $(sql "SELECT count(*) FROM documents WHERE source='fixture:fresh' AND NOT (retain_params ? 'capture_successor')") == 1 ]]
[[ $(sql "SELECT count(*) FROM documents WHERE source='fixture:fresh'") == 1 ]]
as_actor owner-fixture retain "$fresh" 200
as_actor owner-fixture retain "$edit" 200
successor=$(jq -er 'select(.status=="revised")|.document_id' "$work/result")
[[ $successor != "$prior_id" && $(previous) == "$prior_rows" ]]
[[ $(sql "SELECT retain_params->>'capture_successor' FROM documents WHERE id='$prior_id'") == "$successor" ]]
start "$current" PROSPECTA_ACTOR_TOKEN=owner-fixture PROSPECTA_AUTHORITY="$revision_owner"
calls=$(wc -l <"$work/routes")
as_actor owner-fixture retain "$edit" 200
jq -e --arg id "$successor" '.status=="unchanged" and .document_id==$id' "$work/result" >/dev/null
as_actor owner-fixture retain "$(jq -c '.content="Racing edit"' <<<"$edit")" 409
as_actor owner-fixture retain "$fresh" 409
as_actor owner-fixture retain "$(jq -c 'del(.revises)|.action="capture"|.check_only=true' <<<"$edit")" 200
[[ $(wc -l <"$work/routes") == "$calls" ]]
as_actor owner-fixture search '{"bank":"vault","query":"prism","kind":"note","allowed_audience_keys":["west"],"include_superseded":true}' 200
jq -e '[.results[].results[].content]==["Ochre prism"]' "$work/result" >/dev/null
# Competing edits to the same successor: exactly one new current row.
race_edit() {
    local body
    body=$(jq -c --arg id "$successor" --arg t "$1" '.revises=$id|.content=$t' <<<"$edit")
    curl -q --noproxy '*' -sS --max-time 20 -H 'Authorization: Bearer owner-fixture' --json "$body" \
        "http://$addr/retain" -o "$work/$1.json" -w '%{http_code}\n' >"$work/$1.code"
}
calls=$(wc -l <"$work/routes")
race_edit jasper & first_edit=$!
race_edit marble & second_edit=$!
wait "$first_edit"; wait "$second_edit"
[[ $(sort "$work/jasper.code" "$work/marble.code") == $'200\n409' ]]
[[ $(wc -l <"$work/routes") == $((calls+1)) ]]
[[ $(sql "SELECT count(*),count(*) FILTER (WHERE NOT (retain_params ? 'capture_successor')) FROM documents WHERE source='fixture:fresh'") == '3|1' ]]
as_actor owner-fixture retain "$edit" 409
start "$current"
post dream '{"bank":"vault","include_superseded":true}' | jq -e '.notes_scanned==3' >/dev/null
start "$current" PROSPECTA_ACTOR_TOKEN=owner-fixture PROSPECTA_AUTHORITY="$revision_owner"
echo 'revision: grant, preview, shared refusal, rollback, history, restart, racing edits, search and dream passed'
# Attribute an identical observation explicitly, without rewriting the text,
# changing the indexed scope, replacing another origin or calling a provider.
copy=$(jq -c '.source="fixture:copy"|.metadata.revision="copy-1"|.metadata.doc_key="second"' <<<"$observed")
preview=$(jq -c '.action="preview_capture"' <<<"$copy")
attach=$(jq -c --arg id "$old" '.attribute_to=$id' <<<"$copy")
calls=$(wc -l <"$work/routes")
as_actor owner-fixture retain "$copy" 409
as_actor owner-fixture retain "$preview" 200
jq -e --arg id "$old" '.status=="would_attribute" and .document_id==$id' "$work/result" >/dev/null
as_actor owner-fixture retain "$(jq -c '.check_only=true' <<<"$preview")" 409
as_actor owner-fixture retain "$(jq -c '.metadata.also=[]' <<<"$preview")" 400
for change in '.metadata.audience_key="other"' '.metadata.project="private"' '.tags=[]' '.created_on=null' \
              '.attribute_to="00000000-0000-4000-8000-000000000000"' '.content="Copper prism!"'; do
    as_actor owner-fixture retain "$(jq -c "$change" <<<"$attach")" 409
done
[[ $(original_rows) == "$prior" ]]
chunk_before=$(sql "SELECT xmin,to_jsonb(m) FROM memory_items m WHERE document_id='$old'")
as_actor owner-fixture retain "$attach" 200
jq -e --arg id "$old" '.status=="attributed" and .document_id==$id' "$work/result" >/dev/null
[[ $(sql "SELECT document_metadata->'also'->0->>'source',document_metadata->'also'->1->>'doc_key',
 original_text,source FROM documents WHERE id='$old'") == 'other|second|Copper prism|fixture:original' ]]
attached=$(original_rows)
as_actor owner-fixture retain "$attach" 200
jq -e '.status=="unchanged"' "$work/result" >/dev/null
as_actor owner-fixture retain "$(jq -c '.check_only=true' <<<"$preview")" 200
jq -e '.status=="unchanged"' "$work/result" >/dev/null
as_actor owner-fixture retain "$(jq -c '.metadata.revision="copy-2"' <<<"$attach")" 409
[[ $(original_rows) == "$attached" && $(sql "SELECT xmin,to_jsonb(m) FROM memory_items m WHERE document_id='$old'") == "$chunk_before" ]]
# A historical origin has its own ID but lacks the parent's file selector.
# It cannot confirm a richer observation just because text and audience match.
sql "UPDATE documents SET document_metadata=document_metadata || jsonb_build_object('file','primary.md',
 'also',document_metadata->'also' || jsonb_build_array(jsonb_build_object('doc_id','legacy-id',
 'doc_key','legacy-id:' || left(content_hash,16),'source','legacy:copy','kind','note','audience_key','east',
 'created_date','2024-01-01'))) WHERE id='$old'" >/dev/null
legacy_key=$(sql "SELECT 'legacy-id:' || left(content_hash,16) FROM documents WHERE id='$old'")
as_actor owner-fixture retain "$(jq -c --arg k "$legacy_key" '.source="legacy:copy"|.check_only=true|
 .metadata={doc_id:"legacy-id",doc_key:$k,kind:"note",audience_key:"east",created_date:"2024-01-01",file:"secondary.md"}' <<<"$observed")" 409
# Read membership without quoting history or treating a hidden match as absence.
members='{"action":"capture_members","bank":"vault","field":"audience_key","values":["west","east"]}'
as_actor owner-fixture retain "$members" 403
start "$current" PROSPECTA_ACTOR_TOKEN=owner-fixture PROSPECTA_AUTHORITY="$(jq -c '.[3]=[["capture_members",[]]]' <<<"$owner")"
as_actor owner-fixture retain "$edit" 403
as_actor owner-fixture retain "$(jq -c '.bank="trial"' <<<"$members")" 403
as_actor owner-fixture retain "$(jq -c '.values=[]' <<<"$members")" 400
as_actor owner-fixture retain "$(jq -c '.values=[1]' <<<"$members")" 400
as_actor owner-fixture retain "$(jq -c '.values=["missing"]' <<<"$members")" 200
jq -e '.status=="current" and .members==[]' "$work/result" >/dev/null
as_actor owner-fixture retain "$members" 200
current_id=$(sql "SELECT id FROM documents WHERE source='fixture:fresh' AND NOT (retain_params ? 'capture_successor')")
jq -e --arg old "$old" --arg id "$current_id" '.status=="current" and (.members|length)==4 and
  [.members[]|[.value,.source,.document_id,.secondary]]==[["east","fixture:copy",$old,true],["east","fixture:original",$old,false],["east","legacy:copy",$old,true],["west","fixture:fresh",$id,false]] and
  all(.members[]; (.content_hash|length)==64 and (keys|length)==5)' "$work/result" >/dev/null
as_actor owner-fixture retain "$(jq -c '.field="doc_key"|.values=["second"]' <<<"$members")" 200
jq -e '[.members[].source]==["fixture:copy"]' "$work/result" >/dev/null
as_actor owner-fixture retain "$(jq -c '.field="doc_id"|.values=["legacy-id"]' <<<"$members")" 200
jq -e '[.members[].source]==["legacy:copy"]' "$work/result" >/dev/null
as_actor owner-fixture retain "$(jq -c '.field="file"|.values=["primary.md","secondary.md"]' <<<"$members")" 200
jq -e '[.members[].source]==["fixture:original"]' "$work/result" >/dev/null
sql "INSERT INTO documents(bank_id,source,original_text,content_hash,document_metadata)
 VALUES ('vault','unindexed','No chunks',encode(sha256(convert_to('No chunks','UTF8')),'hex'),
 jsonb_build_object('audience_key','unindexed'))" >/dev/null
as_actor owner-fixture retain "$(jq -c '.values=["unindexed","east"]' <<<"$members")" 409
sql "UPDATE memory_items SET standing='disputed' WHERE document_id='$old'" >/dev/null
as_actor owner-fixture retain "$members" 409
sql "UPDATE memory_items SET standing='active' WHERE document_id='$old'" >/dev/null
sql "UPDATE documents SET standing='retracted' WHERE id='$old'" >/dev/null
as_actor owner-fixture retain "$members" 409
[[ $(wc -l <"$work/routes") == "$calls" ]]
echo 'membership: owner-only, exact primary and secondary origins, no history, hidden conflict, zero provider calls passed'
start "$current" PROSPECTA_ACTOR_TOKEN=owner-fixture PROSPECTA_AUTHORITY="$revision_owner"
as_actor owner-fixture retain "$observed" 409
as_actor owner-fixture retain "$attach" 409
[[ $(wc -l <"$work/routes") == "$calls" ]]
echo 'attribution: pinned owner target, original provenance retained, no widening, no re-embedding, exact replay and withdrawal passed'
sql "UPDATE banks SET embedding_model_id=NULL WHERE bank_id='vault'" >/dev/null
echo 'capture: in-place replay, preserved rows, independent scope, withdrawal and new ordinary write passed'
# Multiple new origins require one compatible projection and a single commit.
joint=$(jq -c '.source="multi:first"|.metadata.audience_key="multi"|.content="Indigo lens"|.origins=[(del(.bank,.action)|.source="multi:second"|.metadata.revision="two"), (del(.bank,.action)|.source="multi:third")]' <<<"$observed")
calls=$(wc -l <"$work/routes")
as_actor owner-fixture retain "$(jq -c '.action="preview_capture"' <<<"$joint")" 200
jq -e '.status=="would_create" and .embedding_chars==11' "$work/result" >/dev/null
for change in '.content="different"' '.metadata.audience_key="west"' '.metadata.author=["other"]' '.tags=[]' \
              '.created_on=null' '.source="multi:first"' '.source="multi:second"' '.metadata.also=[]' '.bank="trial"'; do
    as_actor owner-fixture retain "$(jq -c ".origins[1] |= ($change)" <<<"$joint")" 400
done
as_actor owner-fixture retain "$(jq -c '.origins[1].source="fixture:fresh"' <<<"$joint")" 409
as_actor owner-fixture retain "$(jq -c '.origins[1].source="fixture:copy"' <<<"$joint")" 409
[[ $(wc -l <"$work/routes") == "$calls" && $(sql "SELECT count(*) FROM documents WHERE source='multi:first'") == 0 ]]
sql 'CREATE CONSTRAINT TRIGGER reject_joint AFTER INSERT ON documents DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION isolated.reject_change()' >/dev/null
as_actor owner-fixture retain "$joint" 500
sql 'DROP TRIGGER reject_joint ON documents' >/dev/null
[[ $(sql "SELECT count(*) FROM documents WHERE source='multi:first'") == 0 ]]
calls=$(wc -l <"$work/routes")
as_actor owner-fixture retain "$joint" 200
joint_id=$(jq -er 'select(.status=="created")|.document_id' "$work/result")
as_actor owner-fixture retain "$joint" 200
jq -e --arg id "$joint_id" '.status=="unchanged" and .document_id==$id' "$work/result" >/dev/null
as_actor owner-fixture retain "$(jq -c '.origins[0]+{bank:"vault",action:"capture",check_only:true}' <<<"$joint")" 200
jq -e --arg id "$joint_id" '.status=="unchanged" and .document_id==$id' "$work/result" >/dev/null
as_actor owner-fixture retain "$(jq -c '.origins[0]+{bank:"vault",action:"capture",content:"Changed lens"}' <<<"$joint")" 409
[[ $(wc -l <"$work/routes") == $((calls+1)) ]]
[[ $(sql "SELECT document_metadata->'also'->0->>'source',document_metadata->'also'->1->>'source',(SELECT count(*) FROM memory_items WHERE document_id=d.id) FROM documents d WHERE id='$joint_id'") == 'multi:second|multi:third|1' ]]
echo 'joint capture: all origins validated, conflict before inference, commit rollback, one index, exact retry passed'
start "$current" PROSPECTA_ACTOR_TOKEN=owner-fixture PROSPECTA_AUTHORITY="$(jq -c '.[3]=[["profile",[]],["accounting",[]]]' <<<"$owner")"
as_actor owner-fixture retain "$capture" 403
as_actor owner-fixture banks/profile '{"bank":"vault","profile":"staging"}' 403
owner_get 'banks/profile?bank=vault' 200
jq -e '.bank_id=="vault"' "$work/result" >/dev/null
owner_get 'accounting?bank=vault' 200
jq -e '.accounting.notes_tracked==0' "$work/result" >/dev/null
owner_get 'banks/profile?bank=inbox' 403
owner_get 'accounting?bank=inbox' 403
owner_get 'accounting' 403
dated='{"bank":"vault","source":"dated","content":"Indigo chronicle","expected_rev":0,"metadata":{"created_on":"2024-02-29","audience_key":"east","kind":"note"}}'
as_actor owner-fixture docs/put "$(jq -c '.metadata.created_on="2023-02-29"' <<<"$dated")" 400
as_actor owner-fixture docs/put "$dated" 200
as_actor owner-fixture docs/index-status "$address" 403
start "$current" PROSPECTA_ACTOR_TOKEN=owner-fixture PROSPECTA_AUTHORITY="$(jq -c '.[3]=[["index_status",[]]]' <<<"$owner")"
as_actor owner-fixture docs/index-status '{"bank":"trial","source":"dated"}' 403
as_actor owner-fixture docs/index-status '{"bank":"vault","source":"dated"}' 200
jq -e '.rev==1 and .status=="covered" and .chunks==1' "$work/result" >/dev/null
window='{"bank":"vault","query":"chronicle","date_from":"2024-02-29","date_to":"2024-02-29","allowed_audience_keys":["east"],"kind":"note"}'
as_actor owner-fixture search "$window" 200
jq -e '[.results[].results[].source]==["dated"]' "$work/result" >/dev/null
as_actor owner-fixture search "$(jq -c '.allowed_audience_keys=["west"]' <<<"$window")" 200
jq -e '.results[0].results==[]' "$work/result" >/dev/null
as_actor owner-fixture docs/put "$(jq -c '.expected_rev=1|.metadata.created_on="2024-03-01"' <<<"$dated")" 200
as_actor owner-fixture search "$window" 200
jq -e '.results[0].results==[]' "$work/result" >/dev/null
as_actor owner-fixture search "$(jq -c '.date_from="2024-03-01"|.date_to=.date_from' <<<"$window")" 200
jq -e '[.results[].results[].source]==["dated"]' "$work/result" >/dev/null
echo 'owner: explicit capture and scoped diagnostics, restart revocation and bank isolation passed'

# The reviewed revision is the unit of consent. No ordinary grant can withdraw a head.
head_id=$(jq -er '.results[0].results[0].document_id' "$work/result")
retire_head=$(jq -cn --arg id "$head_id" '{bank:"vault",source:"dated",document_id:$id,action:"withdraw",expected_rev:2}')
as_actor owner-fixture retain "$retire_head" 403
head_rule=$(jq -c '.[3]=[["withdraw_head",[]]]' <<<"$owner")
start "$current" PROSPECTA_ACTOR_TOKEN=owner-fixture PROSPECTA_AUTHORITY="$head_rule"
as_actor owner-fixture retain "$(jq -c '.expected_rev=0' <<<"$retire_head")" 400
as_actor owner-fixture retain "$(jq -c '.expected_state="absent"' <<<"$retire_head")" 400
as_actor owner-fixture retain "$(jq -c 'del(.expected_rev)' <<<"$retire_head")" 403
as_actor owner-fixture retain "$(jq -c '.bank="trial"' <<<"$retire_head")" 403
as_actor owner-fixture retain "$(jq -c '.source="account"' <<<"$retire_head")" 403
as_actor owner-fixture retain "$(jq -c '.expected_rev=1' <<<"$retire_head")" 409
head_address='{"bank":"vault","source":"dated"}'
as_actor owner-fixture docs/get "$head_address" 200
jq -e '.doc.rev==2' "$work/result" >/dev/null
snapshot_head() {
    sql "SELECT content_hash,original_text,(SELECT count(*) FROM document_revisions WHERE document_id=d.id),(SELECT count(*) FROM memory_items WHERE document_id=d.id) FROM documents d WHERE id='$head_id'"
}
before_head=$(snapshot_head)
as_actor owner-fixture retain "$retire_head" 200
jq -e '.outcome=="withdrawn"' "$work/result" >/dev/null
version=$(sql "SELECT xmin FROM documents WHERE id='$head_id'")
start "$current" PROSPECTA_ACTOR_TOKEN=owner-fixture PROSPECTA_AUTHORITY="$head_rule"
as_actor owner-fixture retain "$retire_head" 200
[[ $(snapshot_head) == "$before_head" && $(sql "SELECT xmin FROM documents WHERE id='$head_id'") == "$version" ]]
as_actor owner-fixture docs/get "$(jq -c '.rev=1' <<<"$head_address")" 200
jq -e '.outcome=="not_found" and (has("doc")|not)' "$work/result" >/dev/null
as_actor owner-fixture docs/put "$(jq -c '.expected_rev=2' <<<"$dated")" 403
as_actor owner-fixture search "$(jq -c 'del(.date_from,.date_to)' <<<"$window")" 200
jq -e '.results[0].results==[]' "$work/result" >/dev/null
as_actor owner-fixture docs/get "$address" 200
jq -e '.doc.content=="second"' "$work/result" >/dev/null
echo 'versioned withdrawal: exact head, stale consent, restart replay, history custody and independent control passed'
start "$current"

# An actor-bound assignment inherits one parent. Never concatenate versions,
# silently rebase a stale child, or interpret a hidden child as absent.
for b in template team-a team-b; do post banks "{\"bank_id\":\"$b\",\"embedding_dim\":3}" >/dev/null; done
skill=skills/estimate/SKILL.md
for n in {1..12}; do
    post docs/put "$(jq -cn --arg p "$skill" --arg v "base-$n" '{bank:"template",source:$p,content:$v}')" >/dev/null
done
team() {
    local rule
    rule=$(jq -cn --arg p "$skill" --arg b "$1" --argjson id "$2" --argjson enabled "$3" \
        '[$b,["agent",7],["user",1],(if $enabled then [["read",[$p]],["write",[$p]]] else [] end),["template",$p,$id,8]]')
    start "$current" PROSPECTA_ACTOR_TOKEN=skill-fixture PROSPECTA_AUTHORITY="$rule"
    ref=$(jq -cn --arg p "$skill" --arg b "$1" '{bank:$b,source:$p}')
}
team team-a 1 true
as_actor skill-fixture docs/get "$ref" 200
jq -e '.procedure.local_rev==0 and .doc.content=="base-12" and .procedure.parent[4]==12' "$work/result" >/dev/null
save=$(jq -c --argjson r "$ref" '$r+{metadata:{parent:.procedure.parent},expected_rev:0,content:"check units A",author:"contributor"}' "$work/result")
as_actor skill-fixture docs/put "$save" 200
jq -e '.outcome=="created"' "$work/result" >/dev/null
as_actor skill-fixture docs/put "$save" 200
jq -e '.outcome=="conflict" and .actual_rev==1' "$work/result" >/dev/null
as_actor skill-fixture docs/get "$ref" 200
jq -e '.procedure.local_rev==1 and .doc.content=="check units A"' "$work/result" >/dev/null
team team-b 2 true
as_actor skill-fixture docs/get "$ref" 200
jq -e '.procedure.local_rev==0 and .doc.content=="base-12"' "$work/result" >/dev/null
as_actor skill-fixture docs/put "$save" 403
team team-a 1 false
as_actor skill-fixture docs/get "$ref" 403
start "$current"
post docs/put "$(jq -cn --arg p "$skill" '{bank:"template",source:$p,content:"base-13",expected_rev:12}')" >/dev/null
team team-a 1 true
as_actor skill-fixture docs/get "$ref" 409
as_actor skill-fixture docs/put "$(jq -c '.expected_rev=1' <<<"$save")" 409
[[ $(sql "select count(*) from document_revisions where bank_id='team-a' and rev=1 and author='contributor' and metadata->'actor'='[\"agent\",7]'::jsonb") == 1 ]]
sql "update documents set standing='retracted' where bank_id='team-a'" >/dev/null
as_actor skill-fixture docs/get "$ref" 503
echo 'procedure: scoped inheritance, local CAS, sibling, revocation, stale parent and hidden child passed'
start "$current"

# Spire P0-1: no client authority fields or separate deletion API.
post banks '{"bank_id":"withdraw","embedding_dim":3}' >/dev/null
original_note='{"bank":"withdraw","source":"target","content":"RestrictedMarker lantern","expected_state":"absent"}'
saved_note=$(post retain "$original_note")
withdraw=$(jq -c '{bank:"withdraw",action:"withdraw",source:"target",document_id,expected_state:.source_state}' <<<"$saved_note")
key_id=$(jq -er .document_id <<<"$withdraw")
control_id=$(post retain '{"bank":"withdraw","source":"control","content":"Copper lantern"}' | jq -er .document_id)
post feedback "{\"bank\":\"withdraw\",\"document_id\":\"$key_id\",\"signal\":\"harmful\"}" >/dev/null
post dream '{"bank":"withdraw"}' | jq -e '.notes_scanned==2' >/dev/null
post lookup '{"bank":"withdraw","questions":["lantern"]}' | jq -e 'any(.results[].results[];.source=="target")' >/dev/null
calls=$(wc -l <"$work/routes")
post retain "$withdraw" 403 | jq -e '.outcome=="denied"' >/dev/null
post retain "$(jq -c '.content="not an edit"' <<<"$withdraw")" 400 >/dev/null
start "$current" PROSPECTA_ACTOR_TOKEN=fixture PROSPECTA_AUTHORITY='["withdraw",["plugin",1],["user",1],[["write",["target"]]]]'
as_actor fixture retain "$withdraw" 403
grant=$(jq -nc --arg id "$key_id" '["withdraw",["plugin",1],["user",1],[["withdraw",[$id]]]]')
start "$current" PROSPECTA_ACTOR_TOKEN=fixture PROSPECTA_AUTHORITY="$grant"
as_actor fixture retain "$(jq -c '.bank="trial"' <<<"$withdraw")" 403
as_actor fixture retain "$(jq -c --arg id "$control_id" '.source="control"|.document_id=$id' <<<"$withdraw")" 403
as_actor fixture retain "$(jq -c '.source="wrong"' <<<"$withdraw")" 403
as_actor fixture retain "$(jq -c '.expected_state="absent"' <<<"$withdraw")" 409
jq -e '.outcome=="state_conflict"' "$work/result" >/dev/null
[[ $(sql "SELECT standing FROM documents WHERE id='$key_id'") == active ]]
sql "UPDATE memory_items SET visibility_scope='confined' WHERE document_id='$key_id'" >/dev/null
as_actor fixture retain "$withdraw" 403
sql "UPDATE memory_items SET visibility_scope='shared' WHERE document_id='$key_id'" >/dev/null
as_actor fixture retain "$withdraw" 200
jq -e --arg id "$key_id" '.outcome=="withdrawn" and .document_id==$id' "$work/result" >/dev/null
cp "$work/result" "$work/withdrawn"
version=$(sql "SELECT xmin FROM documents WHERE id='$key_id'")
start "$current" PROSPECTA_ACTOR_TOKEN=fixture PROSPECTA_AUTHORITY="$grant"
as_actor fixture retain "$withdraw" 200
cmp "$work/result" "$work/withdrawn"
[[ $(sql "SELECT xmin FROM documents WHERE id='$key_id'") == "$version" ]]
start "$current" PROSPECTA_ACTOR_TOKEN=fixture PROSPECTA_AUTHORITY='["withdraw",["plugin",1],["user",1],[]]'
as_actor fixture retain "$withdraw" 403
start "$current" PROSPECTA_BANK=withdraw PROSPECTA_RERANK_URL="http://$endpoint/active-only" PROSPECTA_RERANKER_MODEL=fixture \
    PROSPECTA_SYNTH_URL="http://$endpoint/answer" PROSPECTA_SYNTH_MODEL=fixture
post retain "$original_note" 409 >/dev/null
post retain "$(jq -c '.content="amended"' <<<"$original_note")" 409 >/dev/null
[[ $(wc -l <"$work/routes") == "$calls" ]]
post lookup '{"questions":["lantern"],"include_superseded":true}' | jq -e '[.results[].results[].source]==["control"]' >/dev/null
for route in search recall; do
    post "$route" '{"query":"lantern"}' | jq -e '[.results[].results[].source]==["control"]' >/dev/null
done
post expand '{"prompt":"lantern","gate":false}' | jq -e '[.items[].source]==["control"]' >/dev/null
post ask '{"question":"lantern"}' | jq -e '[.citations[].source]==["control"]' >/dev/null
post dream '{"bank":"withdraw"}' | jq -e '.notes_scanned==1 and .proposals==[]' >/dev/null
if grep -Fxq unexpected-evidence "$work/routes"; then exit 1; fi
[[ $(sql "SELECT count(*) FROM documents d JOIN memory_items m ON m.document_id=d.id JOIN recall_feedback f ON f.document_id=d.id WHERE d.id='$key_id' AND d.standing='retracted' AND m.original_chunk=d.original_text AND f.signal='harmful'") == 1 ]]
echo 'withdrawal: exact authority, stale refusal, restart replay, grant removal, provider and history controls passed'
start "$current"

# Neither request fields nor the retired environment switch attest a local route.
# Cross-check the effective indexing mode in storage.
ref='{"bank":"trial","source":"fixture.md","retention":"attested","zdr_attested":true}'
post docs/put '{"bank":"trial","source":"fixture.md","content":"First revision","retention":"attested","reindex":"none"}' |
    jq -e '.status=="ok" and .outcome=="created" and .index_action=="indexed" and .retention=="unattested"' >/dev/null
post docs/index-status "$ref" | jq -e '.status=="covered" and .chunks==1' >/dev/null
start "$current" PROSPECTA_ZDR_ATTESTED=true PROSPECTA_DOCS_REINDEX_MODE=none
post docs/get "$ref" | jq -e '.retention=="unattested"' >/dev/null
start "$current" PROSPECTA_ZDR_ATTESTED=1 PROSPECTA_DOCS_REINDEX_MODE=none
calls=$(wc -l <"$work/routes")
post docs/put '{"bank":"trial","source":"fixture.md","content":"Second revision","expected_rev":1,"reindex":"sync"}' |
    jq -e '.status=="ok" and .outcome=="updated" and .index_action=="cleared" and .retention=="unattested"' >/dev/null
post docs/put '{"bank":"trial","source":"fixture.md","content":"Second revision","expected_rev":2}' |
    jq -e '.outcome=="unchanged" and .index_action=="unchanged" and .result.rev==2' >/dev/null
for op in get history list; do
    post "docs/$op" "$ref" | jq -e '.status=="ok" and .retention=="unattested"' >/dev/null
done
post docs/put '{"bank":"trial","source":"fixture.md","content":"Conflict","expected_rev":1}' |
    jq -e '.status=="conflict" and .outcome=="conflict" and .retention=="unattested" and (has("index_action")|not)' >/dev/null
post docs/index-status "$ref" | jq -e '.status=="gap" and .rev==2 and .chunks==0' >/dev/null
[[ $(wc -l <"$work/routes") == "$calls" ]]
env -i ENGINE_FIXTURE_DB="$url" PROSPECTA_ZDR_ATTESTED=1 "$work/client" docs.get trial "$ref" >"$work/direct"
[[ $(head -1 "$work/direct") == 200 ]]
tail -n +2 "$work/direct" | jq -e '.outcome=="found" and .doc.rev==2 and .retention=="unattested"' >/dev/null
start "$current" PROSPECTA_DOCS_REINDEX_MODE=invalid
post docs/put '{"bank":"trial","source":"fixture.md","content":"Refused","expected_rev":2}' 503 |
    jq -e '.status=="unavailable" and .outcome=="indexing_failed" and (has("doc")|not)' >/dev/null
post docs/get "$ref" | jq -e '.doc.rev==2 and .retention=="unattested"' >/dev/null
start "$current" PROSPECTA_DOCS_REINDEX_MODE=' ASYNC '
post docs/put '{"bank":"trial","source":"fixture.md","content":"Third revision","expected_rev":2}' |
    jq -e '.status=="ok" and .outcome=="updated" and .index_action=="queued" and .retention=="unattested"' >/dev/null
for i in {1..100}; do
    [[ $(sql 'SELECT count(*) FROM doc_index_jobs') == 0 ]] && break
    sleep .1
done
post docs/index-status "$ref" | jq -e '.status=="covered" and .rev==3 and .chunks==1' >/dev/null
echo 'document settings: service vs caller, sync, none, invalid, CAS and async passed'
start "$current" PROSPECTA_DOCS_REINDEX_MODE=none
# Versioned heads survive equal bytes at another source, an ordinary note,
# and file indexing/removal at the same source. Check history independently.
(
    post banks '{"bank_id":"versions","embedding_dim":3}' >/dev/null
    mkdir "$work/collision"
    text=$'Café 🌙\r\nsecond line\nlast without newline'
    printf %s "$text" >"$work/collision/guide.md"
    digest=$(sha256sum "$work/collision/guide.md" | cut -d' ' -f1)
    req=$(jq -cn --arg t "$text" '{bank:"versions",source:"files/guide.md",content:$t,expected_rev:0,author:"fixture",message:"initial"}')
    post docs/put "$(jq -c '.expected_rev=1' <<<"$req")" | jq -e '.outcome=="conflict" and .actual_rev==0' >/dev/null
    head_id=$(post docs/put "$req" | jq -er 'select(.outcome=="created")|.result.document_id')
    post docs/put "$(jq -c '.source="archive"' <<<"$req")" |
        jq -e --arg id "$head_id" '.outcome=="created" and .result.document_id!=$id' >/dev/null
    post docs/put "$(jq -c '.expected_rev=1|.content=""' <<<"$req")" | jq -e '.result.rev==2' >/dev/null
    for pass in 1 2; do
        env -i PATH="$PATH" DATABASE_URL="$url" PROSPECTA_EMBED_MODEL=fixture PROSPECTA_EMBED_BASE_URL="http://$endpoint/v1" \
            "$cli" --bank versions index "$work/collision" --source-prefix files --json |
            jq -e --argjson pass "$pass" '.errors==0 and (if $pass==1 then .documents_added else .documents_replaced end)==1' >/dev/null
        printf 'changed' >"$work/collision/guide.md"
    done
    env -i ENGINE_FIXTURE_DB="$url" "$work/client" notes.remove versions '{"sources":["files/guide.md","archive"]}' |
        tail -n +2 | jq -e '.removed==1' >/dev/null
    post retain "$(jq -c '{bank,source:"note",content}' <<<"$req")" | jq -e '.status=="created"' >/dev/null
    post docs/get "$req" | jq -e --arg id "$head_id" '.doc.document_id==$id and .doc.rev==2 and .doc.content=="" and .doc.size_bytes==0' >/dev/null
    post docs/get "$(jq -c '.rev=1' <<<"$req")" | jq -e --arg t "$text" --arg h "$digest" '.doc.content==$t and .doc.content_hash==$h' >/dev/null
    # Cross the historical reconstruction and line-slice boundary together.
    for offset in 1 3; do
        post docs/get "$(jq -c --argjson offset "$offset" '.rev=1|.offset=$offset|.limit=2' <<<"$req")" >"$work/slice-$offset"
    done
    jq -se --arg t "$text" --arg h "$digest" 'map(.doc) |
        all(.[]; .rev==1 and .head_rev==2 and .content_hash==$h and .total_lines==3) and
        map([.line_offset,.lines_returned,.truncated])==[[1,2,true],[3,1,false]] and
        (map(.content)|join(""))==$t' "$work/slice-1" "$work/slice-3" >/dev/null
    for bad in '{"offset":true}' '{"limit":-1}'; do
        post docs/get "$(jq -c --argjson bad "$bad" '.+$bad' <<<"$req")" 400 | jq -e 'has("doc")|not' >/dev/null
    done
    post docs/get '{"bank":"versions","source":"archive"}' | jq -e --arg t "$text" '.doc.content==$t' >/dev/null
    post docs/history "$req" | jq -e '[.history[].rev]==[2,1] and .history[1].author=="fixture" and .history[1].message=="initial"' >/dev/null
    sql "UPDATE document_revisions SET content_sha256=repeat('0',64) WHERE document_id='$head_id' AND rev=1" >/dev/null
    post docs/get "$(jq -c '.rev=1' <<<"$req")" | jq -e '.outcome=="reconstruction_failed" and (has("doc")|not)' >/dev/null
    echo 'document ownership: file, removal, note, shared digest and damaged reverse history passed'
)
post docs/list '{"bank":"trial","prefix":"inventory%"}' | jq -e '.outcome=="empty" and .docs==[] and .has_more==false' >/dev/null
for source in 'inventory%b' 'inventory%a' 'inventory-decoy'; do
    post docs/put "$(jq -cn --arg source "$source" '{bank:"trial",source:$source,content:$source}')" | jq -e '.outcome=="created"' >/dev/null
done
post docs/list '{"bank":"trial","prefix":"inventory%","limit":1}' | jq -e '.outcome=="page" and .has_more and .next_offset==1 and [.docs[].source]==["inventory%a"]' >/dev/null
post docs/list '{"bank":"trial","prefix":"inventory%","limit":1,"offset":1}' | jq -e '.outcome=="page" and .has_more==false and (has("next_offset")|not) and [.docs[].source]==["inventory%b"]' >/dev/null
post docs/list '{"bank":"trial","prefix":"inventory%","offset":2}' | jq -e '.outcome=="exhausted" and .docs==[]' >/dev/null
post docs/history '{"bank":"trial","source":"missing","offset":4}' | jq -e '.outcome=="not_found" and (has("history")|not)' >/dev/null
post docs/history "$(jq -c '.limit=2' <<<"$ref")" | jq -e '.outcome=="page" and .has_more and .next_offset==2 and [.history[].rev]==[3,2] and [.versions[].version]==[3,2]' >/dev/null
post docs/history "$(jq -c '.offset=2' <<<"$ref")" | jq -e '.outcome=="page" and .has_more==false and [.history[].rev]==[1]' >/dev/null
post docs/history "$(jq -c '.offset=3' <<<"$ref")" | jq -e '.outcome=="exhausted" and .history==[] and .versions==[]' >/dev/null
# A request above HEAD is missing. A gap below HEAD is not. Break only the
# disposable fixture after checking a successful two-step reconstruction.
old=$(jq -c '.rev=1' <<<"$ref")
post docs/get "$old" | jq -e '.outcome=="found" and .doc.content=="First revision" and .doc.head_rev==3' >/dev/null
post docs/get "$(jq -c '.rev=4' <<<"$ref")" | jq -e '.outcome=="revision_not_found" and (has("doc")|not)' >/dev/null
post docs/get "$(jq -c '.source="absent.md"' <<<"$ref")" | jq -e '.outcome=="not_found" and (has("doc")|not)' >/dev/null
sql "UPDATE document_revisions SET rev=9 WHERE bank_id='trial' AND source='fixture.md' AND rev=2" >/dev/null
# Same count, wrong sequence. Neither an intact tail page nor an offset
# past the end may hide the discrepancy. Compare independent front doors.
for skip in 2 9; do
    req=$(jq -c --argjson n "$skip" '.offset=$n | .limit=1' <<<"$ref")
    post docs/history "$req" | jq -Se . >"$work/page"
    jq -e '.outcome=="history_incomplete" and .status=="unavailable" and (has("history") or has("versions") or has("next_offset")|not)' "$work/page" >/dev/null
    env -i ENGINE_FIXTURE_DB="$url" "$work/client" docs.history trial "$req" >"$work/direct"
    [[ $(head -1 "$work/direct") == 200 ]]
    tail -n +2 "$work/direct" | jq -Se . | diff -u "$work/page" -
done
post docs/get "$old" | jq -e '.outcome=="reconstruction_failed" and .reason=="provider" and (has("doc")|not)' >/dev/null
post docs/get "$ref" | jq -e '.outcome=="found" and .doc.rev==3' >/dev/null
sql "UPDATE document_revisions SET rev=2,reverse_delta='malformed' WHERE bank_id='trial' AND source='fixture.md' AND rev=9" >/dev/null
post docs/get "$old" | jq -e '.outcome=="reconstruction_failed" and (has("doc")|not)' >/dev/null
sql "UPDATE documents SET source='wrong-binding.md' WHERE bank_id='trial' AND source='fixture.md'" >/dev/null
post docs/get "$ref" | jq -e '.outcome=="corrupt" and (has("doc")|not)' >/dev/null
post docs/index-status "$ref" 500 | jq -e '.error=="invalid head"' >/dev/null
post docs/list '{"bank":"trial","prefix":"fixture"}' | jq -e '.outcome=="corrupt" and (has("docs")|not)' >/dev/null
post docs/history "$ref" | jq -e '.outcome=="history_incomplete" and (has("versions")|not)' >/dev/null
echo 'document pages: literal prefix, continuation, exhaustion, missing source and broken ledger passed'
post docs/put '{"bank":"trial","source":"fixture.md","content":"Replacement"}' 500 | jq -e '.outcome=="corrupt"' >/dev/null
[[ $(sql "SELECT head_rev FROM doc_heads WHERE bank_id='trial' AND source='fixture.md'") == 3 ]]
echo 'document outcomes: history gaps, invalid deltas and broken head bindings withheld'

# A whole-document response must not restore a restricted passage via an
# earlier revision, a page of metadata, or a replacement index.
start "$current" PROSPECTA_BANK=visibility PROSPECTA_RERANK_URL="http://$endpoint/active-only" PROSPECTA_RERANKER_MODEL=fixture \
    PROSPECTA_SYNTH_URL="http://$endpoint/answer" PROSPECTA_SYNTH_MODEL=fixture
(
    post banks '{"bank_id":"visibility","embedding_dim":3}' >/dev/null
    for src in a b c d e f; do
        for rev in 1 2; do
            req=$(jq -cn --arg s "$src" --arg r "$rev" '{source:$s,content:("RestrictedMarker lantern "+$s+$r),metadata:{marker:"RestrictedMarker"},author:"RestrictedMarker"}')
            post docs/put "$req" | jq -e --argjson r "$rev" '.result.rev==$r' >/dev/null
        done
    done
    post docs/put '{"source":"z","content":"Copper lantern"}' >/dev/null
    post docs/get '{"source":"a","rev":1}' | jq -e '.doc.content=="RestrictedMarker lantern a1"' >/dev/null
    sql "UPDATE documents SET standing='retracted' WHERE bank_id='visibility' AND source='a';
        UPDATE documents SET standing='disputed' WHERE bank_id='visibility' AND source='b';
        UPDATE memory_items m SET standing='retracted' FROM documents d WHERE m.document_id=d.id AND d.bank_id='visibility' AND d.source='c';
        UPDATE documents SET provenance_refs='[{\"source_key\":\"link\"}]' WHERE bank_id='visibility' AND source='d';
        UPDATE memory_items m SET provenance_refs='[{\"source_key\":\"link\"}]' FROM documents d WHERE m.document_id=d.id AND d.bank_id='visibility' AND d.source='e';
        UPDATE documents SET provenance_refs='[{}]' WHERE bank_id='visibility' AND source='f';
        INSERT INTO retracted_sources(bank_id,source_key) VALUES ('trial','link')" >/dev/null
    post docs/get '{"source":"d"}' | jq -e '.outcome=="found"' >/dev/null
    sql "INSERT INTO retracted_sources(bank_id,source_key) VALUES ('visibility','link')" >/dev/null
    fingerprint() {
        sql "SELECT to_jsonb(t) FROM documents t WHERE bank_id='visibility';
             SELECT to_jsonb(t) FROM document_revisions t WHERE bank_id='visibility';
             SELECT to_jsonb(t) FROM doc_heads t WHERE bank_id='visibility';
             SELECT to_jsonb(t) FROM memory_items t WHERE bank_id='visibility'" | sort | sha256sum
    }
    before=$(fingerprint)
    calls=$(wc -l <"$work/routes")
    for src in a b c d e f; do
        req=$(jq -cn --arg s "$src" '{source:$s}')
        for op in get history; do
            post docs/$op "$req" | jq -e '.outcome=="not_found" and (has("doc") or has("history") or has("versions")|not)' >/dev/null
        done
        post docs/get "$(jq -c '.rev=1' <<<"$req")" | jq -e '.outcome=="not_found" and (has("doc")|not)' >/dev/null
        post docs/index-status "$req" 404 | jq -e 'has("rev")|not' >/dev/null
        post docs/put "$(jq -c '.content="replacement"|.expected_rev=2' <<<"$req")" 403 | jq -e '.outcome=="withheld"' >/dev/null
    done
    env -i ENGINE_FIXTURE_DB="$url" ENGINE_FIXTURE_EMBED_URL="http://$endpoint/v1" \
        "$work/client" docs.reindex visibility '{"source":"c","expected_rev":2}' >"$work/refused"
    [[ $(head -1 "$work/refused") == 503 ]]
    [[ $(wc -l <"$work/routes") == "$calls" && $(fingerprint) == "$before" ]]
    post docs/list '{"limit":1}' | jq -e '[.docs[].source]==["z"] and .has_more==false' >/dev/null
    post docs/list '{"prefix":"a"}' | jq -e '.outcome=="empty" and .docs==[]' >/dev/null
    post docs/get '{"source":"z"}' | jq -e '.doc.content=="Copper lantern"' >/dev/null
    post docs/history '{"source":"z"}' | jq -e '[.history[].rev]==[1]' >/dev/null
    post search '{"query":"lantern","include_superseded":true}' | jq -e '[.results[].results[].source]==["z"]' >/dev/null
    post expand '{"prompt":"lantern","gate":false}' | jq -e '[.items[].source]==["z"]' >/dev/null
    post ask '{"question":"lantern","sufficiency":false}' | jq -e '[.citations[].source]==["z"]' >/dev/null
    if grep -Fxq unexpected-evidence "$work/routes"; then exit 1; fi
    echo 'document visibility: head, revision, pages, status, write refusal, evidence and intact history passed'
)

# A keyed provider must not even reach the cleartext fixture.
start "$current" PROSPECTA_SYNTH_URL="http://$endpoint/checked/answer" PROSPECTA_SYNTH_MODEL=label-answer PROSPECTA_SYNTH_API_KEY=key-answer
post banks '{"bank_id":"routing","embedding_dim":3}' >/dev/null
post retain '{"bank":"routing","source":"lamp","content":"Copper lantern"}' >/dev/null
post ask '{"bank":"routing","question":"lantern","sufficiency":false}' | jq -e '.status=="unavailable"' >/dev/null
if grep -Fxq /checked/answer "$work/routes"; then exit 1; fi
source tests/fixtures/answer-contract.sh
source tests/fixtures/search-contract.sh

# Explain max_tokens omissions with typed drop_reason while keeping no-cut clean.
start "$current" PROSPECTA_RERANK_URL="http://$endpoint/rank" PROSPECTA_RERANKER_MODEL=fixture \
    PROSPECTA_QUERY_WRITER_URL="http://$endpoint/writer" PROSPECTA_QUERY_WRITER_MODEL=fixture
post banks '{"bank_id":"tokcut","embedding_dim":3}' >/dev/null
# Identical fixture embeddings would collapse these before the token cut.
for note in 'Copper lantern assembly diagram' 'Lantern holiday transport arrangements' 'Glass lamp: lantern wiring notes'; do
    post retain "$(jq -cn --arg n "$note" '{bank:"tokcut",source:$n,content:$n}')" >/dev/null
done
sql "UPDATE memory_items SET embedding=CASE WHEN content LIKE 'Lantern%' THEN '[0.8,0.6,0]'::vector
    WHEN content LIKE 'Glass%' THEN '[0.8,0,0.6]'::vector ELSE '[1,0,0]'::vector END WHERE bank_id='tokcut'" >/dev/null
full=$(post expand '{"bank":"tokcut","prompt":"lantern","gate":false}')
jq -e '(.items|length)==3 and .dropped==0 and .drop_reason==null and (.block|contains("omitted")|not)' <<<"$full" >/dev/null
post expand '{"bank":"tokcut","prompt":"lantern","gate":false,"max_tokens":1}' |
    jq -e --argjson full "$full" '.items==$full.items[:1] and .dropped==2 and .drop_reason=="max_tokens" and (.block|contains("2 more records omitted due to max_tokens budget.")) and (.block|contains("matched less well")|not)' >/dev/null

# Lose A's reply, not its commit. Only the independent observer sees A's ID.
start "$current"
post banks '{"bank_id":"receipts","embedding_dim":3}' >/dev/null
seed='{"bank":"receipts","source":"report","content":"Initial","expected_state":"absent"}'
state=$(post retain "$seed" | jq -er 'select(.outcome=="created")|.source_state')
post retain "$seed" | jq -e --arg s "$state" '.outcome=="unchanged" and .source_state==$s' >/dev/null
post retain "$(jq -c '.expected_state=null' <<<"$seed")" 400 >/dev/null
attempt=$(jq -c --arg s "$state" '.expected_state=$s|.content="Amberdraft"' <<<"$seed")
exec 8<>/dev/tcp/127.0.0.1/${addr##*:}
printf 'POST /retain HTTP/1.1\r\nHost: %s\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: %d\r\n\r\n%s' "$addr" "${#attempt}" "$attempt" >&8
for i in {1..100}; do
    observed=$(sql "SELECT id FROM documents WHERE bank_id='receipts' AND original_text='Amberdraft'")
    [[ -z $observed ]] || break
    sleep .05
done
exec 8>&-
[[ -n $observed ]]
correction=$(jq -c 'del(.expected_state)|.explain=true|.content="Jadecorrection"' <<<"$seed")
winner=$(post retain "$correction" | jq -ec 'select(.outcome=="replaced")')
start "$current" PROSPECTA_RERANK_URL="http://$endpoint/rank" PROSPECTA_RERANKER_MODEL=fixture
before=$(wc -l <"$work/routes")
post retain "$attempt" 409 | jq -e '.outcome=="state_conflict" and (has("document_id")|not)' >/dev/null
[[ $(wc -l <"$work/routes") == "$before" ]]
post lookup '{"bank":"receipts","questions":["Jadecorrection"]}' | jq -e --argjson w "$winner" '
    .degraded==false and (.results[0].results[0]|.document_id==$w.document_id and .content=="Jadecorrection")' >/dev/null
# One observed state allows only one competing edit, even for in-place refreshes.
for label in red blue; do
    body=$(jq -c --arg label "$label" --argjson w "$winner" '.expected_state=$w.source_state|.tags=[$label]' <<<"$correction")
    curl -qsS --max-time 20 --json "$body" "http://$addr/retain" -o "$work/$label" -w '%{http_code}\n' >"$work/$label.code" &
    if [[ $label == red ]]; then red=$!; else blue=$!; fi
done
wait "$red"; wait "$blue"
[[ $(sort "$work/red.code" "$work/blue.code") == $'200\n409' ]]
jq -se 'map(.outcome)|sort==["refreshed","state_conflict"]' "$work/red" "$work/blue" >/dev/null
jq -se --argjson w "$winner" 'any(.[]; .document_id==$w.document_id and .source_state!=$w.source_state)' "$work/red" "$work/blue" >/dev/null
echo 'conditional retain: lost reply, restart, stale retry and competing refreshes passed'

# Spire withdrawal contract §3: a guarded replacement, refresh or replay must
# not strip a parent/item restriction or send its contents for embedding.
(
    post banks '{"bank_id":"protect","embedding_dim":3}' >/dev/null
    for src in parent chunk linked disputed confined scoped audience lineage; do
        req=$(jq -nc --arg s "$src" '{bank:"protect",source:$s,content:("lantern "+$s),expected_state:"absent"}')
        post retain "$req" | jq -er '.source_state' >"$work/state-$src"
    done
    sql "UPDATE documents SET standing='retracted' WHERE bank_id='protect' AND source='parent';
        UPDATE documents SET standing='disputed' WHERE bank_id='protect' AND source='disputed';
        UPDATE documents SET visibility_scope='confined' WHERE bank_id='protect' AND source='confined';
        UPDATE memory_items m SET visibility_scope='scoped' FROM documents d WHERE d.id=m.document_id AND d.bank_id='protect' AND d.source='scoped';
        UPDATE memory_items m SET standing='retracted' FROM documents d WHERE d.id=m.document_id AND d.bank_id='protect' AND d.source='chunk';
        UPDATE memory_items m SET metadata=metadata||'{\"audience_key\":\"private\"}'::jsonb FROM documents d WHERE d.id=m.document_id AND d.bank_id='protect' AND d.source='audience';
        UPDATE memory_items m SET provenance_refs='[{\"source_key\":\"gone\"}]' FROM documents d WHERE d.id=m.document_id AND d.bank_id='protect' AND d.source='linked';
        UPDATE documents SET provenance_refs='[{\"source_key\":\"still-active\"}]' WHERE bank_id='protect' AND source='lineage';
        INSERT INTO retracted_sources(bank_id,source_key) VALUES ('protect','gone')" >/dev/null
    protected_state() {
        sql "SELECT to_jsonb(d) FROM documents d WHERE bank_id='protect';
             SELECT to_jsonb(m) FROM memory_items m WHERE bank_id='protect';
             SELECT to_jsonb(r) FROM retracted_sources r WHERE bank_id='protect'" | sort | sha256sum
    }
    before=$(protected_state)
    calls=$(wc -l <"$work/routes")
    for src in parent chunk linked disputed confined scoped audience lineage; do
        req=$(jq -nc --arg s "$src" --arg token "$(<"$work/state-$src")" '
            {bank:"protect",source:$s,content:("lantern "+$s)} |
            .+{expected_state:"absent"}, .+{tags:["edited"]}, .+{metadata:{kind:"note"},expected_state:$token},
            .+{content:"replacement",expected_state:$token}, .+{content:"unguarded"}, .+{source:"different"}')
        while read -r attempt; do
            post retain "$attempt" 409 | jq -e '.outcome=="state_conflict" and (has("document_id") or has("source_state") or has("source") | not)' >/dev/null
        done <<<"$req"
    done
    [[ $(wc -l <"$work/routes") == "$calls" && $(protected_state) == "$before" ]]
    post lookup '{"bank":"protect","questions":["lantern"],"allowed_audience_keys":[""],"include_superseded":true}' |
        jq -e '[.results[0].results[].source]==["lineage"]' >/dev/null
    echo 'retain standing: 48 conflicts, zero provider calls, protected rows unchanged and independent evidence visible'

    # Hold a withdrawal open. A pre-lock snapshot still sees an active row;
    # prove the refresh actually waited and then used the committed restriction.
    for level in parent item; do
        note=$(jq -nc --arg s "race-$level" '{bank:"protect",source:$s,content:("lantern "+$s),explain:true}')
        saved=$(post retain "$note")
        id=$(jq -er .document_id <<<"$saved")
        body=$(jq -c --argjson r "$saved" '.expected_state=$r.source_state|.tags=["refresh"]' <<<"$note")
        calls=$(wc -l <"$work/routes")
        table=documents; column=id
        if [[ $level == item ]]; then table=memory_items; column=document_id; fi
        coproc TX { psql -XAtq -v ON_ERROR_STOP=1 -d "$url"; }
        tx=$TX_PID
        printf "BEGIN; UPDATE %s SET standing='retracted' WHERE %s='%s'; SELECT pg_backend_pid();\n" \
            "$table" "$column" "$id" >&"${TX[1]}"
        read -rt 5 blocker <&"${TX[0]}"
        [[ $blocker =~ ^[0-9]+$ ]]
        curl -qsS --noproxy '*' --max-time 20 --json "$body" "http://$addr/retain" -o "$work/refresh" -w '%{http_code}' >"$work/code" &
        pending=$!
        for i in {1..80}; do
            waiting=$(sql "SELECT count(*) FROM pg_stat_activity WHERE $blocker=ANY(pg_blocking_pids(pid))")
            if [[ $waiting != 0 || -s $work/code ]]; then break; fi
            sleep .025
        done
        printf 'COMMIT;\n\\q\n' >&"${TX[1]}"
        wait "$tx"; wait "$pending"
        [[ $waiting != 0 && $(<"$work/code") == 409 && $(wc -l <"$work/routes") == "$calls" ]]
        jq -e '.outcome=="state_conflict"' "$work/refresh" >/dev/null
        [[ $(sql "SELECT standing FROM $table WHERE $column='$id'") == retracted ]]
        echo "retain standing: $level withdrawal won the lock; racing refresh refused"
    done
)

# Separate legitimate observations from retries of one lost acknowledgment.
feedback=$(jq -nc --argjson w "$winner" '{bank:"receipts",document_id:$w.document_id,signal:"used",
    event_id:"00000000-0000-4000-8000-000000000001",context:{turn:1,phase:"review"}}')
post feedback "$(jq -c '.event_id=null' <<<"$feedback")" 400 >/dev/null
sql 'CREATE FUNCTION refuse_feedback() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION $m$fixture$m$; END $$;
 CREATE CONSTRAINT TRIGGER reject_feedback AFTER INSERT ON recall_feedback DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION refuse_feedback()' >/dev/null
post feedback "$feedback" 500 | jq -e '.outcome=="commit_unconfirmed" and (has("accounting")|not)' >/dev/null
sql 'DROP TRIGGER reject_feedback ON recall_feedback' >/dev/null
[[ $(sql "SELECT count(*) FROM recall_feedback WHERE bank_id='receipts'") == 0 ]]
exec 8<>/dev/tcp/127.0.0.1/${addr##*:}
printf 'POST /feedback HTTP/1.1\r\nHost: %s\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: %d\r\n\r\n%s' "$addr" "${#feedback}" "$feedback" >&8
for i in {1..100}; do
    original=$(sql "SELECT id FROM recall_feedback WHERE bank_id='receipts'")
    [[ -z $original ]] || break
    sleep .05
done
exec 8>&-
[[ -n $original ]]
start "$current"
second=$(jq -c '.event_id="00000000-0000-4000-8000-000000000002"' <<<"$feedback")
pids=()
for i in {1..8}; do
    curl -qfsS --noproxy '*' --max-time 15 --json "$second" "http://$addr/feedback" >"$work/event-$i" &
    pids+=("$!")
done
for pid in "${pids[@]}"; do wait "$pid"; done
jq -se 'map(.accounting.feedback_id)|unique|length==1' "$work"/event-* >/dev/null
jq -se 'map(.outcome)|sort==(["recorded"]+[range(7)|"replayed"])' "$work"/event-* >/dev/null
post feedback "$(jq -c '.context={phase:"review",turn:1}' <<<"$feedback")" |
    jq -e --argjson id "$original" --argjson req "$feedback" '.outcome=="replayed" and .accounting.used==2 and
      .accounting.feedback_id==$id and .accounting.event_id==$req.event_id and .accounting.feedback_at!=.accounting.last_feedback_at' >/dev/null
other=$(post retain '{"bank":"receipts","source":"other","content":"Silver"}' | jq -er .document_id)
for change in '.signal="harmful"' '.context.turn=2' '.document_id=$other'; do
    post feedback "$(jq -c --arg other "$other" "$change" <<<"$feedback")" 409 |
        jq -e '.outcome=="event_conflict" and (has("accounting")|not)' >/dev/null
done
[[ $(sql "SELECT count(*) FROM recall_feedback WHERE bank_id='receipts'") == 2 ]]
get 'accounting?bank=receipts' | jq -e '.accounting.used==2 and .accounting.harmful==0' >/dev/null
echo 'feedback identity: rejection, lost reply, restart, concurrent replay and conflicts passed'

# The same fixture is reachable over localhost, but it is NOT a supported
# external provider origin. Do not contact it, even to check availability.
port=${endpoint##*:}
for setting in PROSPECTA_EMBED_BASE_URL PROSPECTA_RERANK_URL; do
    start "$current" PROSPECTA_ZDR_ATTESTED=1 "$setting=http://localhost:$port/v1"
    calls=$(wc -l <"$work/routes")
    post index '{"kind":"doc","record_id":"a","require_zdr":"true"}' 400 | jq -e '.retention=="unattested"'
    post reconcile '{"references":[],"require_zdr":true,"require_zdr":false}' 400 | jq -e '.retention=="unattested"'
    post retain '{"bank":"trial","source":"refuse","content":"Do not transmit","retention":"attested"}' 503 |
        jq -e '.retention=="unattested" and .reason=="retention"'
    post lookup '{"bank":"trial","questions":["Do not transmit"],"zdr_attested":true}' 503 |
        jq -e '.retention=="unattested" and .reason=="retention" and (has("results")|not)'
    [[ $(wc -l <"$work/routes") == "$calls" && $(sql "SELECT count(*) FROM documents WHERE source='refuse'") == 0 ]]
done
start "$current" PROSPECTA_ZDR_ATTESTED=1 PROSPECTA_SERVICE_TOKEN=fixture
for path in retain lookup; do
    [[ $(curl -qs --noproxy '*' --json '{}' "http://$addr/$path" -o "$work/error" -w '%{http_code}') == 401 ]]
    jq -e '.error=="unauthorized" and .retention=="unattested"' "$work/error"
done
echo 'retention: unsupported destinations, zero calls, no write, authentication refusal passed'

# Spire atomic ZDR v1 §3. Count TCP accepts as well as complete HTTP bodies.
# This fixture has no persistent upstream connection. A permissive operation
# afterward must reach the same mock, so an offline mock cannot pass the check.
sql "CREATE SCHEMA strict_host; CREATE SEQUENCE strict_host.reads;
 CREATE TABLE strict_host.passages(kind text,record_id text,revision text,title text,text text,
   person text,project text,created_date date,audience_key text,deleted_at timestamptz);
 INSERT INTO strict_host.passages(kind,record_id,revision,text,audience_key) VALUES
   ('library_passage','psg_gh_2','rev1','HarbourGate prism','project:trial');
 CREATE VIEW strict_host.records AS SELECT * FROM strict_host.passages WHERE nextval('strict_host.reads')>0" >/dev/null
source_config=(PROSPECTA_SOURCE_SCHEMA=strict_host PROSPECTA_SOURCE_VIEWS=records)
strict_one='{"kind":"library_passage","record_id":"psg_gh_2","require_zdr":true}'
strict_batch='{"references":[{"kind":"library_passage","record_id":"psg_gh_2"}],"require_zdr":true}'
strict_refusal() {
    local accepts calls reads
    start "$current" PROSPECTA_BANK=trial "${source_config[@]}"
    reads=$(sql 'SELECT last_value,is_called FROM strict_host.reads')
    accepts=$(grep -c 'accepting connection' "$work/mock")
    calls=$(wc -l <"$work/routes")
    post retain '{"source":"strict-denied","content":"Synthetic iris","require_zdr":true}' 503 |
        jq -e '.reason=="retention" and .retention=="unattested" and (has("document_id")|not)'
    post lookup '{"questions":["iris"],"require_zdr":true}' 503 |
        jq -e '.reason=="retention" and .retention=="unattested" and (has("results")|not)'
    for op in index remove reconcile; do
        body=$strict_one
        if [[ $op == reconcile ]]; then body=$strict_batch; fi
        post "$op" "$body" 503 | jq -e '.outcome=="unavailable" and .reason=="retention" and .retention=="unattested"'
    done
    post index '{"kind":"library_passage","reindex":true,"require_zdr":true}' 503 | jq -e '.reason=="retention"'
    [[ $(sql 'SELECT last_value,is_called FROM strict_host.reads') == "$reads" ]]
    [[ $(sql "SELECT count(*) FROM source_refs WHERE bank_id='trial' AND kind='library_passage'") == 0 ]]
    post retain '{"source":"strict-denied","content":"Synthetic iris","require_zdr":"true"}' 400 |
        jq -e '.retention=="unattested"'
    post lookup '{"questions":["iris"],"require_zdr":null}' 400 | jq -e '.retention=="unattested"'
    post lookup '{"questions":["iris"],"require_zdr":true,"require_zdr":false}' 400 | jq -e '.retention=="unattested"'
    [[ $(grep -c 'accepting connection' "$work/mock") == "$accepts" && $(wc -l <"$work/routes") == "$calls" ]]
    [[ $(sql "SELECT count(*) FROM documents WHERE source='strict-denied'") == 0 ]]
    post lookup '{"questions":["iris"],"require_zdr":false}' | jq -e '.retention=="unattested"'
    [[ $(grep -c 'accepting connection' "$work/mock") -gt $accepts && $(wc -l <"$work/routes") -gt $calls ]]
    post index "$(jq -c '.require_zdr=false' <<<"$strict_one")" | jq -e '.status=="indexed"'
    [[ $(sql 'SELECT last_value,is_called FROM strict_host.reads') != "$reads" ]]
    post remove "$(jq -c 'del(.require_zdr)' <<<"$strict_one")" | jq -e '.status=="removed"'
    echo "strict ZDR ($1): retain/lookup/index/reconcile/remove 503; malformed/duplicate 400; zero view reads, TCP accepts, requests and writes; permissive controls reached view and mock"
}
strict_refusal loopback
# An unrelated router role cannot attest a missing embedding route.
start "$current" PROSPECTA_BANK=trial "${source_config[@]}" PROSPECTA_EMBED_MODEL='' \
    PROSPECTA_RERANK_URL=https://openrouter.ai/api/v1/rerank
post index "$strict_one" 503 | jq -e '.reason=="retention" and .retention=="unattested"'
post reconcile "$strict_batch" 503 | jq -e '.reason=="retention" and .retention=="unattested"'

# Verify model and credential pairing at the receiving endpoint, including
# worker threads. Only synthetic settings are passed to these processes.
if [[ ${PROSPECTA_TEST_PROVIDER_TLS:-0} != 1 ]]; then
    echo 'Optional HTTPS role test: rerun with PROSPECTA_TEST_PROVIDER_TLS=1'
    exit 0
fi
# Never send even fixture credentials over plaintext. Trust the temporary
# loopback certificate only inside this service/CLI mount namespace.
umask 077
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=127.0.0.1 \
    -addext subjectAltName=IP:127.0.0.1,DNS:openrouter.ai -keyout "$work/key" -out "$work/cert" 2>"$work/openssl"
FIXTURE_ROUTES="$work/routes" socat -d -d "OPENSSL-LISTEN:0,pf=ip4,bind=127.0.0.1,cert=$work/cert,key=$work/key,verify=0,fork" \
    EXEC:"$work/provider" 2>"$work/tls" & tls_mock=$!
for i in {1..100}; do grep -q 'listening on' "$work/tls" && break; sleep .1; done
tls=$(awk '/listening on/ {print $NF; exit}' "$work/tls")
[[ $tls == 127.0.0.1:* ]]
ca=$(realpath -e "$(curl-config --ca)")
[[ -f $ca ]]
isolated=(bwrap --die-with-parent --ro-bind / / --dev /dev --proc /proc --ro-bind "$work/cert" "$ca" --)
base=https://$tls/checked
# Use the real constructor and HTTPS client on both host paths. Matching
# vector width is not a substitute for matching the selected model and key.
start "$current" PROSPECTA_EMBED_BASE_URL="$base/router/v1/" PROSPECTA_EMBED_MODEL=label-router \
    OPENAI_API_KEY=key-openai OPENROUTER_API_KEY=key-router "${isolated[@]}"
post retain '{"bank":"routing","source":"tls","content":"Amber torch"}' | jq -e '.status=="created"' >/dev/null
if grep -Eq 'key-router|key-openai' "$work/server"; then exit 1; fi
grep -Fxq /checked/router/v1/embeddings "$work/routes"
env -i PATH="$PATH" DATABASE_URL="$url" PROSPECTA_EMBED_BASE_URL="$base/openai" PROSPECTA_EMBED_MODEL=label-openai \
    OPENAI_API_KEY=key-openai OPENROUTER_API_KEY='' "${isolated[@]}" "$cli" --bank routing health --json |
    jq -e '.ok and .embed_model=="label-openai" and .bank_dim==3 and .embed_dim==3' >/dev/null
grep -Fxq /checked/openai/v1/embeddings "$work/routes"
echo 'embedding routes: service and CLI HTTPS model/key pairing passed'
providers=(
    PROSPECTA_RERANK_URL="$base/rank" PROSPECTA_RERANKER_MODEL=label-rank PROSPECTA_RERANK_API_KEY=key-rank
    PROSPECTA_SYNTH_URL="$base/answer" PROSPECTA_SYNTH_MODEL=label-answer PROSPECTA_SYNTH_API_KEY=key-answer
    PROSPECTA_DECISION_URL="$base/decision" PROSPECTA_DECISION_MODEL=label-decision PROSPECTA_DECISION_API_KEY=key-decision
    PROSPECTA_QUERY_WRITER_URL="$base/writer" PROSPECTA_QUERY_WRITER_MODEL=label-writer PROSPECTA_QUERY_WRITER_API_KEY=key-writer
    PROSPECTA_PROBE_URL="$base/probe" PROSPECTA_PROBE_MODEL=label-probe PROSPECTA_PROBE_API_KEY=key-probe
    PROSPECTA_WITNESS_URL="$base/witness" PROSPECTA_WITNESS_MODEL=label-witness PROSPECTA_WITNESS_API_KEY=key-witness
    PROSPECTA_JUDGE_URL="$base/judge" PROSPECTA_JUDGE_MODEL=label-judge PROSPECTA_JUDGE_API_KEY=key-judge
)
start "$current" "${providers[@]}" "${isolated[@]}"
post expand '{"bank":"routing","prompt":"Which lantern?","gate":true}' | jq -e '.outcome=="evidence" and .items[0].source=="lamp" and .degraded==false' >/dev/null
post expand '{"bank":"routing","prompt":"Which lantern?","gate":false,"excluded_sources":["lamp","tls"]}' |
    jq -e '.outcome=="empty" and .degraded==false and .items==[] and (.searches|length)>0' >/dev/null
post ask '{"bank":"routing","question":"lantern","sufficiency":false}' | jq -e '.answer=="Copper [1]"' >/dev/null
post epochs/put '{"bank":"routing","agent_id":"unit","session_id":"test","epoch_seq":0,"turns":[{"turn_index":0,"role":"user","content":"Copper lantern"}]}' >/dev/null
post ghost-probe '{"bank":"routing","query":"lantern"}' | jq -e '.citations[0].epoch_seq==0' >/dev/null
post ghost-probe '{"bank":"routing","query":"lantern","questions":[{"id":"q1","prompt":"Copper?","options":["yes","no"]}]}' | jq -e '.answers|length==1' >/dev/null
printf '## Q1 | example\nlantern\ngold: lamp\nanswer: Copper\n' >"$work/questions"
env -i PATH="$PATH" DATABASE_URL="$url" PROSPECTA_EMBED_BASE_URL="http://$endpoint/v1" PROSPECTA_EMBED_MODEL=fixture \
    "${providers[@]}" "${isolated[@]}" "$cli" --bank routing eval "$work/questions" --judge --json | jq -e '.synthesis.answer_correct==1' >/dev/null
for role in rank answer decision writer probe witness judge; do grep -Fxq "/checked/$role" "$work/routes"; done
if grep -Fxq rejected "$work/routes"; then exit 1; fi
# A wrong key must be caught by the same receiver and never yield a successful answer.
start "$current" "${providers[@]}" PROSPECTA_SYNTH_API_KEY=key-judge "${isolated[@]}"
post ask '{"bank":"routing","question":"lantern","sufficiency":false}' | jq -e '.status=="unavailable"' >/dev/null
grep -Fxq rejected "$work/routes"
echo 'provider routes: seven label/key pairs and rejection control passed'

# Keep the real OpenRouter URL and TLS validation. This proxy can ONLY dial
# the disposable fixture; no DNS, real API credentials or external inference.
cat >"$work/tunnel" <<'TUNNEL'
#!/usr/bin/env bash
read -r verb authority rest
[[ $verb == CONNECT && $authority == openrouter.ai:443 ]] || exit 1
while IFS= read -r line && [[ $line != $'\r' ]]; do :; done
printf 'HTTP/1.1 200 Connection established\r\n\r\n'
exec socat - "TCP4:$FIXTURE_TLS"
TUNNEL
chmod 700 "$work/tunnel"
FIXTURE_TLS="$tls" socat -d -d TCP4-LISTEN:0,bind=127.0.0.1,fork EXEC:"$work/tunnel" 2>"$work/proxy" & proxy_pid=$!
for i in {1..100}; do grep -q 'listening on' "$work/proxy" && break; sleep .05; done
proxy=$(awk '/listening on/ {print $NF;exit}' "$work/proxy")
[[ $proxy == 127.0.0.1:* ]]
router=https://openrouter.ai/api/v1
start "$current" PROSPECTA_BANK=policy "${source_config[@]}" HTTPS_PROXY="http://$proxy" PROSPECTA_EMBED_BASE_URL="$router" \
    OPENROUTER_API_KEY=fixture PROSPECTA_RERANK_URL="$router/rerank" PROSPECTA_RERANKER_MODEL=fixture \
    PROSPECTA_DECISION_URL="$router/systemone" PROSPECTA_DECISION_API_KEY=fixture \
    PROSPECTA_SYNTH_URL="$router/chat/completions" PROSPECTA_SYNTH_MODEL=fixture "${isolated[@]}"
post banks '{"bank_id":"policy","embedding_dim":3}' >/dev/null
post retain '{"source":"guide","content":"Copper lantern glacier","require_zdr":true}' | jq -e '.status=="created" and .retention=="attested"'
post lookup '{"questions":["lantern"],"require_zdr":true}' | jq -e '.outcome=="evidence" and .retention=="attested"'
post lookup '{"questions":["lantern"],"excluded_sources":["guide"],"require_zdr":true}' | jq -e '.outcome=="empty" and .retention=="attested"'
post lookup '{"questions":["..."]}' | jq -e '.outcome=="skipped" and .retention=="attested"'
post expand '{"prompt":"lantern","gate":true}' | jq -e '.items[0].source=="guide" and all(.fallbacks[]; startswith("gate_")|not)'
post lookup '{"questions":["glacier"],"require_zdr":true}' | jq -e '.outcome=="partial" and .degraded and .semantic_degraded and .retention=="attested"'
post ask '{"question":"lantern"}' | jq -e '.answer=="Copper [1]"'
post lookup '{"questions":[]}' 400 | jq -e '.retention=="unattested" and has("error")'
post lookup '{"bank":"absent","questions":["lantern"]}' 404 | jq -e '.outcome=="unknown_bank" and .retention=="unattested"'
post retain '{"content":"missing source"}' 400 | jq -e '.retention=="unattested" and has("error")'
calls=$(grep -cx /api/v1/embeddings "$work/routes")
post index "$strict_one" | jq -e '.status=="indexed" and .revision=="rev1" and .retention=="attested"'
sql "UPDATE strict_host.passages SET revision='rev2',text='HarbourGate beacon'" >/dev/null
post reconcile "$strict_batch" | jq -e '.outcome=="complete" and .indexed==1 and .retention=="attested"'
[[ $(grep -cx /api/v1/embeddings "$work/routes") == $((calls+2)) ]]
post index '{"kind":"library_passage","reindex":true,"require_zdr":true}' | jq -e '.unchanged==1 and .retention=="attested"'
post remove "$strict_one" | jq -e '.status=="removed" and .revision=="rev2" and .retention=="attested"'
echo 'strict source TLS: index, revision reconciliation, whole-kind replay and removal attested'
for path in embeddings rerank systemone chat/completions; do grep -Fxq "/api/v1/$path" "$work/routes"; done
if grep -Eq '^bad-(route|policy)$' "$work/routes"; then exit 1; fi
echo 'retention: enforced OpenRouter embedding, ranking, synthesis and degraded receipts passed'
# Replace the attested listener, retaining the same PostgreSQL database.
strict_refusal restart
