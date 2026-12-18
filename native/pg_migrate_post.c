#define _POSIX_C_SOURCE 200809L
#include "pg_migrate.h"
#include "json_min.h"
#include "bank_index.h"

#include <ctype.h>
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define PROSPECTA_PG_MIGRATE_DEFAULT_BATCH_SIZE 5000u
#define PROSPECTA_BUILDER_LOCK_POLL_NS 50000000L /* 50 ms, matching builder_locks.POLL_SECONDS */

/* =========================================================================
 * libpq Helpers & Builder Advisory Locks
 * ========================================================================= */

static bool exec_cmd_ok(PGconn *conn, const char *sql) {
    PGresult *res = PQexec(conn, sql);
    if (res == NULL) {
        return false;
    }
    ExecStatusType st = PQresultStatus(res);
    bool ok = (st == PGRES_COMMAND_OK || st == PGRES_TUPLES_OK);
    PQclear(res);
    return ok;
}

static bool drop_index_concurrently_if_exists(PGconn *conn, const char *index_name) {
    char sql[160];
    int n = snprintf(sql, sizeof(sql), "DROP INDEX CONCURRENTLY IF EXISTS \"%s\"", index_name);
    if (n <= 0 || (size_t)n >= sizeof(sql)) {
        return false;
    }
    return exec_cmd_ok(conn, sql);
}

static void sleep_poll_interval(void) {
    struct timespec req = {.tv_sec = 0, .tv_nsec = PROSPECTA_BUILDER_LOCK_POLL_NS};
    while (nanosleep(&req, &req) == -1 && errno == EINTR) {
    }
}

static bool acquire_builder_locks(PGconn *conn, size_t *out_taken) {
    static const int64_t keys[4] = {
        PROSPECTA_BUILDER_LOCK_0004,
        PROSPECTA_BUILDER_LOCK_0005,
        PROSPECTA_BUILDER_LOCK_KW,
        PROSPECTA_BUILDER_LOCK_ETSV
    };
    *out_taken = 0u;
    for (size_t i = 0u; i < 4u; i++) {
        char key_buf[32];
        snprintf(key_buf, sizeof(key_buf), "%" PRId64, keys[i]);
        const char *params[1] = {key_buf};
        for (;;) {
            PGresult *res = PQexecParams(
                conn,
                "SELECT pg_try_advisory_lock($1::bigint)",
                1,
                NULL,
                params,
                NULL,
                NULL,
                0
            );
            if (res == NULL || PQresultStatus(res) != PGRES_TUPLES_OK || PQntuples(res) < 1) {
                if (res != NULL) {
                    PQclear(res);
                }
                return false;
            }
            bool got = (strcmp(PQgetvalue(res, 0, 0), "t") == 0);
            PQclear(res);
            if (got) {
                (*out_taken)++;
                break;
            }
            sleep_poll_interval();
        }
    }
    return true;
}

static void release_builder_locks(PGconn *conn, size_t taken) {
    static const int64_t keys[4] = {
        PROSPECTA_BUILDER_LOCK_0004,
        PROSPECTA_BUILDER_LOCK_0005,
        PROSPECTA_BUILDER_LOCK_KW,
        PROSPECTA_BUILDER_LOCK_ETSV
    };
    if (conn == NULL || taken == 0u) {
        return;
    }
    if (taken > 4u) {
        taken = 4u;
    }
    for (size_t i = taken; i > 0u; i--) {
        char key_buf[32];
        snprintf(key_buf, sizeof(key_buf), "%" PRId64, keys[i - 1u]);
        const char *params[1] = {key_buf};
        PGresult *res = PQexecParams(
            conn,
            "SELECT pg_advisory_unlock($1::bigint)",
            1,
            NULL,
            params,
            NULL,
            NULL,
            0
        );
        if (res != NULL) {
            PQclear(res);
        }
    }
}

static bool build_pg_text_array_literal(const char *const *items, size_t count, jmin_sb_t *sb) {
    jmin_sb_init(sb);
    if (!jmin_sb_append_char(sb, '{')) {
        jmin_sb_free(sb);
        return false;
    }
    for (size_t i = 0u; i < count; i++) {
        if (i > 0u && !jmin_sb_append_char(sb, ',')) {
            jmin_sb_free(sb);
            return false;
        }
        if (!jmin_sb_append_char(sb, '"')) {
            jmin_sb_free(sb);
            return false;
        }
        for (const char *p = items[i]; *p != '\0'; p++) {
            if (*p == '"' || *p == '\\') {
                if (!jmin_sb_append_char(sb, '\\')) {
                    jmin_sb_free(sb);
                    return false;
                }
            }
            if (!jmin_sb_append_char(sb, *p)) {
                jmin_sb_free(sb);
                return false;
            }
        }
        if (!jmin_sb_append_char(sb, '"')) {
            jmin_sb_free(sb);
            return false;
        }
    }
    if (!jmin_sb_append_char(sb, '}') || sb->oom) {
        jmin_sb_free(sb);
        return false;
    }
    return true;
}

typedef struct {
    char *bank_id;
    int32_t embedding_dim;
} bank_row_t;

static void free_bank_rows(bank_row_t *rows, size_t count) {
    if (rows == NULL) {
        return;
    }
    for (size_t i = 0u; i < count; i++) {
        free(rows[i].bank_id);
    }
    free(rows);
}

static bool drop_invalid_indexes(
    PGconn *conn,
    const char *table_name,
    const char *const *index_names,
    size_t index_count
) {
    if (index_count == 0u) {
        return true;
    }
    jmin_sb_t arr_sb;
    if (!build_pg_text_array_literal(index_names, index_count, &arr_sb)) {
        return false;
    }
    const char *params[2] = {table_name, arr_sb.data};
    PGresult *res = PQexecParams(
        conn,
        "SELECT c.relname FROM pg_index i "
        "JOIN pg_class c ON c.oid = i.indexrelid "
        "WHERE i.indrelid = to_regclass($1) AND NOT i.indisvalid "
        "AND c.relname = ANY($2::text[])",
        2,
        NULL,
        params,
        NULL,
        NULL,
        0
    );
    jmin_sb_free(&arr_sb);
    if (res == NULL || PQresultStatus(res) != PGRES_TUPLES_OK) {
        if (res != NULL) {
            PQclear(res);
        }
        return false;
    }
    int nrows = PQntuples(res);
    bool ok = true;
    for (int i = 0; i < nrows; i++) {
        const char *name = PQgetvalue(res, i, 0);
        if (!drop_index_concurrently_if_exists(conn, name)) {
            ok = false;
            break;
        }
    }
    PQclear(res);
    return ok;
}

/* =========================================================================
 * 0004 Backfill & Index Helpers
 * ========================================================================= */

prospecta_pg_migrate_status_t prospecta_pg_migrate_finish_0004(
    PGconn *conn,
    uint32_t batch_size
) {
    if (conn == NULL || PQstatus(conn) != CONNECTION_OK) {
        return PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG;
    }
    uint32_t eff_batch = batch_size != 0u ? batch_size : PROSPECTA_PG_MIGRATE_DEFAULT_BATCH_SIZE;

    size_t locks_taken = 0u;
    if (!acquire_builder_locks(conn, &locks_taken)) {
        release_builder_locks(conn, locks_taken);
        return PROSPECTA_PG_MIGRATE_ERR_LOCK;
    }

    prospecta_pg_migrate_status_t status = PROSPECTA_PG_MIGRATE_OK;
    bank_row_t *banks = NULL;
    size_t bank_count = 0u;
    char **ours = NULL;
    size_t ours_count = 0u;

    char batch_buf[24];
    snprintf(batch_buf, sizeof(batch_buf), "%" PRIu32, eff_batch);
    const char *batch_params[1] = {batch_buf};

    for (;;) {
        PGresult *res = PQexecParams(
            conn,
            "WITH batch AS ("
            "  SELECT id FROM memory_items "
            "  WHERE kind = 'question' "
            "    AND created_at <= (SELECT applied_at FROM prospecta_schema_version WHERE version = 4) "
            "    AND metadata->>'chunk_index' ~ '^[0-9]{1,9}$' "
            "    AND metadata->>'start_char' ~ '^[0-9]{1,9}$' "
            "    AND metadata->>'end_char' ~ '^[0-9]{1,9}$' "
            "  LIMIT $1::integer "
            "  FOR UPDATE SKIP LOCKED"
            ") "
            "UPDATE memory_items m "
            "SET kind = 'chunk', "
            "    ordinal = (m.metadata->>'chunk_index')::integer, "
            "    char_start = (m.metadata->>'start_char')::integer, "
            "    char_end = (m.metadata->>'end_char')::integer "
            "FROM batch WHERE m.id = batch.id",
            1,
            NULL,
            batch_params,
            NULL,
            NULL,
            0
        );
        if (res == NULL || PQresultStatus(res) != PGRES_COMMAND_OK) {
            if (res != NULL) {
                PQclear(res);
            }
            status = PROSPECTA_PG_MIGRATE_ERR_SQL;
            goto cleanup;
        }
        const char *tuples_str = PQcmdTuples(res);
        long affected = (tuples_str != NULL && tuples_str[0] != '\0') ? strtol(tuples_str, NULL, 10) : 0L;
        PQclear(res);
        if (affected <= 0L) {
            break;
        }
    }

    {
        PGresult *bres = PQexec(conn, "SELECT bank_id, embedding_dim FROM banks");
        if (bres == NULL || PQresultStatus(bres) != PGRES_TUPLES_OK) {
            if (bres != NULL) {
                PQclear(bres);
            }
            status = PROSPECTA_PG_MIGRATE_ERR_SQL;
            goto cleanup;
        }
        int nrows = PQntuples(bres);
        bank_count = (size_t)(nrows > 0 ? nrows : 0);
        if (bank_count > 0u) {
            banks = calloc(bank_count, sizeof(*banks));
            if (banks == NULL) {
                PQclear(bres);
                status = PROSPECTA_PG_MIGRATE_ERR_OOM;
                goto cleanup;
            }
            for (size_t i = 0u; i < bank_count; i++) {
                const char *bid = PQgetvalue(bres, (int)i, 0);
                const char *dim_str = PQgetvalue(bres, (int)i, 1);
                if (!prospecta_source_is_valid_bank_id(bid)) {
                    PQclear(bres);
                    status = PROSPECTA_PG_MIGRATE_ERR_SQL;
                    goto cleanup;
                }
                size_t bid_len = strlen(bid);
                banks[i].bank_id = malloc(bid_len + 1u);
                if (banks[i].bank_id == NULL) {
                    PQclear(bres);
                    status = PROSPECTA_PG_MIGRATE_ERR_OOM;
                    goto cleanup;
                }
                memcpy(banks[i].bank_id, bid, bid_len + 1u);
                banks[i].embedding_dim = (int32_t)strtol(dim_str, NULL, 10);
                if (banks[i].embedding_dim <= 0) {
                    PQclear(bres);
                    status = PROSPECTA_PG_MIGRATE_ERR_SQL;
                    goto cleanup;
                }
            }
        }
        PQclear(bres);
    }

    ours_count = 1u + bank_count;
    ours = calloc(ours_count, sizeof(*ours));
    if (ours == NULL) {
        status = PROSPECTA_PG_MIGRATE_ERR_OOM;
        goto cleanup;
    }
    ours[0] = "memory_items_bank_kind_idx";
    for (size_t i = 0u; i < bank_count; i++) {
        char *idx_name = malloc(64u);
        if (idx_name == NULL) {
            status = PROSPECTA_PG_MIGRATE_ERR_OOM;
            goto cleanup;
        }
        if (!bank_index_name(conn, banks[i].bank_id, "embedding", idx_name)) {
            free(idx_name);
            status = PROSPECTA_PG_MIGRATE_ERR_SQL;
            goto cleanup;
        }
        ours[1u + i] = idx_name;
    }

    if (!drop_invalid_indexes(conn, "memory_items", (const char *const *)ours, ours_count)) {
        status = PROSPECTA_PG_MIGRATE_ERR_SQL;
        goto cleanup;
    }

    if (!exec_cmd_ok(
            conn,
            "CREATE INDEX CONCURRENTLY IF NOT EXISTS memory_items_bank_kind_idx "
            "ON memory_items (bank_id, kind)")) {
        status = PROSPECTA_PG_MIGRATE_ERR_SQL;
        goto cleanup;
    }

    for (size_t i = 0u; i < bank_count; i++) {
        char sql[512];
        int n = snprintf(
            sql,
            sizeof(sql),
            "CREATE INDEX CONCURRENTLY IF NOT EXISTS %s "
            "ON memory_items USING hnsw ((embedding::vector(%" PRId32 ")) vector_cosine_ops) "
            "WITH (m = 16, ef_construction = 64) "
            "WHERE bank_id = '%s' AND kind = 'chunk'",
            ours[1u + i],
            banks[i].embedding_dim,
            banks[i].bank_id
        );
        if (n <= 0 || (size_t)n >= sizeof(sql) || !exec_cmd_ok(conn, sql)) {
            status = PROSPECTA_PG_MIGRATE_ERR_SQL;
            goto cleanup;
        }
    }

cleanup:
    if (ours != NULL) {
        for (size_t i = 1u; i < ours_count; i++) {
            free(ours[i]);
        }
        free(ours);
    }
    free_bank_rows(banks, bank_count);
    release_builder_locks(conn, locks_taken);
    return status;
}

/* =========================================================================
 * 0005 Document Filter Backfill & Index Helpers
 * ========================================================================= */

static bool is_valid_calendar_date(int y, int m, int d) {
    if (y < 1 || y > 9999 || m < 1 || m > 12 || d < 1) {
        return false;
    }
    static const int mdays[12] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    int dim = mdays[m - 1];
    if (m == 2) {
        bool leap = ((y % 4 == 0) && (y % 100 != 0)) || (y % 400 == 0);
        if (leap) {
            dim = 29;
        }
    }
    return d <= dim;
}

static bool parse_iso_date_prefix(const char *raw, char out_iso[11]) {
    if (raw == NULL) {
        return false;
    }
    while (*raw != '\0' && isspace((unsigned char)*raw)) {
        raw++;
    }
    if (strlen(raw) < 10u) {
        return false;
    }
    for (size_t i = 0u; i < 10u; i++) {
        if (i == 4u || i == 7u) {
            if (raw[i] != '-') {
                return false;
            }
        } else if (!isdigit((unsigned char)raw[i])) {
            return false;
        }
    }
    int y = (raw[0] - '0') * 1000 + (raw[1] - '0') * 100 + (raw[2] - '0') * 10 + (raw[3] - '0');
    int m = (raw[5] - '0') * 10 + (raw[6] - '0');
    int d = (raw[8] - '0') * 10 + (raw[9] - '0');
    if (!is_valid_calendar_date(y, m, d)) {
        return false;
    }
    snprintf(out_iso, 11u, "%04d-%02d-%02d", y, m, d);
    return true;
}

static char *extract_trimmed_scalar_text(const jmin_val_t *v) {
    if (v == NULL) {
        return NULL;
    }
    if (jmin_type(v) == JMIN_ARR) {
        if (jmin_arr_len(v) == 0u) {
            return NULL;
        }
        v = jmin_arr_get(v, 0);
    }
    if (v == NULL) {
        return NULL;
    }
    if (jmin_type(v) == JMIN_STR) {
        size_t len;
        const char *s = jmin_as_str(v, &len);
        size_t start = 0u;
        while (start < len && isspace((unsigned char)s[start])) {
            start++;
        }
        size_t end = len;
        while (end > start && isspace((unsigned char)s[end - 1u])) {
            end--;
        }
        if (end == start) {
            return NULL;
        }
        char *out = malloc(end - start + 1u);
        if (out != NULL) {
            memcpy(out, s + start, end - start);
            out[end - start] = '\0';
        }
        return out;
    }
    if (jmin_type(v) == JMIN_NUM) {
        char buf[64];
        int64_t integer;
        if (jmin_as_strict_i64(v, &integer)) {
            snprintf(buf, sizeof(buf), "%" PRId64, integer);
        } else {
            double x;
            if (!jmin_as_f64(v, &x)) return NULL;
            snprintf(buf, sizeof(buf), "%.17g", x);
        }
        size_t n = strlen(buf);
        char *out = malloc(n + 1u);
        if (out != NULL) {
            memcpy(out, buf, n + 1u);
        }
        return out;
    }
    return NULL;
}

static void extract_doc_filter_fields(
    const char *meta_json,
    bool *out_has_date,
    char out_date[11],
    char **out_person,
    char **out_source_kind
) {
    *out_has_date = false;
    out_date[0] = '\0';
    *out_person = NULL;
    *out_source_kind = NULL;

    if (meta_json == NULL || meta_json[0] == '\0') {
        return;
    }
    jmin_val_t *obj = jmin_parse_cstr(meta_json, NULL);
    if (obj == NULL || jmin_type(obj) != JMIN_OBJ) {
        jmin_free(obj);
        return;
    }

    static const char *const date_keys[3] = {"created_on", "created", "date"};
    for (size_t i = 0u; i < 3u; i++) {
        const jmin_val_t *fv = jmin_obj_get(obj, date_keys[i]);
        const char *s = jmin_as_str(fv, NULL);
        if (s != NULL && parse_iso_date_prefix(s, out_date)) {
            *out_has_date = true;
            break;
        }
    }

    *out_person = extract_trimmed_scalar_text(jmin_obj_get(obj, "person"));

    static const char *const kind_keys[2] = {"source_kind", "type"};
    for (size_t i = 0u; i < 2u; i++) {
        char *k = extract_trimmed_scalar_text(jmin_obj_get(obj, kind_keys[i]));
        if (k != NULL) {
            *out_source_kind = k;
            break;
        }
    }

    jmin_free(obj);
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_finish_0005(
    PGconn *conn,
    uint32_t batch_size
) {
    if (conn == NULL || PQstatus(conn) != CONNECTION_OK) {
        return PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG;
    }
    uint32_t eff_batch = batch_size != 0u ? batch_size : PROSPECTA_PG_MIGRATE_DEFAULT_BATCH_SIZE;

    size_t locks_taken = 0u;
    if (!acquire_builder_locks(conn, &locks_taken)) {
        release_builder_locks(conn, locks_taken);
        return PROSPECTA_PG_MIGRATE_ERR_LOCK;
    }

    prospecta_pg_migrate_status_t status = PROSPECTA_PG_MIGRATE_OK;
    char *after = NULL;
    char batch_buf[24];
    snprintf(batch_buf, sizeof(batch_buf), "%" PRIu32, eff_batch);

    for (;;) {
        const char *sel_params[2] = {after, batch_buf};
        PGresult *res = PQexecParams(
            conn,
            "SELECT id, document_metadata::text FROM documents "
            "WHERE ($1::uuid IS NULL OR id > $1::uuid) "
            "AND created_on IS NULL AND person IS NULL AND source_kind IS NULL "
            "AND document_metadata ?| ARRAY['created_on','created','date',"
            "'person','source_kind','type'] "
            "ORDER BY id LIMIT $2::integer",
            2,
            NULL,
            sel_params,
            NULL,
            NULL,
            0
        );
        if (res == NULL || PQresultStatus(res) != PGRES_TUPLES_OK) {
            if (res != NULL) {
                PQclear(res);
            }
            status = PROSPECTA_PG_MIGRATE_ERR_SQL;
            goto cleanup;
        }

        int nrows = PQntuples(res);
        for (int i = 0; i < nrows; i++) {
            const char *doc_id = PQgetvalue(res, i, 0);
            const char *meta_json = PQgetisnull(res, i, 1) ? NULL : PQgetvalue(res, i, 1);

            bool has_date = false;
            char date_iso[11];
            char *person = NULL;
            char *source_kind = NULL;
            extract_doc_filter_fields(meta_json, &has_date, date_iso, &person, &source_kind);

            if (has_date || person != NULL || source_kind != NULL) {
                const char *upd_params[4] = {
                    has_date ? date_iso : NULL,
                    person,
                    source_kind,
                    doc_id
                };
                PGresult *ures = PQexecParams(
                    conn,
                    "UPDATE documents SET created_on = $1::date, "
                    "person = $2::text, source_kind = $3::text "
                    "WHERE id = $4::uuid AND created_on IS NULL AND person IS NULL "
                    "AND source_kind IS NULL",
                    4,
                    NULL,
                    upd_params,
                    NULL,
                    NULL,
                    0
                );
                if (ures == NULL || PQresultStatus(ures) != PGRES_COMMAND_OK) {
                    if (ures != NULL) {
                        PQclear(ures);
                    }
                    free(person);
                    free(source_kind);
                    PQclear(res);
                    status = PROSPECTA_PG_MIGRATE_ERR_SQL;
                    goto cleanup;
                }
                PQclear(ures);
            }

            free(person);
            free(source_kind);
        }

        if ((uint32_t)nrows < eff_batch) {
            PQclear(res);
            break;
        }

        const char *last_id = PQgetvalue(res, nrows - 1, 0);
        size_t last_len = strlen(last_id);
        char *next_after = malloc(last_len + 1u);
        if (next_after == NULL) {
            PQclear(res);
            status = PROSPECTA_PG_MIGRATE_ERR_OOM;
            goto cleanup;
        }
        memcpy(next_after, last_id, last_len + 1u);
        free(after);
        after = next_after;
        PQclear(res);
    }

    static const char *const doc_indexes[2] = {
        "documents_bank_created_on_idx",
        "documents_bank_person_idx"
    };
    if (!drop_invalid_indexes(conn, "documents", doc_indexes, 2u)) {
        status = PROSPECTA_PG_MIGRATE_ERR_SQL;
        goto cleanup;
    }

    if (!exec_cmd_ok(
            conn,
            "CREATE INDEX CONCURRENTLY IF NOT EXISTS documents_bank_created_on_idx "
            "ON documents (bank_id, created_on)") ||
        !exec_cmd_ok(
            conn,
            "CREATE INDEX CONCURRENTLY IF NOT EXISTS documents_bank_person_idx "
            "ON documents (bank_id, person)")) {
        status = PROSPECTA_PG_MIGRATE_ERR_SQL;
        goto cleanup;
    }

cleanup:
    free(after);
    release_builder_locks(conn, locks_taken);
    return status;
}

/* =========================================================================
 * exact_tsv GIN Index Builder (migration 0020)
 * ========================================================================= */

static bool has_exact_tsv_index(PGconn *conn, bool *out_exists) {
    *out_exists = false;
    const char *params[1] = {"memory_items_exact_tsv_gin"};
    PGresult *res = PQexecParams(
        conn,
        "SELECT 1 FROM pg_index i "
        "JOIN pg_class c ON c.oid = i.indexrelid "
        "WHERE i.indrelid = to_regclass('memory_items') AND c.relname = $1 "
        "AND i.indisvalid AND i.indisready AND c.relnamespace = "
        "(SELECT relnamespace FROM pg_class WHERE oid = to_regclass('memory_items'))",
        1,
        NULL,
        params,
        NULL,
        NULL,
        0
    );
    if (res == NULL || PQresultStatus(res) != PGRES_TUPLES_OK) {
        if (res != NULL) {
            PQclear(res);
        }
        return false;
    }
    *out_exists = (PQntuples(res) > 0);
    PQclear(res);
    return true;
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_ensure_exact_tsv_index(
    PGconn *conn,
    bool rebuild
) {
    if (conn == NULL || PQstatus(conn) != CONNECTION_OK) {
        return PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG;
    }

    bool exists = false;
    if (!rebuild) {
        if (!has_exact_tsv_index(conn, &exists)) {
            return PROSPECTA_PG_MIGRATE_ERR_SQL;
        }
        if (exists) {
            return PROSPECTA_PG_MIGRATE_OK;
        }
    }

    size_t locks_taken = 0u;
    if (!acquire_builder_locks(conn, &locks_taken)) {
        release_builder_locks(conn, locks_taken);
        return PROSPECTA_PG_MIGRATE_ERR_LOCK;
    }

    prospecta_pg_migrate_status_t status = PROSPECTA_PG_MIGRATE_OK;
    if (!has_exact_tsv_index(conn, &exists)) {
        status = PROSPECTA_PG_MIGRATE_ERR_SQL;
        goto cleanup;
    }
    if (exists && !rebuild) {
        goto cleanup;
    }

    if (exists) {
        if (!drop_index_concurrently_if_exists(conn, "memory_items_exact_tsv_gin_new") ||
            !exec_cmd_ok(
                conn,
                "CREATE INDEX CONCURRENTLY \"memory_items_exact_tsv_gin_new\" "
                "ON memory_items USING GIN (exact_tsv)") ||
            !exec_cmd_ok(conn, "DROP INDEX CONCURRENTLY \"memory_items_exact_tsv_gin\"") ||
            !exec_cmd_ok(
                conn,
                "ALTER INDEX \"memory_items_exact_tsv_gin_new\" RENAME TO \"memory_items_exact_tsv_gin\"")) {
            status = PROSPECTA_PG_MIGRATE_ERR_SQL;
            goto cleanup;
        }
    } else {
        if (!drop_index_concurrently_if_exists(conn, "memory_items_exact_tsv_gin") ||
            !exec_cmd_ok(
                conn,
                "CREATE INDEX CONCURRENTLY \"memory_items_exact_tsv_gin\" "
                "ON memory_items USING GIN (exact_tsv)")) {
            status = PROSPECTA_PG_MIGRATE_ERR_SQL;
            goto cleanup;
        }
    }

cleanup:
    release_builder_locks(conn, locks_taken);
    return status;
}

/* =========================================================================
 * Per-Bank Partial GIN Lexical Index Builder
 * ========================================================================= */

typedef struct {
    char *index_name;
    char *bank_id;
    const char *column;
} wanted_lexical_idx_t;

static bool query_valid_lexical_names(
    PGconn *conn,
    const char *const *wanted_names,
    size_t wanted_count,
    bool *out_valid
) {
    memset(out_valid, 0, wanted_count * sizeof(bool));
    if (wanted_count == 0u) {
        return true;
    }
    jmin_sb_t arr_sb;
    if (!build_pg_text_array_literal(wanted_names, wanted_count, &arr_sb)) {
        return false;
    }
    const char *params[1] = {arr_sb.data};
    PGresult *res = PQexecParams(
        conn,
        "SELECT c.relname FROM pg_index i "
        "JOIN pg_class c ON c.oid = i.indexrelid "
        "WHERE i.indrelid = to_regclass('memory_items') AND i.indisvalid AND i.indisready "
        "AND c.relname = ANY($1::text[])",
        1,
        NULL,
        params,
        NULL,
        NULL,
        0
    );
    jmin_sb_free(&arr_sb);
    if (res == NULL || PQresultStatus(res) != PGRES_TUPLES_OK) {
        if (res != NULL) {
            PQclear(res);
        }
        return false;
    }
    int nrows = PQntuples(res);
    for (int i = 0; i < nrows; i++) {
        const char *got = PQgetvalue(res, i, 0);
        for (size_t j = 0u; j < wanted_count; j++) {
            if (strcmp(got, wanted_names[j]) == 0) {
                out_valid[j] = true;
            }
        }
    }
    PQclear(res);
    return true;
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_ensure_bank_lexical_indexes(
    PGconn *conn
) {
    if (conn == NULL || PQstatus(conn) != CONNECTION_OK) {
        return PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG;
    }

    PGresult *bres = PQexec(conn, "SELECT bank_id FROM banks ORDER BY bank_id");
    if (bres == NULL || PQresultStatus(bres) != PGRES_TUPLES_OK) {
        if (bres != NULL) {
            PQclear(bres);
        }
        return PROSPECTA_PG_MIGRATE_ERR_SQL;
    }

    int nrows = PQntuples(bres);
    if (nrows <= 0) {
        PQclear(bres);
        return PROSPECTA_PG_MIGRATE_OK;
    }

    size_t bank_count = (size_t)nrows;
    size_t wanted_count = bank_count * 2u;
    wanted_lexical_idx_t *wanted = calloc(wanted_count, sizeof(*wanted));
    const char **wanted_names = calloc(wanted_count, sizeof(*wanted_names));
    bool *valid_flags = calloc(wanted_count, sizeof(*valid_flags));
    char **bank_ids = calloc(bank_count, sizeof(*bank_ids));
    if (wanted == NULL || wanted_names == NULL || valid_flags == NULL || bank_ids == NULL) {
        free(wanted);
        free(wanted_names);
        free(valid_flags);
        free(bank_ids);
        PQclear(bres);
        return PROSPECTA_PG_MIGRATE_ERR_OOM;
    }

    prospecta_pg_migrate_status_t status = PROSPECTA_PG_MIGRATE_OK;
    size_t locks_taken = 0u;
    static const char *const stems[2] = {"body_tsv", "exact_tsv"};

    for (size_t i = 0u; i < bank_count; i++) {
        const char *bid = PQgetvalue(bres, (int)i, 0);
        if (!prospecta_source_is_valid_bank_id(bid)) {
            status = PROSPECTA_PG_MIGRATE_ERR_SQL;
            goto cleanup;
        }
        size_t bid_len = strlen(bid);
        bank_ids[i] = malloc(bid_len + 1u);
        if (bank_ids[i] == NULL) {
            status = PROSPECTA_PG_MIGRATE_ERR_OOM;
            goto cleanup;
        }
        memcpy(bank_ids[i], bid, bid_len + 1u);

        for (size_t s = 0u; s < 2u; s++) {
            size_t idx = i * 2u + s;
            wanted[idx].bank_id = bank_ids[i];
            wanted[idx].column = stems[s];
            wanted[idx].index_name = malloc(64u);
            if (wanted[idx].index_name == NULL) {
                status = PROSPECTA_PG_MIGRATE_ERR_OOM;
                goto cleanup;
            }
            if (!bank_index_name(conn, bank_ids[i], stems[s], wanted[idx].index_name)) {
                status = PROSPECTA_PG_MIGRATE_ERR_SQL;
                goto cleanup;
            }
            wanted_names[idx] = wanted[idx].index_name;
        }
    }
    PQclear(bres);
    bres = NULL;

    if (!query_valid_lexical_names(conn, wanted_names, wanted_count, valid_flags)) {
        status = PROSPECTA_PG_MIGRATE_ERR_SQL;
        goto cleanup;
    }

    bool any_missing = false;
    for (size_t i = 0u; i < wanted_count; i++) {
        if (!valid_flags[i]) {
            any_missing = true;
            break;
        }
    }
    if (!any_missing) {
        goto cleanup;
    }

    if (!acquire_builder_locks(conn, &locks_taken)) {
        status = PROSPECTA_PG_MIGRATE_ERR_LOCK;
        goto cleanup;
    }

    if (!query_valid_lexical_names(conn, wanted_names, wanted_count, valid_flags)) {
        status = PROSPECTA_PG_MIGRATE_ERR_SQL;
        goto cleanup;
    }
    if (!drop_invalid_indexes(conn, "memory_items", wanted_names, wanted_count)) {
        status = PROSPECTA_PG_MIGRATE_ERR_SQL;
        goto cleanup;
    }

    for (size_t i = 0u; i < bank_count; i++) {
        bool need_bank = !valid_flags[i * 2u] || !valid_flags[i * 2u + 1u];
        if (!need_bank) {
            continue;
        }
        for (size_t s = 0u; s < 2u; s++) {
            size_t idx = i * 2u + s;
            char sql[512];
            int n = snprintf(
                sql,
                sizeof(sql),
                "CREATE INDEX CONCURRENTLY IF NOT EXISTS %s "
                "ON memory_items USING gin (%s) "
                "WHERE bank_id = '%s' AND kind = 'chunk'",
                wanted[idx].index_name,
                wanted[idx].column,
                wanted[idx].bank_id
            );
            if (n <= 0 || (size_t)n >= sizeof(sql) || !exec_cmd_ok(conn, sql)) {
                status = PROSPECTA_PG_MIGRATE_ERR_SQL;
                goto cleanup;
            }
        }
    }

cleanup:
    if (bres != NULL) {
        PQclear(bres);
    }
    release_builder_locks(conn, locks_taken);
    for (size_t i = 0u; i < wanted_count; i++) {
        free(wanted[i].index_name);
    }
    for (size_t i = 0u; i < bank_count; i++) {
        free(bank_ids[i]);
    }
    free(wanted);
    free(wanted_names);
    free(valid_flags);
    free(bank_ids);
    return status;
}
