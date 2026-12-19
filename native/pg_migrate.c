#define _POSIX_C_SOURCE 200809L
#include "pg_migrate.h"
#include "engine_sql.h"
#include "pg_session.h"
#include <dirent.h>

#define PROSPECTA_PG_MIGRATE_DEFAULT_CONNECT_TIMEOUT_MS 10000u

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

const char *prospecta_pg_migrate_status_str(prospecta_pg_migrate_status_t status) {
    switch (status) {
        case PROSPECTA_PG_MIGRATE_OK: return "ok";
        case PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG: return "invalid_arg";
        case PROSPECTA_PG_MIGRATE_ERR_OOM: return "oom";
        case PROSPECTA_PG_MIGRATE_ERR_IO: return "io";
        case PROSPECTA_PG_MIGRATE_ERR_CONNECT: return "connect";
        case PROSPECTA_PG_MIGRATE_ERR_SCHEMA: return "schema";
        case PROSPECTA_PG_MIGRATE_ERR_SQL: return "sql";
        case PROSPECTA_PG_MIGRATE_ERR_LOCK: return "lock";
        default: return "unknown";
    }
}

char *prospecta_pg_migrate_render_sql(const char *sql) {
    if (!sql) return NULL;
    program_t *p = engine_start("schema.render", "", sql, strlen(sql), 0, false);
    if (!p) return NULL;
    jmin_val_t *v = engine_inspect(p);
    char *result = jmin_obj_get_i64(v, "status", 500) == 200 ? dup_cstr(jmin_obj_get_str(v,"body",NULL)) : NULL;
    jmin_free(v);
    engine_drop(p);
    return result;
}

static char *read_file_text(const char *path, prospecta_pg_migrate_status_t *out_status) {
    FILE *fp = fopen(path, "rb");
    if (fp == NULL) {
        *out_status = PROSPECTA_PG_MIGRATE_ERR_IO;
        return NULL;
    }
    char *text = NULL;
    size_t cap = 0;
    ssize_t n = getdelim(&text, &cap, '\0', fp);
    bool ok = feof(fp) && !ferror(fp);
    fclose(fp);
    if (!ok) { /* Includes embedded NUL: never execute a truncated script. */
        free(text);
        *out_status = PROSPECTA_PG_MIGRATE_ERR_IO;
        return NULL;
    }
    if (n < 0) { free(text); text = dup_cstr(""); }
    *out_status = text ? PROSPECTA_PG_MIGRATE_OK : PROSPECTA_PG_MIGRATE_ERR_OOM;
    return text;
}

void prospecta_pg_migrate_free_entries(
    prospecta_pg_migration_entry_t *entries,
    size_t count
) {
    if (entries == NULL) {
        return;
    }
    for (size_t i = 0u; i < count; i++) {
        free((void *)entries[i].name);
        free((void *)entries[i].sql);
    }
    free(entries);
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_discover_dir(
    const char *migrations_dir,
    prospecta_pg_migration_entry_t **out_entries,
    size_t *out_count
) {
    if (out_entries != NULL) {
        *out_entries = NULL;
    }
    if (out_count != NULL) {
        *out_count = 0u;
    }
    if (migrations_dir == NULL || migrations_dir[0] == '\0' ||
        out_entries == NULL || out_count == NULL) {
        return PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG;
    }

    struct dirent **files = NULL;
    int n = scandir(migrations_dir, &files, NULL, NULL);
    if (n < 0) return PROSPECTA_PG_MIGRATE_ERR_IO;
    prospecta_pg_migrate_status_t status = PROSPECTA_PG_MIGRATE_ERR_OOM;
    const char **names = calloc((size_t)n, sizeof(*names));
    program_t *p = engine_start("schema.discover", "", "{}", 2, 0, false);
    jmin_val_t *reply = NULL, *items = NULL;
    if (!names || !p) goto done;
    for (int i = 0; i < n; ++i) names[i] = files[i]->d_name;
    p = engine_advance(p, true, "", names, (size_t)n, 1, 0);
    if (!p) goto done;
    reply = engine_inspect(p);
    if (jmin_obj_get_i64(reply, "status", 500) != 200) goto done;
    items = jmin_parse_cstr(jmin_obj_get_str(reply, "body", ""), NULL);
    if (jmin_type(items) != JMIN_ARR) goto done;
    size_t count = jmin_arr_len(items);
    prospecta_pg_migration_entry_t *entries = count ? calloc(count, sizeof(*entries)) : NULL;
    if (count && !entries) goto done;
    for (size_t i = 0; i < count; ++i) {
        const jmin_val_t *item = jmin_arr_get(items, i);
        int64_t index = jmin_obj_get_i64(item, "index", -1);
        status = PROSPECTA_PG_MIGRATE_ERR_IO;
        if (index < 0 || index >= n) goto failed;
        entries[i].version = (int32_t)jmin_obj_get_i64(item, "version", 0);
        entries[i].name = dup_cstr(jmin_obj_get_str(item, "stem", NULL));
        size_t len = strlen(migrations_dir) + strlen(names[index]) + 2;
        status = PROSPECTA_PG_MIGRATE_ERR_OOM;
        if (!entries[i].name) goto failed;
        char *path = malloc(len);
        if (!path) goto failed;
        snprintf(path, len, "%s/%s", migrations_dir, names[index]);
        entries[i].sql = read_file_text(path, &status);
        free(path);
        if (!entries[i].sql) goto failed;
    }
    *out_entries = entries;
    *out_count = count;
    status = PROSPECTA_PG_MIGRATE_OK;
    goto done;
failed:
    prospecta_pg_migrate_free_entries(entries, count);
done:
    jmin_free(items);
    jmin_free(reply);
    engine_drop(p);
    free(names);
    for (int i = 0; i < n; ++i) free(files[i]);
    free(files);
    return status;
}

void prospecta_pg_migrate_result_free(prospecta_pg_migrate_result_t *result) {
    if (result == NULL) {
        return;
    }
    free(result->applied_versions);
    free(result->skipped_versions);
    free(result->error_message);
    memset(result, 0, sizeof(*result));
}

static bool versions(const jmin_val_t *obj, const char *key, int32_t **dest, size_t *len) {
    const jmin_val_t *values = jmin_obj_get(obj, key);
    if (jmin_type(values) != JMIN_ARR) return false;
    *len = jmin_arr_len(values);
    if (!*len) return true;
    *dest = calloc(*len, sizeof(**dest));
    if (!*dest) return false;
    for (size_t i = 0; i < *len; ++i) {
        int64_t v;
        if (!jmin_as_i64(jmin_arr_get(values, i), &v)) return false;
        (*dest)[i] = (int32_t)v;
    }
    return true;
}

/* Compatibility ABI: caller supplies one dedicated autocommit session.
 * No provider, pool or HTTP dependencies in the migration executable. */
static prospecta_pg_migrate_status_t session(PGconn *conn, const char *op, const char *payload,
        const char *schema, const char **catalog, size_t count, jmin_val_t **reply, char **error) {
    if (!conn || PQtransactionStatus(conn) != PQTRANS_IDLE) return PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG;
    program_t *p = engine_start(op, schema ? schema : "", payload, strlen(payload), 0, false);
    prospecta_pg_migrate_status_t result = PROSPECTA_PG_MIGRATE_ERR_SQL;
    while (p) {
        jmin_val_t *effect = engine_inspect(p);
        const char *kind = jmin_obj_get_str(effect, "op", "");
        if (!strcmp(kind, "migrations") && reply) {
            p = engine_advance(p, true, "", catalog, count, 3, 0);
        } else if (!strcmp(kind, "sql")) {
            p = sql_step(p, conn, jmin_obj_get_str(effect, "text", NULL), jmin_obj_get(effect, "params"), error);
        } else if (!strcmp(kind, "sleep")) {
            p = sleep_step(p, effect);
        } else {
            if (!strcmp(kind, "reply")) {
                int64_t status = jmin_obj_get_i64(effect, "status", 500);
                if (status == 200) result = PROSPECTA_PG_MIGRATE_OK;
                if (reply && status == 200) {
                    *reply = jmin_parse_cstr(jmin_obj_get_str(effect, "body", ""), NULL);
                    if (!*reply) result = PROSPECTA_PG_MIGRATE_ERR_OOM;
                } else if (error && !*error) {
                    *error = dup_cstr(jmin_obj_get_str(effect, "body", "migration failed"));
                }
                if (status == 403) result = PROSPECTA_PG_MIGRATE_ERR_SCHEMA;
                if (status == 400) result = PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG;
                if (status == 503) result = PROSPECTA_PG_MIGRATE_ERR_LOCK;
            }
            jmin_free(effect);
            break;
        }
        jmin_free(effect);
    }
    engine_drop(p);
    return result;
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_get_version(
    const char *conninfo,
    const char *schema,
    int32_t *out_version,
    bool *out_has_version
) {
    if (out_version != NULL) {
        *out_version = 0;
    }
    if (out_has_version != NULL) {
        *out_has_version = false;
    }
    if (conninfo == NULL || conninfo[0] == '\0' || out_version == NULL || out_has_version == NULL) {
        return PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG;
    }

    const char *effective_schema = (schema != NULL && schema[0] != '\0') ? schema : NULL;
    if (effective_schema != NULL && !validate_schema_name(effective_schema)) {
        return PROSPECTA_PG_MIGRATE_ERR_SCHEMA;
    }

    PGconn *conn = connect_with_timeout(conninfo, effective_schema, 0, PROSPECTA_PG_MIGRATE_DEFAULT_CONNECT_TIMEOUT_MS, NULL);
    if (conn == NULL) {
        return PROSPECTA_PG_MIGRATE_ERR_CONNECT;
    }

    jmin_val_t *v = NULL;
    prospecta_pg_migrate_status_t status = session(conn, "schema.version", "{}", effective_schema, NULL, 0, &v, NULL);
    PQfinish(conn);
    if (status != PROSPECTA_PG_MIGRATE_OK) return status;
    int64_t n;
    *out_has_version = jmin_as_i64(jmin_obj_get(v, "version"), &n);
    if (*out_has_version) *out_version = (int32_t)n;
    jmin_free(v);
    return status;
}

static prospecta_pg_migrate_status_t batch(PGconn *conn, const char *op, uint32_t size) {
    char payload[32];
    snprintf(payload, sizeof(payload), "{\"batch\":%" PRIu32 "}", size);
    return session(conn, op, payload, NULL, NULL, 0, NULL, NULL);
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_finish_0004(PGconn *conn, uint32_t size) {
    return batch(conn, "build.chunks", size);
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_finish_0005(PGconn *conn, uint32_t size) {
    return batch(conn, "build.filters", size);
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_ensure_exact_tsv_index(PGconn *conn, bool rebuild) {
    return session(conn, "build.exact", rebuild ? "{\"rebuild\":true}" : "{}", NULL, NULL, 0, NULL, NULL);
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_ensure_bank_lexical_indexes(PGconn *conn) {
    return session(conn, "build.lexical", "{}", NULL, NULL, 0, NULL, NULL);
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_run(
    const prospecta_pg_migrate_config_t *config,
    prospecta_pg_migrate_result_t *out_result
) {
    return prospecta_pg_migrate_report(config, out_result, NULL);
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_report(
    const prospecta_pg_migrate_config_t *config,
    prospecta_pg_migrate_result_t *out_result, char **json
) {
    if (json) *json = NULL;
    if (out_result == NULL) {
        return PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG;
    }
    memset(out_result, 0, sizeof(*out_result));

    if (config == NULL || config->conninfo == NULL || config->conninfo[0] == '\0') {
        out_result->status = PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG;
        out_result->error_message = dup_cstr("conninfo is required");
        return out_result->status;
    }

    const char *effective_schema = (config->schema != NULL && config->schema[0] != '\0') ? config->schema : NULL;
    if (effective_schema != NULL && !validate_schema_name(effective_schema)) {
        out_result->status = PROSPECTA_PG_MIGRATE_ERR_SCHEMA;
        out_result->error_message = dup_cstr("invalid Postgres schema name");
        return out_result->status;
    }

    uint32_t connect_timeout_ms = config->connect_timeout_ms != 0u
        ? config->connect_timeout_ms
        : PROSPECTA_PG_MIGRATE_DEFAULT_CONNECT_TIMEOUT_MS;
    const prospecta_pg_migration_entry_t *entries = NULL;
    size_t entry_count = 0u;
    prospecta_pg_migration_entry_t *owned_entries = NULL;
    size_t owned_count = 0u;

    if (config->entries != NULL && config->entry_count > 0u) {
        entries = config->entries;
        entry_count = config->entry_count;
    } else if (config->migrations_dir != NULL && config->migrations_dir[0] != '\0') {
        prospecta_pg_migrate_status_t dst = prospecta_pg_migrate_discover_dir(
            config->migrations_dir, &owned_entries, &owned_count);
        if (dst != PROSPECTA_PG_MIGRATE_OK) {
            out_result->status = dst;
            out_result->error_message = dup_cstr("failed to discover migration files");
            return out_result->status;
        }
        entries = owned_entries;
        entry_count = owned_count;
    } else {
        out_result->status = PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG;
        out_result->error_message = dup_cstr("either entries or migrations_dir must be provided");
        return out_result->status;
    }

    PGconn *conn = connect_with_timeout(config->conninfo, effective_schema, 0, connect_timeout_ms, &out_result->error_message);
    out_result->status = PROSPECTA_PG_MIGRATE_ERR_CONNECT;
    if (conn) {
        const char **catalog = calloc(entry_count ? entry_count : 1, 3 * sizeof(*catalog));
        char (*numbers)[16] = calloc(entry_count ? entry_count : 1, sizeof(*numbers));
        out_result->status = PROSPECTA_PG_MIGRATE_ERR_OOM;
        if (catalog && numbers) {
            for (size_t i = 0; i < entry_count; ++i) {
                snprintf(numbers[i], sizeof(numbers[i]), "%" PRId32, entries[i].version);
                catalog[3*i] = numbers[i];
                catalog[3*i+1] = entries[i].name ? entries[i].name : "";
                catalog[3*i+2] = entries[i].sql;
            }
            char payload[64];
            snprintf(payload, sizeof(payload), "{\"batch\":%" PRIu32 ",\"skip\":%s}",
                     config->backfill_batch_size, config->skip_post_commit ? "true" : "false");
            jmin_val_t *v = NULL;
            out_result->status = session(conn, "schema.migrate", payload, effective_schema, catalog,
                                         entry_count, &v, &out_result->error_message);
            if (v) {
                if (json) {
                    *json = jmin_serialize(v);
                    if (!*json) out_result->status = PROSPECTA_PG_MIGRATE_ERR_OOM;
                } else if (!versions(v, "applied", &out_result->applied_versions, &out_result->applied_count) ||
                    !versions(v, "skipped", &out_result->skipped_versions, &out_result->skipped_count))
                    out_result->status = PROSPECTA_PG_MIGRATE_ERR_OOM;
                out_result->highest_version = (int32_t)jmin_obj_get_i64(v, "highest", 0);
                jmin_free(v);
            }
        }
        free(catalog);
        free(numbers);
        PQfinish(conn);
    }
    prospecta_pg_migrate_free_entries(owned_entries, owned_count);
    return out_result->status;
}
