#ifndef PROSPECTA_EP_RETAIN_DB_H
#define PROSPECTA_EP_RETAIN_DB_H

#include "embed_client.h"

#include <libpq-fe.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define PROSPECTA_RETAIN_CHUNK_MAX_CHARS 1000u
#define PROSPECTA_RETAIN_CHUNK_OVERLAP 100

/**
 * Outcome status codes for the retain DB pipeline.
 */
typedef enum prospecta_retain_db_status {
    PROSPECTA_RETAIN_DB_OK = 0,
    PROSPECTA_RETAIN_DB_ERR_INVALID_ARG = 1,
    PROSPECTA_RETAIN_DB_ERR_OOM = 2,
    PROSPECTA_RETAIN_DB_ERR_CONFLICT = 3, /* Same content_hash under a different source (HTTP 409) */
    PROSPECTA_RETAIN_DB_ERR_CORE = 4,     /* libprospecta_core initialization or FFI error */
    PROSPECTA_RETAIN_DB_ERR_EMBED = 5,    /* Embeddings client error or count/dim mismatch (HTTP 503) */
    PROSPECTA_RETAIN_DB_ERR_PG = 6        /* Postgres query/transaction error (HTTP 500) */
} prospecta_retain_db_status_t;

/**
 * Caller-supplied inputs for retaining a single document within an open PG transaction.
 *
 * All string fields are borrowed for the duration of `prospecta_retain_db_execute()`.
 */
typedef struct prospecta_retain_db_input {
    const char *bank_id;          /* Required non-empty bank identifier */
    const char *source;           /* Required non-empty source key */
    const char *content;          /* Required non-empty original document text */
    const char *body;             /* Optional body (without frontmatter); NULL -> use `content` */
    uint64_t body_offset;         /* Char offset of `body` within `content` (0 when `body` is NULL) */
    const char *content_hash;     /* Required 64-char lowercase hex SHA-256 of `content` */
    const char *tags_pg_array;    /* Optional Postgres text[] literal (e.g. "{a,b}"); NULL -> "{}" */
    const char *tags_json;        /* Optional JSON array string for items (e.g. "["a"]"); NULL -> "[]" */
    const char *doc_metadata_json;/* Optional JSON object for documents.document_metadata; NULL -> "{}" */
    const char *item_metadata_json;/* Optional JSON object for memory_items.metadata; NULL -> "{}" */
    const char *created_on;       /* Optional "YYYY-MM-DD" date; NULL -> fall back to `today` */
    const char *today;            /* Required "YYYY-MM-DD" fallback date */
    const char *person;           /* Optional person filter field (may be NULL) */
    const char *source_kind;      /* Optional source_kind filter field (may be NULL) */
    const char *update_mode;      /* Optional update_mode; NULL -> "append" */
    uint32_t expected_dim;        /* Optional bank embedding_dim (> 0 validates embed output dim) */
    uint32_t chunk_max_chars;     /* 0 -> PROSPECTA_RETAIN_CHUNK_MAX_CHARS (1000) */
    int32_t chunk_overlap;        /* < 0 -> PROSPECTA_RETAIN_CHUNK_OVERLAP (100) */
} prospecta_retain_db_input_t;

/**
 * Result populated by `prospecta_retain_db_execute()`.
 * Caller must release `error_message` with `prospecta_retain_db_result_free()`.
 */
typedef struct prospecta_retain_db_result {
    prospecta_retain_db_status_t status;
    char document_id[37];         /* NUL-terminated UUID on OK */
    bool replaced;                /* True if existing doc was refreshed or prior same-source docs replaced */
    bool unchanged;               /* True if existing doc with same hash/source had items kept? (set false on full replace) */
    size_t items_inserted;        /* Number of memory_items chunk rows inserted */
    uint32_t embedding_dim;       /* Embedding vector dimension used (0 if no chunks) */
    char *conflict_source;        /* Newly allocated existing source on CONFLICT (freed by _free()) */
    char *error_message;          /* Newly allocated error detail on failure (freed by _free()) */
} prospecta_retain_db_result_t;

/**
 * A single chunk produced by `prospecta_chunk_paragraphs()`.
 */
typedef struct prospecta_retain_chunk {
    int64_t ordinal;
    int64_t char_start;
    int64_t char_end;
    char *content;                /* Heap-allocated NUL-terminated chunk text */
} prospecta_retain_chunk_t;

/**
 * Chunk `body` via `prospecta_chunk_paragraphs()` (Lean DocsChunker FFI),
 * adding `body_offset` to each chunk's `char_start` and `char_end`.
 *
 * On success returns PROSPECTA_RETAIN_DB_OK and sets `*out_chunks` and `*out_count`.
 * Caller must free with `prospecta_retain_chunks_free(*out_chunks, *out_count)`.
 */
prospecta_retain_db_status_t prospecta_retain_chunk_body(
    const char *body,
    uint64_t body_offset,
    uint32_t max_chars,
    int32_t overlap,
    prospecta_retain_chunk_t **out_chunks,
    size_t *out_count,
    char **out_err
);

/**
 * Free an array of chunks returned by `prospecta_retain_chunk_body()`. Passing NULL is a no-op.
 */
void prospecta_retain_chunks_free(prospecta_retain_chunk_t *chunks, size_t count);

/**
 * Format `dim` floats from `vec` into a pgvector text literal `[x0,x1,...]`.
 * Returns a newly allocated NUL-terminated string (freed via free()), or NULL on invalid arg / OOM.
 */
char *prospecta_retain_vec_literal(const float *vec, size_t dim);

/**
 * Format a Postgres TEXT[] array literal from a JSON array of strings (or NULL -> "{}").
 * Returns a newly allocated NUL-terminated string (freed via free()), or NULL on invalid input / OOM.
 */
char *prospecta_retain_pg_text_array_from_json(const char *tags_json);

/**
 * Execute the retain DB pipeline on an open, caller-managed transaction (`conn`):
 *   1. Acquire `pg_advisory_xact_lock(hashtextextended('retain:<bank_id>:<content_hash>', 0))`.
 *   2. Check `documents` for `(bank_id, content_hash)`:
 *      - If found with different `source`: return `PROSPECTA_RETAIN_DB_ERR_CONFLICT`.
 *      - If found with same `source`: `UPDATE documents` + `DELETE FROM memory_items WHERE document_id = $1`.
 *      - If not found: `INSERT INTO documents ... RETURNING id`.
 *   3. Delete any prior documents at `(bank_id, source)` with `id <> document_id` (replace-on-source-match).
 *   4. Chunk `body` (or `content`) via `prospecta_chunk_paragraphs()`.
 *   5. Batch-embed chunks via `prospecta_embed_texts()` (when `count > 0`) and validate dimensions.
 *   6. Insert `kind = 'chunk'` rows into `memory_items`.
 *
 * Note: This function does NOT issue BEGIN/COMMIT/ROLLBACK; the caller owns the transaction boundary.
 */
prospecta_retain_db_status_t prospecta_retain_db_execute(
    PGconn *conn,
    prospecta_embed_client_t *embed_client,
    const prospecta_retain_db_input_t *input,
    prospecta_retain_db_result_t *out_result
);

/**
 * Free heap fields owned by `result` and zero it. Passing NULL is a no-op.
 */
void prospecta_retain_db_result_free(prospecta_retain_db_result_t *result);

/* Caller owns the transaction and initializes result.document_id. Roll back on failure. */
prospecta_retain_db_status_t prospecta_insert_document_chunks(
    PGconn *conn, prospecta_embed_client_t *embed_client,
    const prospecta_retain_db_input_t *input, const char *tags_arr,
    prospecta_retain_db_result_t *out_result);

/**
 * Return a static human-readable name for a `prospecta_retain_db_status_t` code.
 */
const char *prospecta_retain_db_status_str(prospecta_retain_db_status_t status);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_EP_RETAIN_DB_H */
