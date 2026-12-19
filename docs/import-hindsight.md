# Importing a Hindsight bank

Restore a trusted Hindsight dump into an isolated Postgres database first. Use a
read-only role for the source and migrate a separate target with `prospecta-cli migrate`.
Set `PROSPECTA_HINDSIGHT_URL` and `DATABASE_URL` through protected environment settings.
Do not supply credentials on the command line. Examples for a known compatible source:

```bash
prospecta-cli --bank archive import hindsight --hindsight-bank sample --source-model all-MiniLM-L6-v2 --json
prospecta-cli import hindsight --all-banks --source-model all-MiniLM-L6-v2
```

`import.hindsight` is a local engine command. The source connection belongs to the host;
the engine verifies a read-only, repeatable-read transaction before reading `public`.
There is no HTTP route. The optional positional source connection overrides the environment.
Without a selector the source must have exactly one bank. `--all-banks` maps each bank to
its own same-named target. Do not use this flag across different embedding spaces.
`--batch N` controls rows per fetch and write batch (default 1000). `--json` returns
one array of bank reports. Exit 0 means complete, 1 means invalid selection or connection,
2 means an operational failure, and 3 means individual rows failed. A failed run may have
committed earlier batches. Retry the same snapshot, not a changing source.

## Where each of the 17 Hindsight tables goes

| Hindsight table | Lands in prospecta as |
|---|---|
| `memory_units` | one `documents` row (`source = hindsight:<unit id>`, `original_text` = text verbatim, `created_at`/`updated_at` kept) + one `memory_items` row (`kind = 'chunk'`: content = original_chunk = the whole fact text, ordinal 0). Whole unit row (fact_type, context, event_date, occurred_*, mentioned_at, proof_count, source_memory_ids = observation provenance, consolidated_at, metadata, ids…) kept in `documents.document_metadata.hindsight`. Tags: `hindsight`, `fact_type:<t>`, `entity:<slug>`, unit tags. |
| `unit_entities` | `imported_edges` kind `unit_entity` |
| `entity_cooccurrences` | `imported_edges` kind `cooccurrence` (count, last_cooccurred) |
| `memory_links` (3.37M in the real dump) | `imported_edges` kind `memory_link` (type, entity, weight, created_at) |
| `entities`, `documents`, `chunks`, `observation_history`, `mental_models`, `mental_model_history`, `knowledge_pages`, `invalidated_memory_units`, `directives`, `file_storage`, `audit_log`, `llm_requests`, `banks` | `imported_records` (kind per table), one row each, the full source row as JSON (primary key as `source_key`). Nothing is interpreted; it is preserved so nothing is lost. Hindsight `documents`/`chunks` keep their original text here; the units reference them by id. |

`imported_records` and `imported_edges` are created on first import (`CREATE TABLE IF NOT EXISTS`, cascade-deleted with the bank). Edges and records are inserted in batches (parameterized JSONB batches with `ON CONFLICT DO NOTHING`), so the 3.37M links stream through a server-side cursor in `--batch`-sized chunks.

### Deliberately not carried (counted and reported as `not carried`)

- `alembic_version` — Hindsight's migration marker.
- `async_operations`, `graph_maintenance_queue` — transient job queues; their products are imported.
- `bank_stats_cache` — derived cache.
- `webhooks` — outbound endpoint config with signing secrets; secrets are not copied.
- Derived columns not copied: `memory_units.search_vector` (prospecta regenerates its own tsvector) and the `memory_units_bm25` view.

## Embedding compatibility

- `--source-model ID` is an operator attestation, not a guess based on width. Confirm
  the source and destination model, revision, preprocessing and normalization first.
  If the target has no model label, the attestation also covers the target. A missing
  bank is created only with this option and a single observed non-null source width;
  the bank records the declared model and source mission.
- The engine carries vectors only for a confirmed compatible model and matching width.
  It uses pgvector's round-trippable text, not a conversion through host floats.
- `--reembed` explicitly authorizes provider calls. Without `--source-model`, create the
  destination first; every new unit is re-embedded. With both flags, only missing or
  incompatible vectors are re-embedded. Configure `PROSPECTA_EMBED_MODEL` and the native
  endpoint for the target. A declared target label must match the provider identifier.
  Do not assume a provider is appropriate for private notes merely because a key exists.
- Without an authorized compatible embedder, missing vectors are reported as failures.
  Provider batch failures retry individual texts. An import does not change the embedding
  space of previously imported rows; use a fresh bank to change models.

## Idempotency

- A target is bound to the source bank key in `imported_records` before the first unit.
  Concurrent attempts to bind different source banks cannot both succeed. This identifies
  a bank name, not a globally unique database: never combine unrelated snapshots sharing
  a name in one target.
- Each unit keeps `source = hindsight:<id>` and `content_hash = sha256("hindsight:<id>\n<text>")`.
  Identical text in distinct units remains distinct. Replay checks source identity, the
  stored digest and chunk presence. A conflicting owner or an old question-only item is
  not a successful duplicate. Document and chunk insertion commit together.
- Records/edges: primary-keyed, `ON CONFLICT DO NOTHING`. Existing rows are never updated; re-running the same dump adds nothing.

## No-loss report

Per Hindsight table: `in = imported + skipped_duplicate + failed` (or `in = not_carried`). Failed rows are listed with table, key and reason; a failing batch is retried row by row so one bad row doesn't hide the rest. Also reported: embeddings carried vs re-embedded, and `missing_tables`. The engine checks these totals before returning a report. Failures identify keys, not note text. The imported data itself can contain sensitive metadata; protect it as carefully as the source.
