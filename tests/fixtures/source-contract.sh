# Sourced by native_archive_dream.sh in its disposable restore only.
[[ ${BASH_SOURCE[0]} != "$0" && $url == postgresql://postgres@127.0.0.1:*/rehearsal ]] || exit 2
sql "CREATE SCHEMA host_app;
 CREATE TABLE host_app.records(kind text,record_id text,revision text,title text,text text,
   person text,project text,created_date date,audience_key text,deleted_at timestamptz);
 INSERT INTO host_app.records VALUES ('entry','a','r:01','Heading','Copper beacon',NULL,'garden',NULL,'red',NULL)" >/dev/null
start "$current" PROSPECTA_SCHEMA=isolated PROSPECTA_BANK=isolated_trial PROSPECTA_SOURCE_SCHEMA=host_app PROSPECTA_SOURCE_VIEWS=records
one='{"kind":"entry","record_id":"a"}'
batch=$(jq -cn --argjson r "$one" '{references:[$r,$r,{kind:"entry",record_id:"missing"}]}')
get 'coverage?kind=empty' | jq -e '.outcome=="empty" and .coverage[0].live==0' >/dev/null
post reconcile "$batch" | jq -e '.outcome=="complete" and .indexed==1 and .unchanged==1 and .absent==1 and .unreadable==[]' >/dev/null
post reconcile "$(jq -c '.references+=[{}]' <<<"$batch")" | jq -e '.outcome=="partial" and .unchanged==2 and (.unreadable|length)==1' >/dev/null
get 'coverage?kind=entry' | jq -e '.outcome=="reported" and .coverage[0].indexed==1' >/dev/null
anchor=$(sql "SELECT document_id FROM isolated.source_refs WHERE record_id='a'")
# Unreadable source, not an empty source. Preserve the anchor and chunks.
sql 'ALTER TABLE host_app.records RENAME TO offline' >/dev/null
post reconcile "$batch" | jq -e '.outcome=="unavailable" and .removed==0 and .absent==0 and (.unreadable|length)==3' >/dev/null
[[ $(sql "SELECT count(*) FROM isolated.memory_items WHERE document_id='$anchor'") == 1 ]]
sql 'ALTER TABLE host_app.offline RENAME TO records' >/dev/null
sql "UPDATE host_app.records SET revision='r:00',audience_key='blue'" >/dev/null
get 'coverage?kind=entry' | jq -e '.coverage[0].stale==[{record_id:"a",revision:"r:00",indexed_revision:"r:01"}]' >/dev/null
post index "$one" | jq -e '.status=="indexed" and .revision=="r:00"' >/dev/null
[[ $(sql "SELECT count(*) FROM isolated.source_refs WHERE audience_key='blue' AND document_id<>'$anchor'") == 1 ]]
# A broken anchor cannot justify unchanged, coverage or an explicit deletion.
sql "UPDATE isolated.documents SET source='wrong' WHERE source='entry:a'" >/dev/null
post index "$one" 409 >/dev/null
post remove "$one" 409 >/dev/null
[[ $(curl -q --noproxy '*' -sS --max-time 10 -o "$work/result" -w '%{http_code}' "http://$addr/coverage?kind=entry") == 409 ]]
[[ $(sql 'SELECT count(*) FROM isolated.source_refs') == 1 ]]
sql "UPDATE isolated.documents SET source='entry:a' WHERE source='wrong'; UPDATE host_app.records SET deleted_at=now()" >/dev/null
post index "$one" | jq -e '.status=="removed" and .revision=="r:00"' >/dev/null
post remove "$one" | jq -e '.status=="absent"' >/dev/null
post index '{"kind":"empty","reindex":true}' | jq -e '.outcome=="empty"' >/dev/null
echo 'sources: partial batches, unreadable host, opaque revision, binding refusal and confirmed removal passed'

# Real parallel fan-out must bind the same chunks as serial indexing. Keep a
# same-term control for each audience and a separate project in the same bank.
sql "INSERT INTO host_app.records(kind,record_id,revision,text,project,audience_key) VALUES
    ('scope','r','1','Lantern orchard','garden','red'),
    ('scope','b','1','Lantern river','garden','blue'),
    ('scope','blank','1','Lantern field','garden',''),
    ('scope','other','1','Lantern station','rail','red')" >/dev/null
for n in 1 8; do
    post banks "{\"bank_id\":\"source-$n\",\"embedding_dim\":3}" >/dev/null
    start "$current" PROSPECTA_SCHEMA=isolated PROSPECTA_BANK="source-$n" PROSPECTA_SOURCE_SCHEMA=host_app PROSPECTA_SOURCE_VIEWS=records
    post index "{\"kind\":\"scope\",\"reindex\":true,\"concurrency\":$n}" |
        jq -e '.outcome=="complete" and .indexed==4' >/dev/null
    sql "SELECT r.record_id,r.revision,r.audience_key,r.project,m.ordinal,m.original_chunk
         FROM isolated.source_refs r JOIN isolated.memory_items m USING (document_id)
         WHERE r.bank_id='source-$n' ORDER BY r.record_id,m.ordinal" >"$work/source-$n"
done
[[ $(wc -l <"$work/source-1") == 4 ]]
cmp "$work/source-1" "$work/source-8"
visible_ids() {
    post lookup "$(jq -c '.questions=["lantern"]' <<<"$1")" | jq -ec '[.results[0].results[].record_id]|sort'
}
[[ $(visible_ids '{}') == '["b","blank","other","r"]' ]]
[[ $(visible_ids '{"allowed_audience_keys":["red"],"allowed_projects":["garden"]}') == '["r"]' ]]
[[ $(visible_ids '{"allowed_audience_keys":["red",""]}') == '["blank","other","r"]' ]]
[[ $(visible_ids '{"allowed_audience_keys":[]}') == '[]' ]]
echo 'sources: serial and parallel projections match; audience, blank key, empty list and project intersection passed'
