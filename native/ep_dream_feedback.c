#define _POSIX_C_SOURCE 200809L

#include "ep_dream_feedback.h"
#include "json_min.h"
#include "prospecta_core.h"

#include <ctype.h>
#include <errno.h>
#include <libpq-fe.h>
#include <limits.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* =========================================================================
 * Internal helpers: memory, UUID, dates, signals, SHA-256
 * ========================================================================= */

static char *dup_str(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s);
    char *p = malloc(n + 1);
    if (!p) return NULL;
    memcpy(p, s, n + 1);
    return p;
}

static const char *ctx_default_bank(const prospecta_ep_dream_feedback_ctx_t *ctx) {
    if (ctx && ctx->default_bank_id && ctx->default_bank_id[0] != '\0') {
        return ctx->default_bank_id;
    }
    return "default";
}

/* =========================================================================
 * Proleptic Gregorian calendar helpers (matching Python date.toordinal())
 * ========================================================================= */

static bool is_leap_year(int y) {
    return (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0);
}

static int days_in_month(int y, int m) {
    static const int dm[12] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    if (m == 2 && is_leap_year(y)) return 29;
    return dm[m - 1];
}

static int64_t ymd_to_ordinal(int y, int m, int d) {
    int64_t y1 = (int64_t)y - 1;
    int64_t days_before_year = y1 * 365 + y1 / 4 - y1 / 100 + y1 / 400;
    int64_t days_before_month = 0;
    for (int i = 1; i < m; i++) {
        days_before_month += days_in_month(y, i);
    }
    return days_before_year + days_before_month + d;
}

static bool parse_iso_date_prefix(const char *s, int *out_y, int *out_m, int *out_d, int64_t *out_ord) {
    if (!s) return false;
    while (*s && isspace((unsigned char)*s)) s++;
    if (strlen(s) < 10) return false;
    for (int i = 0; i < 10; i++) {
        if (i == 4 || i == 7) {
            if (s[i] != '-') return false;
        } else {
            if (!isdigit((unsigned char)s[i])) return false;
        }
    }
    int y = (s[0] - '0') * 1000 + (s[1] - '0') * 100 + (s[2] - '0') * 10 + (s[3] - '0');
    int m = (s[5] - '0') * 10 + (s[6] - '0');
    int d = (s[8] - '0') * 10 + (s[9] - '0');
    if (y < 1 || y > 9999 || m < 1 || m > 12) return false;
    if (d < 1 || d > days_in_month(y, m)) return false;
    if (out_y) *out_y = y;
    if (out_m) *out_m = m;
    if (out_d) *out_d = d;
    if (out_ord) *out_ord = ymd_to_ordinal(y, m, d);
    return true;
}

static bool parse_strict_iso_date(const char *s, int *out_y, int *out_m, int *out_d, int64_t *out_ord) {
    if (!s || strlen(s) != 10) return false;
    return parse_iso_date_prefix(s, out_y, out_m, out_d, out_ord);
}

static void today_utc_ymd(int *out_y, int *out_m, int *out_d, int64_t *out_ord) {
    time_t now = time(NULL);
    struct tm tm_utc;
    gmtime_r(&now, &tm_utc);
    int y = tm_utc.tm_year + 1900;
    int m = tm_utc.tm_mon + 1;
    int d = tm_utc.tm_mday;
    if (out_y) *out_y = y;
    if (out_m) *out_m = m;
    if (out_d) *out_d = d;
    if (out_ord) *out_ord = ymd_to_ordinal(y, m, d);
}

static int cmp_cstr_ptr(const void *a, const void *b) {
    const char *sa = *(const char *const *)a;
    const char *sb = *(const char *const *)b;
    return strcmp(sa, sb);
}

/* =========================================================================
 * Postgres helpers: bank check, feedback recording, accounting summary
 * ========================================================================= */

static bool pg_check_bank_exists(PGconn *conn, const char *bank_id, char **out_profile, char **out_profile_cfg) {
    const char *params[1] = { bank_id };
    PGresult *res = PQexecParams(
        conn,
        "SELECT profile, profile_config::text FROM banks WHERE bank_id = $1",
        1, NULL, params, NULL, NULL, 0
    );
    if (!res || PQresultStatus(res) != PGRES_TUPLES_OK || PQntuples(res) == 0) {
        if (res) PQclear(res);
        return false;
    }
    if (out_profile) {
        const char *p = PQgetisnull(res, 0, 0) ? "task_domain" : PQgetvalue(res, 0, 0);
        *out_profile = dup_str(p);
    }
    if (out_profile_cfg) {
        const char *c = PQgetisnull(res, 0, 1) ? "{}" : PQgetvalue(res, 0, 1);
        *out_profile_cfg = dup_str(c);
    }
    PQclear(res);
    return true;
}

/* libpq boundary. The compiled plan supplies SQL and delta; Postgres performs
 * both inserts in a single statement, also usable inside a dream transaction. */
static char *accounting_json(PGresult *result, bool summary) {
    int width = summary ? 18 : 10;
    if (PQnfields(result) != width || PQntuples(result) < 1) return NULL;
    size_t count = (size_t)PQntuples(result);
    const char **cells = calloc(count, (size_t)width * sizeof(*cells));
    if (!cells) return NULL;
    for (size_t i = 0; i < count; ++i)
        for (int j = 0; j < width; ++j)
            if (!PQgetisnull(result, (int)i, j)) cells[i * width + j] = PQgetvalue(result, (int)i, j);
    char *json = prospecta_feedback_reply(cells, count, summary);
    free(cells);
    if (json && !*json) { prospecta_core_free(json); return NULL; }
    return json;
}

static bool pg_record_recall_feedback(PGconn *conn, const char *bank_id, const char *doc_uuid,
    const char *signal, const char *ctx_json, char **out, int *http, char **error) {
    char *sql = prospecta_feedback_sql(false);
    char *delta = prospecta_feedback_delta(signal);
    const char *params[] = {bank_id, doc_uuid, signal, ctx_json, delta};
    PGresult *row = sql && delta && ctx_json && strcmp(delta, "null") != 0
        ? PQexecParams(conn, sql, 5, NULL, params, NULL, NULL, 0) : NULL;
    prospecta_core_free(sql);
    prospecta_core_free(delta);
    bool ok = row && PQresultStatus(row) == PGRES_TUPLES_OK;
    if (ok && !PQntuples(row)) {
        *http = 404;
        *error = dup_str("no such document");
        ok = false;
    } else if (!ok || (out && !(*out = accounting_json(row, false)))) {
        *http = 500;
        *error = dup_str("feedback failed");
        ok = false;
    }
    PQclear(row);
    return ok;
}

void prospecta_ep_handle_feedback(const prospecta_http_request_t *req, prospecta_http_response_t *res,
                                   void *user_data) {
    prospecta_ep_dream_feedback_ctx_t *ctx = user_data;
    if (!req || !res) return;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }
    jmin_val_t *raw = jmin_parse(req->body, req->body_len, NULL);
    if (jmin_type(raw) != JMIN_OBJ) {
        jmin_free(raw);
        prospecta_http_res_set_error(res, 400, "request body must be a JSON object");
        return;
    }
    const char *fallback = ctx_default_bank(ctx);
    jmin_val_t *body = prospecta_feedback_request(raw, fallback);
    jmin_free(raw);
    const char *err = jmin_as_str(body, NULL);
    if (err) {
        prospecta_http_res_set_error(res, 400, err);
        jmin_free(body);
        return;
    }
    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }
    const char *bank = jmin_obj_get_str(body, "bank", NULL);
    if (strcmp(bank, fallback) && !pg_check_bank_exists(conn, bank, NULL, NULL)) {
        prospecta_http_res_set_error(res, 404, "no such bank");
    } else {
        char *context = jmin_serialize(jmin_obj_get(body, "context"));
        char *reply = NULL, *error = NULL;
        int code = 500;
        if (pg_record_recall_feedback(conn, bank, jmin_obj_get_str(body, "document_id", NULL),
            jmin_obj_get_str(body, "signal", NULL), context, &reply, &code, &error))
            prospecta_http_res_set_json_owned(res, 200, reply, strlen(reply));
        else prospecta_http_res_set_error(res, code, error ? error : "feedback failed");
        free(context);
        free(error);
    }
    prospecta_pg_pool_release(ctx->pool, conn);
    jmin_free(body);
}

/* =========================================================================
 * GET /accounting?bank=&limit=
 * ========================================================================= */

static bool parse_strict_int(const char *s, int64_t *out) {
    if (!s || s[0] == '\0') return false;
    const char *p = s;
    if (*p == '+' || *p == '-') p++;
    if (!isdigit((unsigned char)*p)) return false;
    while (*p) {
        if (!isdigit((unsigned char)*p)) return false;
        p++;
    }
    errno = 0;
    char *end = NULL;
    long long v = strtoll(s, &end, 10);
    if (errno == ERANGE || !end || *end != '\0') return false;
    *out = (int64_t)v;
    return true;
}

void prospecta_ep_handle_accounting(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    prospecta_ep_dream_feedback_ctx_t *ctx = (prospecta_ep_dream_feedback_ctx_t *)user_data;
    if (!req || !res) return;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }

    int64_t limit = 50;
    char limit_buf[64];
    if (prospecta_http_query_param(req->query, "limit", limit_buf, sizeof(limit_buf))) {
        if (limit_buf[0] != '\0') {
            if (!parse_strict_int(limit_buf, &limit) || limit < 1 || limit > 500) {
                prospecta_http_res_set_error(res, 400, "limit must be an integer 1..500");
                return;
            }
        }
    }

    char bank_buf[128];
    bool has_bank = false;
    if (prospecta_http_query_param(req->query, "bank", bank_buf, sizeof(bank_buf))) {
        if (bank_buf[0] != '\0') {
            if (!prospecta_source_is_valid_bank_id(bank_buf)) {
                prospecta_http_res_set_error(res, 400, "invalid bank_id");
                return;
            }
            has_bank = true;
        }
    }

    PGconn *conn = NULL;
    prospecta_pg_pool_status_t pst = prospecta_pg_pool_acquire(ctx->pool, &conn);
    if (pst != PROSPECTA_PG_POOL_OK || !conn) {
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }

    const char *def_bank = ctx_default_bank(ctx);
    if (has_bank && strcmp(bank_buf, def_bank) != 0) {
        if (!pg_check_bank_exists(conn, bank_buf, NULL, NULL)) {
            prospecta_pg_pool_release(ctx->pool, conn);
            char errbuf[192];
            snprintf(errbuf, sizeof(errbuf), "no such bank: %.128s", bank_buf);
            prospecta_http_res_set_error(res, 404, errbuf);
            return;
        }
    }

    const char *params[] = { has_bank ? bank_buf : NULL, limit_buf };
    snprintf(limit_buf, sizeof(limit_buf), "%lld", (long long)limit);
    char *sql = prospecta_feedback_sql(true);
    PGresult *rows = sql ? PQexecParams(conn, sql, 2, NULL, params, NULL, NULL, 0) : NULL;
    prospecta_core_free(sql);
    prospecta_pg_pool_release(ctx->pool, conn);
    char *reply = rows && PQresultStatus(rows) == PGRES_TUPLES_OK ? accounting_json(rows, true) : NULL;
    PQclear(rows);
    if (reply) prospecta_http_res_set_json_owned(res, 200, reply, strlen(reply));
    else prospecta_http_res_set_error(res, 500, "failed to query accounting summary");
}

/* =========================================================================
 * POST /dream helpers: parsing embeddings, exact_tsv, note dates, FFI calls
 * ========================================================================= */

typedef struct dream_note {
    char *document_id;
    char *source;
    char *content;
    char *tags_json;
    char *metadata_json;
    double *embedding;
    size_t emb_len;
    char **exact_tokens;
    size_t n_tokens;
    int64_t considered;
    int64_t recalled;
    int64_t used;
    int64_t harmful;
    char *verification_status;
    bool has_date;
    int64_t date_ord;
    int date_y;
    int date_m;
    int date_d;
} dream_note_t;

static void free_dream_notes(dream_note_t *notes, size_t n) {
    if (!notes) return;
    for (size_t i = 0; i < n; i++) {
        free(notes[i].document_id);
        free(notes[i].source);
        free(notes[i].content);
        free(notes[i].tags_json);
        free(notes[i].metadata_json);
        free(notes[i].embedding);
        for (size_t j = 0; j < notes[i].n_tokens; j++) {
            free(notes[i].exact_tokens[j]);
        }
        free(notes[i].exact_tokens);
        free(notes[i].verification_status);
    }
    free(notes);
}

/* Parse pgvector text '[0.1,0.2,...]' into double array. */
static bool parse_pgvector_text(const char *s, double **out_vec, size_t *out_len) {
    *out_vec = NULL;
    *out_len = 0;
    if (!s) return false;
    while (*s && isspace((unsigned char)*s)) s++;
    if (*s != '[') return false;
    s++;
    while (*s && isspace((unsigned char)*s)) s++;
    if (*s == ']') return false;

    size_t cap = 64, len = 0;
    double *vec = malloc(cap * sizeof(double));
    if (!vec) return false;

    const char *p = s;
    while (*p) {
        while (*p && isspace((unsigned char)*p)) p++;
        if (*p == ']') break;
        errno = 0;
        char *end = NULL;
        double v = strtod(p, &end);
        if (end == p || errno == ERANGE || !isfinite(v)) {
            free(vec);
            return false;
        }
        if (len == cap) {
            cap *= 2;
            double *nv = realloc(vec, cap * sizeof(double));
            if (!nv) {
                free(vec);
                return false;
            }
            vec = nv;
        }
        vec[len++] = v;
        p = end;
        while (*p && isspace((unsigned char)*p)) p++;
        if (*p == ',') {
            p++;
        } else if (*p == ']') {
            break;
        } else {
            free(vec);
            return false;
        }
    }
    if (len == 0) {
        free(vec);
        return false;
    }
    *out_vec = vec;
    *out_len = len;
    return true;
}

static bool is_fallback_word_char(unsigned char c) {
    return isalnum(c) || c == '_' || c == '.' || c == '/' || c == '-';
}

static void add_unique_token(char ***arr, size_t *len, size_t *cap, const char *tok, size_t tok_len) {
    if (tok_len == 0) return;
    char *lower = malloc(tok_len + 1);
    if (!lower) return;
    for (size_t i = 0; i < tok_len; i++) {
        lower[i] = (char)tolower((unsigned char)tok[i]);
    }
    lower[tok_len] = '\0';
    for (size_t i = 0; i < *len; i++) {
        if (strcmp((*arr)[i], lower) == 0) {
            free(lower);
            return;
        }
    }
    if (*len == *cap) {
        size_t nc = (*cap == 0) ? 16 : (*cap * 2);
        char **na = realloc(*arr, nc * sizeof(char *));
        if (!na) {
            free(lower);
            return;
        }
        *arr = na;
        *cap = nc;
    }
    (*arr)[(*len)++] = lower;
}

/* Parse Postgres tsvector text "'foo':1A 'bar''s':2" or fallback to content words. */
static void parse_exact_tsv_tokens(
    const char *tsv_text,
    const char *fallback_text,
    char ***out_tokens,
    size_t *out_len
) {
    char **arr = NULL;
    size_t len = 0, cap = 0;

    if (tsv_text && tsv_text[0] != '\0') {
        const char *p = tsv_text;
        bool found_quoted = false;
        while (*p) {
            if (*p == '\'') {
                found_quoted = true;
                p++;
                jmin_sb_t tb;
                jmin_sb_init(&tb);
                while (*p) {
                    if (*p == '\'') {
                        if (p[1] == '\'') {
                            jmin_sb_append_char(&tb, '\'');
                            p += 2;
                        } else {
                            p++;
                            break;
                        }
                    } else {
                        jmin_sb_append_char(&tb, *p);
                        p++;
                    }
                }
                if (tb.len > 0 && tb.data) {
                    add_unique_token(&arr, &len, &cap, tb.data, tb.len);
                }
                jmin_sb_free(&tb);
                if (*p == ':') {
                    p++;
                    while (*p && (isalnum((unsigned char)*p) || *p == ',')) p++;
                }
            } else {
                p++;
            }
        }
        if (!found_quoted) {
            p = tsv_text;
            while (*p) {
                while (*p && isspace((unsigned char)*p)) p++;
                const char *start = p;
                while (*p && !isspace((unsigned char)*p)) p++;
                if (p > start) {
                    add_unique_token(&arr, &len, &cap, start, (size_t)(p - start));
                }
            }
        }
    }

    if (len == 0 && fallback_text && fallback_text[0] != '\0') {
        const char *p = fallback_text;
        while (*p) {
            while (*p && !is_fallback_word_char((unsigned char)*p)) p++;
            const char *start = p;
            while (*p && is_fallback_word_char((unsigned char)*p)) p++;
            if (p > start) {
                add_unique_token(&arr, &len, &cap, start, (size_t)(p - start));
            }
        }
    }

    if (len > 1) {
        qsort(arr, len, sizeof(char *), cmp_cstr_ptr);
    }
    *out_tokens = arr;
    *out_len = len;
}

static void append_scaled_embedding_json(jmin_sb_t *sb, const double *vec, size_t len) {
    if (!vec || len == 0) {
        jmin_sb_append(sb, "null");
        return;
    }
    bool all_int = true;
    double max_abs = 0.0;
    for (size_t i = 0; i < len; i++) {
        double a = fabs(vec[i]);
        if (a > max_abs) max_abs = a;
        if (floor(vec[i]) != vec[i] || a > 1e12) {
            all_int = false;
        }
    }
    jmin_sb_append_char(sb, '[');
    if (all_int) {
        for (size_t i = 0; i < len; i++) {
            if (i > 0) jmin_sb_append_char(sb, ',');
            jmin_sb_append_json_i64(sb, (int64_t)llround(vec[i]));
        }
    } else if (max_abs <= 0.0) {
        for (size_t i = 0; i < len; i++) {
            if (i > 0) jmin_sb_append_char(sb, ',');
            jmin_sb_append_char(sb, '0');
        }
    } else {
        double scale = 1e9 / max_abs;
        for (size_t i = 0; i < len; i++) {
            if (i > 0) jmin_sb_append_char(sb, ',');
            jmin_sb_append_json_i64(sb, (int64_t)llround(vec[i] * scale));
        }
    }
    jmin_sb_append_char(sb, ']');
}

static void append_exact_rat_json(jmin_sb_t *sb, double val) {
    int64_t num = (int64_t)llround(val * 1000000.0);
    int64_t den = 1000000;
    jmin_sb_append(sb, "{\"num\":");
    jmin_sb_append_json_i64(sb, num);
    jmin_sb_append(sb, ",\"den\":");
    jmin_sb_append_json_i64(sb, den);
    jmin_sb_append_char(sb, '}');
}

static void append_sanitized_stored_config(jmin_sb_t *sb, const jmin_val_t *cfg) {
    if (!cfg || jmin_type(cfg) != JMIN_OBJ) {
        jmin_sb_append(sb, "{}");
        return;
    }
    jmin_sb_append_char(sb, '{');
    bool first = true;
    const jmin_val_t *v;
    bool bval;
    int64_t ival;
    const char *sval;

    v = jmin_obj_get(cfg, "recall_allowed");
    if (jmin_as_bool(v, &bval)) {
        if (!first) jmin_sb_append_char(sb, ',');
        jmin_sb_append(sb, "\"recall_allowed\":");
        jmin_sb_append_json_bool(sb, bval);
        first = false;
    }
    v = jmin_obj_get(cfg, "auto_retire");
    if (jmin_as_bool(v, &bval)) {
        if (!first) jmin_sb_append_char(sb, ',');
        jmin_sb_append(sb, "\"auto_retire\":");
        jmin_sb_append_json_bool(sb, bval);
        first = false;
    }
    v = jmin_obj_get(cfg, "promote_to");
    sval = jmin_as_str(v, NULL);
    if (sval) {
        if (!first) jmin_sb_append_char(sb, ',');
        jmin_sb_append(sb, "\"promote_to\":");
        jmin_sb_append_json_str(sb, sval);
        first = false;
    }
    v = jmin_obj_get(cfg, "retention_days");
    if (jmin_as_i64(v, &ival)) {
        if (!first) jmin_sb_append_char(sb, ',');
        jmin_sb_append(sb, "\"retention_days\":");
        jmin_sb_append_json_i64(sb, ival);
        first = false;
    }
    v = jmin_obj_get(cfg, "window");
    if (jmin_as_i64(v, &ival)) {
        if (!first) jmin_sb_append_char(sb, ',');
        jmin_sb_append(sb, "\"window\":");
        jmin_sb_append_json_i64(sb, ival);
    }
    jmin_sb_append_char(sb, '}');
}

static void append_lean_note_json(jmin_sb_t *sb, const dream_note_t *n) {
    jmin_sb_append(sb, "{\"document_id\":");
    jmin_sb_append_json_str(sb, n->document_id);
    jmin_sb_append(sb, ",\"source\":");
    jmin_sb_append_json_str(sb, n->source);
    jmin_sb_append(sb, ",\"considered\":");
    jmin_sb_append_json_i64(sb, n->considered);
    jmin_sb_append(sb, ",\"recalled\":");
    jmin_sb_append_json_i64(sb, n->recalled);
    jmin_sb_append(sb, ",\"used\":");
    jmin_sb_append_json_i64(sb, n->used);
    jmin_sb_append(sb, ",\"harmful\":");
    jmin_sb_append_json_i64(sb, n->harmful);
    jmin_sb_append(sb, ",\"verification_status\":");
    jmin_sb_append_json_str(sb, n->verification_status);
    jmin_sb_append(sb, ",\"created_on_days\":");
    if (n->has_date) {
        jmin_sb_append_json_i64(sb, n->date_ord);
    } else {
        jmin_sb_append(sb, "null");
    }
    if (n->has_date) {
        char date[16];
        snprintf(date, sizeof(date), "%04d-%02d-%02d", n->date_y, n->date_m, n->date_d);
        jmin_sb_append(sb, ",\"date\":");
        jmin_sb_append_json_str(sb, date);
    }
    {
        jmin_sb_append(sb, ",\"embedding\":");
        append_scaled_embedding_json(sb, n->embedding, n->emb_len);
        jmin_sb_append(sb, ",\"exact_tokens\":[");
        for (size_t i = 0; i < n->n_tokens; i++) {
            if (i > 0) jmin_sb_append_char(sb, ',');
            jmin_sb_append_json_str(sb, n->exact_tokens[i]);
        }
        jmin_sb_append_char(sb, ']');
    }
    jmin_sb_append_char(sb, '}');
}

static jmin_val_t *call_lean_dream_fn(
    char *(*fn)(const char *),
    const char *req_json,
    char **out_err
) {
    char *raw = fn(req_json);
    if (!raw) {
        if (out_err) *out_err = dup_str("Lean FFI returned NULL");
        return NULL;
    }
    jmin_err_t jerr;
    jmin_val_t *resp = jmin_parse_cstr(raw, &jerr);
    prospecta_core_free(raw);
    if (!resp || jmin_type(resp) != JMIN_OBJ) {
        jmin_free(resp);
        if (out_err) *out_err = dup_str("Lean FFI returned invalid JSON");
        return NULL;
    }
    const char *st = jmin_obj_get_str(resp, "status", "");
    if (strcmp(st, "ok") != 0) {
        const char *em = jmin_obj_get_str(resp, "error", "Lean FFI error");
        if (out_err) *out_err = dup_str(em);
        jmin_free(resp);
        return NULL;
    }
    return resp;
}

static size_t find_note_index_by_id(const dream_note_t *notes, size_t n_notes, const char *doc_id) {
    for (size_t i = 0; i < n_notes; i++) {
        if (strcmp(notes[i].document_id, doc_id) == 0) return i;
    }
    return SIZE_MAX;
}

/* Only compiled plans reach this interpreter. A promotion receipt is consumed
 * by the immediately following feedback step and also bound into the report. */
static char *execute_dream(prospecta_ep_dream_feedback_ctx_t *ctx, PGconn *conn,
    const char *bank, const dream_note_t *notes, size_t count, const jmin_val_t *plan,
    int *http, char **error) {
    const jmin_val_t *steps = jmin_obj_get(plan, "steps");
    const char *report = jmin_obj_get_str(plan, "report", NULL);
    if (!report || jmin_type(steps) != JMIN_ARR) return NULL;
    char *pending = NULL, *reply = NULL;
    const char *origin = NULL;
    jmin_sb_t receipts;
    jmin_sb_init(&receipts);
    jmin_sb_append_char(&receipts, '[');
    for (size_t i = 0; i < jmin_arr_len(steps); ++i) {
        const jmin_val_t *step = jmin_arr_get(steps, i);
        const char *op = jmin_obj_get_str(step, "op", "");
        const char *id = jmin_obj_get_str(step, "document_id", NULL);
        if (!id || (pending && (strcmp(op, "feedback") || strcmp(id, origin)))) goto done;
        if (!strcmp(op, "annotate")) {
            const char *sql = jmin_obj_get_str(step, "sql", NULL);
            const char *args[] = {jmin_obj_get_str(step, "metadata", NULL), bank, id};
            if (!sql || !args[0]) goto done;
            PGresult *row = PQexecParams(conn, sql, 3, NULL, args, NULL, NULL, 0);
            bool ok = row && PQresultStatus(row) == PGRES_COMMAND_OK && !strcmp(PQcmdTuples(row), "1");
            PQclear(row);
            if (!ok) goto done;
        } else if (!strcmp(op, "promote")) {
            const char *target = jmin_obj_get_str(step, "target", NULL);
            size_t idx = find_note_index_by_id(notes, count, id);
            if (!target || idx == SIZE_MAX) goto done;
            const dream_note_t *n = &notes[idx];
            origin = id;
            if (ctx->promote_fn) pending = ctx->promote_fn(ctx->promote_user_data, target, bank,
                id, n->source, n->content, n->tags_json, n->metadata_json, error, conn);
            if (!pending || !*pending) {
                *http = 503;
                if (!*error) *error = dup_str("promotion returned no document");
                goto done;
            }
            if (receipts.len > 1) jmin_sb_append_char(&receipts, ',');
            jmin_sb_append_json_str(&receipts, pending);
        } else if (!strcmp(op, "feedback")) {
            const char *payload = jmin_obj_get_str(step, "context", NULL);
            const char *signal = jmin_obj_get_str(step, "signal", NULL);
            if (!payload || !signal) goto done;
            char *bound = pending ? prospecta_dream_context(payload, pending) : NULL;
            if (pending) payload = bound;
            bool ok = payload && *payload && pg_record_recall_feedback(conn, bank, id, signal,
                payload, NULL, http, error);
            prospecta_core_free(bound);
            free(pending);
            pending = NULL;
            if (!ok) goto done;
        } else goto done;
    }
    jmin_sb_append_char(&receipts, ']');
    if (!pending && !receipts.oom) reply = prospecta_dream_finish(report, receipts.data);
    if (reply && !*reply) { prospecta_core_free(reply); reply = NULL; }
done:
    free(pending);
    jmin_sb_free(&receipts);
    return reply;
}

/* =========================================================================
 * POST /dream handler
 * ========================================================================= */

static bool json_number_as_f64(const jmin_val_t *v, double *out) {
    if (!v || jmin_type(v) != JMIN_NUM) return false;
    return jmin_as_f64(v, out);
}

static bool json_strict_int(const jmin_val_t *v, int64_t *out) {
    return jmin_as_strict_i64(v, out);
}

void prospecta_ep_handle_dream(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    prospecta_ep_dream_feedback_ctx_t *ctx = (prospecta_ep_dream_feedback_ctx_t *)user_data;
    if (!req || !res) return;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }

    jmin_err_t jerr;
    jmin_val_t *body = NULL;
    if (req->body && req->body_len > 0) {
        body = jmin_parse(req->body, req->body_len, &jerr);
        if (!body || jmin_type(body) != JMIN_OBJ) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "request body must be a JSON object");
            return;
        }
    } else {
        body = jmin_parse_cstr("{}", &jerr);
    }

    const char *def_bank = ctx_default_bank(ctx);
    const char *bank_id = def_bank;
    const jmin_val_t *v_bank = jmin_obj_get(body, "bank");
    if (v_bank && !jmin_is_null(v_bank)) {
        const char *b = jmin_as_str(v_bank, NULL);
        if (!b || b[0] == '\0') {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "bank must be a non-empty string");
            return;
        }
        if (!prospecta_source_is_valid_bank_id(b)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "invalid bank_id");
            return;
        }
        bank_id = b;
    }

    bool dry_run = true;
    const jmin_val_t *v_dry = jmin_obj_get(body, "dry_run");
    if (v_dry && !jmin_is_null(v_dry)) {
        if (!jmin_as_bool(v_dry, &dry_run)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "dry_run must be true or false");
            return;
        }
    }

    bool include_superseded = false;
    const jmin_val_t *v_inc_sup = jmin_obj_get(body, "include_superseded");
    if (v_inc_sup && !jmin_is_null(v_inc_sup)) {
        if (!jmin_as_bool(v_inc_sup, &include_superseded)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "include_superseded must be true or false");
            return;
        }
    }

    bool include_harmful = true;
    const jmin_val_t *v_inc_harm = jmin_obj_get(body, "include_harmful");
    if (v_inc_harm && !jmin_is_null(v_inc_harm)) {
        if (!jmin_as_bool(v_inc_harm, &include_harmful)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "include_harmful must be true or false");
            return;
        }
    }

    const char *target_bank = NULL;
    const jmin_val_t *v_tgt = jmin_obj_get(body, "target_bank");
    if (v_tgt && !jmin_is_null(v_tgt)) {
        const char *tb = jmin_as_str(v_tgt, NULL);
        if (!tb || tb[0] == '\0') {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "target_bank must be a non-empty string");
            return;
        }
        if (!prospecta_source_is_valid_bank_id(tb)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "invalid target_bank");
            return;
        }
        if (strcmp(tb, bank_id) == 0) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "target_bank_id must differ from bank_id");
            return;
        }
        target_bank = tb;
    }

    double cosine_threshold = 0.90;
    const jmin_val_t *v_cos = jmin_obj_get(body, "cosine_threshold");
    if (v_cos && !jmin_is_null(v_cos)) {
        if (!json_number_as_f64(v_cos, &cosine_threshold) ||
            !(cosine_threshold > 0.0 && cosine_threshold <= 1.0)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "cosine_threshold must be a number in (0, 1]");
            return;
        }
    }

    double jaccard_threshold = 0.85;
    const jmin_val_t *v_jac = jmin_obj_get(body, "jaccard_threshold");
    if (v_jac && !jmin_is_null(v_jac)) {
        if (!json_number_as_f64(v_jac, &jaccard_threshold) ||
            !(jaccard_threshold > 0.0 && jaccard_threshold <= 1.0)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "jaccard_threshold must be a number in (0, 1]");
            return;
        }
    }

    uint32_t default_promote_min = 1u;
    if (prospecta_core_init() != 0) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "Lean core initialization failed");
        return;
    }
    {
        uint32_t pm = prospecta_dream_default_promote_used_min();
        if (pm > 0) default_promote_min = pm;
    }

    int64_t promote_used_min = (int64_t)default_promote_min;
    const jmin_val_t *v_pm = jmin_obj_get(body, "promote_used_min");
    if (v_pm && !jmin_is_null(v_pm)) {
        if (!json_strict_int(v_pm, &promote_used_min) || promote_used_min < 1) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "promote_used_min must be an integer >= 1");
            return;
        }
    }

    int64_t limit = 500;
    const jmin_val_t *v_lim = jmin_obj_get(body, "limit");
    if (v_lim && !jmin_is_null(v_lim)) {
        if (!json_strict_int(v_lim, &limit) || limit < 1 || limit > 5000) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "limit must be an integer 1..5000");
            return;
        }
    }

    int as_of_y = 0, as_of_m = 0, as_of_d = 0;
    int64_t as_of_ord = 0;
    const jmin_val_t *v_as_of = jmin_obj_get(body, "as_of_date");
    if (v_as_of && !jmin_is_null(v_as_of)) {
        const char *ds = jmin_as_str(v_as_of, NULL);
        if (!ds || !parse_strict_iso_date(ds, &as_of_y, &as_of_m, &as_of_d, &as_of_ord)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "as_of_date must be a YYYY-MM-DD date");
            return;
        }
    } else {
        today_utc_ymd(&as_of_y, &as_of_m, &as_of_d, &as_of_ord);
    }

    PGconn *conn = NULL;
    prospecta_pg_pool_status_t pst = prospecta_pg_pool_acquire(ctx->pool, &conn);
    if (pst != PROSPECTA_PG_POOL_OK || !conn) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }

    PGresult *begin_res = PQexec(conn, "BEGIN");
    if (!begin_res || PQresultStatus(begin_res) != PGRES_COMMAND_OK) {
        if (begin_res) PQclear(begin_res);
        prospecta_pg_pool_discard(ctx->pool, conn);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to begin transaction");
        return;
    }
    PQclear(begin_res);

    char *profile = NULL;
    char *profile_cfg_str = NULL;
    if (!pg_check_bank_exists(conn, bank_id, &profile, &profile_cfg_str)) {
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        prospecta_pg_pool_release(ctx->pool, conn);
        char errbuf[192];
        snprintf(errbuf, sizeof(errbuf), "no such bank: %.128s", bank_id);
        jmin_free(body);
        prospecta_http_res_set_error(res, 404, errbuf);
        return;
    }

    jmin_val_t *stored_cfg_dom = jmin_parse_cstr(profile_cfg_str ? profile_cfg_str : "{}", &jerr);
    char *eff_cfg_str = prospecta_effective_profile_config(profile, profile_cfg_str ? profile_cfg_str : "{}");
    jmin_val_t *eff_cfg_dom = eff_cfg_str ? jmin_parse_cstr(eff_cfg_str, &jerr) : NULL;
    prospecta_core_free(eff_cfg_str);

    const char *effective_target = target_bank;
    if (!effective_target && eff_cfg_dom) {
        const char *pt = jmin_obj_get_str(jmin_obj_get(eff_cfg_dom, "effective"), "promote_to", NULL);
        if (pt && pt[0] != '\0') effective_target = pt;
    }
    char *effective_target_owned = effective_target ? dup_str(effective_target) : NULL;

    if (effective_target_owned) {
        if (!prospecta_source_is_valid_bank_id(effective_target_owned)) {
            free(effective_target_owned);
            jmin_free(eff_cfg_dom);
            jmin_free(stored_cfg_dom);
            free(profile);
            free(profile_cfg_str);
            PGresult *rb = PQexec(conn, "ROLLBACK");
            if (rb) PQclear(rb);
            prospecta_pg_pool_release(ctx->pool, conn);
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "invalid target_bank_id");
            return;
        }
        char *tgt_profile = NULL;
        if (!pg_check_bank_exists(conn, effective_target_owned, &tgt_profile, NULL)) {
            char errbuf[192];
            snprintf(errbuf, sizeof(errbuf), "no such target bank: %.128s", effective_target_owned);
            free(effective_target_owned);
            jmin_free(eff_cfg_dom);
            jmin_free(stored_cfg_dom);
            free(profile);
            free(profile_cfg_str);
            PGresult *rb = PQexec(conn, "ROLLBACK");
            if (rb) PQclear(rb);
            prospecta_pg_pool_release(ctx->pool, conn);
            jmin_free(body);
            prospecta_http_res_set_error(res, 404, errbuf);
            return;
        }
        if (tgt_profile && strcmp(tgt_profile, "staging") == 0) {
            char errbuf[192];
            snprintf(errbuf, sizeof(errbuf), "target bank cannot be staging: %.128s", effective_target_owned);
            free(tgt_profile);
            free(effective_target_owned);
            jmin_free(eff_cfg_dom);
            jmin_free(stored_cfg_dom);
            free(profile);
            free(profile_cfg_str);
            PGresult *rb = PQexec(conn, "ROLLBACK");
            if (rb) PQclear(rb);
            prospecta_pg_pool_release(ctx->pool, conn);
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, errbuf);
            return;
        }
        free(tgt_profile);
    }

    char lim_buf[32];
    snprintf(lim_buf, sizeof(lim_buf), "%lld", (long long)limit);
    const char *notes_params[2] = { bank_id, lim_buf };
    char *snapshot = prospecta_dream_snapshot_sql();
    PGresult *nres = snapshot ? PQexecParams(conn, snapshot, 2, NULL, notes_params, NULL, NULL, 0) : NULL;
    prospecta_core_free(snapshot);
    if (!nres || PQresultStatus(nres) != PGRES_TUPLES_OK) {
        if (nres) PQclear(nres);
        free(effective_target_owned);
        jmin_free(eff_cfg_dom);
        jmin_free(stored_cfg_dom);
        free(profile);
        free(profile_cfg_str);
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        prospecta_pg_pool_release(ctx->pool, conn);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to load notes for dreaming");
        return;
    }

    size_t n_notes = (size_t)PQntuples(nres);
    dream_note_t *notes = n_notes > 0 ? calloc(n_notes, sizeof(dream_note_t)) : NULL;
    if (n_notes > 0 && !notes) {
        PQclear(nres);
        free(effective_target_owned);
        jmin_free(eff_cfg_dom);
        jmin_free(stored_cfg_dom);
        free(profile);
        free(profile_cfg_str);
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        prospecta_pg_pool_release(ctx->pool, conn);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }

    for (size_t i = 0; i < n_notes; i++) {
        int row = (int)i;
        notes[i].document_id = dup_str(PQgetvalue(nres, row, 0));
        notes[i].source = PQgetisnull(nres, row, 1) ? dup_str(notes[i].document_id) : dup_str(PQgetvalue(nres, row, 1));
        notes[i].content = PQgetisnull(nres, row, 2) ? dup_str("") : dup_str(PQgetvalue(nres, row, 2));
        notes[i].metadata_json = PQgetisnull(nres, row, 3) ? dup_str("{}") : dup_str(PQgetvalue(nres, row, 3));
        notes[i].tags_json = PQgetisnull(nres, row, 4) ? dup_str("[]") : dup_str(PQgetvalue(nres, row, 4));
        if (!PQgetisnull(nres, row, 5)) {
            parse_pgvector_text(PQgetvalue(nres, row, 5), &notes[i].embedding, &notes[i].emb_len);
        }
        const char *tsv_txt = PQgetisnull(nres, row, 6) ? NULL : PQgetvalue(nres, row, 6);
        parse_exact_tsv_tokens(tsv_txt, notes[i].content, &notes[i].exact_tokens, &notes[i].n_tokens);
        notes[i].considered = strtoll(PQgetvalue(nres, row, 7), NULL, 10);
        notes[i].recalled = strtoll(PQgetvalue(nres, row, 8), NULL, 10);
        notes[i].used = strtoll(PQgetvalue(nres, row, 9), NULL, 10);
        notes[i].harmful = strtoll(PQgetvalue(nres, row, 10), NULL, 10);
        notes[i].verification_status = dup_str(PQgetvalue(nres, row, 11));
        const char *c_on = PQgetisnull(nres, row, 12) ? NULL : PQgetvalue(nres, row, 12);
        const char *c_at = PQgetisnull(nres, row, 13) ? NULL : PQgetvalue(nres, row, 13);
        if (c_on && parse_iso_date_prefix(c_on, &notes[i].date_y, &notes[i].date_m, &notes[i].date_d, &notes[i].date_ord)) {
            notes[i].has_date = true;
        } else if (c_at && parse_iso_date_prefix(c_at, &notes[i].date_y, &notes[i].date_m, &notes[i].date_d, &notes[i].date_ord)) {
            notes[i].has_date = true;
        }
    }
    PQclear(nres);

    jmin_sb_t run_req;
    jmin_sb_init(&run_req);
    jmin_sb_append(&run_req, "{\"bank_id\":");
    jmin_sb_append_json_str(&run_req, bank_id);
    jmin_sb_append(&run_req, ",\"profile\":");
    jmin_sb_append_json_str(&run_req, profile);
    jmin_sb_append(&run_req, ",\"stored\":");
    append_sanitized_stored_config(&run_req, stored_cfg_dom);
    jmin_sb_append(&run_req, ",\"target_bank_id\":");
    jmin_sb_append_json_str_or_null(&run_req, effective_target_owned);
    jmin_sb_append(&run_req, ",\"dry_run\":");
    jmin_sb_append_json_bool(&run_req, dry_run);
    jmin_sb_append(&run_req, ",\"promote_used_min\":");
    jmin_sb_append_json_i64(&run_req, promote_used_min);
    jmin_sb_append(&run_req, ",\"as_of\":");
    jmin_sb_append_json_i64(&run_req, as_of_ord);
    jmin_sb_append(&run_req, ",\"include_superseded\":");
    jmin_sb_append_json_bool(&run_req, include_superseded);
    jmin_sb_append(&run_req, ",\"include_harmful\":");
    jmin_sb_append_json_bool(&run_req, include_harmful);
    jmin_sb_append(&run_req, ",\"cosine_threshold\":");
    append_exact_rat_json(&run_req, cosine_threshold);
    jmin_sb_append(&run_req, ",\"jaccard_threshold\":");
    append_exact_rat_json(&run_req, jaccard_threshold);
    jmin_sb_append(&run_req, ",\"notes\":[");
    for (size_t i = 0; i < n_notes; i++) {
        if (i > 0) jmin_sb_append_char(&run_req, ',');
        append_lean_note_json(&run_req, &notes[i]);
    }
    jmin_sb_append(&run_req, "]}");

    char *error = NULL;
    int http = 500;
    jmin_val_t *plan = run_req.oom ? NULL : call_lean_dream_fn(prospecta_dream_run, run_req.data, &error);
    jmin_sb_free(&run_req);
    char *reply = plan ? execute_dream(ctx, conn, bank_id, notes, n_notes, plan, &http, &error) : NULL;
    jmin_free(plan);
    free_dream_notes(notes, n_notes);
    free(effective_target_owned);
    jmin_free(eff_cfg_dom);
    jmin_free(stored_cfg_dom);
    free(profile);
    free(profile_cfg_str);
    jmin_free(body);

    bool commit = reply && !dry_run;
    PGresult *end = PQexec(conn, commit ? "COMMIT" : "ROLLBACK");
    if (!end || PQresultStatus(end) != PGRES_COMMAND_OK || (commit && strcmp(PQcmdStatus(end), "COMMIT"))) {
        prospecta_pg_pool_discard(ctx->pool, conn);
        prospecta_core_free(reply);
        prospecta_http_res_set_error(res, 500, "failed to finish dream transaction");
    } else {
        prospecta_pg_pool_release(ctx->pool, conn);
        if (reply) prospecta_http_res_set_json_owned(res, 200, reply, strlen(reply));
        else prospecta_http_res_set_error(res, http, error ? error : "dream failed");
    }
    PQclear(end);
    free(error);
}

/* =========================================================================
 * Route registration
 * ========================================================================= */

int prospecta_ep_dream_feedback_register(
    prospecta_http_server_t *srv,
    prospecta_ep_dream_feedback_ctx_t *ctx
) {
    if (!srv || !ctx) return -1;
    if (prospecta_http_server_route(srv, "POST", "/feedback", prospecta_ep_handle_feedback, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "GET", "/accounting", prospecta_ep_handle_accounting, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "POST", "/dream", prospecta_ep_handle_dream, ctx) != 0) {
        return -1;
    }
    return 0;
}
