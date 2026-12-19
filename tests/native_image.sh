#!/usr/bin/env bash
# Run after docker build. Entirely disposable: no external DB, exposed port or credentials.
set -euo pipefail
image=${1:?usage: tests/native_image.sh IMAGE}
network=$(docker network create --internal "prospecta-test-$$-$RANDOM")
cleanup() {
    if [[ -n ${web:-} ]]; then docker rm -f "$web" >/dev/null; fi
    if [[ -n ${pg:-} ]]; then docker rm -fv "$pg" >/dev/null; fi
    docker network rm "$network" >/dev/null
}
trap cleanup EXIT
pg=$(docker run -d --network "$network" --network-alias db -e POSTGRES_HOST_AUTH_METHOD=trust pgvector/pgvector:pg16)
for i in {1..60}; do
    if docker exec "$pg" pg_isready -h 127.0.0.1 -U postgres >/dev/null; then break; fi
    sleep 1
done
web=$(docker run -d --network "$network" -e DATABASE_URL=postgresql://postgres@db/postgres \
    -e PROSPECTA_SERVICE_HOST=127.0.0.1 --health-interval=1s "$image")
for i in {1..60}; do
    if [[ $(docker inspect --format '{{.State.Health.Status}}' "$web") == healthy ]]; then break; fi
    sleep 1
done
[[ $(docker inspect --format '{{.State.Health.Status}}' "$web") == healthy ]]
docker exec "$web" bash -ec '
    if command -v python || command -v python3 || command -v pip; then exit 1; fi
    [[ $(id -u) != 0 ]]
    prospecta-serve --check-core
    prospecta-cli --check-core
'
count=$(docker exec "$pg" psql -U postgres -Atc 'SELECT count(*) FROM prospecta_schema_version')
[[ $count == "$(git ls-files 'db/migrations/*.sql' | wc -l)" && $count -gt 0 ]]
docker exec "$web" prospecta-cli migrate --json | jq -e --argjson n "$count" \
    '.ok and (.applied == []) and (.skipped == [range(1; $n+1)])'
docker exec "$web" prospecta-cli create-bank --id trial --embedding-dim 3 --json | jq -e '.bank.bank_id == "trial"'
docker exec "$web" prospecta-cli --bank trial set-profile --profile lived_experience | jq -e '.bank.profile == "lived_experience"'
for text in copper amber; do
    docker exec "$web" bash -ec 'printf %s "$1" > /tmp/guide.md; prospecta-cli --bank trial sync-docs /tmp/guide.md --json' _ "$text" |
        jq -e '.errors == 0 and (.created + .updated == 1)'
done
# Recover the earlier revision over the server API, not via the CLI that wrote it.
docker exec -i "$web" bash -es <<'SH' | jq -e '.doc.rev == 1 and .doc.content == "copper"'
body='{"source":"guide.md","bank":"trial","rev":1}'
exec 3<>/dev/tcp/127.0.0.1/8080
printf 'POST /docs/get HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' "${#body}" "$body" >&3
read -r _ code _ <&3
[[ $code == 200 ]]
while IFS= read -r line <&3 && [[ $line != $'\r' ]]; do :; done
cat <&3
SH
id=$(docker exec "$pg" psql -U postgres -Atc "SELECT document_id FROM doc_heads WHERE bank_id='trial' AND source='guide.md'")
docker exec "$web" prospecta-cli --bank trial feedback --document-id "$id" --signal verified --json |
    jq -e '.accounting.verification_status == "verified"'
docker exec "$web" prospecta-cli --bank trial stats --accounting --json | jq -e '.accounting.by_status.verified == 1'
docker exec "$web" prospecta-cli --bank trial stats --local --bank-only --accounting --json |
    jq -e '.profile == "lived_experience" and .accounting.by_status.verified == 1 and .counters.documents == 1'
docker exec "$web" bash -ec 'printf "## Q01 | simple\nCopper\ngold: guide.md\n## Q02 | multi\nAmber\ngold: guide.md,other.md\n" > /tmp/panel.md; prospecta-cli --bank trial eval /tmp/panel.md --ablate --json' |
    jq -e '.n_questions==2 and .full.summary.abstention.false_abstain==2 and .full.summary.multinote_cover10==0 and .ablations[0].earns==null'
# A versioned bank must not be flattened into ordinary notes, even if
# the operator explicitly opts in. No model or new bank is needed to refuse.
rc=0
docker exec "$web" prospecta-cli migrate-bank --source-bank trial --embed-model fixture --confirm-backup || rc=$?
[[ $rc == 3 ]]
[[ $(docker exec "$pg" psql -U postgres -Atc "SELECT count(*) FROM banks WHERE bank_id='trial-v2'") == 0 ]]
docker exec "$web" mkdir /tmp/empty-corpus
docker exec "$web" prospecta-cli --bank trial sweep /tmp/empty-corpus --once --json |
    jq -e '.files_scanned == 0 and .files_pruned == 0 and .scan_failed == false'
docker exec "$pg" createdb -U postgres fresh_copy
docker exec "$web" prospecta-cli backup /tmp/check.sql
docker exec -e DATABASE_URL=postgresql://postgres@db/fresh_copy "$web" prospecta-cli restore /tmp/check.sql
docker exec -e DATABASE_URL=postgresql://postgres@db/fresh_copy "$web" prospecta-cli --bank trial stats --local --bank-only --accounting --json |
    jq -e '.counters.documents == 1 and .counters.sweep_passes == 1 and .accounting.by_status.verified == 1'
# A minimal source has no optional record or graph tables and no provider.
docker exec "$pg" createdb -U postgres source_copy
docker exec -i "$pg" psql -Xq -v ON_ERROR_STOP=1 -U postgres source_copy <<'SQL'
CREATE EXTENSION vector;
CREATE TABLE banks(bank_id text PRIMARY KEY, mission text);
INSERT INTO banks VALUES ('sample','fixture');
CREATE TABLE memory_units(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),bank_id text,text text,
  embedding vector,tags varchar[],fact_type text,created_at timestamptz,updated_at timestamptz);
INSERT INTO memory_units(bank_id,text,embedding,fact_type,created_at,updated_at)
 VALUES ('sample','Copper light','[1,0,0]','world',now(),now());
SQL
docker exec -e PROSPECTA_HINDSIGHT_URL=postgresql://postgres@db/source_copy "$web" \
    prospecta-cli --bank imported import hindsight --source-model fixture --json |
    jq -e '.[0] | .tables.memory_units.imported==1 and .embeddings.carried==1 and (.missing_tables|length)==20'
echo "native image: healthy, $count migrations replayed, restored and imported without Python"
