#!/usr/bin/env bash
# Local filesystem → compiled client → standalone engine → disposable PostgreSQL.
set -euo pipefail
cd "$(dirname "$0")/.."
cli=$PWD/native/build/prospecta-cli
if [[ ! -x $cli ]]; then bash scripts/build_cli.sh; fi
work=$(mktemp -d)
cleanup() {
  if [[ -n ${mock:-} ]]; then kill "$mock" 2>/dev/null || true; fi
  if [[ -n ${pg:-} ]]; then docker rm -fv "$pg" >/dev/null; fi
  rm -r -- "$work"
}
trap cleanup EXIT
pg=$(docker run -d -p 127.0.0.1::5432 -e POSTGRES_HOST_AUTH_METHOD=trust pgvector/pgvector:pg16)
port=$(docker port "$pg" 5432/tcp)
url="postgresql://postgres@${port}/postgres"
for i in {1..60}; do
  if pg_isready -d "$url" >/dev/null; then break; fi
  sleep 1
done
sql() { psql -XAt -v ON_ERROR_STOP=1 -d "$url" -c "$1"; }
run() { env -i PATH="$PATH" DATABASE_URL="$url" "$cli" --bank trial "$@"; }
run migrate --json | jq -e .ok
sql "INSERT INTO banks(bank_id,embedding_dim) VALUES ('trial',3)"
root=$work/docs
mkdir -p "$root/guides" "$root/.git"
printf '# Intro\nhello\n' > "$root/intro.md"
printf 'Café\r\n' > "$root/guides/setup.txt"
printf 'ignored.md\n' > "$root/.memoryignore"
touch "$root/.git/hidden.md" "$root/ignored.md"
ln -s "$root/intro.md" "$root/link.md"
sync_docs() { run sync-docs "$root" --source-prefix /repo/docs/ --tags docs,sync --json "$@"; }
sync_docs --dry-run | jq -e '.files_scanned==2 and .created==2 and .items[0].status=="would_create"'
[[ $(sql 'SELECT count(*) FROM doc_heads') == 0 ]]
sync_docs | jq -e '.created==2 and .errors==0 and [.items[].source]==["repo/docs/guides/setup.txt","repo/docs/intro.md"]'
sync_docs --ext 'md, .TXT' | jq -e '.unchanged==2 and .created==0 and .updated==0'
printf '# Intro\nhello v2\n' > "$root/intro.md"
sync_docs --dry-run | jq -e '.updated==1 and .items[1].status=="would_update"'
[[ $(sql 'SELECT max(head_rev) FROM doc_heads') == 1 ]]
sync_docs --author fixture --message revised | jq -e '.updated==1 and .unchanged==1 and .items[1].rev==2'
[[ $(sql "SELECT author||':'||message FROM document_revisions WHERE rev=2") == fixture:revised ]]
[[ $(sql "SELECT original_text FROM documents WHERE source='repo/docs/intro.md'") == $'# Intro\nhello v2' ]]
[[ $(sql "SELECT encode(convert_to(original_text,'utf8'),'hex') FROM documents WHERE source LIKE '%setup.txt'") == 436166c3a90d0a ]]
[[ $(sql 'SELECT count(*) FROM document_revisions') == 3 ]]
[[ $(sql "SELECT count(*) FROM document_revisions WHERE rev=1 AND reverse_delta<>''") == 1 ]]
printf '\0' > "$root/blob.bin"; printf '\377' > "$root/bad.txt"
sync_docs --ext '*' | jq -e '.skipped==2 and .unchanged==2'
run sync-docs "$root/intro.md" --tags edited --source-prefix repo/docs --json | jq -e '.updated==1'
[[ $(sql "SELECT tags[1] FROM doc_heads WHERE source='repo/docs/intro.md'") == edited ]]

# A real loopback HTTP exchange, no external provider or API key.
cat > "$work/embedding" <<'SH'
#!/usr/bin/env bash
while IFS= read -r line && [[ $line != $'\r' ]]; do
  if [[ $line == Content-Length:* ]]; then len=${line#*: }; fi
done
LC_ALL=C read -r -N "${len%$'\r'}" payload || exit 1
body='{"model":"fixture","data":[{"index":0,"embedding":[1,0,0]}]}'
printf 'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' "${#body}" "$body"
SH
chmod +x "$work/embedding"
socat -d -d TCP4-LISTEN:0,bind=127.0.0.1,fork EXEC:"$work/embedding" 2>"$work/log" & mock=$!
for i in {1..50}; do grep -q 'listening on' "$work/log" && break; sleep .1; done
endpoint=$(awk '/listening on/ {print $NF; exit}' "$work/log")
[[ $endpoint == 127.0.0.1:* ]]
index() { env -i PATH="$PATH" DATABASE_URL="$url" PROSPECTA_EMBED_BASE_URL="http://$endpoint/v1" \
  PROSPECTA_EMBED_MODEL=fixture "$cli" --bank trial index "$root" --source-prefix files --json; }
index | jq -e '.documents_added==1 and .errors==0'
index | jq -e '.files_unchanged==1 and .errors==0'
[[ $(sql "SELECT count(*) FROM memory_items m JOIN documents d ON m.document_id=d.id WHERE d.source='files/intro.md'") == 1 ]]
echo 'native files: sync, preview, revision history, isolation, indexing and replay passed'
