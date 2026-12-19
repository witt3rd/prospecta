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
#define CLI_DEFAULT_MIGRATIONS_DIR "db/migrations"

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
