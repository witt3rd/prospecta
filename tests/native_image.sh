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
echo "native image: healthy, $count migrations applied and replayed without Python"
