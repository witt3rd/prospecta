#ifndef PROSPECTA_CLI_MIGRATE_H
#define PROSPECTA_CLI_MIGRATE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Configuration for `prospecta-cli migrate`.
 */
typedef struct prospecta_cli_migrate_opts {
    const char *database_url;     /* Required Postgres connection URL / conninfo (or DATABASE_URL). */
    const char *schema;           /* Optional shared schema (NULL/empty -> PROSPECTA_SCHEMA env). */
    const char *migrations_dir;   /* Optional directory of NNNN_*.sql files (NULL/empty -> default). */
    uint32_t connect_timeout_ms;  /* 0 -> default (10000 ms). */
    uint32_t backfill_batch_size; /* 0 -> default (5000). */
    bool skip_post_commit;        /* Skip post-commit index/backfill helpers when true. */
    bool json_output;             /* Emit JSON instead of human-readable text when true. */
} prospecta_cli_migrate_opts_t;

/**
 * Configuration for `prospecta-cli health`.
 */
typedef struct prospecta_cli_health_opts {
    const char *database_url;     /* Required Postgres connection URL / conninfo (or DATABASE_URL). */
    const char *schema;           /* Optional shared schema (NULL/empty -> PROSPECTA_SCHEMA env). */
    const char *bank_id;          /* Optional bank id for embedding_dim check (NULL/empty -> "prospecta"). */
    const char *embed_base_url;   /* Optional OpenAI-compat base URL (NULL/empty -> PROSPECTA_EMBED_BASE_URL). */
    const char *embed_api_key;    /* Optional Bearer API key (NULL/empty -> OPENROUTER_API_KEY). */
    const char *embed_model;      /* Optional model name (NULL/empty -> PROSPECTA_EMBED_MODEL). */
    uint32_t connect_timeout_ms;  /* 0 -> default (10000 ms). */
    uint32_t embed_timeout_ms;    /* 0 -> default (10000 ms). */
    bool json_output;             /* Emit JSON instead of one-line PROSPECTA OK/DOWN when true. */
} prospecta_cli_health_opts_t;

/**
 * Resolve the effective migrations directory:
 *   1. `explicit_dir` if non-NULL and non-empty
 *   2. `$PROSPECTA_MIGRATIONS_DIR` if set and non-empty
 *   3. `"prospecta/db/migrations"` if that directory exists
 *
 * Returns a heap-allocated NUL-terminated path (caller must free()), or NULL if none
 * could be resolved / OOM.
 */
char *prospecta_cli_resolve_migrations_dir(const char *explicit_dir);

/**
 * Run pending database migrations locally via `pg_migrate` and print the summary to stdout
 * (or errors to stderr).
 *
 * Exit codes match `prospecta migrate`:
 *   0 on success
 *   2 if `database_url` is missing/empty or options are invalid
 *   1 on migration / database / I/O error
 */
int prospecta_cli_cmd_migrate(const prospecta_cli_migrate_opts_t *opts);

/**
 * Check database reachability (plus shared-schema writability when configured) and, when an
 * embedder is configured, probe `POST /v1/embeddings` and verify vector dimension against the
 * target bank's `embedding_dim` (if the bank exists).
 *
 * Prints a single `PROSPECTA OK: ...` or `PROSPECTA DOWN: ...` line (or JSON when
 * `opts->json_output` is true) to stdout.
 *
 * Returns 0 when healthy, 1 when down or invalid.
 */
int prospecta_cli_cmd_health(const prospecta_cli_health_opts_t *opts);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_CLI_MIGRATE_H */
