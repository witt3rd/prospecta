#define _POSIX_C_SOURCE 200809L
#include "cli_migrate.h"

#include "embed_client.h"
#include "json_min.h"
#include "pg_migrate.h"
#include "pg_pool.h"

#include <inttypes.h>
#include <libpq-fe.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#define CLI_DEFAULT_CONNECT_TIMEOUT_MS 10000u
#define CLI_DEFAULT_EMBED_TIMEOUT_MS 10000u
#define CLI_DEFAULT_BANK_ID "prospecta"
#define CLI_DEFAULT_MIGRATIONS_DIR "prospecta/db/migrations"

static char *dup_cstr(const char *s) {
    if (s == NULL) {
        return NULL;
    }
    size_t len = strlen(s);
    char *out = malloc(len + 1u);
    if (out != NULL) {
        memcpy(out, s, len + 1u);
    }
    return out;
}

static const char *nonempty_or_env(const char *explicit_val, const char *env_name) {
    if (explicit_val != NULL && explicit_val[0] != '\0') {
        return explicit_val;
    }
    if (env_name != NULL) {
        const char *env_val = getenv(env_name);
        if (env_val != NULL && env_val[0] != '\0') {
            return env_val;
        }
    }
    return NULL;
}

static bool dir_exists(const char *path) {
    if (path == NULL || path[0] == '\0') {
        return false;
    }
    struct stat st;
    if (stat(path, &st) != 0) {
        return false;
    }
    return S_ISDIR(st.st_mode);
}

static void sanitize_single_line(char *s) {
    if (s == NULL) {
        return;
    }
    for (char *p = s; *p != '\0'; p++) {
        if (*p == '\n' || *p == '\r') {
            *p = ' ';
        }
    }
}

static void append_version_array(jmin_sb_t *sb, const int32_t *arr, size_t count) {
    jmin_sb_append_char(sb, '[');
    for (size_t i = 0u; i < count; i++) {
        if (i > 0u) {
            jmin_sb_append_char(sb, ',');
        }
        jmin_sb_append_json_i64(sb, (int64_t)arr[i]);
    }
    jmin_sb_append_char(sb, ']');
}

static void print_version_list(const char *label, const int32_t *arr, size_t count) {
    printf("%s: [", label);
    for (size_t i = 0u; i < count; i++) {
        if (i > 0u) {
            printf(", ");
        }
        printf("%" PRId32, arr[i]);
    }
    printf("]\n");
}

char *prospecta_cli_resolve_migrations_dir(const char *explicit_dir) {
    const char *chosen = nonempty_or_env(explicit_dir, "PROSPECTA_MIGRATIONS_DIR");
    if (chosen != NULL) {
        return dup_cstr(chosen);
    }
    if (dir_exists(CLI_DEFAULT_MIGRATIONS_DIR)) {
        return dup_cstr(CLI_DEFAULT_MIGRATIONS_DIR);
    }
    return NULL;
}

int prospecta_cli_cmd_migrate(const prospecta_cli_migrate_opts_t *opts) {
    if (opts == NULL) {
        fprintf(stderr, "error: migrate options are NULL\n");
        return 2;
    }

    const char *db_url = nonempty_or_env(opts->database_url, "DATABASE_URL");
    if (db_url == NULL) {
        fprintf(stderr, "error: --database-url or DATABASE_URL env var required\n");
        return 2;
    }

    const char *schema = nonempty_or_env(opts->schema, "PROSPECTA_SCHEMA");
    if (schema != NULL && !prospecta_pg_pool_validate_schema_name(schema)) {
        fprintf(stderr, "error: invalid schema name: %s\n", schema);
        return 2;
    }

    char *migrations_dir = prospecta_cli_resolve_migrations_dir(opts->migrations_dir);
    if (migrations_dir == NULL) {
        fprintf(stderr, "error: migrations directory not found (set --migrations-dir or PROSPECTA_MIGRATIONS_DIR)\n");
        return 1;
    }

    prospecta_pg_migrate_config_t cfg = {
        .conninfo = db_url,
        .schema = schema,
        .migrations_dir = migrations_dir,
        .entries = NULL,
        .entry_count = 0u,
        .connect_timeout_ms = opts->connect_timeout_ms != 0u
            ? opts->connect_timeout_ms
            : CLI_DEFAULT_CONNECT_TIMEOUT_MS,
        .backfill_batch_size = opts->backfill_batch_size,
        .skip_post_commit = opts->skip_post_commit,
    };

    prospecta_pg_migrate_result_t res = {0};
    prospecta_pg_migrate_status_t st = prospecta_pg_migrate_run(&cfg, &res);
    free(migrations_dir);

    if (st != PROSPECTA_PG_MIGRATE_OK) {
        const char *detail = (res.error_message != NULL && res.error_message[0] != '\0')
            ? res.error_message
            : prospecta_pg_migrate_status_str(st);
        if (opts->json_output) {
            jmin_sb_t sb;
            jmin_sb_init(&sb);
            jmin_sb_append(&sb, "{\"ok\":false,\"status\":");
            jmin_sb_append_json_str(&sb, prospecta_pg_migrate_status_str(st));
            jmin_sb_append(&sb, ",\"error\":");
            jmin_sb_append_json_str(&sb, detail);
            jmin_sb_append(&sb, "}\n");
            char *json = jmin_sb_take(&sb);
            if (json != NULL) {
                fputs(json, stdout);
                free(json);
            }
        } else {
            fprintf(stderr, "error: migrate failed (%s): %s\n",
                    prospecta_pg_migrate_status_str(st), detail);
        }
        prospecta_pg_migrate_result_free(&res);
        return (st == PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG || st == PROSPECTA_PG_MIGRATE_ERR_SCHEMA) ? 2 : 1;
    }

    int32_t schema_version = res.highest_version;
    bool has_version = (schema_version > 0);
    int32_t queried_ver = 0;
    bool queried_has = false;
    if (prospecta_pg_migrate_get_version(db_url, schema, &queried_ver, &queried_has) == PROSPECTA_PG_MIGRATE_OK) {
        schema_version = queried_has ? queried_ver : 0;
        has_version = queried_has;
    }

    if (opts->json_output) {
        jmin_sb_t sb;
        jmin_sb_init(&sb);
        jmin_sb_append(&sb, "{\"ok\":true,\"applied\":");
        append_version_array(&sb, res.applied_versions, res.applied_count);
        jmin_sb_append(&sb, ",\"skipped\":");
        append_version_array(&sb, res.skipped_versions, res.skipped_count);
        jmin_sb_append(&sb, ",\"schema_version\":");
        if (has_version) {
            jmin_sb_append_json_i64(&sb, (int64_t)schema_version);
        } else {
            jmin_sb_append(&sb, "null");
        }
        jmin_sb_append(&sb, "}\n");
        char *json = jmin_sb_take(&sb);
        if (json == NULL) {
            prospecta_pg_migrate_result_free(&res);
            fprintf(stderr, "error: out of memory formatting migrate output\n");
            return 1;
        }
        fputs(json, stdout);
        free(json);
    } else {
        print_version_list("Applied", res.applied_versions, res.applied_count);
        print_version_list("Skipped", res.skipped_versions, res.skipped_count);
        if (has_version) {
            printf("Schema version: %" PRId32 "\n", schema_version);
        } else {
            printf("Schema version: None\n");
        }
    }

    prospecta_pg_migrate_result_free(&res);
    return 0;
}

static bool probe_database_and_bank_dim(
    const char *db_url,
    const char *schema,
    const char *bank_id,
    uint32_t connect_timeout_ms,
    bool *out_has_bank_dim,
    int64_t *out_bank_dim,
    char *err_buf,
    size_t err_cap
) {
    *out_has_bank_dim = false;
    *out_bank_dim = 0;

    if (db_url == NULL || db_url[0] == '\0') {
        snprintf(err_buf, err_cap, "database unavailable (DATABASE_URL not set)");
        return false;
    }

    if (schema != NULL && !prospecta_pg_pool_validate_schema_name(schema)) {
        snprintf(err_buf, err_cap, "database unavailable (invalid schema name: %s)", schema);
        return false;
    }

    prospecta_pg_pool_config_t pcfg = {
        .conninfo = db_url,
        .schema = schema,
        .max_size = 1u,
        .idle_timeout_ms = 5000u,
        .acquire_timeout_ms = connect_timeout_ms,
        .connect_timeout_ms = connect_timeout_ms,
        .statement_timeout_ms = 0u,
    };

    prospecta_pg_pool_t *pool = NULL;
    prospecta_pg_pool_status_t pst = prospecta_pg_pool_create(&pcfg, &pool);
    if (pst != PROSPECTA_PG_POOL_OK || pool == NULL) {
        snprintf(err_buf, err_cap, "database unavailable (%s)", prospecta_pg_pool_status_str(pst));
        return false;
    }

    PGconn *conn = NULL;
    pst = prospecta_pg_pool_acquire(pool, &conn);
    if (pst != PROSPECTA_PG_POOL_OK || conn == NULL) {
        snprintf(err_buf, err_cap, "database unavailable (%s)", prospecta_pg_pool_status_str(pst));
        prospecta_pg_pool_destroy(pool);
        return false;
    }

    if (schema != NULL) {
        const char *sp[1] = {schema};
        PGresult *priv = PQexecParams(
            conn,
            "SELECT has_schema_privilege($1, 'USAGE'), has_schema_privilege($1, 'CREATE')",
            1,
            NULL,
            sp,
            NULL,
            NULL,
            0
        );
        if (priv == NULL || PQresultStatus(priv) != PGRES_TUPLES_OK || PQntuples(priv) < 1) {
            const char *pq_err = PQerrorMessage(conn);
            snprintf(err_buf, err_cap, "database unavailable (schema check failed: %s)",
                     (pq_err != NULL && pq_err[0] != '\0') ? pq_err : "unknown");
            sanitize_single_line(err_buf);
            if (priv != NULL) PQclear(priv);
            prospecta_pg_pool_discard(pool, conn);
            prospecta_pg_pool_destroy(pool);
            return false;
        }
        bool has_usage = (strcmp(PQgetvalue(priv, 0, 0), "t") == 0);
        bool has_create = (strcmp(PQgetvalue(priv, 0, 1), "t") == 0);
        PQclear(priv);
        if (!has_usage || !has_create) {
            snprintf(err_buf, err_cap, "database unavailable (schema %s not writable)", schema);
            prospecta_pg_pool_release(pool, conn);
            prospecta_pg_pool_destroy(pool);
            return false;
        }
    }

    PGresult *ping = PQexec(conn, "SELECT 1");
    if (ping == NULL || PQresultStatus(ping) != PGRES_TUPLES_OK) {
        const char *pq_err = PQerrorMessage(conn);
        snprintf(err_buf, err_cap, "database unavailable (%s)",
                 (pq_err != NULL && pq_err[0] != '\0') ? pq_err : "SELECT 1 failed");
        sanitize_single_line(err_buf);
        if (ping != NULL) PQclear(ping);
        prospecta_pg_pool_discard(pool, conn);
        prospecta_pg_pool_destroy(pool);
        return false;
    }
    PQclear(ping);

    if (bank_id != NULL && bank_id[0] != '\0') {
        const char *bp[1] = {bank_id};
        PGresult *bres = PQexecParams(
            conn,
            "SELECT embedding_dim FROM banks WHERE bank_id = $1",
            1,
            NULL,
            bp,
            NULL,
            NULL,
            0
        );
        if (bres != NULL && PQresultStatus(bres) == PGRES_TUPLES_OK && PQntuples(bres) > 0 &&
            !PQgetisnull(bres, 0, 0)) {
            int64_t dim = strtoll(PQgetvalue(bres, 0, 0), NULL, 10);
            if (dim > 0) {
                *out_has_bank_dim = true;
                *out_bank_dim = dim;
            }
        }
        if (bres != NULL) {
            PQclear(bres);
        }
    }

    prospecta_pg_pool_release(pool, conn);
    prospecta_pg_pool_destroy(pool);
    return true;
}

static bool probe_embedder(
    const char *base_url,
    const char *api_key,
    const char *model,
    uint32_t connect_timeout_ms,
    uint32_t embed_timeout_ms,
    size_t *out_dims,
    char *err_buf,
    size_t err_cap
) {
    *out_dims = 0u;
    if (base_url == NULL || base_url[0] == '\0' || model == NULL || model[0] == '\0') {
        snprintf(err_buf, err_cap,
                 "embedder unavailable (PROSPECTA_EMBED_BASE_URL / PROSPECTA_EMBED_MODEL not set)");
        return false;
    }

    prospecta_embed_config_t ecfg = {
        .base_url = base_url,
        .api_key = (api_key != NULL && api_key[0] != '\0') ? api_key : NULL,
        .model = model,
        .batch_size = 1u,
        .timeout_ms = embed_timeout_ms,
        .connect_timeout_ms = connect_timeout_ms,
    };
    prospecta_embed_client_t *client = prospecta_embed_client_create(&ecfg);
    if (client == NULL) {
        snprintf(err_buf, err_cap, "embedder unavailable (failed to initialize embed client)");
        return false;
    }

    const char *probe_texts[1] = {"prospecta health probe"};
    prospecta_embed_result_t eres = {0};
    prospecta_embed_status_t est = prospecta_embed_texts(client, probe_texts, 1u, &eres);
    if (est != PROSPECTA_EMBED_OK || eres.dims == 0u) {
        const char *detail = (eres.error_message != NULL && eres.error_message[0] != '\0')
            ? eres.error_message
            : prospecta_embed_status_str(est);
        snprintf(err_buf, err_cap, "embedder unavailable (%s)", detail);
        sanitize_single_line(err_buf);
        prospecta_embed_result_free(&eres);
        prospecta_embed_client_destroy(client);
        return false;
    }

    *out_dims = eres.dims;
    prospecta_embed_result_free(&eres);
    prospecta_embed_client_destroy(client);
    return true;
}

int prospecta_cli_cmd_health(const prospecta_cli_health_opts_t *opts) {
    if (opts == NULL) {
        fprintf(stdout, "PROSPECTA DOWN: invalid health options\n");
        return 1;
    }

    const char *db_url = nonempty_or_env(opts->database_url, "DATABASE_URL");
    const char *schema = nonempty_or_env(opts->schema, "PROSPECTA_SCHEMA");
    const char *bank_id = nonempty_or_env(opts->bank_id, "PROSPECTA_BANK");
    if (bank_id == NULL) {
        bank_id = CLI_DEFAULT_BANK_ID;
    }
    const char *embed_url = nonempty_or_env(opts->embed_base_url, "PROSPECTA_EMBED_BASE_URL");
    const char *embed_key = nonempty_or_env(opts->embed_api_key, "OPENROUTER_API_KEY");
    const char *embed_model = nonempty_or_env(opts->embed_model, "PROSPECTA_EMBED_MODEL");

    uint32_t conn_timeout = opts->connect_timeout_ms != 0u
        ? opts->connect_timeout_ms
        : CLI_DEFAULT_CONNECT_TIMEOUT_MS;
    uint32_t emb_timeout = opts->embed_timeout_ms != 0u
        ? opts->embed_timeout_ms
        : CLI_DEFAULT_EMBED_TIMEOUT_MS;

    char db_err[512] = {0};
    bool has_bank_dim = false;
    int64_t bank_dim = 0;
    bool db_ok = probe_database_and_bank_dim(
        db_url, schema, bank_id, conn_timeout, &has_bank_dim, &bank_dim, db_err, sizeof(db_err));

    char emb_err[512] = {0};
    size_t embed_dim = 0u;
    bool emb_ok = probe_embedder(
        embed_url, embed_key, embed_model, conn_timeout, emb_timeout, &embed_dim, emb_err, sizeof(emb_err));

    char dim_err[512] = {0};
    bool dim_mismatch = false;
    if (emb_ok && has_bank_dim && (int64_t)embed_dim != bank_dim) {
        dim_mismatch = true;
        snprintf(dim_err, sizeof(dim_err),
                 "embedder %s dim=%zu does not match bank '%s' embedding_dim=%" PRId64,
                 embed_model, embed_dim, bank_id, bank_dim);
    }

    bool all_ok = db_ok && emb_ok && !dim_mismatch;
    if (opts->json_output) {
        jmin_sb_t sb;
        jmin_sb_init(&sb);
        jmin_sb_append(&sb, "{\"ok\":");
        jmin_sb_append_json_bool(&sb, all_ok);
        jmin_sb_append(&sb, ",\"database_ok\":");
        jmin_sb_append_json_bool(&sb, db_ok);
        jmin_sb_append(&sb, ",\"embedder_ok\":");
        jmin_sb_append_json_bool(&sb, emb_ok && !dim_mismatch);
        jmin_sb_append(&sb, ",\"embed_model\":");
        jmin_sb_append_json_str_or_null(&sb, embed_model);
        jmin_sb_append(&sb, ",\"embed_dim\":");
        if (emb_ok) {
            jmin_sb_append_json_u64(&sb, (uint64_t)embed_dim);
        } else {
            jmin_sb_append(&sb, "null");
        }
        jmin_sb_append(&sb, ",\"bank_id\":");
        jmin_sb_append_json_str(&sb, bank_id);
        jmin_sb_append(&sb, ",\"bank_dim\":");
        if (has_bank_dim) {
            jmin_sb_append_json_i64(&sb, bank_dim);
        } else {
            jmin_sb_append(&sb, "null");
        }
        jmin_sb_append(&sb, ",\"problems\":[");
        bool first = true;
        if (!db_ok) {
            jmin_sb_append_json_str(&sb, db_err);
            first = false;
        }
        if (!emb_ok) {
            if (!first) jmin_sb_append_char(&sb, ',');
            jmin_sb_append_json_str(&sb, emb_err);
            first = false;
        } else if (dim_mismatch) {
            if (!first) jmin_sb_append_char(&sb, ',');
            jmin_sb_append_json_str(&sb, dim_err);
        }
        jmin_sb_append(&sb, "]}\n");
        char *json = jmin_sb_take(&sb);
        if (json != NULL) {
            fputs(json, stdout);
            free(json);
        }
        return all_ok ? 0 : 1;
    }

    if (!all_ok) {
        jmin_sb_t msg;
        jmin_sb_init(&msg);
        bool first = true;
        if (!db_ok) {
            jmin_sb_append(&msg, db_err);
            first = false;
        }
        if (!emb_ok) {
            if (!first) jmin_sb_append(&msg, "; ");
            jmin_sb_append(&msg, emb_err);
            first = false;
        } else if (dim_mismatch) {
            if (!first) jmin_sb_append(&msg, "; ");
            jmin_sb_append(&msg, dim_err);
        }
        char *joined = jmin_sb_take(&msg);
        sanitize_single_line(joined);
        printf("PROSPECTA DOWN: %s\n", joined != NULL ? joined : "unknown error");
        free(joined);
        return 1;
    }

    printf("PROSPECTA OK: database reachable, embedder %s dim=%zu\n", embed_model, embed_dim);
    return 0;
}
