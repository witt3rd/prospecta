#!/usr/bin/env bash
# Local filesystem → compiled client → standalone engine → disposable PostgreSQL.
set -euo pipefail
cd "$(dirname "$0")/.."
cli=$PWD/native/build/prospecta-cli
if [[ ! -x $cli ]]; then bash scripts/build_cli.sh; fi
work=$(mktemp -d)
cleanup() {
  if [[ -n ${watcher:-} ]]; then kill "$watcher" 2>/dev/null || true; wait "$watcher" || true; fi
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
# Full catalog coverage in both public and isolated schemas, including replay.
for scope in public new_scope; do
  opts=(); if [[ $scope != public ]]; then opts=(--schema "$scope"); fi
  run "${opts[@]}" migrate --json | jq -e '.ok and .applied==[range(1;30)] and .skipped==[] and .schema_version==29'
  run "${opts[@]}" migrate --json | jq -e '.ok and .applied==[] and .skipped==[range(1;30)] and .schema_version==29'
done
env -i PATH="$PATH" DATABASE_URL="$url" PROSPECTA_SCHEMA=new_scope "$cli" migrate --json |
    jq -e '.applied==[] and .skipped==[range(1;30)] and .schema_version==29'
for scope in public new_scope; do
  [[ $(sql "SELECT count(*) FROM $scope.prospecta_schema_version") == 29 ]]
  # PostgreSQL must resolve both partial uniqueness rules from 0023. An
  # unscoped digest constraint would prevent independently authored copies.
  sql "EXPLAIN INSERT INTO $scope.documents DEFAULT VALUES
         ON CONFLICT (bank_id,content_hash) WHERE versioned=false DO NOTHING;
       EXPLAIN INSERT INTO $scope.documents DEFAULT VALUES
         ON CONFLICT (bank_id,source) WHERE versioned=true DO NOTHING" >/dev/null
  # Resolve migration 0024 objects in each schema, not via search_path fallback.
  sql "SELECT r.source_key, e.standing, e.provenance_refs, l.visibility_scope,
              h.overlay_of_bank_id, h.overlay_of_path, h.promotion_attestation, w.watermark_seq
       FROM $scope.retracted_sources r, $scope.memory_entities e, $scope.entity_links l,
            $scope.doc_heads h, $scope.dream_watermarks w WHERE false" >/dev/null
done
expect_exit() {
    local expected=$1 rc=0
    shift
    "$@" >"$work/out" 2>&1 || rc=$?
    if [[ $rc != "$expected" ]]; then echo "expected $expected, got $rc" >&2; exit 1; fi
}
run create-bank --local --id trial --embedding-dim 3 --json | jq -e '.outcome=="created" and .bank.profile=="task_domain"'
run create-bank --local --id trial --embedding-dim 3 --profile staging | grep -F 'profile=task_domain'
expect_exit 3 run create-bank --local --id trial --embedding-dim 3 --embedding-model-id fixture
grep -q model_mismatch "$work/out"
run create-bank --local --id other --embedding-dim 3 --profile staging --profile-config '{"window":7}' --json |
    jq -e '.bank.profile_config.window == 7'
sql "SELECT json_build_array(channel_config,recall_config,link_config) FROM banks WHERE bank_id='trial'" |
    jq -e '. == [[{"name":"hybrid_chunk","enabled":true,"weight":1,"params":{}}],{"rerank":{"enabled":true,"stage":"cross_encoder"}},{}]'
expect_exit 3 run create-bank --local --id trial --embedding-dim 8
run set-profile --local --profile-config '{"recall_allowed":false}' | jq -e '.outcome=="updated" and .profile=="task_domain"'
bank_version=$(sql "SELECT xmin::text FROM banks WHERE bank_id='trial'")
run set-profile --local --profile-config '{"recall_allowed":false}' | jq -e '.outcome=="unchanged"'
[[ $(sql "SELECT xmin::text FROM banks WHERE bank_id='trial'") == "$bank_version" ]]
run set-profile --local --profile lived_experience | jq -e '.profile_config.recall_allowed==false and .effective_profile_config.recall_allowed==false'
run set-profile --local --profile task_domain --profile-config '{}' | jq -e '.effective_profile_config.recall_allowed==true'
expect_exit 3 run --bank missing stats --local --bank-only
expect_exit 4 run --bank '' stats --local --bank-only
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
install -m755 tests/fixtures/provider.sh "$work/embedding"
FIXTURE_DB="$url" socat -d -d TCP4-LISTEN:0,bind=127.0.0.1,fork EXEC:"$work/embedding" 2>"$work/log" & mock=$!
for i in {1..50}; do grep -q 'listening on' "$work/log" && break; sleep .1; done
endpoint=$(awk '/listening on/ {print $NF; exit}' "$work/log")
[[ $endpoint == 127.0.0.1:* ]]
index() { env -i PATH="$PATH" DATABASE_URL="$url" PROSPECTA_EMBED_BASE_URL="http://$endpoint/v1" \
  PROSPECTA_EMBED_MODEL=fixture "$cli" --bank trial index "$root" --source-prefix files --json; }
index | jq -e '.documents_added==1 and .errors==0'
index | jq -e '.files_unchanged==1 and .errors==0'
[[ $(sql "SELECT count(*) FROM memory_items m JOIN documents d ON m.document_id=d.id WHERE d.source='files/intro.md'") == 1 ]]
id=$(sql "SELECT id FROM documents WHERE source='files/intro.md'")
expect_exit 3 run --bank other feedback --local --document-id "$id" --signal used
expect_exit 4 run feedback --local --document-id "$id" --signal used --context '[]'
# The ledger and projection must both roll back when the projection fails.
sql 'ALTER TABLE note_accounting ADD CONSTRAINT reject_projection CHECK (false)'
expect_exit 2 run feedback --local --document-id "$id" --signal used
[[ $(sql 'SELECT count(*) FROM recall_feedback') == 0 ]]
[[ $(sql 'SELECT count(*) FROM note_accounting') == 0 ]]
sql 'ALTER TABLE note_accounting DROP CONSTRAINT reject_projection'
# A trigger returning NULL silently skips a row. Even though PostgreSQL
# reports a successful statement, never leave an event without a projection.
sql 'CREATE FUNCTION skip_row() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NULL; END $$'
for table in note_accounting recall_feedback; do
    sql "CREATE TRIGGER skip_write BEFORE INSERT ON $table FOR EACH ROW EXECUTE FUNCTION skip_row()"
    expect_exit 2 run feedback --local --document-id "$id" --signal used
    grep -q inconsistent "$work/out"
    sql "DROP TRIGGER skip_write ON $table"
    [[ $(sql 'SELECT count(*) FROM recall_feedback') == 0 && $(sql 'SELECT count(*) FROM note_accounting') == 0 ]]
done
sql 'CREATE FUNCTION reject_event() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION $m$fixture$m$; END $$;
     CREATE CONSTRAINT TRIGGER defer_event AFTER INSERT ON recall_feedback DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION reject_event()'
expect_exit 2 run feedback --local --document-id "$id" --signal recalled
grep -q commit_unconfirmed "$work/out"
[[ $(sql 'SELECT count(*) FROM recall_feedback') == 0 && $(sql 'SELECT count(*) FROM note_accounting') == 0 ]]
sql 'DROP TRIGGER defer_event ON recall_feedback'
for signal in considered recalled used verified unverified superseded harmful; do
    run feedback --local --document-id "$id" --signal "$signal" --context '{"reason":"fixture"}' --json |
        jq -e --arg id "$id" --arg signal "$signal" '.status=="ok" and .outcome=="recorded" and .signal==$signal and .accounting.document_id==$id and
            .accounting.verification_status==(if (["considered","recalled","used"] | index($signal)) then "unverified" else $signal end)'
done
[[ $(sql "SELECT count(*) FROM recall_feedback WHERE context->>'reason'='fixture'") == 7 ]]
run stats --local --json | jq -e '.counters.banks==2 and (.counters|length)==6 and (has("accounting")|not)'
documents=$(sql "SELECT count(*) FROM documents WHERE bank_id='trial'")
run stats --local --accounting --bank-only --json | jq -e --argjson docs "$documents" '.bank=="trial" and .bank_only and .profile=="task_domain" and
    .counters.banks==1 and .counters.documents==$docs and .counters.memory_items==1 and .accounting.notes_tracked==1 and
    [.accounting.considered,.accounting.recalled,.accounting.used,.accounting.harmful]==[1,1,1,1] and
    .accounting.review_candidates[0].reasons==["harmful_feedback"]'
run --bank other stats --local --bank-only --accounting --json | jq -e '.counters.documents==0 and .accounting.notes_tracked==0 and .profile=="staging"'
run --bank other stats --local --accounting --json | jq -e '.accounting.notes_tracked==1 and .bank_only==false'
run stats --local --bank-only --accounting > "$work/report"
grep -q 'files/intro.md' "$work/report"
grep -q 'harmful_feedback' "$work/report"
with_embed() { env -i PATH="$PATH" DATABASE_URL="$url" PROSPECTA_EMBED_BASE_URL="http://$endpoint/v1" \
    PROSPECTA_EMBED_MODEL=fixture "$cli" --bank trial "$@"; }
with_embed health --json | jq -e '.ok and .bank_ready and .bank_dim==3 and .embed_dim==3'
with_embed health | grep -Fq 'bank trial ready'
with_embed --bank missing health --json | jq -e '.ok and .database_ok and .embedder_ok and (.bank_ready|not) and .bank_dim==null and .embed_dim==3'
with_embed --bank missing health | grep -Fq 'bank missing unprovisioned'
# The same bank, local database and embedder work, but a failed HTTP command
# must never fall through to them. A closed loopback port is not a service.
expect_exit 2 with_embed --service-url=http://127.0.0.1:1 -- retain 'Must not persist' --source no-fallback
[[ $(sql "SELECT count(*) FROM documents WHERE bank_id='trial' AND source='no-fallback'") == 0 ]]
run create-bank --local --id mismatch --embedding-dim 4
expect_exit 1 with_embed --bank mismatch health --json
jq -e '.database_ok and .bank_ready==false and .embedder_ok==false and .embed_dim==3 and .bank_dim==4 and (.problems|index("embedding dimension mismatch")!=null)' "$work/out"
with_embed --bank mismatch search --local lantern --json |
    jq -e '.outcome=="incomplete" and .degraded and .semantic_degraded and .reason=="semantic_unavailable"'
printf 'Amber lantern' > "$work/note"
with_embed retain --local "@$work/note" --source lantern --path "$work/copy" --tags amber,light --json |
    jq -e '.status=="created"'
cmp "$work/note" "$work/copy"
with_embed retain --local 'Copper lantern' --source lantern --path "$work/copy" --json | jq -e '.status=="replaced"'
cmp "$work/note" "$work/copy"
with_embed search --local lantern --depth deep --json | jq -e '.results[0].results | any(.source=="lantern" and .content=="Copper lantern")'
expect_exit 3 with_embed --bank other search --local lantern
expect_exit 4 with_embed search --local lantern --stdin </dev/null
printf '%s' '--help' | with_embed search --local --stdin --json | jq -e '.results[0].question=="--help"'
# Score a real paired retrieval. A lexical match ranks intro first; the
# cross-encoder fixture deliberately chooses the other source.
printf '## Q1 | example\nIntro\ngold: lantern.md\ngold2: files/intro.md\nanswer: Copper\n' > "$work/questions"
eval_panel() { env -i PATH="$PATH" DATABASE_URL="$url" PROSPECTA_EMBED_BASE_URL="http://$endpoint/v1" \
    PROSPECTA_EMBED_MODEL=fixture PROSPECTA_RERANK_URL="http://$endpoint/rank" \
    PROSPECTA_SYNTH_URL="http://$endpoint/answer" PROSPECTA_SYNTH_MODEL=fixture \
    PROSPECTA_JUDGE_URL="http://$endpoint/${judge_route:-judge}" PROSPECTA_JUDGE_MODEL=fixture \
    "$cli" --bank trial eval "$work/questions" "$@"; }
before=$(sql "SELECT recall_config FROM banks WHERE bank_id='trial'")
eval_panel --ablate --judge --depth deep --json > "$work/panel"
jq -e '.depth=="deep" and .rerank_min_rel==0.05 and .full.summary.gold.hit1==1 and
    .full.summary.by_class.example.n==1 and .full.summary.gold2.hit10==1 and
    .ablations[0].summary.gold.hit1==0 and .ablations[0].earns and
    .synthesis.cited_gold_rate==1 and .synthesis.judged==1 and .synthesis.answer_correct==1 and
    (.provider_calls|any(.provider=="judge" and .reported_cost==0.0005))' "$work/panel"
[[ $(sql "SELECT recall_config FROM banks WHERE bank_id='trial'") == "$before" ]]
expect_exit 3 with_embed --bank other eval "$work/questions"
judge_route=malformed eval_panel --judge --json | jq -e '.synthesis.judged==0 and .synthesis.judge_unavailable==1 and .synthesis.answer_correct_rate==null'
judge_route=revoke expect_exit 2 eval_panel --judge --json
grep -q 'bank policy changed' "$work/out"
[[ $(sql "SELECT profile FROM banks WHERE bank_id='trial'") == staging ]]
sql "UPDATE banks SET profile='task_domain' WHERE bank_id='trial'"
[[ $(sql 'SELECT count(*) FROM recall_events') == 0 ]]
with_embed eval "$work/questions" --ablate --judge --json | jq -e '.ablations[0].earns==null and .synthesis.unavailable==1 and .synthesis.judged==0'
printf '### Q2\nclass: multi\nquestion: What is on\nthe mat?\ngold: intro.md, lantern.md\n' > "$work/questions"
eval_panel --ablate | grep 'depth: standard'
printf '## Q1\nMissing gold\n' > "$work/questions"
expect_exit 4 eval_panel --json
run dream --local --json --no-include-harmful --include-superseded --as-of-date 2026-04-15 \
    --cosine-threshold 0.9 --jaccard-threshold 0.85 --promote-used-min 2 --limit 120 |
    jq -e '.dry_run and .bank_id=="trial" and .summary.applied_total==0'
[[ $(sql 'SELECT count(*) FROM recall_feedback') == 7 ]]
printf '@literal\n--help\n' | with_embed retain --local --stdin --source literal --json | jq -e '.status=="created"'
[[ $(sql "SELECT original_text FROM documents WHERE source='literal'") == $'@literal\n--help' ]]
# Use only fresh databases inside this test's disposable container.
for name in bootstrap restored rollback_target; do sql "CREATE DATABASE $name"; done
admin() {
    local db=$1; shift
    if [[ $1 == psql ]]; then shift; psql -d "${url%/*}/$db" "$@"; return; fi
    env -i PATH="$PATH" DATABASE_URL="${url%/*}/$db" "$@"
}
# Use the same directory reader and transaction as the service, not mock libpq.
mkdir "$work/catalog"
printf 'CREATE TABLE markers(n int);\n' >"$work/catalog/99_first.sql"
printf 'INSERT INTO markers VALUES (1);\n' >"$work/catalog/100_second.sql"
printf 'INVALID;\n' >"$work/catalog/001_ignore.txt"
printf 'SELECT 1/0;\n' >>"$work/catalog/100_second.sql"
rc=0; run migrate --migrations-dir "$work/catalog" --json >"$work/out" || rc=$?
[[ $rc == 1 ]]
jq -e '.ok==false and .error=="sql"' "$work/out" >/dev/null
[[ $(sql "SELECT max(version)=29 AND to_regclass('markers') IS NULL FROM prospecta_schema_version") == t ]]
printf 'INSERT INTO markers VALUES (1);\n' >"$work/catalog/100_second.sql"
run migrate --migrations-dir "$work/catalog" --json | jq -e '.applied==[99,100]'
run migrate --migrations-dir "$work/catalog" --json | jq -e '.applied==[] and .skipped==[99,100]'
[[ $(sql 'SELECT count(*) FROM markers') == 1 ]]
cp "$work/catalog/100_second.sql" "$work/catalog/0100_duplicate.sql"
expect_exit 1 run migrate --migrations-dir "$work/catalog" --json
jq -e '.ok==false' "$work/out" >/dev/null
[[ $(sql 'SELECT count(*) FROM markers') == 1 ]]
# Populated pre-0004 upgrade, and recovery after 0004 committed but before
# its post-commit builder. Assert the entire pending sequence, including 0029.
mkdir "$work/v3"
cp db/migrations/000{1..3}_*.sql "$work/v3/"
for old in 3 4; do
    db="from_v$old"
    sql "CREATE DATABASE $db"
    admin "$db" "$cli" migrate --migrations-dir "$work/v3" --json | jq -e '.applied==[1,2,3]'
    admin "$db" psql -Xq -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO banks(bank_id,embedding_dim) VALUES ('prior',3);
WITH doc AS (INSERT INTO documents(bank_id,source,original_text,content_hash)
  VALUES ('prior','first','beacon','fixture') RETURNING id)
INSERT INTO memory_items(bank_id,document_id,content,original_chunk,metadata,embedding)
  SELECT 'prior',id,'beacon','beacon','{"chunk_index":0,"start_char":0,"end_char":6}','[1,0,0]' FROM doc;
SQL
    if [[ $old == 4 ]]; then
        admin "$db" psql -Xq -1 -v ON_ERROR_STOP=1 -f db/migrations/0004_*.sql \
          -c 'INSERT INTO prospecta_schema_version(version) VALUES (4)'
    fi
    admin "$db" "$cli" migrate --json | jq -e --argjson v "$old" \
        '.applied==[range($v+1;30)] and .skipped==[range(1;$v+1)] and .schema_version==29'
    [[ $(admin "$db" psql -XAtc 'SELECT kind,ordinal,char_end FROM memory_items') == 'chunk|0|6' ]]
    admin "$db" "$cli" migrate --json | jq -e '.applied==[] and .skipped==[range(1;30)]'
done
# Upgrade v19 banks with both empty and manually configured settings. Check
# the original columns (including timestamps) separately from v21 additions.
sql 'CREATE DATABASE upgrade'
mkdir "$work/old"
cp db/migrations/00{01..19}_*.sql "$work/old/"
admin upgrade "$cli" migrate --migrations-dir "$work/old" --json | jq -e '.schema_version == 19'
admin upgrade psql -X -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO banks (bank_id, embedding_dim, channel_config, recall_config, link_config)
SELECT 'sample-'||i, 32,
  CASE WHEN i<=2 THEN '[]' ELSE '[{"name":"hybrid_chunk","enabled":true,"weight":1,"params":{}}]' END::jsonb,
  CASE WHEN i<=2 THEN '{}' ELSE '{"rerank":{"enabled":true,"stage":"cross_encoder","model":"qwen/qwen3-reranker-8b","top_n":10,"min_score":0.15,"timeout_s":2.5,"deduplicate_near_copies":true}}' END::jsonb,
  '{}'::jsonb FROM generate_series(1,4) AS i;
SQL
admin upgrade psql -XAtc 'SELECT to_jsonb(b) FROM banks b ORDER BY bank_id' > "$work/before"
admin upgrade "$cli" migrate --json | jq -e '.applied[0] == 20'
admin upgrade psql -XAtc "SELECT to_jsonb(b)-'profile'-'profile_config' FROM banks b ORDER BY bank_id" > "$work/after"
cmp "$work/before" "$work/after"
[[ $(admin upgrade psql -XAtc "SELECT count(*) FROM banks WHERE profile='task_domain' AND profile_config='{}'::jsonb") == 4 ]]
admin bootstrap "$cli" init --no-substrate --embedding-dim 32
admin bootstrap "$cli" init --no-substrate --embedding-dim 32 > "$work/replayed"
[[ $(grep -c already "$work/replayed") == 2 ]]
expect_exit 4 admin bootstrap "$cli" init --no-substrate --embedding-dim 384
admin bootstrap PROSPECTA_EMBEDDING_DIM=128 "$cli" --bank small init --no-substrate
admin bootstrap "$cli" --bank ordinary init --no-substrate > "$work/default"
grep -q '1536' "$work/default"
[[ $(admin bootstrap psql -XAtc 'SELECT bank_id,embedding_dim FROM banks ORDER BY bank_id') == $'default|32\nordinary|1536\nsmall|128' ]]
admin bootstrap psql -XAtc 'SELECT channel_config, recall_config FROM banks LIMIT 1' | grep -q 'cross_encoder'

# The timeout setting is data, not a preamble directive, in both text columns.
note=$'intro\nSET transaction_timeout = 0;\noutro marker-zebra'
with_embed retain --local "$note" --source tricky
sql "CREATE TABLE sample(payload text); INSERT INTO sample VALUES ('SET transaction_timeout = 0;')"
file="$work/backup with spaces.sql"
expect_exit 2 run --schema tenant backup "$file"
[[ ! -e $file ]]
run backup "$file"
[[ -s $file && $(stat -c %a "$file") == 600 ]]
checksum=$(sha256sum "$file")
expect_exit 2 run backup "$file"
[[ $(sha256sum "$file") == "$checksum" ]]
expect_exit 2 run restore "$file"
admin restored "$cli" restore "$file"
[[ $(admin restored psql -XAtc 'SELECT payload FROM sample') == 'SET transaction_timeout = 0;' ]]
expect_exit 2 admin restored "$cli" restore "$file"
[[ $(admin restored psql -XAtc "SELECT original_text FROM documents WHERE source='tricky'") == "$note" ]]
admin restored PROSPECTA_EMBED_BASE_URL="http://$endpoint/v1" PROSPECTA_EMBED_MODEL=fixture \
    "$cli" --bank trial search --local 'marker zebra' --json | jq -e --arg note "$note" '.results[0].results | any(.content==$note)'
# A late SQL failure rolls back even objects created at the start of the script.
awk '/^-- PostgreSQL database dump complete/ {print "SELECT 1/0;"} {print}' "$file" > "$work/broken.sql"
expect_exit 2 admin rollback_target "$cli" restore "$work/broken.sql"
[[ $(admin rollback_target psql -XAtc "SELECT to_regclass('banks') IS NULL") == t ]]
head -n 20 "$file" > "$work/truncated.sql"
expect_exit 2 admin rollback_target "$cli" restore "$work/truncated.sql"
# No table name conflict: only the explicit empty-target guard prevents this merge.
admin rollback_target psql -XAtc 'CREATE TABLE unrelated(x int)'
expect_exit 2 admin rollback_target "$cli" restore "$file"
[[ $(admin rollback_target psql -XAtc "SELECT to_regclass('banks') IS NULL AND to_regclass('unrelated') IS NOT NULL") == t ]]
# A conflicting file must not block its sibling or damage the original note.
corpus=$work/drift
mkdir "$corpus"
printf 'Copper lantern' > "$corpus/conflict.md"
printf 'first drift' > "$corpus/guide.MD"
printf 'do not read' > "$corpus/ignored.md"
printf 'ignored.md\n' > "$corpus/.memoryignore"
ln -s "$corpus/ignored.md" "$corpus/link.md"
mkdir "$work/outside"
printf 'outside corpus' > "$work/outside/other.md"
ln -s "$work/outside" "$corpus/linked-tree"
expect_exit 2 with_embed sweep "$work/missing" "$corpus" --once --json
jq -se 'length==2 and .[0].scan_failed and .[0].files_unseen==null and
    .[1].files_scanned==2 and .[1].errors==1 and .[1].files_indexed==1 and
    (.[1].error_paths[0].path|endswith("conflict.md"))' "$work/out"
[[ $(sql "SELECT count(*) FROM documents WHERE source='lantern' AND original_text='Copper lantern'") == 1 ]]
rm "$corpus/conflict.md"
with_embed sweep "$corpus" --json | jq -e '.files_indexed==0 and .files_skipped==1 and .errors==0'
printf 'second drift' > "$corpus/guide.MD"
with_embed sweep "$corpus" --json | jq -e '.files_indexed==1 and .files_unseen==0'
rm "$corpus/guide.MD"
with_embed sweep "$corpus" --json | jq -e '.files_scanned==0 and .files_unseen==1 and .files_pruned==0'
[[ $(sql "SELECT count(*) FROM documents WHERE original_text='second drift'") == 1 ]]
[[ $(sql "SELECT count(*) FROM sweep_passes WHERE bank_id='trial'") == 5 ]]
[[ $(sql "SELECT last_pass_files_seen FROM sweeper_state WHERE corpus_path='$corpus'") == 0 ]]
# A failed projection must not leave an orphan pass row.
sql 'ALTER TABLE sweeper_state ADD CONSTRAINT stop_pass CHECK (false) NOT VALID'
expect_exit 2 with_embed sweep "$corpus"
[[ $(sql 'SELECT count(*) FROM sweep_passes') == 5 ]]
sql 'ALTER TABLE sweeper_state DROP CONSTRAINT stop_pass'
# A long-lived client must re-read policy on the next pass.
env -i PATH="$PATH" DATABASE_URL="$url" PROSPECTA_EMBED_BASE_URL="http://$endpoint/v1" \
    PROSPECTA_EMBED_MODEL=fixture "$cli" --bank trial sweep "$corpus" --watch --interval 0.1 --json > "$work/watch" &
watcher=$!
for i in {1..100}; do [[ -s $work/watch ]] && break; sleep .05; done
[[ -s $work/watch ]]
: > "$corpus/.memoryignore"
for i in {1..100}; do grep -q '"files_indexed":1' "$work/watch" && break; sleep .05; done
grep -q '"files_indexed":1' "$work/watch"
kill "$watcher"; wait "$watcher" || true; watcher=
[[ $(sql "SELECT count(*) FROM documents WHERE original_text='do not read'") == 1 ]]
with_embed retain --local 'hot path still working' --source independent --json | jq -e '.status=="created"'
echo 'native engine: file sync, profiles, accounting, health, retain, search, eval, dream, init, backup, restore and sweep passed'
