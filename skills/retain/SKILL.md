---
name: retain
description: Writing notes into a Prospecta bank. Use when deciding what to retain, how to date and source it, or what the write path does and does not do.
---

# retain

`POST /retain` and `Client.retain(bank=..., content=..., source=...)` write one note. The
reference is [`docs/schema.md`](../../docs/schema.md), "Write semantics". The compiled engine is
[`Engine/Notes.lean`](../../spec/ProspectaSpec/Engine/Notes.lean). For attributed capture use `action:"capture"` and the [in-place contract](../../docs/source-contract.md); it does not replace conflicting observations.

For strict ZDR, use [upgraded service replicas](../../docs/deployment.md#service-processing-boundary)
and send `require_zdr:true` on every `POST /retain`, including retries. Never downgrade on refusal.

For explicit withdrawal, follow the [ordinary withdrawal contract](../../docs/source-contract.md):
`POST /retain` with `action:"withdraw"`, bank, source, document ID and the last state token.
Never substitute supersession, deletion or a blank replacement. Stop on denial or stale state.

## What a write is

- **Chunks, no model.** The note is stored verbatim in `documents.original_text`, cut into chunks of at
  most 1000 characters at paragraph boundaries (100 characters of overlap), embedded in one call and
  written as `kind = 'chunk'` rows, in one transaction. Nothing calls a model; there is no question
  indexing and no linking. *Why:* a write that calls a model can fail, cost money and drift with the model
  version; a match on the note's own words stays true. *Evidence:* [`PRINCIPLES.md`](../../PRINCIPLES.md)
  P7 and P20; `tests/native_archive_dream.sh` checks the actual provider calls.
- **The write needs only the embedder.** It works offline with local embeddings and no key. *Evidence:*
  [`README.md`](../../README.md), "Offline / keyless retain".
- **Why the linker and extraction are gone.** The bake-off found nothing that beat plain keyword or
  fused search, and the richer recipe cost seconds and dollars per recall. See
  [`references/why-chunks-only.md`](references/why-chunks-only.md).

## Give every note a date

`documents.created_on` is the **note date**: the note's own date (frontmatter `created`, `created_on` or
`date`, or the `metadata=` argument; the caller's keys win), else today in `PROSPECTA_TIMEZONE` (UTC when
unset). It is always set. *Why:* every date window, the date-only search (a query with no words and a
window lists the newest notes in it) and the date shown in every citation read it; a note without its own
date carries its retention day, so a window then selects by when it was written down, not by when it
happened. Pass the real date whenever you know it (a backfill, an import). *Evidence:* `docs/schema.md`
(documents; gotcha 4); `docs/postgres-hybrid.md` section 3 (date-only questions).

## Source, tags, metadata, idempotence

- **`source`** is an opaque string the caller owns (a path, a URL, `turn:41`); the library never parses
  it. It is the citation target and the key of the anti-echo filter, so choose one you can later name in
  `excluded_sources`. With none given, `retain://<hash prefix>` is used.
- **Compiled retain:** a protected or ambiguous source or digest returns `409 state_conflict`
  before embedding, even on identical replay. Do not try a new source or bypass the guard.
  For an unprotected note, the same content and source with matching ordered tags and supplied metadata
  is an unchanged replay. Different tags or metadata refresh the same ID. Changed content replaces
  that source with a new ID. `explain:true` on `/retain` distinguishes refresh from replacement.
  On a confirmed supporting `/retain` service, guard a new note with `expected_state:"absent"`
  or a correction with the previous receipt’s `source_state` as `expected_state`. Preserve this
  condition with the original intent before sending. After a lost reply replay it unchanged;
  stop on `409 state_conflict`. Never refresh the condition automatically. `unchanged` confirms
  current state, not who wrote it. Unguarded retries can overwrite later corrections.
  See [conditional ordinary notes](../../docs/source-contract.md).
- **Legacy Python: same content, same source: replace** (the document row stays; its chunks are rewritten). **Same
  content, different source: `DocumentSourceConflictError`**; the caller routes, the library never
  re-binds silently. **New content: a new document.** *Why:* a retry or a re-run must not duplicate
  notes. *Evidence:* `docs/schema.md`, write semantics steps 1 to 4; `tests/native_archive_dream.sh`.
- **`tags`** and **`metadata`** are stored with the document. `metadata` is filterable with `@>` through
  `metadata_filter`, and `person` / `source_kind` (frontmatter or metadata) become the filters and the
  cited `kind`.
- **`index_directory`** walks a corpus with the same write path and frontmatter rules (chunk overlap 200
  there by default); run `prospecta-cli sweep PATH --watch` separately for drift, never on the hot path (`PRINCIPLES.md` P14).

## The `exact_tsv` column

The exact / phrase retriever reads `memory_items.exact_tsv`, a stored generated column (the unstemmed
`simple` words of the chunk plus the pieces of a path split at slashes). The database fills it on every
insert, so no write path can forget it, and a new database needs nothing. *Why stored:* computed per row
at query time, a question of very common words took 6 to 7 seconds on a 73,000-chunk synthetic bank; stored
it takes 0.25 s. Adding it to an existing database rewrites the table: see the `operating` skill.
*Evidence:* [`docs/exact-tsv.md`](../../docs/exact-tsv.md).

## Importers

`prospecta-cli import hindsight` preserves each unit as one chunk. Explicitly confirm the
source model before carrying vectors: equal widths alone do not establish compatibility.
Only `--reembed` permits sending text to an embedding provider. Re-run the same snapshot
to retry failures. *Evidence:* [`docs/import-hindsight.md`](../../docs/import-hindsight.md).
Use `POST /index` or `/reconcile` for host views. The engine keeps derived chunks, not a second original
([`docs/source-contract.md`](../../docs/source-contract.md)).

## Related

[`search-and-ask`](../search-and-ask/SKILL.md) reads what this writes; [`operating`](../operating/SKILL.md)
covers migrations and backups.
