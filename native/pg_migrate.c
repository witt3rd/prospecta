#define _POSIX_C_SOURCE 200809L
#include "pg_migrate.h"
#include "pg_pool.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define PROSPECTA_PG_MIGRATE_DEFAULT_CONNECT_TIMEOUT_MS 10000u
#define PROSPECTA_PG_MIGRATE_DEFAULT_BATCH_SIZE 5000u

/*
 * Post-commit helpers live in native/pg_migrate_post.c. Marking them weak here
 * lets standalone tests compile and link native/pg_migrate.c alone while still
 * dispatching to the real implementations when pg_migrate_post.o is linked.
 */
#if defined(__GNUC__) || defined(__clang__)
__attribute__((weak)) prospecta_pg_migrate_status_t prospecta_pg_migrate_finish_0004(PGconn *conn, uint32_t batch_size);
__attribute__((weak)) prospecta_pg_migrate_status_t prospecta_pg_migrate_finish_0005(PGconn *conn, uint32_t batch_size);
__attribute__((weak)) prospecta_pg_migrate_status_t prospecta_pg_migrate_ensure_exact_tsv_index(PGconn *conn, bool rebuild);
__attribute__((weak)) prospecta_pg_migrate_status_t prospecta_pg_migrate_ensure_bank_lexical_indexes(PGconn *conn);
#endif

typedef struct strbuf {
    char *data;
    size_t len;
    size_t cap;
} strbuf_t;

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

static char *dup_cstr_n(const char *s, size_t len) {
    char *out = malloc(len + 1u);
    if (out != NULL) {
        if (len > 0u) {
            memcpy(out, s, len);
        }
        out[len] = '\0';
    }
    return out;
}

static bool strbuf_reserve(strbuf_t *sb, size_t extra) {
    if (extra > SIZE_MAX - sb->len - 1u) {
        return false;
    }
    size_t needed = sb->len + extra + 1u;
    if (needed <= sb->cap) {
        return true;
    }
    size_t new_cap = sb->cap == 0u ? 128u : sb->cap;
    while (new_cap < needed) {
        if (new_cap > SIZE_MAX / 2u) {
            new_cap = needed;
            break;
        }
        new_cap *= 2u;
    }
    char *next = realloc(sb->data, new_cap);
    if (next == NULL) {
        return false;
    }
    sb->data = next;
    sb->cap = new_cap;
    return true;
}

static bool strbuf_append_n(strbuf_t *sb, const char *s, size_t n) {
    if (!strbuf_reserve(sb, n)) {
        return false;
    }
    if (n > 0u) {
        memcpy(sb->data + sb->len, s, n);
        sb->len += n;
    }
    sb->data[sb->len] = '\0';
    return true;
}

static bool strbuf_append_c(strbuf_t *sb, char c) {
    return strbuf_append_n(sb, &c, 1u);
}

static bool strbuf_append_uri_encoded(strbuf_t *sb, const char *s) {
    static const char hex[] = "0123456789ABCDEF";
    for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; p++) {
        unsigned char c = *p;
        bool unreserved =
            (c >= 'A' && c <= 'Z') ||
            (c >= 'a' && c <= 'z') ||
            (c >= '0' && c <= '9') ||
            c == '-' || c == '_' || c == '.' || c == '~';
        if (unreserved) {
            if (!strbuf_append_c(sb, (char)c)) {
                return false;
            }
        } else {
            char esc[3] = {'%', hex[(c >> 4) & 0x0Fu], hex[c & 0x0Fu]};
            if (!strbuf_append_n(sb, esc, 3u)) {
                return false;
            }
        }
    }
    return true;
}

static bool strbuf_append_kv_escaped(strbuf_t *sb, const char *s) {
    if (!strbuf_append_c(sb, '\'')) {
        return false;
    }
    for (const char *p = s; *p != '\0'; p++) {
        if (*p == '\\' || *p == '\'') {
            if (!strbuf_append_c(sb, '\\')) {
                return false;
            }
        }
        if (!strbuf_append_c(sb, *p)) {
            return false;
        }
    }
    return strbuf_append_c(sb, '\'');
}

static bool validate_schema_name(const char *schema) {
    if (schema == NULL || schema[0] == '\0') {
        return false;
    }
    size_t len = strlen(schema);
    if (len > 63u) {
        return false;
    }
    char c0 = schema[0];
    if (!((c0 >= 'a' && c0 <= 'z') || c0 == '_')) {
        return false;
    }
    for (size_t i = 1u; i < len; i++) {
        char c = schema[i];
        bool ok = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_';
        if (!ok) {
            return false;
        }
    }
    if (strncmp(schema, "pg_", 3u) == 0) {
        return false;
    }
    if (strcmp(schema, "information_schema") == 0 || strcmp(schema, "public") == 0) {
        return false;
    }
    return true;
}

static bool build_effective_conninfo(
    const char *raw_conninfo,
    const char *schema,
    uint32_t connect_timeout_ms,
    char **out_conninfo
) {
    *out_conninfo = NULL;

    strbuf_t opts = {0};
    if (schema != NULL && schema[0] != '\0') {
        if (!strbuf_append_n(&opts, "-c search_path=\"", 16u) ||
            !strbuf_append_n(&opts, schema, strlen(schema)) ||
            !strbuf_append_n(&opts, "\",public -c prospecta.shared=on", 31u)) {
            free(opts.data);
            return false;
        }
    }

    uint32_t connect_timeout_s = (connect_timeout_ms + 999u) / 1000u;
    if (connect_timeout_s == 0u) {
        connect_timeout_s = 1u;
    }

    strbuf_t res = {0};
    bool is_uri = (strstr(raw_conninfo, "://") != NULL);
    if (is_uri) {
        const char *q = strchr(raw_conninfo, '?');
        bool has_query = (q != NULL);
        bool ends_with_sep = has_query && (q[1] == '\0' || raw_conninfo[strlen(raw_conninfo) - 1u] == '&');
        if (!strbuf_append_n(&res, raw_conninfo, strlen(raw_conninfo))) {
            free(opts.data);
            free(res.data);
            return false;
        }
        if (!has_query) {
            if (!strbuf_append_c(&res, '?')) {
                free(opts.data);
                free(res.data);
                return false;
            }
            ends_with_sep = true;
        }

        if (strstr(raw_conninfo, "connect_timeout=") == NULL) {
            if (!ends_with_sep && !strbuf_append_c(&res, '&')) {
                free(opts.data);
                free(res.data);
                return false;
            }
            char ct_buf[48];
            int ct_len = snprintf(ct_buf, sizeof(ct_buf), "connect_timeout=%" PRIu32, connect_timeout_s);
            if (ct_len <= 0 || (size_t)ct_len >= sizeof(ct_buf) ||
                !strbuf_append_n(&res, ct_buf, (size_t)ct_len)) {
                free(opts.data);
                free(res.data);
                return false;
            }
            ends_with_sep = false;
        }

        if (opts.len > 0u) {
            if (!ends_with_sep && !strbuf_append_c(&res, '&')) {
                free(opts.data);
                free(res.data);
                return false;
            }
            if (!strbuf_append_n(&res, "options=", 8u) ||
                !strbuf_append_uri_encoded(&res, opts.data)) {
                free(opts.data);
                free(res.data);
                return false;
            }
        }
    } else {
        if (!strbuf_append_n(&res, raw_conninfo, strlen(raw_conninfo))) {
            free(opts.data);
            free(res.data);
            return false;
        }
        if (strstr(raw_conninfo, "connect_timeout=") == NULL) {
            char ct_buf[48];
            int ct_len = snprintf(ct_buf, sizeof(ct_buf), " connect_timeout=%" PRIu32, connect_timeout_s);
            if (ct_len <= 0 || (size_t)ct_len >= sizeof(ct_buf) ||
                !strbuf_append_n(&res, ct_buf, (size_t)ct_len)) {
                free(opts.data);
                free(res.data);
                return false;
            }
        }
        if (opts.len > 0u) {
            if (!strbuf_append_n(&res, " options=", 9u) ||
                !strbuf_append_kv_escaped(&res, opts.data)) {
                free(opts.data);
                free(res.data);
                return false;
            }
        }
    }

    free(opts.data);
    *out_conninfo = res.data;
    return true;
}

static uint64_t monotonic_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ull + (uint64_t)(ts.tv_nsec / 1000000ull);
}

static PGconn *connect_with_timeout(const char *conninfo, uint32_t timeout_ms, char **out_err) {
    PGconn *conn = PQconnectStart(conninfo);
    if (conn == NULL) {
        if (out_err != NULL) {
            *out_err = dup_cstr("PQconnectStart returned NULL (out of memory)");
        }
        return NULL;
    }
    if (PQstatus(conn) == CONNECTION_BAD) {
        if (out_err != NULL) {
            const char *msg = PQerrorMessage(conn);
            *out_err = dup_cstr((msg != NULL && msg[0] != '\0') ? msg : "Postgres connection failed");
        }
        PQfinish(conn);
        return NULL;
    }

    uint64_t deadline = monotonic_ms() + (uint64_t)timeout_ms;
    PostgresPollingStatusType poll_status = PGRES_POLLING_WRITING;

    for (;;) {
        ConnStatusType st = PQstatus(conn);
        if (st == CONNECTION_OK) {
            return conn;
        }
        if (st == CONNECTION_BAD) {
            if (out_err != NULL) {
                const char *msg = PQerrorMessage(conn);
                *out_err = dup_cstr((msg != NULL && msg[0] != '\0') ? msg : "Postgres connection failed");
            }
            PQfinish(conn);
            return NULL;
        }

        uint64_t now = monotonic_ms();
        if (now >= deadline) {
            if (out_err != NULL) {
                *out_err = dup_cstr("Postgres connection timed out");
            }
            PQfinish(conn);
            return NULL;
        }

        int sock = PQsocket(conn);
        if (sock < 0) {
            if (out_err != NULL) {
                *out_err = dup_cstr("Postgres connection socket unavailable");
            }
            PQfinish(conn);
            return NULL;
        }

        if (poll_status == PGRES_POLLING_READING || poll_status == PGRES_POLLING_WRITING) {
            struct pollfd pfd;
            pfd.fd = sock;
            pfd.events = (poll_status == PGRES_POLLING_READING) ? POLLIN : POLLOUT;
            pfd.revents = 0;

            uint64_t rem = deadline - now;
            int wait_ms = rem > (uint64_t)INT_MAX ? INT_MAX : (int)rem;
            int pr = poll(&pfd, 1u, wait_ms);
            if (pr < 0) {
                if (errno == EINTR) {
                    continue;
                }
                if (out_err != NULL) {
                    *out_err = dup_cstr("poll() failed while connecting to Postgres");
                }
                PQfinish(conn);
                return NULL;
            }
            if (pr == 0) {
                if (out_err != NULL) {
                    *out_err = dup_cstr("Postgres connection timed out");
                }
                PQfinish(conn);
                return NULL;
            }
        }

        poll_status = PQconnectPoll(conn);
        if (poll_status == PGRES_POLLING_OK) {
            return conn;
        }
        if (poll_status == PGRES_POLLING_FAILED) {
            if (out_err != NULL) {
                const char *msg = PQerrorMessage(conn);
                *out_err = dup_cstr((msg != NULL && msg[0] != '\0') ? msg : "Postgres connection failed");
            }
            PQfinish(conn);
            return NULL;
        }
    }
}

static char *format_pg_error(PGconn *conn, PGresult *res, const char *fallback) {
    const char *msg = NULL;
    if (res != NULL) {
        msg = PQresultErrorMessage(res);
    }
    if ((msg == NULL || msg[0] == '\0') && conn != NULL) {
        msg = PQerrorMessage(conn);
    }
    if (msg == NULL || msg[0] == '\0') {
        msg = fallback != NULL ? fallback : "Postgres error";
    }
    size_t len = strlen(msg);
    while (len > 0u && (msg[len - 1u] == '\n' || msg[len - 1u] == '\r')) {
        len--;
    }
    return dup_cstr_n(msg, len);
}

static bool exec_cmd(PGconn *conn, const char *sql, char **out_err) {
    PGresult *res = PQexec(conn, sql);
    if (res == NULL) {
        if (out_err != NULL) {
            *out_err = format_pg_error(conn, NULL, "PQexec returned NULL");
        }
        return false;
    }
    ExecStatusType st = PQresultStatus(res);
    bool ok = (st == PGRES_COMMAND_OK || st == PGRES_TUPLES_OK);
    if (!ok && out_err != NULL) {
        *out_err = format_pg_error(conn, res, "SQL command failed");
    }
    PQclear(res);
    return ok;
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
    if (sql == NULL) {
        return NULL;
    }
    const char *placeholder = PROSPECTA_EXACT_TSV_PLACEHOLDER;
    const size_t placeholder_len = strlen(placeholder);
    const char *replacement = PROSPECTA_EXACT_TSV_EXPRESSION;
    const size_t replacement_len = strlen(replacement);

    strbuf_t sb = {0};
    const char *cur = sql;
    for (;;) {
        const char *hit = strstr(cur, placeholder);
        if (hit == NULL) {
            if (!strbuf_append_n(&sb, cur, strlen(cur))) {
                free(sb.data);
                return NULL;
            }
            break;
        }
        if (!strbuf_append_n(&sb, cur, (size_t)(hit - cur)) ||
            !strbuf_append_n(&sb, replacement, replacement_len)) {
            free(sb.data);
            return NULL;
        }
        cur = hit + placeholder_len;
    }

    if (sb.data == NULL) {
        return dup_cstr("");
    }
    return sb.data;
}

static bool parse_migration_filename(const char *filename, int32_t *out_version, char **out_stem) {
    if (filename == NULL || !isdigit((unsigned char)filename[0])) {
        return false;
    }
    size_t len = strlen(filename);
    if (len < 6u || strcmp(filename + len - 4u, ".sql") != 0) {
        return false;
    }

    size_t i = 0u;
    uint64_t ver = 0u;
    while (i < len && isdigit((unsigned char)filename[i])) {
        uint64_t digit = (uint64_t)(filename[i] - '0');
        if (ver > ((uint64_t)INT32_MAX - digit) / 10ull) {
            return false;
        }
        ver = ver * 10ull + digit;
        i++;
    }
    if (i == 0u || filename[i] != '_') {
        return false;
    }

    char *stem = dup_cstr_n(filename, len - 4u);
    if (stem == NULL) {
        return false;
    }
    *out_version = (int32_t)ver;
    *out_stem = stem;
    return true;
}

static char *read_file_text(const char *path, prospecta_pg_migrate_status_t *out_status) {
    FILE *fp = fopen(path, "rb");
    if (fp == NULL) {
        *out_status = PROSPECTA_PG_MIGRATE_ERR_IO;
        return NULL;
    }
    strbuf_t sb = {0};
    char buf[4096];
    for (;;) {
        size_t n = fread(buf, 1u, sizeof(buf), fp);
        if (n > 0u) {
            if (!strbuf_append_n(&sb, buf, n)) {
                fclose(fp);
                free(sb.data);
                *out_status = PROSPECTA_PG_MIGRATE_ERR_OOM;
                return NULL;
            }
        }
        if (n < sizeof(buf)) {
            if (ferror(fp)) {
                fclose(fp);
                free(sb.data);
                *out_status = PROSPECTA_PG_MIGRATE_ERR_IO;
                return NULL;
            }
            break;
        }
    }
    fclose(fp);
    if (sb.data == NULL) {
        char *empty = dup_cstr("");
        if (empty == NULL) {
            *out_status = PROSPECTA_PG_MIGRATE_ERR_OOM;
            return NULL;
        }
        *out_status = PROSPECTA_PG_MIGRATE_OK;
        return empty;
    }
    *out_status = PROSPECTA_PG_MIGRATE_OK;
    return sb.data;
}

static int compare_migration_entries(const void *a, const void *b) {
    const prospecta_pg_migration_entry_t *ea = (const prospecta_pg_migration_entry_t *)a;
    const prospecta_pg_migration_entry_t *eb = (const prospecta_pg_migration_entry_t *)b;
    if (ea->version < eb->version) {
        return -1;
    }
    if (ea->version > eb->version) {
        return 1;
    }
    if (ea->name == NULL && eb->name == NULL) {
        return 0;
    }
    if (ea->name == NULL) {
        return -1;
    }
    if (eb->name == NULL) {
        return 1;
    }
    return strcmp(ea->name, eb->name);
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

    DIR *dir = opendir(migrations_dir);
    if (dir == NULL) {
        return PROSPECTA_PG_MIGRATE_ERR_IO;
    }

    prospecta_pg_migration_entry_t *entries = NULL;
    size_t count = 0u;
    size_t cap = 0u;
    size_t dir_len = strlen(migrations_dir);

    struct dirent *de = NULL;
    for (;;) {
        errno = 0;
        de = readdir(dir);
        if (de == NULL) {
            if (errno != 0) {
                closedir(dir);
                prospecta_pg_migrate_free_entries(entries, count);
                return PROSPECTA_PG_MIGRATE_ERR_IO;
            }
            break;
        }
        int32_t version = 0;
        char *stem = NULL;
        if (!parse_migration_filename(de->d_name, &version, &stem)) {
            continue;
        }

        size_t name_len = strlen(de->d_name);
        size_t path_len = dir_len + 1u + name_len + 1u;
        char *path = malloc(path_len);
        if (path == NULL) {
            free(stem);
            closedir(dir);
            prospecta_pg_migrate_free_entries(entries, count);
            return PROSPECTA_PG_MIGRATE_ERR_OOM;
        }
        snprintf(path, path_len, "%s/%s", migrations_dir, de->d_name);

        prospecta_pg_migrate_status_t read_st = PROSPECTA_PG_MIGRATE_OK;
        char *sql = read_file_text(path, &read_st);
        free(path);
        if (sql == NULL) {
            free(stem);
            closedir(dir);
            prospecta_pg_migrate_free_entries(entries, count);
            return read_st;
        }

        if (count == cap) {
            size_t new_cap = cap == 0u ? 16u : cap * 2u;
            if (new_cap > SIZE_MAX / sizeof(*entries)) {
                free(stem);
                free(sql);
                closedir(dir);
                prospecta_pg_migrate_free_entries(entries, count);
                return PROSPECTA_PG_MIGRATE_ERR_OOM;
            }
            prospecta_pg_migration_entry_t *next = realloc(entries, new_cap * sizeof(*entries));
            if (next == NULL) {
                free(stem);
                free(sql);
                closedir(dir);
                prospecta_pg_migrate_free_entries(entries, count);
                return PROSPECTA_PG_MIGRATE_ERR_OOM;
            }
            entries = next;
            cap = new_cap;
        }

        entries[count].version = version;
        entries[count].name = stem;
        entries[count].sql = sql;
        count++;
    }
    closedir(dir);

    if (count > 1u) {
        qsort(entries, count, sizeof(*entries), compare_migration_entries);
    }

    *out_entries = entries;
    *out_count = count;
    return PROSPECTA_PG_MIGRATE_OK;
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

static bool append_version(int32_t **arr, size_t *count, size_t *cap, int32_t version) {
    if (*count == *cap) {
        size_t new_cap = *cap == 0u ? 16u : (*cap * 2u);
        if (new_cap > SIZE_MAX / sizeof(int32_t)) {
            return false;
        }
        int32_t *next = realloc(*arr, new_cap * sizeof(int32_t));
        if (next == NULL) {
            return false;
        }
        *arr = next;
        *cap = new_cap;
    }
    (*arr)[(*count)++] = version;
    return true;
}

static bool version_in_list(const int32_t *arr, size_t count, int32_t version) {
    for (size_t i = 0u; i < count; i++) {
        if (arr[i] == version) {
            return true;
        }
    }
    return false;
}

static prospecta_pg_migrate_status_t ensure_and_check_schema(
    const char *raw_conninfo,
    const char *schema,
    uint32_t timeout_ms,
    char **out_err
) {
    PGconn *conn = connect_with_timeout(raw_conninfo, timeout_ms, out_err);
    if (conn == NULL) {
        return PROSPECTA_PG_MIGRATE_ERR_CONNECT;
    }

    const char *exists_params[1] = {schema};
    PGresult *res = PQexecParams(
        conn,
        "SELECT 1 FROM pg_namespace WHERE nspname = $1",
        1,
        NULL,
        exists_params,
        NULL,
        NULL,
        0
    );
    if (res == NULL || PQresultStatus(res) != PGRES_TUPLES_OK) {
        if (out_err != NULL) {
            *out_err = format_pg_error(conn, res, "failed to query pg_namespace");
        }
        if (res != NULL) PQclear(res);
        PQfinish(conn);
        return PROSPECTA_PG_MIGRATE_ERR_SCHEMA;
    }
    bool exists = (PQntuples(res) > 0);
    PQclear(res);

    if (!exists) {
        char create_sql[128];
        snprintf(create_sql, sizeof(create_sql), "CREATE SCHEMA \"%s\"", schema);
        if (!exec_cmd(conn, create_sql, out_err)) {
            PQfinish(conn);
            return PROSPECTA_PG_MIGRATE_ERR_SCHEMA;
        }
    }

    PGresult *priv = PQexecParams(
        conn,
        "SELECT has_schema_privilege($1, 'USAGE'), has_schema_privilege($1, 'CREATE')",
        1,
        NULL,
        exists_params,
        NULL,
        NULL,
        0
    );
    if (priv == NULL || PQresultStatus(priv) != PGRES_TUPLES_OK || PQntuples(priv) < 1) {
        if (out_err != NULL) {
            *out_err = format_pg_error(conn, priv, "failed to verify schema privileges");
        }
        if (priv != NULL) PQclear(priv);
        PQfinish(conn);
        return PROSPECTA_PG_MIGRATE_ERR_SCHEMA;
    }
    bool has_usage = (strcmp(PQgetvalue(priv, 0, 0), "t") == 0);
    bool has_create = (strcmp(PQgetvalue(priv, 0, 1), "t") == 0);
    PQclear(priv);
    if (!has_usage || !has_create) {
        if (out_err != NULL) {
            *out_err = dup_cstr("configured schema is not writable by this role");
        }
        PQfinish(conn);
        return PROSPECTA_PG_MIGRATE_ERR_SCHEMA;
    }

    if (!exec_cmd(conn, "BEGIN", out_err)) {
        PQfinish(conn);
        return PROSPECTA_PG_MIGRATE_ERR_SCHEMA;
    }
    char probe_create[160];
    snprintf(probe_create, sizeof(probe_create), "CREATE TABLE \"%s\"._prospecta_write_probe (x int)", schema);
    char probe_insert[160];
    snprintf(probe_insert, sizeof(probe_insert), "INSERT INTO \"%s\"._prospecta_write_probe VALUES (1)", schema);
    bool probe_ok = exec_cmd(conn, probe_create, out_err) && exec_cmd(conn, probe_insert, out_err);
    PGresult *rb = PQexec(conn, "ROLLBACK");
    if (rb != NULL) PQclear(rb);
    if (!probe_ok) {
        PQfinish(conn);
        return PROSPECTA_PG_MIGRATE_ERR_SCHEMA;
    }

    PGresult *vec = PQexec(conn, "SELECT 1 FROM pg_extension WHERE extname = 'vector'");
    if (vec == NULL || PQresultStatus(vec) != PGRES_TUPLES_OK) {
        if (out_err != NULL) {
            *out_err = format_pg_error(conn, vec, "failed to check pg_extension for vector");
        }
        if (vec != NULL) PQclear(vec);
        PQfinish(conn);
        return PROSPECTA_PG_MIGRATE_ERR_SCHEMA;
    }
    bool has_vec = (PQntuples(vec) > 0);
    PQclear(vec);
    PQfinish(conn);

    if (!has_vec) {
        if (out_err != NULL) {
            *out_err = dup_cstr("vector extension is not installed in this database");
        }
        return PROSPECTA_PG_MIGRATE_ERR_SCHEMA;
    }
    return PROSPECTA_PG_MIGRATE_OK;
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

    char *effective_conninfo = NULL;
    if (!build_effective_conninfo(
            conninfo,
            effective_schema,
            PROSPECTA_PG_MIGRATE_DEFAULT_CONNECT_TIMEOUT_MS,
            &effective_conninfo)) {
        return PROSPECTA_PG_MIGRATE_ERR_OOM;
    }

    PGconn *conn = connect_with_timeout(effective_conninfo, PROSPECTA_PG_MIGRATE_DEFAULT_CONNECT_TIMEOUT_MS, NULL);
    free(effective_conninfo);
    if (conn == NULL) {
        return PROSPECTA_PG_MIGRATE_ERR_CONNECT;
    }

    PGresult *reg = PQexec(conn, "SELECT to_regclass('prospecta_schema_version') IS NOT NULL");
    if (reg == NULL || PQresultStatus(reg) != PGRES_TUPLES_OK || PQntuples(reg) < 1) {
        if (reg != NULL) PQclear(reg);
        PQfinish(conn);
        return PROSPECTA_PG_MIGRATE_ERR_SQL;
    }
    bool table_exists = (strcmp(PQgetvalue(reg, 0, 0), "t") == 0);
    PQclear(reg);

    if (!table_exists) {
        PQfinish(conn);
        *out_version = 0;
        *out_has_version = false;
        return PROSPECTA_PG_MIGRATE_OK;
    }

    PGresult *ver = PQexec(conn, "SELECT COALESCE(MAX(version), 0), COUNT(*) > 0 FROM prospecta_schema_version");
    if (ver == NULL || PQresultStatus(ver) != PGRES_TUPLES_OK || PQntuples(ver) < 1) {
        if (ver != NULL) PQclear(ver);
        PQfinish(conn);
        return PROSPECTA_PG_MIGRATE_ERR_SQL;
    }
    bool has_rows = (strcmp(PQgetvalue(ver, 0, 1), "t") == 0);
    int32_t max_ver = has_rows ? (int32_t)strtol(PQgetvalue(ver, 0, 0), NULL, 10) : 0;
    PQclear(ver);
    PQfinish(conn);

    *out_version = max_ver;
    *out_has_version = has_rows;
    return PROSPECTA_PG_MIGRATE_OK;
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_run(
    const prospecta_pg_migrate_config_t *config,
    prospecta_pg_migrate_result_t *out_result
) {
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
    uint32_t batch_size = config->backfill_batch_size != 0u
        ? config->backfill_batch_size
        : PROSPECTA_PG_MIGRATE_DEFAULT_BATCH_SIZE;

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

    if (effective_schema != NULL) {
        prospecta_pg_migrate_status_t sst = ensure_and_check_schema(
            config->conninfo, effective_schema, connect_timeout_ms, &out_result->error_message);
        if (sst != PROSPECTA_PG_MIGRATE_OK) {
            prospecta_pg_migrate_free_entries(owned_entries, owned_count);
            out_result->status = sst;
            return out_result->status;
        }
    }

    char *effective_conninfo = NULL;
    if (!build_effective_conninfo(config->conninfo, effective_schema, connect_timeout_ms, &effective_conninfo)) {
        prospecta_pg_migrate_free_entries(owned_entries, owned_count);
        out_result->status = PROSPECTA_PG_MIGRATE_ERR_OOM;
        out_result->error_message = dup_cstr("out of memory building conninfo");
        return out_result->status;
    }

    PGconn *conn = connect_with_timeout(effective_conninfo, connect_timeout_ms, &out_result->error_message);
    if (conn == NULL) {
        free(effective_conninfo);
        prospecta_pg_migrate_free_entries(owned_entries, owned_count);
        out_result->status = PROSPECTA_PG_MIGRATE_ERR_CONNECT;
        return out_result->status;
    }

    int32_t *existing_versions = NULL;
    size_t existing_count = 0u;
    size_t existing_cap = 0u;
    size_t applied_cap = 0u;
    size_t skipped_cap = 0u;

    if (!exec_cmd(conn, "BEGIN", &out_result->error_message)) {
        out_result->status = PROSPECTA_PG_MIGRATE_ERR_SQL;
        goto fail_tx;
    }

    {
        char lock_arg[32];
        snprintf(lock_arg, sizeof(lock_arg), "%" PRId64, (int64_t)PROSPECTA_MIGRATE_LOCK_KEY);
        const char *lock_params[1] = {lock_arg};
        PGresult *lres = PQexecParams(
            conn,
            "SELECT pg_advisory_xact_lock($1::bigint)",
            1,
            NULL,
            lock_params,
            NULL,
            NULL,
            0
        );
        if (lres == NULL || PQresultStatus(lres) != PGRES_TUPLES_OK) {
            out_result->error_message = format_pg_error(conn, lres, "failed to acquire migration advisory lock");
            if (lres != NULL) PQclear(lres);
            out_result->status = PROSPECTA_PG_MIGRATE_ERR_LOCK;
            goto fail_tx;
        }
        PQclear(lres);
    }

    if (!exec_cmd(
            conn,
            "CREATE TABLE IF NOT EXISTS prospecta_schema_version ("
            "version INTEGER PRIMARY KEY, "
            "applied_at TIMESTAMPTZ NOT NULL DEFAULT now(), "
            "description TEXT NOT NULL DEFAULT '')",
            &out_result->error_message)) {
        out_result->status = PROSPECTA_PG_MIGRATE_ERR_SQL;
        goto fail_tx;
    }

    {
        PGresult *vres = PQexec(conn, "SELECT version FROM prospecta_schema_version");
        if (vres == NULL || PQresultStatus(vres) != PGRES_TUPLES_OK) {
            out_result->error_message = format_pg_error(conn, vres, "failed to query prospecta_schema_version");
            if (vres != NULL) PQclear(vres);
            out_result->status = PROSPECTA_PG_MIGRATE_ERR_SQL;
            goto fail_tx;
        }
        int nrows = PQntuples(vres);
        for (int i = 0; i < nrows; i++) {
            int32_t v = (int32_t)strtol(PQgetvalue(vres, i, 0), NULL, 10);
            if (!append_version(&existing_versions, &existing_count, &existing_cap, v)) {
                PQclear(vres);
                out_result->status = PROSPECTA_PG_MIGRATE_ERR_OOM;
                out_result->error_message = dup_cstr("out of memory");
                goto fail_tx;
            }
            if (v > out_result->highest_version) {
                out_result->highest_version = v;
            }
        }
        PQclear(vres);
    }

    for (size_t i = 0u; i < entry_count; i++) {
        const prospecta_pg_migration_entry_t *ent = &entries[i];
        if (version_in_list(existing_versions, existing_count, ent->version)) {
            if (!append_version(&out_result->skipped_versions, &out_result->skipped_count, &skipped_cap, ent->version)) {
                out_result->status = PROSPECTA_PG_MIGRATE_ERR_OOM;
                out_result->error_message = dup_cstr("out of memory");
                goto fail_tx;
            }
            continue;
        }

        if (ent->sql == NULL) {
            out_result->status = PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG;
            out_result->error_message = dup_cstr("migration entry has NULL sql");
            goto fail_tx;
        }

        char *rendered = prospecta_pg_migrate_render_sql(ent->sql);
        if (rendered == NULL) {
            out_result->status = PROSPECTA_PG_MIGRATE_ERR_OOM;
            out_result->error_message = dup_cstr("out of memory rendering migration SQL");
            goto fail_tx;
        }

        bool sql_ok = exec_cmd(conn, rendered, &out_result->error_message);
        free(rendered);
        if (!sql_ok) {
            out_result->status = PROSPECTA_PG_MIGRATE_ERR_SQL;
            goto fail_tx;
        }

        char ver_buf[24];
        snprintf(ver_buf, sizeof(ver_buf), "%" PRId32, ent->version);
        const char *ins_params[2] = {ver_buf, ent->name != NULL ? ent->name : ""};
        PGresult *ires = PQexecParams(
            conn,
            "INSERT INTO prospecta_schema_version (version, description) VALUES ($1::integer, $2)",
            2,
            NULL,
            ins_params,
            NULL,
            NULL,
            0
        );
        if (ires == NULL || PQresultStatus(ires) != PGRES_COMMAND_OK) {
            out_result->error_message = format_pg_error(conn, ires, "failed to record schema version");
            if (ires != NULL) PQclear(ires);
            out_result->status = PROSPECTA_PG_MIGRATE_ERR_SQL;
            goto fail_tx;
        }
        PQclear(ires);

        if (!append_version(&out_result->applied_versions, &out_result->applied_count, &applied_cap, ent->version) ||
            !append_version(&existing_versions, &existing_count, &existing_cap, ent->version)) {
            out_result->status = PROSPECTA_PG_MIGRATE_ERR_OOM;
            out_result->error_message = dup_cstr("out of memory");
            goto fail_tx;
        }
        if (ent->version > out_result->highest_version) {
            out_result->highest_version = ent->version;
        }
    }

    if (!exec_cmd(conn, "COMMIT", &out_result->error_message)) {
        out_result->status = PROSPECTA_PG_MIGRATE_ERR_SQL;
        goto fail_tx;
    }

    PQfinish(conn);
    conn = NULL;

    if (!config->skip_post_commit) {
        bool has_4 = version_in_list(existing_versions, existing_count, 4);
        bool has_5 = version_in_list(existing_versions, existing_count, 5);
        bool has_20 = version_in_list(existing_versions, existing_count, 20);

        if (has_4 || has_5 || has_20) {
            PGconn *post_conn = connect_with_timeout(effective_conninfo, connect_timeout_ms, &out_result->error_message);
            if (post_conn == NULL) {
                out_result->status = PROSPECTA_PG_MIGRATE_ERR_CONNECT;
                goto done;
            }
            prospecta_pg_migrate_status_t pst = PROSPECTA_PG_MIGRATE_OK;
            if (has_4 && prospecta_pg_migrate_finish_0004 != NULL) {
                pst = prospecta_pg_migrate_finish_0004(post_conn, batch_size);
                if (pst != PROSPECTA_PG_MIGRATE_OK) {
                    out_result->status = pst;
                    out_result->error_message = dup_cstr("finish_0004 post-commit step failed");
                    PQfinish(post_conn);
                    goto done;
                }
            }
            if (has_5 && prospecta_pg_migrate_finish_0005 != NULL) {
                pst = prospecta_pg_migrate_finish_0005(post_conn, batch_size);
                if (pst != PROSPECTA_PG_MIGRATE_OK) {
                    out_result->status = pst;
                    out_result->error_message = dup_cstr("finish_0005 post-commit step failed");
                    PQfinish(post_conn);
                    goto done;
                }
            }
            if (has_20 && prospecta_pg_migrate_ensure_exact_tsv_index != NULL) {
                pst = prospecta_pg_migrate_ensure_exact_tsv_index(post_conn, false);
                if (pst != PROSPECTA_PG_MIGRATE_OK) {
                    out_result->status = pst;
                    out_result->error_message = dup_cstr("ensure_exact_tsv_index post-commit step failed");
                    PQfinish(post_conn);
                    goto done;
                }
            }
            if (has_20 && prospecta_pg_migrate_ensure_bank_lexical_indexes != NULL) {
                pst = prospecta_pg_migrate_ensure_bank_lexical_indexes(post_conn);
                if (pst != PROSPECTA_PG_MIGRATE_OK) {
                    out_result->status = pst;
                    out_result->error_message = dup_cstr("ensure_bank_lexical_indexes post-commit step failed");
                    PQfinish(post_conn);
                    goto done;
                }
            }
            PQfinish(post_conn);
        }
    }

    out_result->status = PROSPECTA_PG_MIGRATE_OK;
    goto done;

fail_tx:
    if (conn != NULL) {
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb != NULL) PQclear(rb);
        PQfinish(conn);
        conn = NULL;
    }

done:
    free(existing_versions);
    free(effective_conninfo);
    prospecta_pg_migrate_free_entries(owned_entries, owned_count);
    return out_result->status;
}
