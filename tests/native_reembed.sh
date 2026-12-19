#!/usr/bin/env bash
# Rehearse on a restore in a private disposable cluster. No caller database or model.
set -euo pipefail
cd "$(dirname "$0")/.."
cli=$PWD/native/build/prospecta-cli
work=$(mktemp -d)
cleanup() {
  if [[ -n ${mock:-} ]]; then kill "$mock" 2>/dev/null || true; fi
  if [[ -n ${pg:-} ]]; then docker rm -fv "$pg" >/dev/null; fi
  rm -r -- "$work"
}
trap cleanup EXIT
pg=$(docker run -d -p 127.0.0.1::5432 -e POSTGRES_HOST_AUTH_METHOD=trust pgvector/pgvector:pg16)
port=$(docker port "$pg" 5432/tcp)
original=postgresql://postgres@$port/postgres
url=postgresql://postgres@$port/rehearsal
for i in {1..60}; do pg_isready -d "$original" >/dev/null && break; sleep 1; done
sql() { psql -XAt -v ON_ERROR_STOP=1 -d "$url" -c "$1"; }
expect() {
  local wanted=$1 rc=0; shift
  "$@" >"$work/out" 2>"$work/err" || rc=$?
  if [[ $rc != "$wanted" ]]; then tail -4 "$work/err"; echo "expected $wanted, got $rc"; exit 1; fi
}
env -i DATABASE_URL="$original" "$cli" --bank old init --no-substrate --embedding-dim 3
psql -Xq -d "$original" -v ON_ERROR_STOP=1 <<'SQL'
CREATE DATABASE rehearsal;
INSERT INTO documents(id,bank_id,source,content_hash,original_text,tags,document_metadata,created_on,person,source_kind)
 SELECT lpad(n::text,32,'0')::uuid,'old','file-'||n,'hash-'||n,
 'copper 🌙 '||n||E'\n\n'||repeat('amber '||n||E'\n\n',n*90),'{note}','{"project":"garden"}',date '2025-01-02','fixture','guide'
 FROM generate_series(1,5) n;
INSERT INTO memory_items(bank_id,document_id,content,original_chunk,embedding,kind)
 SELECT 'old',id,'Legacy question','body','[1,0,0]','question' FROM documents;
INSERT INTO note_accounting(bank_id,document_id,used,verification_status)
 SELECT 'old',id,4,'verified' FROM documents WHERE source='file-1';
SQL
env -i PATH="$PATH" DATABASE_URL="$original" "$cli" backup "$work/source.sql"
env -i PATH="$PATH" DATABASE_URL="$url" "$cli" restore "$work/source.sql"
cat > "$work/embed" <<'SH'
#!/usr/bin/env bash
while IFS= read -r line && [[ $line != $'\r' ]]; do
  if [[ $line == Content-Length:* ]]; then len=${line#*: }; fi
done
LC_ALL=C read -r -N "${len%$'\r'}" body || exit 1
jq '.input | length' <<<"$body" >> "$WORK/sizes"
if [[ -e $WORK/pause ]]; then
  touch "$WORK/waiting"
  for i in {1..200}; do [[ ! -e $WORK/pause ]] && break; sleep .05; done
fi
if [[ -e $WORK/fail ]] || [[ -e $WORK/once ]]; then
  rm -f "$WORK/once"
  out='{}'
else
  out=$(jq -c '{model:.model,data:[.input|to_entries[]|{index:.key,embedding:[1,0,0,0]}]}' <<<"$body")
fi
printf 'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' "${#out}" "$out"
SH
chmod +x "$work/embed"
WORK="$work" socat -d -d TCP4-LISTEN:0,bind=127.0.0.1,fork EXEC:"$work/embed" 2>"$work/log" & mock=$!
for i in {1..50}; do grep -q 'listening on' "$work/log" && break; sleep .1; done
endpoint=$(awk '/listening on/ {print $NF; exit}' "$work/log")
[[ $endpoint == 127.0.0.1:* ]]
run() { env -i PATH="$PATH" DATABASE_URL="$url" PROSPECTA_EMBED_BASE_URL="http://$endpoint/v1" PROSPECTA_EMBED_MODEL=fixture "$cli" "$@"; }
migrate() { run migrate-bank --source-bank old --embedding-dim 4 --batch-size 3 --confirm-backup "$@"; }
snapshot() {
  for t in documents banks memory_items note_accounting; do
    sql "SELECT to_jsonb(x) FROM $t x WHERE bank_id='old' ORDER BY 1"
  done
}
snapshot > "$work/before"
expect 4 run migrate-bank --source-bank old --embedding-dim 4
expect 4 migrate --target-bank old
expect 3 migrate --embed-model wrong
[[ ! -e $work/sizes ]]
touch "$work/once"
expect 5 migrate --max-documents 2
jq -e '.documents_migrated==2 and .remaining==3 and .embed_retries==1 and (.verified|not)' "$work/out"
touch "$work/fail"
expect 4 migrate --retries 0
rm "$work/fail"
[[ $(sql "SELECT count(*) FROM documents WHERE bank_id='old-v2'") == 2 ]]
migrate | jq -e '.verified and .documents_already_done==2 and .documents_migrated==3'
[[ $(sort -nr "$work/sizes" | head -1) == 3 ]]
requests=$(wc -l < "$work/sizes")
migrate | jq -e '.verified and .documents_already_done==5 and .documents_migrated==0 and .embed_batches==0'
env -i DATABASE_URL="$url" "$cli" migrate-bank --source-bank old --embedding-dim 4 --verify-only --embed-model fixture | jq -e .verified
[[ $(wc -l < "$work/sizes") == "$requests" ]]
[[ $(sql "SELECT count(*) FROM memory_items i JOIN documents d ON i.document_id=d.id WHERE i.bank_id='old-v2' AND (kind<>'chunk' OR vector_dims(embedding)<>4 OR substring(original_text FROM char_start+1 FOR char_end-char_start)<>original_chunk)") == 0 ]]
[[ $(sql "SELECT used FROM note_accounting WHERE bank_id='old-v2'") == 4 ]]
[[ $(sql "SELECT count(*) FROM banks WHERE bank_id='old-v2' AND channel_config->0->>'name'='hybrid_chunk' AND recall_config->'rerank'->>'stage'='cross_encoder'") == 1 ]]
run --bank old-v2 search --local copper --json | jq -e '.results[0].results|length>0'
snapshot > "$work/after"
cmp "$work/before" "$work/after"
[[ $(psql -XAt -d "$original" -c 'SELECT count(*) FROM banks') == 1 ]]
# A wrong model with the right dimension is still incompatible.
run create-bank --local --id incompatible --embedding-dim 4 --embedding-model-id other
requests=$(wc -l < "$work/sizes")
expect 3 migrate --target-bank incompatible
[[ $(wc -l < "$work/sizes") == "$requests" ]]
# A failed chunk INSERT must roll back its parent; replay only committed rows.
sql "ALTER TABLE memory_items ADD CONSTRAINT reject_copy CHECK (bank_id<>'blocked') NOT VALID"
expect 2 migrate --target-bank blocked
[[ $(sql "SELECT count(*) FROM documents WHERE bank_id='blocked'") == 0 ]]
sql 'ALTER TABLE memory_items DROP CONSTRAINT reject_copy'
migrate --target-bank blocked | jq -e '.verified and .documents_migrated==5'
# Mutate a disposable source while its first embedding is in flight.
touch "$work/pause"
migrate --target-bank race --max-documents 1 >"$work/race" 2>&1 & job=$!
for i in {1..120}; do [[ -e $work/waiting ]] && break; sleep .05; done
[[ -e $work/waiting ]]
sql "UPDATE documents SET visibility_scope='confined' WHERE bank_id='old' AND source='file-1'"
rm "$work/pause"
rc=0; wait "$job" || rc=$?
[[ $rc == 3 ]]
[[ $(sql "SELECT count(*) FROM documents WHERE bank_id='race'") == 0 ]]
requests=$(wc -l < "$work/sizes")
expect 3 migrate --target-bank protected
[[ $(sql "SELECT count(*) FROM banks WHERE bank_id='protected'") == 0 ]]
[[ $(wc -l < "$work/sizes") == "$requests" ]]
sql "UPDATE documents SET visibility_scope='shared' WHERE bank_id='old' AND source='file-1'"
# A marker with a missing chunk is not a receipt.
sql "DELETE FROM memory_items WHERE id=(SELECT id FROM memory_items WHERE bank_id='old-v2' LIMIT 1)"
expect 3 migrate
[[ $(sql "SELECT count(*) FROM documents WHERE bank_id='old-v2'") == 5 ]]
echo 'native migration: restored rehearsal, staging, retry, verification and source isolation passed'
