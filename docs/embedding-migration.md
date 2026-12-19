# Re-embedding a bank: runbook

A bank's `embedding_dim` is fixed, so a change of embedder (another model, another width) means
a **new bank**, `<bank>-v2`: the notes are re-chunked and embedded again into it. The source
bank is only read, never modified; it keeps serving until you switch the callers' bank id.

**Never run this against a live database before a verified dump, and rehearse on a restored
scratch copy first.**

## 1. Dump and verify

```
pg_dump -Fc -f /path/to/backup/prospecta-$(date +%F).dump "$DATABASE_URL"
pg_restore --list /path/to/backup/prospecta-*.dump >/dev/null     # readable
createdb prospecta_scratch                                         # then:
psql prospecta_scratch -c 'CREATE EXTENSION IF NOT EXISTS vector'
pg_restore --no-owner -d prospecta_scratch /path/to/backup/prospecta-*.dump
```

Compare `documents` and `memory_items` counts per bank between live and the
scratch restore. Nothing proceeds without a verified dump. (`prospecta-cli backup`
/ `restore` wrap the dump and restore steps.)

## 2. Rehearse on the scratch restore

Point `DATABASE_URL` at the **scratch** database, apply additive migrations
(`prospecta-cli migrate`), then run the backfill below. Check the report and
counts. Only then repeat on live, in a window with writers paused.

## 3. Backfill a note bank

Use a dedicated destination. This is an **ordinary note** migration, not a database clone.
It refuses versioned documents, source-view anchors, Hindsight unit records, archived epochs,
retractions, superseded notes, restricted ACLs, provenance references and incompatible item
scope. A bank that denies recall cannot be sent for embedding. Never remove protections to
make it eligible. Keep both banks quiescent during backfill and verification.

```bash
# On the restored scratch database, configure the approved target provider first.
export PROSPECTA_EMBED_MODEL=text-embedding-3-small
prospecta-cli migrate-bank --source-bank notes --embedding-dim 1536 --confirm-backup
prospecta-cli migrate-bank --source-bank notes --embedding-dim 1536 --verify-only
```

`--confirm-backup` is the operator's attestation, not proof that a backup exists. The
command does not choose a provider for you. Text is sent to the native embedding endpoint.
`--embed-model` must match `PROSPECTA_EMBED_MODEL` for a write. The label defaults to the
model identifier. An explicit `--embedding-model-id` must equal that identifier or the
identifier followed by `@WIDTH`. The default width is 1536; the HNSW vector maximum is 2000.

`--target-bank` defaults to `SOURCE-v2`. A new target inherits the source profile and profile
settings, with the standard hybrid and rerank defaults. An existing target must match the
width, label and profile, and must be empty or contain only copies from this bank. The engine
binds the destination to the source name in `banks.config.reembedded_from`. An incompatible
or unlabelled target is never silently reused.

Each document is copied with a `migrated_from_document_id` marker, the source dates, tags,
metadata and current accounting projection. Historical events stay on the source. The target
has only paragraph chunks of the projected body, with character offsets into the original
text. Old generated questions are not copied. The engine checks the source snapshot before
outbound batches and again at publication. Bytes already transmitted cannot be recalled.
Each document, its accounting and all its chunks commit together.

Use `--batch-size N` (default 128) for the embedding batch and `--max-documents N` for staged
runs. Retry delays double from one second (`--retries`, default 6). Repeat the same invocation
to resume. An interrupted run can repeat provider requests but does not count rolled-back
writes. Exit 5 means documents remain; 4 means invalid arguments or exhausted embedding
attempts, 3 means a missing bank, policy refusal, conflict or inconsistent data, and 2 means
an operational failure. Inspect errors rather than overwriting the target.

`--verify-only` checks the whole bound pair without creating a bank, writing data or calling
a provider. Pass `--embed-model` to identify the expected label when no provider is configured.
The final repeatable-read audit checks source identity, copied fields, accounting, chunk text,
ordered offsets, tags, metadata and vector dimensions. `verified: true` is structural coverage
at that snapshot. It does not certify provider identity, vector values, quality or future writes.
Compare `prospecta-cli eval` on both banks with their respective embedders before cutover.

## 4. Shadow reads (legacy Python consumers)

```python
Memory(database_url=url, bank_id="forge", embed=embed_old,
       shadow_bank_id="forge-v2", shadow_embed=embed_new)
```

Every `recall()` then also queries the new bank; callers still receive only
the old bank's results. Both runs are stored in `recall_events` (one row per
bank, same `trace->'shadow'->>'id'`, `role` old/new, plus both result sets
mapped to original document ids and their `jaccard` overlap). A shadow failure
(an embedder error, a failing Stage 1) is recorded in the trace and never fails
the recall. Compare on the logged queries. The single-event behaviour is
unchanged when no shadow bank is set.

## 5. Cut over and rollback

Change the bank id in the callers' config to `<bank>-v2` (and its embedder).
Rollback is the same flip back. Keep the old bank for a rollback period, then
remove it (the delete cascades its items). Those are separate, human-approved
steps; this tool does none of them.
