#!/usr/bin/env bash
# Only disposable databases; never use the caller's configured provider or bank.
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
url=postgresql://postgres@$port/postgres
for i in {1..60}; do pg_isready -d "$url" >/dev/null && break; sleep 1; done
sql() { psql -XAt -v ON_ERROR_STOP=1 -d "$url" -c "$1"; }
sql 'CREATE DATABASE fixture'
psql -Xq -v ON_ERROR_STOP=1 -d "${url%/*}/fixture" -f tests/fixtures/hindsight.sql -f tests/fixtures/hindsight-data.sql
run() { env -i PATH="$PATH" DATABASE_URL="$url" PROSPECTA_HINDSIGHT_URL="postgresql://fixture_reader@$port/fixture" "$@"; }
expect() {
  local expected=$1 rc=0; shift
  "$@" >"$work/result" || rc=$?
  [[ $rc == "$expected" ]] || { echo "expected $expected, got $rc" >&2; exit 1; }
}
run "$cli" migrate --json | jq -e .ok
expect 1 run "$cli" import hindsight --source-model fixture
expect 1 run "$cli" import hindsight --all-banks --batch 0 --source-model fixture
expect 1 run "$cli" import hindsight --all-banks
expect 2 run "$cli" --schema absent --bank unexpected import hindsight --hindsight-bank alpha --source-model fixture
[[ $(sql "SELECT to_regclass('imported_records') IS NULL") == t ]]
[[ $(sql 'SELECT count(*) FROM banks') == 0 ]]
expect 3 run "$cli" --bank alpha import hindsight --hindsight-bank alpha --batch 100 --source-model fixture --json
jq -e '.[0] | (.tables|length)==22 and (.failures|length)==6 and .embeddings.carried==144 and
 .tables.memory_links.imported==2400 and .tables.entity_cooccurrences.imported==29 and
 .tables.unit_entities.imported==150 and .tables.file_storage.imported==6 and .tables.webhooks.not_carried==1 and
 (.tables|all(.total>0 and .total==.imported+.skipped_duplicate+.failed+.not_carried))' "$work/result"
[[ $(sql "SELECT count(*) FROM imported_records WHERE data::text LIKE '%excluded-marker%' OR data->>'bank_id'='beta'") == 0 ]]
[[ $(sql "SELECT count(*) FROM documents WHERE tags @> ARRAY['hindsight','fact_type:observation','light','entity:entity-5'] AND document_metadata->'hindsight_entities'='[\"Entity 5\"]'::jsonb AND created_at='2025-01-06' AND updated_at='2025-09-01'") == 1 ]]
[[ $(sql "SELECT count(*) FROM memory_items WHERE kind='chunk' AND ordinal=0 AND char_start=0 AND char_end=length(content) AND original_chunk=content AND embedding='[0.25,0.5,0.75]'::vector") == 144 ]]
# Force fallback from provider batches to individual texts.
cat >"$work/embed" <<'SH'
#!/usr/bin/env bash
while IFS= read -r line && [[ $line != $'\r' ]]; do
  if [[ $line == Content-Length:* ]]; then len=${line#*: }; fi
done
LC_ALL=C read -r -N "${len%$'\r'}" payload || exit 1
body=$(jq -c 'if (.input|length)>1 then {} else {model:.model,data:[{index:0,embedding:[range(.dimensions)|1]}]} end' <<<"$payload")
printf 'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' "${#body}" "$body"
SH
chmod +x "$work/embed"
socat -d -d TCP4-LISTEN:0,bind=127.0.0.1,fork EXEC:"$work/embed" 2>"$work/log" & mock=$!
for i in {1..50}; do grep -q 'listening on' "$work/log" && break; sleep .1; done
endpoint=$(awk '/listening on/ {print $NF; exit}' "$work/log")
[[ $endpoint == 127.0.0.1:* ]]
cli_embed() { run PROSPECTA_EMBED_MODEL=fixture PROSPECTA_EMBED_BASE_URL="http://$endpoint/v1" "$cli" "$@"; }
cli_embed import hindsight --all-banks --source-model fixture --reembed --json >"$work/result"
jq -e 'length==2 and .[0].embeddings.re_embedded==6 and .[0].tables.memory_units.skipped_duplicate==144 and .[1].tables.memory_units.imported==40' "$work/result"
run "$cli" import hindsight --all-banks --source-model fixture --json | jq -e 'all(.tables|all(.imported==0 and .failed==0))'
cli_embed --bank alpha search --local 'Copper beacon' --json | jq -e '.results[0].results|any(.source|startswith("hindsight:"))'
run "$cli" create-bank --local --id other --embedding-dim 4 --embedding-model-id fixture
cli_embed --bank other import hindsight --hindsight-bank beta --source-model old --reembed --batch 16 --json |
  jq -e '.[0].embeddings=={"carried":0,"re_embedded":40}'
# A bank mapping cannot be reused for a different source, and equal width
# alone is not authorization to carry a vector into another named space.
expect 2 run "$cli" --bank alpha import hindsight --hindsight-bank beta --source-model fixture
expect 1 run "$cli" --bank alpha import hindsight --hindsight-bank alpha --source-model unrelated
[[ $(sql "SELECT count(*) FROM documents WHERE bank_id='alpha'") == 150 ]]
# A single bad chunk must roll back its document and leave healthy siblings.
run "$cli" create-bank --local --id retry --embedding-dim 3 --embedding-model-id fixture
sql "ALTER TABLE memory_items ADD CONSTRAINT stop_one CHECK (bank_id<>'retry' OR created_at<>'2025-01-06') NOT VALID"
expect 3 cli_embed --bank retry import hindsight --hindsight-bank beta --batch 16 --source-model fixture --reembed --json
jq -e '.[0].tables.memory_units | .failed==1 and .imported==39' "$work/result"
[[ $(sql "SELECT count(*) FROM documents WHERE bank_id='retry'") == 39 ]]
sql 'ALTER TABLE memory_items DROP CONSTRAINT stop_one'
cli_embed --bank retry import hindsight --hindsight-bank beta --source-model fixture --reembed --json |
  jq -e '.[0].tables.memory_units | .imported==1 and .skipped_duplicate==39'
[[ $(sql "SELECT count(*) FROM documents d JOIN memory_items m ON m.document_id=d.id WHERE d.bank_id='retry'") == 40 ]]
# Concurrent attempts to bind a fresh target cannot combine two source banks.
run "$cli" create-bank --local --id race --embedding-dim 3 --embedding-model-id fixture
cli_embed --bank race import hindsight --hindsight-bank alpha --source-model fixture --reembed --json >"$work/a" & first=$!
cli_embed --bank race import hindsight --hindsight-bank beta --source-model fixture --reembed --json >"$work/b" & second=$!
a=0; b=0; wait "$first" || a=$?; wait "$second" || b=$?
[[ $a:$b == 0:2 || $a:$b == 2:0 ]]
[[ $(sql "SELECT count(DISTINCT document_metadata->'hindsight'->>'bank_id') FROM documents WHERE bank_id='race'") == 1 ]]
echo 'native import: all tables, no write access to source, concurrent binding, recovery, replay and retrieval passed'
