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

/* Parse & canonicalize a UUID string into 36-char lowercase hyphenated form. */
static bool parse_uuid_canonical(const char *in, char out[37]) {
    if (!in) return false;
    while (*in && isspace((unsigned char)*in)) in++;
    size_t len = strlen(in);
    while (len > 0 && isspace((unsigned char)in[len - 1])) len--;

    char hex[32];
    size_t h = 0;
    if (len == 36) {
        for (size_t i = 0; i < 36; i++) {
            char c = in[i];
            if (i == 8 || i == 13 || i == 18 || i == 23) {
                if (c != '-') return false;
            } else {
                if (!isxdigit((unsigned char)c)) return false;
                hex[h++] = (char)tolower((unsigned char)c);
            }
        }
    } else if (len == 32) {
        for (size_t i = 0; i < 32; i++) {
            char c = in[i];
            if (!isxdigit((unsigned char)c)) return false;
            hex[h++] = (char)tolower((unsigned char)c);
        }
    } else {
        return false;
    }

    size_t p = 0;
    for (size_t i = 0; i < 32; i++) {
        if (i == 8 || i == 12 || i == 16 || i == 20) {
            out[p++] = '-';
        }
        out[p++] = hex[i];
    }
    out[36] = '\0';
    return true;
}

static bool signal_effects(
    const char *signal,
    int *d_considered,
    int *d_recalled,
    int *d_used,
    int *d_harmful,
    const char **next_status
) {
    if (!signal) return false;
    if (strcmp(signal, "considered") == 0) {
        *d_considered = 1; *d_recalled = 0; *d_used = 0; *d_harmful = 0; *next_status = NULL;
        return true;
    }
    if (strcmp(signal, "recalled") == 0) {
        *d_considered = 0; *d_recalled = 1; *d_used = 0; *d_harmful = 0; *next_status = NULL;
        return true;
    }
    if (strcmp(signal, "used") == 0) {
        *d_considered = 0; *d_recalled = 0; *d_used = 1; *d_harmful = 0; *next_status = NULL;
        return true;
    }
    if (strcmp(signal, "harmful") == 0) {
        *d_considered = 0; *d_recalled = 0; *d_used = 0; *d_harmful = 1; *next_status = "harmful";
        return true;
    }
    if (strcmp(signal, "verified") == 0 ||
        strcmp(signal, "unverified") == 0 ||
        strcmp(signal, "superseded") == 0) {
        *d_considered = 0; *d_recalled = 0; *d_used = 0; *d_harmful = 0; *next_status = signal;
        return true;
    }
    return false;
}

static bool is_valid_bank_id_fallback(const char *s) {
    if (!s || !s[0]) return false;
    size_t n = strlen(s);
    if (n > 64) return false;
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        if (isalnum(c) || c == '_' || c == '-' || c == '.') continue;
        return false;
    }
    return true;
}

static bool check_bank_id(const char *s) {
    if (!s || !s[0]) return false;
    if (prospecta_core_init() == 0) {
        return prospecta_source_is_valid_bank_id(s) == 1;
    }
    return is_valid_bank_id_fallback(s);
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

/* =========================================================================
 * Minimal SHA-256 for deterministic 16-hex-char proposal_id
 * ========================================================================= */

static inline uint32_t rotr32(uint32_t x, uint32_t n) {
    return (x >> n) | (x << (32u - n));
}

static void sha256_bytes(const uint8_t *data, size_t len, uint8_t out[32]) {
    static const uint32_t K[64] = {
        0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u,
        0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
        0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u,
        0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
        0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu,
        0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
        0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u,
        0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
        0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u,
        0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
        0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u,
        0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
        0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u,
        0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
        0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u,
        0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u
    };
    uint32_t h[8] = {
        0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
        0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u
    };

    size_t total_bits = len * 8u;
    size_t pad_len = ((len + 9u + 63u) / 64u) * 64u;
    uint8_t *buf = calloc(1, pad_len);
    if (!buf) {
        memset(out, 0, 32);
        return;
    }
    if (len > 0 && data) memcpy(buf, data, len);
    buf[len] = 0x80u;
    uint64_t bit_len = (uint64_t)total_bits;
    for (int i = 0; i < 8; i++) {
        buf[pad_len - 1u - (size_t)i] = (uint8_t)((bit_len >> (i * 8)) & 0xffu);
    }

    for (size_t off = 0; off < pad_len; off += 64u) {
        uint32_t w[64];
        for (size_t i = 0; i < 16u; i++) {
            const uint8_t *p = buf + off + i * 4u;
            w[i] = ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
                   ((uint32_t)p[2] << 8) | (uint32_t)p[3];
        }
        for (size_t i = 16u; i < 64u; i++) {
            uint32_t s0 = rotr32(w[i - 15], 7) ^ rotr32(w[i - 15], 18) ^ (w[i - 15] >> 3);
            uint32_t s1 = rotr32(w[i - 2], 17) ^ rotr32(w[i - 2], 19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16] + s0 + w[i - 7] + s1;
        }
        uint32_t a = h[0], b = h[1], c = h[2], d = h[3];
        uint32_t e = h[4], f = h[5], g = h[6], hh = h[7];
        for (size_t i = 0; i < 64u; i++) {
            uint32_t S1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25);
            uint32_t ch = (e & f) ^ ((~e) & g);
            uint32_t temp1 = hh + S1 + ch + K[i] + w[i];
            uint32_t S0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22);
            uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
            uint32_t temp2 = S0 + maj;
            hh = g; g = f; f = e; e = d + temp1;
            d = c; c = b; b = a; a = temp1 + temp2;
        }
        h[0] += a; h[1] += b; h[2] += c; h[3] += d;
        h[4] += e; h[5] += f; h[6] += g; h[7] += hh;
    }
    free(buf);
    for (int i = 0; i < 8; i++) {
        out[i * 4 + 0] = (uint8_t)((h[i] >> 24) & 0xffu);
        out[i * 4 + 1] = (uint8_t)((h[i] >> 16) & 0xffu);
        out[i * 4 + 2] = (uint8_t)((h[i] >> 8) & 0xffu);
        out[i * 4 + 3] = (uint8_t)(h[i] & 0xffu);
    }
}

static int cmp_cstr_ptr(const void *a, const void *b) {
    const char *sa = *(const char *const *)a;
    const char *sb = *(const char *const *)b;
    return strcmp(sa, sb);
}

static void compute_proposal_id(
    const char *kind,
    const char *bank_id,
    const char *const *doc_ids,
    size_t n_docs,
    char out_hex[17]
) {
    const char **sorted = NULL;
    if (n_docs > 0) {
        sorted = malloc(n_docs * sizeof(char *));
        if (sorted) {
            memcpy(sorted, doc_ids, n_docs * sizeof(char *));
            qsort(sorted, n_docs, sizeof(char *), cmp_cstr_ptr);
        }
    }
    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, kind);
    jmin_sb_append_char(&sb, ':');
    jmin_sb_append(&sb, bank_id);
    jmin_sb_append_char(&sb, ':');
    for (size_t i = 0; i < n_docs; i++) {
        if (i > 0) jmin_sb_append_char(&sb, ',');
        jmin_sb_append(&sb, sorted ? sorted[i] : doc_ids[i]);
    }
    free(sorted);
    uint8_t digest[32];
    sha256_bytes((const uint8_t *)(sb.data ? sb.data : ""), sb.len, digest);
    jmin_sb_free(&sb);
    static const char hex[] = "0123456789abcdef";
    for (int i = 0; i < 8; i++) {
        out_hex[i * 2 + 0] = hex[(digest[i] >> 4) & 0xf];
        out_hex[i * 2 + 1] = hex[digest[i] & 0xf];
    }
    out_hex[16] = '\0';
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

static bool pg_record_recall_feedback(
    PGconn *conn,
    const char *bank_id,
    const char *doc_uuid,
    const char *signal,
    const char *ctx_json,
    jmin_sb_t *out_acct_json,
    int *out_http_err,
    char **out_err_msg
) {
    int d_cons = 0, d_rec = 0, d_used = 0, d_harm = 0;
    const char *next_status = NULL;
    if (!signal_effects(signal, &d_cons, &d_rec, &d_used, &d_harm, &next_status)) {
        if (out_http_err) *out_http_err = 400;
        if (out_err_msg) *out_err_msg = dup_str("invalid signal");
        return false;
    }

    const char *fb_params[4] = { bank_id, doc_uuid, signal, ctx_json ? ctx_json : "{}" };
    PGresult *fb_res = PQexecParams(
        conn,
        "INSERT INTO recall_feedback (bank_id, document_id, signal, context) "
        "VALUES ($1, $2::uuid, $3, $4::jsonb) "
        "RETURNING id, to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"')",
        4, NULL, fb_params, NULL, NULL, 0
    );
    if (!fb_res || PQresultStatus(fb_res) != PGRES_TUPLES_OK || PQntuples(fb_res) == 0) {
        if (fb_res) PQclear(fb_res);
        if (out_http_err) *out_http_err = 500;
        if (out_err_msg) *out_err_msg = dup_str(PQerrorMessage(conn));
        return false;
    }
    int64_t fb_id = strtoll(PQgetvalue(fb_res, 0, 0), NULL, 10);
    char *fb_at = PQgetisnull(fb_res, 0, 1) ? NULL : dup_str(PQgetvalue(fb_res, 0, 1));
    PQclear(fb_res);

    char buf_cons[32], buf_rec[32], buf_used[32], buf_harm[32];
    snprintf(buf_cons, sizeof(buf_cons), "%d", d_cons);
    snprintf(buf_rec, sizeof(buf_rec), "%d", d_rec);
    snprintf(buf_used, sizeof(buf_used), "%d", d_used);
    snprintf(buf_harm, sizeof(buf_harm), "%d", d_harm);

    const char *up_params[7] = {
        bank_id, doc_uuid, buf_cons, buf_rec, buf_used, buf_harm, next_status
    };
    PGresult *up_res = PQexecParams(
        conn,
        "INSERT INTO note_accounting ("
        "    bank_id, document_id, considered, recalled, used, harmful, "
        "    verification_status, last_feedback_at"
        ") VALUES ("
        "    $1, $2::uuid, $3::int, $4::int, $5::int, $6::int, "
        "    COALESCE($7::text, 'unverified'), now()"
        ") "
        "ON CONFLICT (bank_id, document_id) DO UPDATE SET "
        "    considered = note_accounting.considered + EXCLUDED.considered, "
        "    recalled   = note_accounting.recalled   + EXCLUDED.recalled, "
        "    used       = note_accounting.used       + EXCLUDED.used, "
        "    harmful    = note_accounting.harmful    + EXCLUDED.harmful, "
        "    verification_status = CASE "
        "        WHEN $7::text IS NOT NULL THEN $7::text "
        "        ELSE note_accounting.verification_status "
        "    END, "
        "    last_feedback_at = now() "
        "RETURNING bank_id, document_id::text, considered, recalled, used, harmful, "
        "          verification_status, "
        "          to_char(last_feedback_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"')",
        7, NULL, up_params, NULL, NULL, 0
    );
    if (!up_res || PQresultStatus(up_res) != PGRES_TUPLES_OK || PQntuples(up_res) == 0) {
        free(fb_at);
        if (up_res) PQclear(up_res);
        if (out_http_err) *out_http_err = 500;
        if (out_err_msg) *out_err_msg = dup_str(PQerrorMessage(conn));
        return false;
    }

    if (out_acct_json) {
        jmin_sb_append(out_acct_json, "{\"feedback_id\":");
        jmin_sb_append_json_i64(out_acct_json, fb_id);
        jmin_sb_append(out_acct_json, ",\"feedback_at\":");
        jmin_sb_append_json_str_or_null(out_acct_json, fb_at);
        jmin_sb_append(out_acct_json, ",\"bank_id\":");
        jmin_sb_append_json_str(out_acct_json, PQgetvalue(up_res, 0, 0));
        jmin_sb_append(out_acct_json, ",\"document_id\":");
        jmin_sb_append_json_str(out_acct_json, PQgetvalue(up_res, 0, 1));
        jmin_sb_append(out_acct_json, ",\"considered\":");
        jmin_sb_append_json_i64(out_acct_json, strtoll(PQgetvalue(up_res, 0, 2), NULL, 10));
        jmin_sb_append(out_acct_json, ",\"recalled\":");
        jmin_sb_append_json_i64(out_acct_json, strtoll(PQgetvalue(up_res, 0, 3), NULL, 10));
        jmin_sb_append(out_acct_json, ",\"used\":");
        jmin_sb_append_json_i64(out_acct_json, strtoll(PQgetvalue(up_res, 0, 4), NULL, 10));
        jmin_sb_append(out_acct_json, ",\"harmful\":");
        jmin_sb_append_json_i64(out_acct_json, strtoll(PQgetvalue(up_res, 0, 5), NULL, 10));
        jmin_sb_append(out_acct_json, ",\"verification_status\":");
        jmin_sb_append_json_str(out_acct_json, PQgetvalue(up_res, 0, 6));
        jmin_sb_append(out_acct_json, ",\"last_feedback_at\":");
        jmin_sb_append_json_str_or_null(
            out_acct_json,
            PQgetisnull(up_res, 0, 7) ? NULL : PQgetvalue(up_res, 0, 7)
        );
        jmin_sb_append_char(out_acct_json, '}');
    }

    free(fb_at);
    PQclear(up_res);
    return true;
}

/* =========================================================================
 * POST /feedback
 * ========================================================================= */

void prospecta_ep_handle_feedback(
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
    jmin_val_t *body = jmin_parse(req->body ? req->body : "", req->body_len, &jerr);
    if (!body || jmin_type(body) != JMIN_OBJ) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "request body must be a JSON object");
        return;
    }

    const jmin_val_t *v_doc = jmin_obj_get(body, "document_id");
    const char *raw_doc = jmin_as_str(v_doc, NULL);
    if (!raw_doc || raw_doc[0] == '\0') {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "document_id is required");
        return;
    }
    char doc_uuid[37];
    if (!parse_uuid_canonical(raw_doc, doc_uuid)) {
        char errbuf[160];
        snprintf(errbuf, sizeof(errbuf), "invalid document_id: %.100s", raw_doc);
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, errbuf);
        return;
    }

    const jmin_val_t *v_sig = jmin_obj_get(body, "signal");
    const char *signal = jmin_as_str(v_sig, NULL);
    if (!signal || signal[0] == '\0') {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "signal is required");
        return;
    }
    int dc, dr, du, dh;
    const char *ns;
    if (!signal_effects(signal, &dc, &dr, &du, &dh, &ns)) {
        jmin_free(body);
        prospecta_http_res_set_error(
            res, 400,
            "invalid signal; expected one of considered, recalled, used, harmful, verified, unverified, superseded"
        );
        return;
    }

    char *ctx_json = NULL;
    const jmin_val_t *v_ctx = jmin_obj_get(body, "context");
    if (v_ctx && !jmin_is_null(v_ctx)) {
        if (jmin_type(v_ctx) != JMIN_OBJ) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "context must be a JSON object");
            return;
        }
        ctx_json = jmin_serialize(v_ctx);
        if (!ctx_json) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 500, "out of memory");
            return;
        }
    } else {
        ctx_json = dup_str("{}");
    }

    const char *def_bank = ctx_default_bank(ctx);
    const char *bank_id = def_bank;
    const jmin_val_t *v_bank = jmin_obj_get(body, "bank");
    if (v_bank && !jmin_is_null(v_bank)) {
        const char *b = jmin_as_str(v_bank, NULL);
        if (!b || b[0] == '\0') {
            free(ctx_json);
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "bank must be a non-empty string");
            return;
        }
        if (!check_bank_id(b)) {
            free(ctx_json);
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "invalid bank_id");
            return;
        }
        bank_id = b;
    }

    PGconn *conn = NULL;
    prospecta_pg_pool_status_t pst = prospecta_pg_pool_acquire(ctx->pool, &conn);
    if (pst != PROSPECTA_PG_POOL_OK || !conn) {
        free(ctx_json);
        jmin_free(body);
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }

    if (strcmp(bank_id, def_bank) != 0) {
        if (!pg_check_bank_exists(conn, bank_id, NULL, NULL)) {
            prospecta_pg_pool_release(ctx->pool, conn);
            char errbuf[160];
            snprintf(errbuf, sizeof(errbuf), "no such bank: %.120s", bank_id);
            free(ctx_json);
            jmin_free(body);
            prospecta_http_res_set_error(res, 404, errbuf);
            return;
        }
    }

    PGresult *begin_res = PQexec(conn, "BEGIN");
    if (!begin_res || PQresultStatus(begin_res) != PGRES_COMMAND_OK) {
        if (begin_res) PQclear(begin_res);
        prospecta_pg_pool_discard(ctx->pool, conn);
        free(ctx_json);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to begin transaction");
        return;
    }
    PQclear(begin_res);

    const char *doc_check_params[2] = { bank_id, doc_uuid };
    PGresult *doc_res = PQexecParams(
        conn,
        "SELECT 1 FROM documents WHERE bank_id = $1 AND id = $2::uuid",
        2, NULL, doc_check_params, NULL, NULL, 0
    );
    if (!doc_res || PQresultStatus(doc_res) != PGRES_TUPLES_OK || PQntuples(doc_res) == 0) {
        if (doc_res) PQclear(doc_res);
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        prospecta_pg_pool_release(ctx->pool, conn);
        char errbuf[96];
        snprintf(errbuf, sizeof(errbuf), "no such document: %s", doc_uuid);
        free(ctx_json);
        jmin_free(body);
        prospecta_http_res_set_error(res, 404, errbuf);
        return;
    }
    PQclear(doc_res);

    jmin_sb_t acct_sb;
    jmin_sb_init(&acct_sb);
    int err_http = 500;
    char *err_msg = NULL;
    if (!pg_record_recall_feedback(conn, bank_id, doc_uuid, signal, ctx_json, &acct_sb, &err_http, &err_msg)) {
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        prospecta_pg_pool_release(ctx->pool, conn);
        jmin_sb_free(&acct_sb);
        free(ctx_json);
        jmin_free(body);
        prospecta_http_res_set_error(res, err_http, err_msg ? err_msg : "feedback failed");
        free(err_msg);
        return;
    }

    PGresult *cm = PQexec(conn, "COMMIT");
    if (!cm || PQresultStatus(cm) != PGRES_COMMAND_OK) {
        if (cm) PQclear(cm);
        prospecta_pg_pool_discard(ctx->pool, conn);
        jmin_sb_free(&acct_sb);
        free(ctx_json);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "commit failed");
        return;
    }
    PQclear(cm);
    prospecta_pg_pool_release(ctx->pool, conn);

    jmin_sb_t resp_sb;
    jmin_sb_init(&resp_sb);
    jmin_sb_append(&resp_sb, "{\"status\":\"ok\",\"accounting\":");
    jmin_sb_append_n(&resp_sb, acct_sb.data ? acct_sb.data : "{}", acct_sb.len);
    jmin_sb_append_char(&resp_sb, '}');

    jmin_sb_free(&acct_sb);
    free(ctx_json);
    jmin_free(body);

    if (resp_sb.oom) {
        jmin_sb_free(&resp_sb);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    size_t rlen = resp_sb.len;
    char *rjson = jmin_sb_take(&resp_sb);
    prospecta_http_res_set_json_owned(res, 200, rjson, rlen);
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
            if (!check_bank_id(bank_buf)) {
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

    uint32_t harm_min = 1u;
    uint32_t rec_min = 3u;
    if (prospecta_core_init() == 0) {
        uint32_t hm = prospecta_dream_review_harmful_min();
        uint32_t rm = prospecta_dream_review_recalled_without_use_min();
        if (hm > 0) harm_min = hm;
        if (rm > 0) rec_min = rm;
    }

    PGresult *agg_res = NULL;
    if (has_bank) {
        const char *p[1] = { bank_buf };
        agg_res = PQexecParams(
            conn,
            "SELECT "
            "    COUNT(*)::bigint AS notes_tracked, "
            "    COALESCE(SUM(na.considered), 0)::bigint AS considered, "
            "    COALESCE(SUM(na.recalled), 0)::bigint AS recalled, "
            "    COALESCE(SUM(na.used), 0)::bigint AS used, "
            "    COALESCE(SUM(na.harmful), 0)::bigint AS harmful, "
            "    COUNT(*) FILTER (WHERE na.verification_status = 'unverified')::bigint, "
            "    COUNT(*) FILTER (WHERE na.verification_status = 'verified')::bigint, "
            "    COUNT(*) FILTER (WHERE na.verification_status = 'harmful')::bigint, "
            "    COUNT(*) FILTER (WHERE na.verification_status = 'superseded')::bigint "
            "FROM note_accounting na WHERE na.bank_id = $1",
            1, NULL, p, NULL, NULL, 0
        );
    } else {
        agg_res = PQexec(
            conn,
            "SELECT "
            "    COUNT(*)::bigint AS notes_tracked, "
            "    COALESCE(SUM(na.considered), 0)::bigint AS considered, "
            "    COALESCE(SUM(na.recalled), 0)::bigint AS recalled, "
            "    COALESCE(SUM(na.used), 0)::bigint AS used, "
            "    COALESCE(SUM(na.harmful), 0)::bigint AS harmful, "
            "    COUNT(*) FILTER (WHERE na.verification_status = 'unverified')::bigint, "
            "    COUNT(*) FILTER (WHERE na.verification_status = 'verified')::bigint, "
            "    COUNT(*) FILTER (WHERE na.verification_status = 'harmful')::bigint, "
            "    COUNT(*) FILTER (WHERE na.verification_status = 'superseded')::bigint "
            "FROM note_accounting na"
        );
    }
    if (!agg_res || PQresultStatus(agg_res) != PGRES_TUPLES_OK || PQntuples(agg_res) == 0) {
        if (agg_res) PQclear(agg_res);
        prospecta_pg_pool_release(ctx->pool, conn);
        prospecta_http_res_set_error(res, 500, "failed to query accounting summary");
        return;
    }

    char harm_buf[32], rec_buf[32], lim_buf[32];
    snprintf(harm_buf, sizeof(harm_buf), "%u", harm_min);
    snprintf(rec_buf, sizeof(rec_buf), "%u", rec_min);
    snprintf(lim_buf, sizeof(lim_buf), "%lld", (long long)limit);

    PGresult *cand_res = NULL;
    if (has_bank) {
        const char *cp[4] = { bank_buf, harm_buf, rec_buf, lim_buf };
        cand_res = PQexecParams(
            conn,
            "SELECT "
            "    na.bank_id, na.document_id::text, d.source, "
            "    na.considered, na.recalled, na.used, na.harmful, "
            "    na.verification_status, "
            "    to_char(na.last_feedback_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"') "
            "FROM note_accounting na "
            "JOIN documents d ON d.id = na.document_id "
            "WHERE na.bank_id = $1 AND ("
            "    na.harmful >= $2::int OR na.verification_status = 'harmful' "
            "    OR (na.recalled >= $3::int AND na.used = 0 AND na.verification_status = 'unverified')"
            ") "
            "ORDER BY na.harmful DESC, na.recalled DESC, na.bank_id, na.document_id "
            "LIMIT $4::int",
            4, NULL, cp, NULL, NULL, 0
        );
    } else {
        const char *cp[3] = { harm_buf, rec_buf, lim_buf };
        cand_res = PQexecParams(
            conn,
            "SELECT "
            "    na.bank_id, na.document_id::text, d.source, "
            "    na.considered, na.recalled, na.used, na.harmful, "
            "    na.verification_status, "
            "    to_char(na.last_feedback_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"') "
            "FROM note_accounting na "
            "JOIN documents d ON d.id = na.document_id "
            "WHERE ("
            "    na.harmful >= $1::int OR na.verification_status = 'harmful' "
            "    OR (na.recalled >= $2::int AND na.used = 0 AND na.verification_status = 'unverified')"
            ") "
            "ORDER BY na.harmful DESC, na.recalled DESC, na.bank_id, na.document_id "
            "LIMIT $3::int",
            3, NULL, cp, NULL, NULL, 0
        );
    }
    if (!cand_res || PQresultStatus(cand_res) != PGRES_TUPLES_OK) {
        if (cand_res) PQclear(cand_res);
        PQclear(agg_res);
        prospecta_pg_pool_release(ctx->pool, conn);
        prospecta_http_res_set_error(res, 500, "failed to query review candidates");
        return;
    }

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"status\":\"ok\",\"accounting\":{");
    jmin_sb_append(&sb, "\"notes_tracked\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg_res, 0, 0), NULL, 10));
    jmin_sb_append(&sb, ",\"considered\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg_res, 0, 1), NULL, 10));
    jmin_sb_append(&sb, ",\"recalled\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg_res, 0, 2), NULL, 10));
    jmin_sb_append(&sb, ",\"used\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg_res, 0, 3), NULL, 10));
    jmin_sb_append(&sb, ",\"harmful\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg_res, 0, 4), NULL, 10));
    jmin_sb_append(&sb, ",\"by_status\":{");
    jmin_sb_append(&sb, "\"unverified\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg_res, 0, 5), NULL, 10));
    jmin_sb_append(&sb, ",\"verified\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg_res, 0, 6), NULL, 10));
    jmin_sb_append(&sb, ",\"harmful\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg_res, 0, 7), NULL, 10));
    jmin_sb_append(&sb, ",\"superseded\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg_res, 0, 8), NULL, 10));
    jmin_sb_append(&sb, "},\"review_candidates\":[");

    int nrows = PQntuples(cand_res);
    for (int i = 0; i < nrows; i++) {
        if (i > 0) jmin_sb_append_char(&sb, ',');
        const char *b_id = PQgetvalue(cand_res, i, 0);
        const char *doc_id = PQgetvalue(cand_res, i, 1);
        const char *source = PQgetisnull(cand_res, i, 2) ? NULL : PQgetvalue(cand_res, i, 2);
        int64_t cons = strtoll(PQgetvalue(cand_res, i, 3), NULL, 10);
        int64_t rec = strtoll(PQgetvalue(cand_res, i, 4), NULL, 10);
        int64_t used = strtoll(PQgetvalue(cand_res, i, 5), NULL, 10);
        int64_t harm = strtoll(PQgetvalue(cand_res, i, 6), NULL, 10);
        const char *status = PQgetvalue(cand_res, i, 7);
        const char *last_fb = PQgetisnull(cand_res, i, 8) ? NULL : PQgetvalue(cand_res, i, 8);

        bool r_harm = (harm >= (int64_t)harm_min) || (strcmp(status, "harmful") == 0);
        bool r_rec = (rec >= (int64_t)rec_min) && (used == 0) && (strcmp(status, "unverified") == 0);

        jmin_sb_append(&sb, "{\"bank_id\":");
        jmin_sb_append_json_str(&sb, b_id);
        jmin_sb_append(&sb, ",\"document_id\":");
        jmin_sb_append_json_str(&sb, doc_id);
        jmin_sb_append(&sb, ",\"source\":");
        jmin_sb_append_json_str_or_null(&sb, source);
        jmin_sb_append(&sb, ",\"considered\":");
        jmin_sb_append_json_i64(&sb, cons);
        jmin_sb_append(&sb, ",\"recalled\":");
        jmin_sb_append_json_i64(&sb, rec);
        jmin_sb_append(&sb, ",\"used\":");
        jmin_sb_append_json_i64(&sb, used);
        jmin_sb_append(&sb, ",\"harmful\":");
        jmin_sb_append_json_i64(&sb, harm);
        jmin_sb_append(&sb, ",\"verification_status\":");
        jmin_sb_append_json_str(&sb, status);
        jmin_sb_append(&sb, ",\"last_feedback_at\":");
        jmin_sb_append_json_str_or_null(&sb, last_fb);
        jmin_sb_append(&sb, ",\"reasons\":[");
        bool first_r = true;
        if (r_harm) {
            jmin_sb_append_json_str(&sb, "harmful_feedback");
            first_r = false;
        }
        if (r_rec) {
            if (!first_r) jmin_sb_append_char(&sb, ',');
            jmin_sb_append_json_str(&sb, "recalled_without_use");
        }
        jmin_sb_append(&sb, "]}");
    }
    jmin_sb_append(&sb, "]}}");

    PQclear(cand_res);
    PQclear(agg_res);
    prospecta_pg_pool_release(ctx->pool, conn);

    if (sb.oom) {
        jmin_sb_free(&sb);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    size_t rlen = sb.len;
    char *rjson = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, rjson, rlen);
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
    bool in_window;
    bool is_superseded;
    bool is_harmful;
    bool in_cluster;
} dream_note_t;

typedef struct dream_proposal {
    char proposal_id[17];
    char *kind;
    char *bank_id;
    char *target_bank_id;
    char *action;
    char *reason;
    bool dry_run;
    bool applied;
    bool auto_apply_allowed;
    char *blocked_reason;
    /* merge fields */
    size_t cluster_size;
    double max_cosine;
    double max_exact_jaccard;
    char **match_signals;
    size_t n_match_signals;
    size_t canonical_idx;
    size_t *dup_indices;
    size_t n_dups;
    /* single-note fields (retire / promote_from_staging) */
    size_t note_idx;
    bool has_retention;
    int64_t retention_days;
    bool has_age_days;
    int64_t age_days;
    char *promoted_document_id;
} dream_proposal_t;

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

static void free_dream_proposals(dream_proposal_t *props, size_t n) {
    if (!props) return;
    for (size_t i = 0; i < n; i++) {
        free(props[i].kind);
        free(props[i].bank_id);
        free(props[i].target_bank_id);
        free(props[i].action);
        free(props[i].reason);
        free(props[i].blocked_reason);
        for (size_t j = 0; j < props[i].n_match_signals; j++) {
            free(props[i].match_signals[j]);
        }
        free(props[i].match_signals);
        free(props[i].dup_indices);
        free(props[i].promoted_document_id);
    }
    free(props);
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

static double pair_cosine(const double *a, size_t la, const double *b, size_t lb) {
    if (!a || !b || la == 0 || la != lb) return 0.0;
    double dot = 0.0, na = 0.0, nb = 0.0;
    for (size_t i = 0; i < la; i++) {
        dot += a[i] * b[i];
        na += a[i] * a[i];
        nb += b[i] * b[i];
    }
    if (na <= 0.0 || nb <= 0.0) return 0.0;
    double c = dot / sqrt(na * nb);
    if (c < -1.0) c = -1.0;
    if (c > 1.0) c = 1.0;
    return c;
}

static double pair_jaccard(char *const *a, size_t la, char *const *b, size_t lb) {
    if (la == 0 || lb == 0) return 0.0;
    size_t i = 0, j = 0, inter = 0;
    while (i < la && j < lb) {
        int cmp = strcmp(a[i], b[j]);
        if (cmp == 0) {
            inter++;
            i++;
            j++;
        } else if (cmp < 0) {
            i++;
        } else {
            j++;
        }
    }
    size_t uni = la + lb - inter;
    return uni ? ((double)inter / (double)uni) : 0.0;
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

static void append_lean_note_json(jmin_sb_t *sb, const dream_note_t *n, bool include_cluster_fields) {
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
    if (include_cluster_fields) {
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

typedef struct idx_pair {
    size_t idx;
    const dream_note_t *note;
} idx_pair_t;

static int cmp_note_source_id(const void *a, const void *b) {
    const idx_pair_t *pa = (const idx_pair_t *)a;
    const idx_pair_t *pb = (const idx_pair_t *)b;
    int c = strcmp(pa->note->source, pb->note->source);
    if (c != 0) return c;
    return strcmp(pa->note->document_id, pb->note->document_id);
}

/* =========================================================================
 * POST /dream handler
 * ========================================================================= */

static bool json_number_as_f64(const jmin_val_t *v, double *out) {
    if (!v || jmin_type(v) != JMIN_NUM) return false;
    return jmin_as_f64(v, out);
}

static bool json_strict_int(const jmin_val_t *v, int64_t *out) {
    if (!v || jmin_type(v) != JMIN_NUM || !v->u.num.is_int) return false;
    *out = v->u.num.i64;
    return true;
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
        if (!check_bank_id(b)) {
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
        if (!check_bank_id(tb)) {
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
    uint32_t review_harmful_min = 1u;
    if (prospecta_core_init() != 0) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "Lean core initialization failed");
        return;
    }
    {
        uint32_t pm = prospecta_dream_default_promote_used_min();
        if (pm > 0) default_promote_min = pm;
        uint32_t hm = prospecta_dream_review_harmful_min();
        if (hm > 0) review_harmful_min = hm;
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
        const char *pt = jmin_obj_get_str(eff_cfg_dom, "promote_to", NULL);
        if (pt && pt[0] != '\0') effective_target = pt;
    }
    char *effective_target_owned = effective_target ? dup_str(effective_target) : NULL;

    if (effective_target_owned) {
        if (!check_bank_id(effective_target_owned)) {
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
    PGresult *nres = PQexecParams(
        conn,
        "SELECT "
        "    d.id::text, "
        "    d.source, "
        "    d.original_text, "
        "    COALESCE(d.document_metadata::text, '{}'), "
        "    COALESCE(array_to_json(d.tags)::text, '[]'), "
        "    mi.embedding::text, "
        "    mi.exact_tsv::text, "
        "    COALESCE(na.considered, 0), "
        "    COALESCE(na.recalled, 0), "
        "    COALESCE(na.used, 0), "
        "    COALESCE(na.harmful, 0), "
        "    COALESCE(na.verification_status, 'unverified'), "
        "    to_char(d.created_on, 'YYYY-MM-DD'), "
        "    to_char(d.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD') "
        "FROM documents d "
        "LEFT JOIN LATERAL ( "
        "    SELECT embedding, exact_tsv "
        "    FROM memory_items m "
        "    WHERE m.bank_id = d.bank_id AND m.document_id = d.id AND m.kind = 'chunk' "
        "    ORDER BY m.chunk_index ASC NULLS LAST, m.id ASC "
        "    LIMIT 1 "
        ") mi ON true "
        "LEFT JOIN note_accounting na "
        "  ON na.bank_id = d.bank_id AND na.document_id = d.id "
        "WHERE d.bank_id = $1 "
        "ORDER BY d.created_at ASC, d.id ASC "
        "LIMIT $2::int",
        2, NULL, notes_params, NULL, NULL, 0
    );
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

    int64_t notes_superseded = 0;
    int64_t notes_harmful = 0;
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
        notes[i].is_superseded = (strcmp(notes[i].verification_status, "superseded") == 0);
        notes[i].is_harmful = (notes[i].harmful >= (int64_t)review_harmful_min) ||
                              (strcmp(notes[i].verification_status, "harmful") == 0);
        if (notes[i].is_superseded) notes_superseded++;
        else if (notes[i].is_harmful) notes_harmful++;

        const char *c_on = PQgetisnull(nres, row, 12) ? NULL : PQgetvalue(nres, row, 12);
        const char *c_at = PQgetisnull(nres, row, 13) ? NULL : PQgetvalue(nres, row, 13);
        if (c_on && parse_iso_date_prefix(c_on, &notes[i].date_y, &notes[i].date_m, &notes[i].date_d, &notes[i].date_ord)) {
            notes[i].has_date = true;
        } else if (c_at && parse_iso_date_prefix(c_at, &notes[i].date_y, &notes[i].date_m, &notes[i].date_d, &notes[i].date_ord)) {
            notes[i].has_date = true;
        }
    }
    PQclear(nres);

    int64_t notes_active = (int64_t)n_notes - notes_superseded;
    int64_t superseded_excluded = include_superseded ? 0 : notes_superseded;
    int64_t harmful_excluded = include_harmful ? 0 : notes_harmful;

    /* Step 1: Windowing via Lean planNoteProposalsJson */
    jmin_sb_t win_req;
    jmin_sb_init(&win_req);
    jmin_sb_append(&win_req, "{\"bank_id\":");
    jmin_sb_append_json_str(&win_req, bank_id);
    jmin_sb_append(&win_req, ",\"profile\":");
    jmin_sb_append_json_str(&win_req, profile);
    jmin_sb_append(&win_req, ",\"stored\":");
    append_sanitized_stored_config(&win_req, stored_cfg_dom);
    jmin_sb_append(&win_req, ",\"target_bank_id\":");
    jmin_sb_append_json_str_or_null(&win_req, effective_target_owned);
    jmin_sb_append(&win_req, ",\"dry_run\":");
    jmin_sb_append_json_bool(&win_req, dry_run);
    jmin_sb_append(&win_req, ",\"promote_used_min\":");
    jmin_sb_append_json_i64(&win_req, promote_used_min);
    jmin_sb_append(&win_req, ",\"as_of\":");
    jmin_sb_append_json_i64(&win_req, as_of_ord);
    jmin_sb_append(&win_req, ",\"notes\":[");
    for (size_t i = 0; i < n_notes; i++) {
        if (i > 0) jmin_sb_append_char(&win_req, ',');
        append_lean_note_json(&win_req, &notes[i], false);
    }
    jmin_sb_append(&win_req, "]}");

    char *lean_err = NULL;
    jmin_val_t *win_resp = NULL;
    if (!win_req.oom && win_req.data) {
        win_resp = call_lean_dream_fn(prospecta_dream_plan_note_proposals_json, win_req.data, &lean_err);
    }
    jmin_sb_free(&win_req);
    if (!win_resp) {
        free_dream_notes(notes, n_notes);
        free(effective_target_owned);
        jmin_free(eff_cfg_dom);
        jmin_free(stored_cfg_dom);
        free(profile);
        free(profile_cfg_str);
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        prospecta_pg_pool_release(ctx->pool, conn);
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, lean_err ? lean_err : "windowing failed");
        free(lean_err);
        return;
    }

    const jmin_val_t *wids = jmin_obj_get(win_resp, "windowed_doc_ids");
    size_t n_win_ids = jmin_arr_len(wids);
    size_t n_windowed = 0;
    for (size_t i = 0; i < n_win_ids; i++) {
        const char *did = jmin_as_str(jmin_arr_get(wids, i), NULL);
        if (did) {
            size_t idx = find_note_index_by_id(notes, n_notes, did);
            if (idx != SIZE_MAX && !notes[idx].in_window) {
                notes[idx].in_window = true;
                n_windowed++;
            }
        }
    }
    jmin_free(win_resp);

    /* Step 2: Near-duplicate clustering via Lean clusterNearDuplicates */
    dream_proposal_t *proposals = NULL;
    size_t n_proposals = 0;
    size_t cap_proposals = 0;
    size_t clusters_found = 0;

    if (n_windowed >= 2) {
        jmin_sb_t cl_req;
        jmin_sb_init(&cl_req);
        jmin_sb_append(&cl_req, "{\"cosine_threshold\":");
        append_exact_rat_json(&cl_req, cosine_threshold);
        jmin_sb_append(&cl_req, ",\"jaccard_threshold\":");
        append_exact_rat_json(&cl_req, jaccard_threshold);
        jmin_sb_append(&cl_req, ",\"include_superseded\":");
        jmin_sb_append_json_bool(&cl_req, include_superseded);
        jmin_sb_append(&cl_req, ",\"include_harmful\":");
        jmin_sb_append_json_bool(&cl_req, include_harmful);
        jmin_sb_append(&cl_req, ",\"notes\":[");
        bool first_w = true;
        for (size_t i = 0; i < n_notes; i++) {
            if (!notes[i].in_window) continue;
            if (!first_w) jmin_sb_append_char(&cl_req, ',');
            append_lean_note_json(&cl_req, &notes[i], true);
            first_w = false;
        }
        jmin_sb_append(&cl_req, "]}");

        jmin_val_t *cl_resp = NULL;
        if (!cl_req.oom && cl_req.data) {
            cl_resp = call_lean_dream_fn(prospecta_dream_cluster_near_duplicates_json, cl_req.data, &lean_err);
        }
        jmin_sb_free(&cl_req);
        if (!cl_resp) {
            free_dream_notes(notes, n_notes);
            free(effective_target_owned);
            jmin_free(eff_cfg_dom);
            jmin_free(stored_cfg_dom);
            free(profile);
            free(profile_cfg_str);
            PGresult *rb = PQexec(conn, "ROLLBACK");
            if (rb) PQclear(rb);
            prospecta_pg_pool_release(ctx->pool, conn);
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, lean_err ? lean_err : "clustering failed");
            free(lean_err);
            return;
        }

        const jmin_val_t *cl_arr = jmin_obj_get(cl_resp, "clusters");
        clusters_found = jmin_arr_len(cl_arr);
        if (clusters_found > 0) {
            cap_proposals = clusters_found + 16;
            proposals = calloc(cap_proposals, sizeof(dream_proposal_t));
        }
        for (size_t ci = 0; ci < clusters_found && proposals; ci++) {
            const jmin_val_t *lc = jmin_arr_get(cl_arr, ci);
            const char *canon_id = jmin_obj_get_str(lc, "canonical_id", "");
            size_t canon_idx = find_note_index_by_id(notes, n_notes, canon_id);
            const jmin_val_t *dup_ids_v = jmin_obj_get(lc, "duplicate_ids");
            const jmin_val_t *note_ids_v = jmin_obj_get(lc, "note_ids");
            const jmin_val_t *ms_v = jmin_obj_get(lc, "match_signals");
            if (canon_idx == SIZE_MAX) continue;

            size_t n_dups = jmin_arr_len(dup_ids_v);
            size_t n_ranked = jmin_arr_len(note_ids_v);
            size_t *ranked_idx = n_ranked > 0 ? malloc(n_ranked * sizeof(size_t)) : NULL;
            size_t r_cnt = 0;
            for (size_t k = 0; k < n_ranked && ranked_idx; k++) {
                const char *nid = jmin_as_str(jmin_arr_get(note_ids_v, k), NULL);
                size_t idx = nid ? find_note_index_by_id(notes, n_notes, nid) : SIZE_MAX;
                if (idx != SIZE_MAX) ranked_idx[r_cnt++] = idx;
            }

            double max_cos = 0.0, max_jac = 0.0;
            for (size_t a = 0; a < r_cnt; a++) {
                for (size_t b = a + 1; b < r_cnt; b++) {
                    const dream_note_t *na = &notes[ranked_idx[a]];
                    const dream_note_t *nb = &notes[ranked_idx[b]];
                    double cos_v = pair_cosine(na->embedding, na->emb_len, nb->embedding, nb->emb_len);
                    double jac_v = pair_jaccard(na->exact_tokens, na->n_tokens, nb->exact_tokens, nb->n_tokens);
                    if (cos_v >= cosine_threshold - 1e-12 || jac_v >= jaccard_threshold - 1e-12) {
                        if (cos_v > max_cos) max_cos = cos_v;
                        if (jac_v > max_jac) max_jac = jac_v;
                    }
                }
            }
            free(ranked_idx);

            dream_proposal_t *p = &proposals[n_proposals++];
            p->kind = dup_str("merge");
            p->bank_id = dup_str(bank_id);
            p->target_bank_id = dup_str(bank_id);
            p->action = dup_str("merge_cluster");
            p->reason = dup_str("near_duplicate_cluster");
            p->dry_run = dry_run;
            p->applied = false;
            p->auto_apply_allowed = true;
            p->blocked_reason = NULL;
            p->cluster_size = n_ranked;
            p->max_cosine = round(max_cos * 1e6) / 1e6;
            p->max_exact_jaccard = round(max_jac * 1e6) / 1e6;
            p->canonical_idx = canon_idx;

            p->n_dups = 0;
            p->dup_indices = n_dups > 0 ? malloc(n_dups * sizeof(size_t)) : NULL;
            const char **all_doc_ids = malloc((1 + n_dups) * sizeof(char *));
            size_t all_cnt = 0;
            if (all_doc_ids) all_doc_ids[all_cnt++] = notes[canon_idx].document_id;
            for (size_t k = 0; k < n_dups; k++) {
                const char *did = jmin_as_str(jmin_arr_get(dup_ids_v, k), NULL);
                size_t didx = did ? find_note_index_by_id(notes, n_notes, did) : SIZE_MAX;
                if (didx != SIZE_MAX) {
                    notes[didx].in_cluster = true;
                    if (p->dup_indices) p->dup_indices[p->n_dups++] = didx;
                    if (all_doc_ids) all_doc_ids[all_cnt++] = notes[didx].document_id;
                }
            }
            compute_proposal_id("merge", bank_id, all_doc_ids, all_cnt, p->proposal_id);
            free(all_doc_ids);

            size_t n_ms = jmin_arr_len(ms_v);
            p->match_signals = n_ms > 0 ? calloc(n_ms, sizeof(char *)) : NULL;
            for (size_t k = 0; k < n_ms && p->match_signals; k++) {
                const char *ms = jmin_as_str(jmin_arr_get(ms_v, k), NULL);
                if (ms) p->match_signals[p->n_match_signals++] = dup_str(ms);
            }
        }
        jmin_free(cl_resp);
    }

    /* Step 3: Per-note retire / promote_from_staging proposals */
    bool has_retention_cfg = false;
    int64_t retention_days_cfg = 0;
    if (eff_cfg_dom) {
        const jmin_val_t *rv = jmin_obj_get(eff_cfg_dom, "retention_days");
        if (rv && !jmin_is_null(rv) && jmin_as_i64(rv, &retention_days_cfg)) {
            has_retention_cfg = true;
        }
    }

    idx_pair_t *elig = n_notes > 0 ? malloc(n_notes * sizeof(idx_pair_t)) : NULL;
    size_t n_elig = 0;
    for (size_t i = 0; i < n_notes && elig; i++) {
        if (!notes[i].in_window) continue;
        if (notes[i].in_cluster) continue;
        if (notes[i].is_superseded && !include_superseded) continue;
        if (notes[i].is_harmful && !include_harmful) continue;
        elig[n_elig].idx = i;
        elig[n_elig].note = &notes[i];
        n_elig++;
    }
    if (n_elig > 1) {
        qsort(elig, n_elig, sizeof(idx_pair_t), cmp_note_source_id);
    }

    for (size_t ei = 0; ei < n_elig; ei++) {
        size_t ni = elig[ei].idx;
        const dream_note_t *n = &notes[ni];

        jmin_sb_t nreq;
        jmin_sb_init(&nreq);
        jmin_sb_append(&nreq, "{\"bank_id\":");
        jmin_sb_append_json_str(&nreq, bank_id);
        jmin_sb_append(&nreq, ",\"profile\":");
        jmin_sb_append_json_str(&nreq, profile);
        jmin_sb_append(&nreq, ",\"stored\":");
        append_sanitized_stored_config(&nreq, stored_cfg_dom);
        jmin_sb_append(&nreq, ",\"target_bank_id\":");
        jmin_sb_append_json_str_or_null(&nreq, effective_target_owned);
        jmin_sb_append(&nreq, ",\"dry_run\":");
        jmin_sb_append_json_bool(&nreq, dry_run);
        jmin_sb_append(&nreq, ",\"promote_used_min\":");
        jmin_sb_append_json_i64(&nreq, promote_used_min);
        jmin_sb_append(&nreq, ",\"as_of\":");
        jmin_sb_append_json_i64(&nreq, as_of_ord);
        jmin_sb_append(&nreq, ",\"notes\":[");
        append_lean_note_json(&nreq, n, false);
        jmin_sb_append(&nreq, "]}");

        jmin_val_t *nresp = NULL;
        if (!nreq.oom && nreq.data) {
            nresp = call_lean_dream_fn(prospecta_dream_plan_note_proposals_json, nreq.data, &lean_err);
        }
        jmin_sb_free(&nreq);
        if (!nresp) {
            free(lean_err);
            lean_err = NULL;
            continue;
        }
        const jmin_val_t *parr = jmin_obj_get(nresp, "proposals");
        if (jmin_arr_len(parr) == 0) {
            jmin_free(nresp);
            continue;
        }
        const jmin_val_t *lp = jmin_arr_get(parr, 0);
        const char *kind = jmin_obj_get_str(lp, "kind", "");
        if (strcmp(kind, "retire") != 0 && strcmp(kind, "promote_from_staging") != 0) {
            jmin_free(nresp);
            continue;
        }

        if (n_proposals == cap_proposals) {
            size_t nc = (cap_proposals == 0) ? 16 : (cap_proposals * 2);
            dream_proposal_t *np = realloc(proposals, nc * sizeof(dream_proposal_t));
            if (!np) {
                jmin_free(nresp);
                continue;
            }
            memset(np + cap_proposals, 0, (nc - cap_proposals) * sizeof(dream_proposal_t));
            proposals = np;
            cap_proposals = nc;
        }

        dream_proposal_t *p = &proposals[n_proposals++];
        const char *doc_arr[1] = { n->document_id };
        compute_proposal_id(kind, bank_id, doc_arr, 1, p->proposal_id);
        p->kind = dup_str(kind);
        p->bank_id = dup_str(jmin_obj_get_str(lp, "bank_id", bank_id));
        const char *tb = jmin_obj_get_str(lp, "target_bank_id", NULL);
        p->target_bank_id = tb ? dup_str(tb) : NULL;
        p->dry_run = jmin_obj_get_bool(lp, "dry_run", dry_run);
        p->applied = jmin_obj_get_bool(lp, "applied", false);
        p->auto_apply_allowed = jmin_obj_get_bool(lp, "auto_apply_allowed", false);
        const char *br = jmin_obj_get_str(lp, "blocked_reason", NULL);
        p->blocked_reason = br ? dup_str(br) : NULL;
        p->note_idx = ni;

        if (strcmp(kind, "retire") == 0) {
            const char *rr = jmin_obj_get_str(lp, "retire_reason", "");
            p->action = dup_str("retire_note");
            p->reason = dup_str(rr);
            if (strcmp(rr, "retention_expired") == 0) {
                p->has_retention = has_retention_cfg;
                p->retention_days = retention_days_cfg;
                if (n->has_date) {
                    p->has_age_days = true;
                    p->age_days = as_of_ord - n->date_ord;
                }
            }
        } else {
            const char *pr = jmin_obj_get_str(lp, "promote_reason", "");
            p->action = dup_str("promote_note");
            p->reason = dup_str(pr);
        }
        jmin_free(nresp);
    }
    free(elig);

    /* Step 4: Apply proposals when dry_run == false via Lean applyProposals */
    bool apply_ok = true;
    int apply_http_err = 500;
    char *apply_err_msg = NULL;

    if (!dry_run && n_proposals > 0) {
        jmin_sb_t ap_req;
        jmin_sb_init(&ap_req);
        jmin_sb_append(&ap_req, "{\"dry_run\":false,\"profile\":");
        jmin_sb_append_json_str(&ap_req, profile);
        jmin_sb_append(&ap_req, ",\"stored\":");
        append_sanitized_stored_config(&ap_req, stored_cfg_dom);
        jmin_sb_append(&ap_req, ",\"proposals\":[");
        for (size_t i = 0; i < n_proposals; i++) {
            const dream_proposal_t *p = &proposals[i];
            if (i > 0) jmin_sb_append_char(&ap_req, ',');
            jmin_sb_append(&ap_req, "{\"kind\":");
            jmin_sb_append_json_str(&ap_req, p->kind);
            jmin_sb_append(&ap_req, ",\"bank_id\":");
            jmin_sb_append_json_str(&ap_req, p->bank_id);
            jmin_sb_append(&ap_req, ",\"target_bank_id\":");
            jmin_sb_append_json_str_or_null(&ap_req, p->target_bank_id);
            jmin_sb_append(&ap_req, ",\"dry_run\":");
            jmin_sb_append_json_bool(&ap_req, p->dry_run);
            jmin_sb_append(&ap_req, ",\"applied\":");
            jmin_sb_append_json_bool(&ap_req, p->applied);
            jmin_sb_append(&ap_req, ",\"auto_apply_allowed\":");
            jmin_sb_append_json_bool(&ap_req, p->auto_apply_allowed);
            jmin_sb_append(&ap_req, ",\"blocked_reason\":");
            jmin_sb_append_json_str_or_null(&ap_req, p->blocked_reason);
            jmin_sb_append(&ap_req, ",\"retire_reason\":");
            jmin_sb_append_json_str_or_null(&ap_req, strcmp(p->kind, "retire") == 0 ? p->reason : NULL);
            jmin_sb_append(&ap_req, ",\"promote_reason\":");
            jmin_sb_append_json_str_or_null(&ap_req, strcmp(p->kind, "promote_from_staging") == 0 ? p->reason : NULL);
            jmin_sb_append_char(&ap_req, '}');
        }
        jmin_sb_append(&ap_req, "]}");

        jmin_val_t *ap_resp = NULL;
        if (!ap_req.oom && ap_req.data) {
            ap_resp = call_lean_dream_fn(prospecta_dream_apply_proposals_json, ap_req.data, &lean_err);
        }
        jmin_sb_free(&ap_req);

        if (!ap_resp) {
            apply_ok = false;
            apply_http_err = 400;
            apply_err_msg = lean_err ? lean_err : dup_str("applyProposals failed");
            lean_err = NULL;
        } else {
            const jmin_val_t *ap_arr = jmin_obj_get(ap_resp, "proposals");
            size_t n_ap = jmin_arr_len(ap_arr);
            for (size_t i = 0; i < n_proposals && i < n_ap && apply_ok; i++) {
                dream_proposal_t *p = &proposals[i];
                const jmin_val_t *lp = jmin_arr_get(ap_arr, i);
                p->auto_apply_allowed = jmin_obj_get_bool(lp, "auto_apply_allowed", p->auto_apply_allowed);
                free(p->blocked_reason);
                const char *br = jmin_obj_get_str(lp, "blocked_reason", NULL);
                p->blocked_reason = br ? dup_str(br) : NULL;

                if (!jmin_obj_get_bool(lp, "applied", false)) {
                    p->applied = false;
                    continue;
                }

                if (strcmp(p->kind, "merge") == 0) {
                    const dream_note_t *canon = &notes[p->canonical_idx];
                    jmin_sb_t meta_sb;
                    jmin_sb_init(&meta_sb);
                    jmin_sb_append(&meta_sb, "{\"merged_from_ids\":[");
                    for (size_t k = 0; k < p->n_dups; k++) {
                        if (k > 0) jmin_sb_append_char(&meta_sb, ',');
                        jmin_sb_append_json_str(&meta_sb, notes[p->dup_indices[k]].document_id);
                    }
                    jmin_sb_append(&meta_sb, "],\"merged_from_sources\":[");
                    for (size_t k = 0; k < p->n_dups; k++) {
                        if (k > 0) jmin_sb_append_char(&meta_sb, ',');
                        jmin_sb_append_json_str(&meta_sb, notes[p->dup_indices[k]].source);
                    }
                    jmin_sb_append(&meta_sb, "]}");

                    const char *up_p[3] = {
                        meta_sb.data ? meta_sb.data : "{}",
                        bank_id,
                        canon->document_id
                    };
                    PGresult *ures = PQexecParams(
                        conn,
                        "UPDATE documents "
                        "SET document_metadata = COALESCE(document_metadata, '{}'::jsonb) || $1::jsonb, "
                        "    updated_at = now() "
                        "WHERE bank_id = $2 AND id = $3::uuid",
                        3, NULL, up_p, NULL, NULL, 0
                    );
                    jmin_sb_free(&meta_sb);
                    if (!ures || PQresultStatus(ures) != PGRES_COMMAND_OK) {
                        if (ures) PQclear(ures);
                        apply_ok = false;
                        apply_http_err = 500;
                        apply_err_msg = dup_str(PQerrorMessage(conn));
                        break;
                    }
                    PQclear(ures);

                    for (size_t k = 0; k < p->n_dups; k++) {
                        const dream_note_t *dn = &notes[p->dup_indices[k]];
                        jmin_sb_t ctx_sb;
                        jmin_sb_init(&ctx_sb);
                        jmin_sb_append(&ctx_sb, "{\"dream_action\":\"merge\",\"proposal_id\":");
                        jmin_sb_append_json_str(&ctx_sb, p->proposal_id);
                        jmin_sb_append(&ctx_sb, ",\"canonical_document_id\":");
                        jmin_sb_append_json_str(&ctx_sb, canon->document_id);
                        jmin_sb_append(&ctx_sb, ",\"canonical_source\":");
                        jmin_sb_append_json_str(&ctx_sb, canon->source);
                        jmin_sb_append_char(&ctx_sb, '}');
                        if (!pg_record_recall_feedback(
                                conn, bank_id, dn->document_id, "superseded",
                                ctx_sb.data, NULL, &apply_http_err, &apply_err_msg)) {
                            jmin_sb_free(&ctx_sb);
                            apply_ok = false;
                            break;
                        }
                        jmin_sb_free(&ctx_sb);
                    }
                    if (apply_ok) p->applied = true;
                } else if (strcmp(p->kind, "retire") == 0) {
                    const dream_note_t *rn = &notes[p->note_idx];
                    jmin_sb_t ctx_sb;
                    jmin_sb_init(&ctx_sb);
                    jmin_sb_append(&ctx_sb, "{\"dream_action\":\"retire\",\"proposal_id\":");
                    jmin_sb_append_json_str(&ctx_sb, p->proposal_id);
                    jmin_sb_append(&ctx_sb, ",\"reason\":");
                    jmin_sb_append_json_str(&ctx_sb, p->reason);
                    jmin_sb_append_char(&ctx_sb, '}');
                    if (!pg_record_recall_feedback(
                            conn, bank_id, rn->document_id, "superseded",
                            ctx_sb.data, NULL, &apply_http_err, &apply_err_msg)) {
                        jmin_sb_free(&ctx_sb);
                        apply_ok = false;
                        break;
                    }
                    jmin_sb_free(&ctx_sb);
                    p->applied = true;
                } else if (strcmp(p->kind, "promote_from_staging") == 0) {
                    const dream_note_t *pn = &notes[p->note_idx];
                    if (ctx->promote_fn) {
                        char *prom_err = NULL;
                        char *prom_id = ctx->promote_fn(
                            ctx->promote_user_data,
                            p->target_bank_id,
                            bank_id,
                            pn->document_id,
                            pn->source,
                            pn->content,
                            pn->tags_json,
                            pn->metadata_json,
                            &prom_err
                        );
                        if (!prom_id && prom_err) {
                            apply_ok = false;
                            apply_http_err = 503;
                            apply_err_msg = prom_err;
                            break;
                        }
                        free(prom_err);
                        p->promoted_document_id = prom_id;
                    }
                    jmin_sb_t ctx_sb;
                    jmin_sb_init(&ctx_sb);
                    jmin_sb_append(&ctx_sb, "{\"dream_action\":\"promote_from_staging\",\"proposal_id\":");
                    jmin_sb_append_json_str(&ctx_sb, p->proposal_id);
                    jmin_sb_append(&ctx_sb, ",\"target_bank_id\":");
                    jmin_sb_append_json_str_or_null(&ctx_sb, p->target_bank_id);
                    jmin_sb_append(&ctx_sb, ",\"promoted_document_id\":");
                    jmin_sb_append_json_str_or_null(&ctx_sb, p->promoted_document_id);
                    jmin_sb_append_char(&ctx_sb, '}');
                    if (!pg_record_recall_feedback(
                            conn, bank_id, pn->document_id, "superseded",
                            ctx_sb.data, NULL, &apply_http_err, &apply_err_msg)) {
                        jmin_sb_free(&ctx_sb);
                        apply_ok = false;
                        break;
                    }
                    jmin_sb_free(&ctx_sb);
                    p->applied = true;
                }
            }
            jmin_free(ap_resp);
        }
    }

    if (!apply_ok) {
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        prospecta_pg_pool_release(ctx->pool, conn);
        free_dream_proposals(proposals, n_proposals);
        free_dream_notes(notes, n_notes);
        free(effective_target_owned);
        jmin_free(eff_cfg_dom);
        jmin_free(stored_cfg_dom);
        free(profile);
        free(profile_cfg_str);
        jmin_free(body);
        prospecta_http_res_set_error(res, apply_http_err, apply_err_msg ? apply_err_msg : "dream apply failed");
        free(apply_err_msg);
        return;
    }

    if (dry_run) {
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
    } else {
        PGresult *cm = PQexec(conn, "COMMIT");
        if (!cm || PQresultStatus(cm) != PGRES_COMMAND_OK) {
            if (cm) PQclear(cm);
            prospecta_pg_pool_discard(ctx->pool, conn);
            free_dream_proposals(proposals, n_proposals);
            free_dream_notes(notes, n_notes);
            free(effective_target_owned);
            jmin_free(eff_cfg_dom);
            jmin_free(stored_cfg_dom);
            free(profile);
            free(profile_cfg_str);
            jmin_free(body);
            prospecta_http_res_set_error(res, 500, "commit failed");
            return;
        }
        PQclear(cm);
    }
    prospecta_pg_pool_release(ctx->pool, conn);

    /* Build DreamReport JSON response */
    int64_t cnt_merge = 0, cnt_retire = 0, cnt_promote = 0;
    int64_t app_merge = 0, app_retire = 0, app_promote = 0;
    int64_t cnt_blocked = 0;
    for (size_t i = 0; i < n_proposals; i++) {
        const dream_proposal_t *p = &proposals[i];
        if (strcmp(p->kind, "merge") == 0) {
            cnt_merge++;
            if (p->applied) app_merge++;
        } else if (strcmp(p->kind, "retire") == 0) {
            cnt_retire++;
            if (p->applied) app_retire++;
        } else if (strcmp(p->kind, "promote_from_staging") == 0) {
            cnt_promote++;
            if (p->applied) app_promote++;
        }
        if (p->blocked_reason != NULL) cnt_blocked++;
    }

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"status\":\"ok\",\"bank_id\":");
    jmin_sb_append_json_str(&sb, bank_id);
    jmin_sb_append(&sb, ",\"profile\":");
    jmin_sb_append_json_str(&sb, profile);
    jmin_sb_append(&sb, ",\"target_bank_id\":");
    jmin_sb_append_json_str_or_null(&sb, effective_target_owned);
    jmin_sb_append(&sb, ",\"dry_run\":");
    jmin_sb_append_json_bool(&sb, dry_run);
    jmin_sb_append(&sb, ",\"include_superseded\":");
    jmin_sb_append_json_bool(&sb, include_superseded);
    jmin_sb_append(&sb, ",\"include_harmful\":");
    jmin_sb_append_json_bool(&sb, include_harmful);
    jmin_sb_append(&sb, ",\"notes_scanned\":");
    jmin_sb_append_json_u64(&sb, (uint64_t)n_notes);
    jmin_sb_append(&sb, ",\"clusters_found\":");
    jmin_sb_append_json_u64(&sb, (uint64_t)clusters_found);
    jmin_sb_append(&sb, ",\"summary\":{");
    jmin_sb_append(&sb, "\"notes_scanned\":");
    jmin_sb_append_json_u64(&sb, (uint64_t)n_notes);
    jmin_sb_append(&sb, ",\"notes_active\":");
    jmin_sb_append_json_i64(&sb, notes_active);
    jmin_sb_append(&sb, ",\"notes_superseded\":");
    jmin_sb_append_json_i64(&sb, notes_superseded);
    jmin_sb_append(&sb, ",\"notes_harmful\":");
    jmin_sb_append_json_i64(&sb, notes_harmful);
    jmin_sb_append(&sb, ",\"superseded_excluded\":");
    jmin_sb_append_json_i64(&sb, superseded_excluded);
    jmin_sb_append(&sb, ",\"harmful_excluded\":");
    jmin_sb_append_json_i64(&sb, harmful_excluded);
    jmin_sb_append(&sb, ",\"clusters_found\":");
    jmin_sb_append_json_u64(&sb, (uint64_t)clusters_found);
    jmin_sb_append(&sb, ",\"total_proposals\":");
    jmin_sb_append_json_u64(&sb, (uint64_t)n_proposals);
    jmin_sb_append(&sb, ",\"merge\":");
    jmin_sb_append_json_i64(&sb, cnt_merge);
    jmin_sb_append(&sb, ",\"retire\":");
    jmin_sb_append_json_i64(&sb, cnt_retire);
    jmin_sb_append(&sb, ",\"promote_from_staging\":");
    jmin_sb_append_json_i64(&sb, cnt_promote);
    jmin_sb_append(&sb, ",\"applied_total\":");
    jmin_sb_append_json_i64(&sb, app_merge + app_retire + app_promote);
    jmin_sb_append(&sb, ",\"applied_merge\":");
    jmin_sb_append_json_i64(&sb, app_merge);
    jmin_sb_append(&sb, ",\"applied_retire\":");
    jmin_sb_append_json_i64(&sb, app_retire);
    jmin_sb_append(&sb, ",\"applied_promote_from_staging\":");
    jmin_sb_append_json_i64(&sb, app_promote);
    jmin_sb_append(&sb, ",\"blocked\":");
    jmin_sb_append_json_i64(&sb, cnt_blocked);
    jmin_sb_append(&sb, "},\"proposals\":[");

    for (size_t i = 0; i < n_proposals; i++) {
        const dream_proposal_t *p = &proposals[i];
        if (i > 0) jmin_sb_append_char(&sb, ',');
        jmin_sb_append(&sb, "{\"proposal_id\":");
        jmin_sb_append_json_str(&sb, p->proposal_id);
        jmin_sb_append(&sb, ",\"kind\":");
        jmin_sb_append_json_str(&sb, p->kind);
        jmin_sb_append(&sb, ",\"bank_id\":");
        jmin_sb_append_json_str(&sb, p->bank_id);
        jmin_sb_append(&sb, ",\"target_bank_id\":");
        jmin_sb_append_json_str_or_null(&sb, p->target_bank_id);
        jmin_sb_append(&sb, ",\"action\":");
        jmin_sb_append_json_str(&sb, p->action);
        jmin_sb_append(&sb, ",\"reason\":");
        jmin_sb_append_json_str(&sb, p->reason);
        jmin_sb_append(&sb, ",\"dry_run\":");
        jmin_sb_append_json_bool(&sb, p->dry_run);
        jmin_sb_append(&sb, ",\"applied\":");
        jmin_sb_append_json_bool(&sb, p->applied);
        jmin_sb_append(&sb, ",\"auto_apply_allowed\":");
        jmin_sb_append_json_bool(&sb, p->auto_apply_allowed);
        jmin_sb_append(&sb, ",\"blocked_reason\":");
        jmin_sb_append_json_str_or_null(&sb, p->blocked_reason);

        if (strcmp(p->kind, "merge") == 0) {
            const dream_note_t *canon = &notes[p->canonical_idx];
            jmin_sb_append(&sb, ",\"evidence\":{\"cluster_size\":");
            jmin_sb_append_json_u64(&sb, (uint64_t)p->cluster_size);
            jmin_sb_append(&sb, ",\"max_cosine\":");
            jmin_sb_append_json_f64(&sb, p->max_cosine);
            jmin_sb_append(&sb, ",\"max_exact_jaccard\":");
            jmin_sb_append_json_f64(&sb, p->max_exact_jaccard);
            jmin_sb_append(&sb, ",\"match_signals\":[");
            for (size_t k = 0; k < p->n_match_signals; k++) {
                if (k > 0) jmin_sb_append_char(&sb, ',');
                jmin_sb_append_json_str(&sb, p->match_signals[k]);
            }
            jmin_sb_append(&sb, "],\"canonical_accounting\":{\"considered\":");
            jmin_sb_append_json_i64(&sb, canon->considered);
            jmin_sb_append(&sb, ",\"recalled\":");
            jmin_sb_append_json_i64(&sb, canon->recalled);
            jmin_sb_append(&sb, ",\"used\":");
            jmin_sb_append_json_i64(&sb, canon->used);
            jmin_sb_append(&sb, ",\"harmful\":");
            jmin_sb_append_json_i64(&sb, canon->harmful);
            jmin_sb_append(&sb, ",\"verification_status\":");
            jmin_sb_append_json_str(&sb, canon->verification_status);
            jmin_sb_append(&sb, "}},\"provenance\":{\"canonical_document_id\":");
            jmin_sb_append_json_str(&sb, canon->document_id);
            jmin_sb_append(&sb, ",\"canonical_source\":");
            jmin_sb_append_json_str(&sb, canon->source);
            jmin_sb_append(&sb, ",\"merged_document_ids\":[");
            for (size_t k = 0; k < p->n_dups; k++) {
                if (k > 0) jmin_sb_append_char(&sb, ',');
                jmin_sb_append_json_str(&sb, notes[p->dup_indices[k]].document_id);
            }
            jmin_sb_append(&sb, "],\"merged_sources\":[");
            for (size_t k = 0; k < p->n_dups; k++) {
                if (k > 0) jmin_sb_append_char(&sb, ',');
                jmin_sb_append_json_str(&sb, notes[p->dup_indices[k]].source);
            }
            jmin_sb_append(&sb, "],\"source_document_ids\":[");
            jmin_sb_append_json_str(&sb, canon->document_id);
            for (size_t k = 0; k < p->n_dups; k++) {
                jmin_sb_append_char(&sb, ',');
                jmin_sb_append_json_str(&sb, notes[p->dup_indices[k]].document_id);
            }
            jmin_sb_append(&sb, "],\"sources\":[");
            jmin_sb_append_json_str(&sb, canon->source);
            for (size_t k = 0; k < p->n_dups; k++) {
                jmin_sb_append_char(&sb, ',');
                jmin_sb_append_json_str(&sb, notes[p->dup_indices[k]].source);
            }
            jmin_sb_append(&sb, "],\"preserved\":true}");
        } else if (strcmp(p->kind, "retire") == 0) {
            const dream_note_t *rn = &notes[p->note_idx];
            jmin_sb_append(&sb, ",\"evidence\":{\"considered\":");
            jmin_sb_append_json_i64(&sb, rn->considered);
            jmin_sb_append(&sb, ",\"recalled\":");
            jmin_sb_append_json_i64(&sb, rn->recalled);
            jmin_sb_append(&sb, ",\"used\":");
            jmin_sb_append_json_i64(&sb, rn->used);
            jmin_sb_append(&sb, ",\"harmful\":");
            jmin_sb_append_json_i64(&sb, rn->harmful);
            jmin_sb_append(&sb, ",\"verification_status\":");
            jmin_sb_append_json_str(&sb, rn->verification_status);
            if (strcmp(p->reason, "retention_expired") == 0) {
                jmin_sb_append(&sb, ",\"retention_days\":");
                if (p->has_retention) jmin_sb_append_json_i64(&sb, p->retention_days);
                else jmin_sb_append(&sb, "null");
                jmin_sb_append(&sb, ",\"age_days\":");
                if (p->has_age_days) jmin_sb_append_json_i64(&sb, p->age_days);
                else jmin_sb_append(&sb, "null");
                jmin_sb_append(&sb, ",\"note_date\":");
                if (rn->has_date) {
                    char dbuf[16];
                    snprintf(dbuf, sizeof(dbuf), "%04d-%02d-%02d", rn->date_y, rn->date_m, rn->date_d);
                    jmin_sb_append_json_str(&sb, dbuf);
                } else {
                    jmin_sb_append(&sb, "null");
                }
            }
            jmin_sb_append(&sb, "},\"provenance\":{\"source_document_ids\":[");
            jmin_sb_append_json_str(&sb, rn->document_id);
            jmin_sb_append(&sb, "],\"sources\":[");
            jmin_sb_append_json_str(&sb, rn->source);
            jmin_sb_append(&sb, "],\"origin_bank_id\":");
            jmin_sb_append_json_str(&sb, bank_id);
            jmin_sb_append(&sb, ",\"origin_profile\":");
            jmin_sb_append_json_str(&sb, profile);
            jmin_sb_append(&sb, ",\"preserved\":true}");
        } else {
            const dream_note_t *pn = &notes[p->note_idx];
            jmin_sb_append(&sb, ",\"evidence\":{\"considered\":");
            jmin_sb_append_json_i64(&sb, pn->considered);
            jmin_sb_append(&sb, ",\"recalled\":");
            jmin_sb_append_json_i64(&sb, pn->recalled);
            jmin_sb_append(&sb, ",\"used\":");
            jmin_sb_append_json_i64(&sb, pn->used);
            jmin_sb_append(&sb, ",\"harmful\":");
            jmin_sb_append_json_i64(&sb, pn->harmful);
            jmin_sb_append(&sb, ",\"verification_status\":");
            jmin_sb_append_json_str(&sb, pn->verification_status);
            jmin_sb_append(&sb, "},\"provenance\":{\"source_document_ids\":[");
            jmin_sb_append_json_str(&sb, pn->document_id);
            jmin_sb_append(&sb, "],\"sources\":[");
            jmin_sb_append_json_str(&sb, pn->source);
            jmin_sb_append(&sb, "],\"origin_bank_id\":");
            jmin_sb_append_json_str(&sb, bank_id);
            jmin_sb_append(&sb, ",\"origin_document_id\":");
            jmin_sb_append_json_str(&sb, pn->document_id);
            jmin_sb_append(&sb, ",\"origin_source\":");
            jmin_sb_append_json_str(&sb, pn->source);
            jmin_sb_append(&sb, ",\"origin_profile\":");
            jmin_sb_append_json_str(&sb, profile);
            jmin_sb_append(&sb, ",\"target_bank_id\":");
            jmin_sb_append_json_str_or_null(&sb, p->target_bank_id);
            if (!dry_run && p->applied) {
                jmin_sb_append(&sb, ",\"promoted_document_id\":");
                jmin_sb_append_json_str_or_null(&sb, p->promoted_document_id);
            }
            jmin_sb_append(&sb, ",\"preserved\":true}");
        }
        jmin_sb_append_char(&sb, '}');
    }
    jmin_sb_append(&sb, "]}");

    free_dream_proposals(proposals, n_proposals);
    free_dream_notes(notes, n_notes);
    free(effective_target_owned);
    jmin_free(eff_cfg_dom);
    jmin_free(stored_cfg_dom);
    free(profile);
    free(profile_cfg_str);
    jmin_free(body);

    if (sb.oom) {
        jmin_sb_free(&sb);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    size_t rlen = sb.len;
    char *rjson = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, rjson, rlen);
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
