#ifndef PROSPECTA_PG_MIGRATE_H
#define PROSPECTA_PG_MIGRATE_H

#include <libpq-fe.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Advisory-lock key for migration serialization (ASCII "prospec", 7 bytes / 56 bits).
 * Fits safely in a signed Postgres BIGINT; matches prospecta.db.migrate.MIGRATE_LOCK_KEY.
 */
#define PROSPECTA_MIGRATE_LOCK_KEY INT64_C(0x70726F73706563)

/**
 * Post-commit index-builder advisory keys (taken in ascending order, polled via pg_try_advisory_lock).
 * Matches prospecta.db.builder_locks.BUILDER_KEYS.
 */
#define PROSPECTA_BUILDER_LOCK_0004 (PROSPECTA_MIGRATE_LOCK_KEY + INT64_C(1))
#define PROSPECTA_BUILDER_LOCK_0005 (PROSPECTA_MIGRATE_LOCK_KEY + INT64_C(2))
#define PROSPECTA_BUILDER_LOCK_KW   (PROSPECTA_MIGRATE_LOCK_KEY + INT64_C(3))
#define PROSPECTA_BUILDER_LOCK_ETSV (PROSPECTA_MIGRATE_LOCK_KEY + INT64_C(4))

/**
 * Placeholder token in migration 0020_exact_tsv.sql and its canonical SQL expansion.
 * Matches prospecta.db.exact_tsv.column_expression() byte-for-byte.
 */
#define PROSPECTA_EXACT_TSV_PLACEHOLDER "{{EXACT_TSV_EXPRESSION}}"
#define PROSPECTA_EXACT_TSV_EXPRESSION \
    "(to_tsvector('simple'::regconfig, original_chunk) || " \
    "to_tsvector('simple'::regconfig, translate(original_chunk, '/\\', '  ')))"

typedef enum prospecta_pg_migrate_status {
    PROSPECTA_PG_MIGRATE_OK = 0,
    PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG = 1,
    PROSPECTA_PG_MIGRATE_ERR_OOM = 2,
    PROSPECTA_PG_MIGRATE_ERR_IO = 3,
    PROSPECTA_PG_MIGRATE_ERR_CONNECT = 4,
    PROSPECTA_PG_MIGRATE_ERR_SCHEMA = 5,
    PROSPECTA_PG_MIGRATE_ERR_SQL = 6,
    PROSPECTA_PG_MIGRATE_ERR_LOCK = 7
} prospecta_pg_migrate_status_t;

typedef struct prospecta_pg_migration_entry {
    int32_t version;
    const char *name;        /* filename stem, e.g. "0001_initial" */
    const char *sql;         /* raw SQL text (may contain {{EXACT_TSV_EXPRESSION}}) */
} prospecta_pg_migration_entry_t;

typedef struct prospecta_pg_migrate_config {
    const char *conninfo;         /* required non-empty libpq connection string or URI */
    const char *schema;           /* optional; if non-NULL and non-empty, scopes search_path */
    const char *migrations_dir;   /* optional; directory of NNNN_*.sql files */
    const prospecta_pg_migration_entry_t *entries; /* optional; in-memory migration table */
    size_t entry_count;           /* number of entries when `entries` is non-NULL */
    uint32_t connect_timeout_ms;  /* 0 -> default (10000) */
    uint32_t backfill_batch_size; /* 0 -> default (5000) */
    bool skip_post_commit;        /* if true, skip finish_0004/0005 and exact_tsv/lexical indexes */
} prospecta_pg_migrate_config_t;

typedef struct prospecta_pg_migrate_result {
    prospecta_pg_migrate_status_t status;
    int32_t *applied_versions;    /* heap-allocated array of applied migration versions */
    size_t applied_count;
    int32_t *skipped_versions;    /* heap-allocated array of skipped migration versions */
    size_t skipped_count;
    int32_t highest_version;      /* highest version after run (0 if none) */
    char *error_message;          /* NUL-terminated error detail (NULL on OK) */
} prospecta_pg_migrate_result_t;

/**
 * Render a migration SQL template by substituting every occurrence of
 * {{EXACT_TSV_EXPRESSION}} with PROSPECTA_EXACT_TSV_EXPRESSION.
 * Caller must free() the returned NUL-terminated string. Returns NULL on
 * invalid argument (sql == NULL) or out-of-memory.
 */
char *prospecta_pg_migrate_render_sql(const char *sql);

/**
 * Discover and sort NNNN_*.sql migration files from `migrations_dir` in ascending
 * numeric version order. On success sets `*out_entries` and `*out_count`.
 * Caller must release with `prospecta_pg_migrate_free_entries()`.
 */
prospecta_pg_migrate_status_t prospecta_pg_migrate_discover_dir(
    const char *migrations_dir,
    prospecta_pg_migration_entry_t **out_entries,
    size_t *out_count
);

/**
 * Free entries allocated by `prospecta_pg_migrate_discover_dir()`.
 * Passing NULL is a no-op.
 */
void prospecta_pg_migrate_free_entries(
    prospecta_pg_migration_entry_t *entries,
    size_t count
);

/**
 * Apply pending migrations idempotently under pg_advisory_xact_lock(PROSPECTA_MIGRATE_LOCK_KEY).
 * If `config->entries` is non-NULL (and `entry_count > 0`), uses those entries; otherwise
 * discovers NNNN_*.sql files from `config->migrations_dir`.
 * Always initializes `*out_result`; caller must free with `prospecta_pg_migrate_result_free()`.
 * Returns `out_result->status`.
 */
prospecta_pg_migrate_status_t prospecta_pg_migrate_run(
    const prospecta_pg_migrate_config_t *config,
    prospecta_pg_migrate_result_t *out_result
);

/**
 * Query the highest applied migration version from `prospecta_schema_version`.
 * Sets `*out_has_version = false` and `*out_version = 0` if the table does not exist
 * or has no rows.
 */
prospecta_pg_migrate_status_t prospecta_pg_migrate_get_version(
    const char *conninfo,
    const char *schema,
    int32_t *out_version,
    bool *out_has_version
);

/**
 * Post-commit helper for migration 0004 (batched backfill + kind/HNSW indexes).
 */
prospecta_pg_migrate_status_t prospecta_pg_migrate_finish_0004(
    PGconn *conn,
    uint32_t batch_size
);

/**
 * Post-commit helper for migration 0005 (batched document filter backfill + indexes).
 */
prospecta_pg_migrate_status_t prospecta_pg_migrate_finish_0005(
    PGconn *conn,
    uint32_t batch_size
);

/**
 * Ensure `memory_items_exact_tsv_gin` exists and is valid (rebuilding invalid leftovers).
 */
prospecta_pg_migrate_status_t prospecta_pg_migrate_ensure_exact_tsv_index(
    PGconn *conn,
    bool rebuild
);

/**
 * Ensure per-bank partial GIN lexical indexes exist for every bank in `banks`.
 */
prospecta_pg_migrate_status_t prospecta_pg_migrate_ensure_bank_lexical_indexes(
    PGconn *conn
);

/**
 * Free buffers owned by `result` and zero its fields. Passing NULL is a no-op.
 */
void prospecta_pg_migrate_result_free(prospecta_pg_migrate_result_t *result);

/**
 * Return a static human-readable name for a status code.
 */
const char *prospecta_pg_migrate_status_str(prospecta_pg_migrate_status_t status);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_PG_MIGRATE_H */
