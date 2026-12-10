#define _POSIX_C_SOURCE 200809L

#include "ep_retain_banks.h"
#include "json_min.h"
#include "prospecta_core.h"

#include <ctype.h>
#include <inttypes.h>
#include <libpq-fe.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* =========================================================================
 * Internal helpers: defaults, validation, MD5 index naming, JSON/SQL
 * ========================================================================= */

static const char *ctx_default_bank(const prospecta_ep_retain_banks_ctx_t *ctx) {
    if (ctx != NULL && ctx->default_bank_id != NULL && ctx->default_bank_id[0] != '\0') {
        return ctx->default_bank_id;
    }
    return "default";
}

static bool is_valid_bank_id_fallback(const char *s) {
    if (s == NULL || s[0] == '\0') {
        return false;
    }
    size_t n = strlen(s);
    if (n > 63u) {
        return false;
    }
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        if (isalnum(c) || c == '_' || c == '-') {
            continue;
        }
        return false;
    }
    return true;
}

static bool check_bank_id(const char *s) {
    if (s == NULL || s[0] == '\0') {
        return false;
    }
    if (prospecta_core_init() == 0) {
        return prospecta_source_is_valid_bank_id(s) == 1;
    }
    return is_valid_bank_id_fallback(s);
}

static bool check_bank_profile(const char *profile) {
    if (profile == NULL || profile[0] == '\0') {
        return false;
    }
    if (prospecta_core_init() == 0) {
        return prospecta_validate_bank_profile(profile) == 1;
    }
    return strcmp(profile, "task_domain") == 0 ||
           strcmp(profile, "lived_experience") == 0 ||
           strcmp(profile, "staging") == 0;
}

/* =========================================================================
 * Minimal RFC 1321 MD5 for >63-byte Postgres index name truncation parity
 * ========================================================================= */

typedef struct {
    uint32_t state[4];
    uint64_t count;
    uint8_t buffer[64];
} md5_ctx_t;

static inline uint32_t md5_rotl(uint32_t x, unsigned int n) {
    return (x << n) | (x >> (32u - n));
}

static void md5_transform(uint32_t state[4], const uint8_t block[64]) {
    static const uint32_t k[64] = {
        0xd76aa478u, 0xe8c7b756u, 0x242070dbu, 0xc1bdceeeu,
        0xf57c0fafu, 0x4787c62au, 0xa8304613u, 0xfd469501u,
        0x698098d8u, 0x8b44f7afu, 0xffff5bb1u, 0x895cd7beu,
        0x6b901122u, 0xfd987193u, 0xa679438eu, 0x49b40821u,
        0xf61e2562u, 0xc040b340u, 0x265e5a51u, 0xe9b6c7aau,
        0xd62f105du, 0x02441453u, 0xd8a1e681u, 0xe7d3fbc8u,
        0x21e1cde6u, 0xc33707d6u, 0xf4d50d87u, 0x455a14edu,
        0xa9e3e905u, 0xfcefa3f8u, 0x676f02d9u, 0x8d2a4c8au,
        0xfffa3942u, 0x8771f681u, 0x6d9d6122u, 0xfde5380cu,
        0xa4beea44u, 0x4bdecfa9u, 0xf6bb4b60u, 0xbebfbc70u,
        0x289b7ec6u, 0xeaa127fau, 0xd4ef3085u, 0x04881d05u,
        0xd9d4d039u, 0xe6db99e5u, 0x1fa27cf8u, 0xc4ac5665u,
        0xf4292244u, 0x432aff97u, 0xab9423a7u, 0xfc93a039u,
        0x655b59c3u, 0x8f0ccc92u, 0xffeff47du, 0x85845dd1u,
        0x6fa87e4fu, 0xfe2ce6e0u, 0xa3014314u, 0x4e0811a1u,
        0xf7537e82u, 0xbd3af235u, 0x2ad7d2bbu, 0xeb86d391u
    };
    static const unsigned int r[64] = {
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
        5,  9, 14, 20, 5,  9, 14, 20, 5,  9, 14, 20, 5,  9, 14, 20,
        4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
        6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
    };
    uint32_t m[16];
    for (size_t i = 0; i < 16u; i++) {
        m[i] = ((uint32_t)block[i * 4u]) |
               ((uint32_t)block[i * 4u + 1u] << 8) |
               ((uint32_t)block[i * 4u + 2u] << 16) |
               ((uint32_t)block[i * 4u + 3u] << 24);
    }
    uint32_t a = state[0], b = state[1], c = state[2], d = state[3];
    for (size_t i = 0; i < 64u; i++) {
        uint32_t f, g;
        if (i < 16u) {
            f = (b & c) | ((~b) & d);
            g = (uint32_t)i;
        } else if (i < 32u) {
            f = (d & b) | ((~d) & c);
            g = (uint32_t)((5u * i + 1u) & 15u);
        } else if (i < 48u) {
            f = b ^ c ^ d;
            g = (uint32_t)((3u * i + 5u) & 15u);
        } else {
            f = c ^ (b | (~d));
            g = (uint32_t)((7u * i) & 15u);
        }
        uint32_t temp = d;
        d = c;
        c = b;
        b = b + md5_rotl(a + f + k[i] + m[g], r[i]);
        a = temp;
    }
    state[0] += a;
    state[1] += b;
    state[2] += c;
    state[3] += d;
}

static void md5_init(md5_ctx_t *ctx) {
    ctx->state[0] = 0x67452301u;
    ctx->state[1] = 0xefcdab89u;
    ctx->state[2] = 0x98badcfeu;
    ctx->state[3] = 0x10325476u;
    ctx->count = 0u;
}

static void md5_update(md5_ctx_t *ctx, const void *data, size_t len) {
    const uint8_t *in = (const uint8_t *)data;
    size_t idx = (size_t)(ctx->count & 63u);
    ctx->count += (uint64_t)len;
    size_t i = 0u;
    if (idx > 0u && idx + len >= 64u) {
        size_t take = 64u - idx;
        memcpy(ctx->buffer + idx, in, take);
        md5_transform(ctx->state, ctx->buffer);
        i = take;
        idx = 0u;
    }
    while (i + 64u <= len) {
        md5_transform(ctx->state, in + i);
        i += 64u;
    }
    if (i < len) {
        memcpy(ctx->buffer + idx, in + i, len - i);
    }
}

static void md5_final(md5_ctx_t *ctx, uint8_t digest[16]) {
    uint64_t bit_len = ctx->count * 8u;
    uint8_t bits[8];
    for (size_t i = 0; i < 8u; i++) {
        bits[i] = (uint8_t)((bit_len >> (i * 8u)) & 0xffu);
    }
    size_t idx = (size_t)(ctx->count & 63u);
    size_t pad_len = (idx < 56u) ? (56u - idx) : (120u - idx);
    uint8_t pad[64] = {0x80u};
    md5_update(ctx, pad, pad_len);
    md5_update(ctx, bits, 8u);
    for (size_t i = 0; i < 4u; i++) {
        digest[i * 4u]      = (uint8_t)(ctx->state[i] & 0xffu);
        digest[i * 4u + 1u] = (uint8_t)((ctx->state[i] >> 8) & 0xffu);
        digest[i * 4u + 2u] = (uint8_t)((ctx->state[i] >> 16) & 0xffu);
        digest[i * 4u + 3u] = (uint8_t)((ctx->state[i] >> 24) & 0xffu);
    }
}

static void md5_hex8(const char *s, char out[9]) {
    static const char hex[] = "0123456789abcdef";
    md5_ctx_t ctx;
    uint8_t digest[16];
    md5_init(&ctx);
    md5_update(&ctx, s, strlen(s));
    md5_final(&ctx, digest);
    for (size_t i = 0; i < 4u; i++) {
        out[i * 2u] = hex[(digest[i] >> 4) & 0x0fu];
        out[i * 2u + 1u] = hex[digest[i] & 0x0fu];
    }
    out[8] = '\0';
}

static void make_safe_bank_name(const char *bank_id, char out[64]) {
    size_t i = 0u;
    for (; bank_id[i] != '\0' && i < 63u; i++) {
        out[i] = (bank_id[i] == '-') ? '_' : bank_id[i];
    }
    out[i] = '\0';
}

static bool format_hnsw_kind_index_name(const char *bank_id, const char *kind, char out[64]) {
    char safe[64];
    make_safe_bank_name(bank_id, safe);
    size_t safe_len = strlen(safe);
    size_t kind_len = strlen(kind);
    size_t full_len = 23u + safe_len + 1u + kind_len + 4u;
    if (full_len <= 63u) {
        size_t pos = 0u;
        memcpy(out + pos, "memory_items_embedding_", 23u); pos += 23u;
        memcpy(out + pos, safe, safe_len); pos += safe_len;
        out[pos++] = '_';
        memcpy(out + pos, kind, kind_len); pos += kind_len;
        memcpy(out + pos, "_idx", 4u); pos += 4u;
        out[pos] = '\0';
        return true;
    }
    char digest[9];
    md5_hex8(bank_id, digest);
    size_t fixed_len = 37u + kind_len;
    if (fixed_len > 63u) {
        return false;
    }
    size_t room = 63u - fixed_len;
    if (room > safe_len) {
        room = safe_len;
    }
    size_t pos = 0u;
    memcpy(out + pos, "memory_items_embedding_", 23u); pos += 23u;
    memcpy(out + pos, safe, room); pos += room;
    out[pos++] = '_';
    memcpy(out + pos, digest, 8u); pos += 8u;
    out[pos++] = '_';
    memcpy(out + pos, kind, kind_len); pos += kind_len;
    memcpy(out + pos, "_idx", 4u); pos += 4u;
    out[pos] = '\0';
    return true;
}

static bool format_lexical_kind_index_name(
    const char *stem,
    const char *bank_id,
    const char *kind,
    char out[64]
) {
    char safe[64];
    make_safe_bank_name(bank_id, safe);
    size_t stem_len = strlen(stem);
    size_t safe_len = strlen(safe);
    size_t kind_len = strlen(kind);
    size_t full_len = 13u + stem_len + 1u + safe_len + 1u + kind_len + 4u;
    if (full_len <= 63u) {
        size_t pos = 0u;
        memcpy(out + pos, "memory_items_", 13u); pos += 13u;
        memcpy(out + pos, stem, stem_len); pos += stem_len;
        out[pos++] = '_';
        memcpy(out + pos, safe, safe_len); pos += safe_len;
        out[pos++] = '_';
        memcpy(out + pos, kind, kind_len); pos += kind_len;
        memcpy(out + pos, "_gin", 4u); pos += 4u;
        out[pos] = '\0';
        return true;
    }
    char digest[9];
    md5_hex8(bank_id, digest);
    size_t fixed_len = 28u + stem_len + kind_len;
    if (fixed_len > 63u) {
        return false;
    }
    size_t room = 63u - fixed_len;
    if (room > safe_len) {
        room = safe_len;
    }
    size_t pos = 0u;
    memcpy(out + pos, "memory_items_", 13u); pos += 13u;
    memcpy(out + pos, stem, stem_len); pos += stem_len;
    out[pos++] = '_';
    memcpy(out + pos, safe, room); pos += room;
    out[pos++] = '_';
    memcpy(out + pos, digest, 8u); pos += 8u;
    out[pos++] = '_';
    memcpy(out + pos, kind, kind_len); pos += kind_len;
    memcpy(out + pos, "_gin", 4u); pos += 4u;
    out[pos] = '\0';
    return true;
}

/* =========================================================================
 * Bank row serialization & ProfilePolicy FFI wrappers
 * ========================================================================= */

#define SELECT_BANK_SQL                                                       \
    "SELECT bank_id, embedding_dim, embedding_model_id, mission, "            \
    "retain_mission, "                                                        \
    "to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"'), " \
    "to_char(updated_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"'), " \
    "COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') " \
    "FROM banks WHERE bank_id = $1"

static void append_bank_row_json(jmin_sb_t *sb, PGresult *pg, int row) {
    const char *cfg = PQgetisnull(pg, row, 8) ? "{}" : PQgetvalue(pg, row, 8);
    if (cfg[0] == '\0') {
        cfg = "{}";
    }
    jmin_sb_append(sb, "{\"bank_id\":");
    jmin_sb_append_json_str(sb, PQgetvalue(pg, row, 0));
    jmin_sb_append(sb, ",\"embedding_dim\":");
    jmin_sb_append_json_i64(sb, strtoll(PQgetvalue(pg, row, 1), NULL, 10));
    jmin_sb_append(sb, ",\"embedding_model_id\":");
    jmin_sb_append_json_str_or_null(sb, PQgetisnull(pg, row, 2) ? NULL : PQgetvalue(pg, row, 2));
    jmin_sb_append(sb, ",\"mission\":");
    jmin_sb_append_json_str_or_null(sb, PQgetisnull(pg, row, 3) ? NULL : PQgetvalue(pg, row, 3));
    jmin_sb_append(sb, ",\"retain_mission\":");
    jmin_sb_append_json_str_or_null(sb, PQgetisnull(pg, row, 4) ? NULL : PQgetvalue(pg, row, 4));
    jmin_sb_append(sb, ",\"profile\":");
    jmin_sb_append_json_str(sb, PQgetvalue(pg, row, 7));
    jmin_sb_append(sb, ",\"profile_config\":");
    jmin_sb_append(sb, cfg);
    jmin_sb_append(sb, ",\"created_at\":");
    jmin_sb_append_json_str_or_null(sb, PQgetisnull(pg, row, 5) ? NULL : PQgetvalue(pg, row, 5));
    jmin_sb_append(sb, ",\"updated_at\":");
    jmin_sb_append_json_str_or_null(sb, PQgetisnull(pg, row, 6) ? NULL : PQgetvalue(pg, row, 6));
    jmin_sb_append_char(sb, '}');
}

static void send_bank_by_id(
    PGconn *conn,
    prospecta_pg_pool_t *pool,
    const char *bank_id,
    prospecta_http_response_t *res
) {
    const char *params[1] = {bank_id};
    PGresult *pg = PQexecParams(conn, SELECT_BANK_SQL, 1, NULL, params, NULL, NULL, 0);
    if (pg == NULL || PQresultStatus(pg) != PGRES_TUPLES_OK) {
        if (pg != NULL) PQclear(pg);
        prospecta_pg_pool_release(pool, conn);
        prospecta_http_res_set_error(res, 500, "failed to read bank");
        return;
    }
    if (PQntuples(pg) == 0) {
        PQclear(pg);
        prospecta_pg_pool_release(pool, conn);
        char errbuf[160];
        snprintf(errbuf, sizeof(errbuf), "no such bank: %.128s", bank_id);
        prospecta_http_res_set_error(res, 404, errbuf);
        return;
    }
    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"bank\":");
    append_bank_row_json(&sb, pg, 0);
    jmin_sb_append_char(&sb, '}');
    PQclear(pg);
    prospecta_pg_pool_release(pool, conn);

    if (sb.oom) {
        jmin_sb_free(&sb);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

/* Validate `cfg_json` against `profile` via Lean ProfilePolicy.
 * On success, returns a newly allocated normalized JSON string (caller frees via free()).
 * On failure, returns NULL and writes a message to `errbuf`.
 */
static char *validate_profile_cfg_via_core(
    const char *cfg_json,
    const char *profile,
    char *errbuf,
    size_t errcap
) {
    if (prospecta_core_init() != 0) {
        snprintf(errbuf, errcap, "core runtime initialization failed");
        return NULL;
    }
    jmin_sb_t prof_sb;
    jmin_sb_init(&prof_sb);
    jmin_sb_append_json_str_or_null(&prof_sb, profile);
    if (prof_sb.oom) {
        jmin_sb_free(&prof_sb);
        snprintf(errbuf, errcap, "out of memory");
        return NULL;
    }
    char *lean_out = prospecta_validate_profile_config(cfg_json, prof_sb.data);
    jmin_sb_free(&prof_sb);
    if (lean_out == NULL) {
        snprintf(errbuf, errcap, "profile_config validation failed");
        return NULL;
    }
    jmin_val_t *dom = jmin_parse_cstr(lean_out, NULL);
    prospecta_core_free(lean_out);
    if (dom == NULL || jmin_type(dom) != JMIN_OBJ) {
        jmin_free(dom);
        snprintf(errbuf, errcap, "invalid profile_config response");
        return NULL;
    }
    bool ok = jmin_obj_get_bool(dom, "ok", false);
    if (!ok) {
        const char *msg = jmin_obj_get_str(dom, "error", "invalid profile_config");
        snprintf(errbuf, errcap, "%s", msg);
        jmin_free(dom);
        return NULL;
    }
    const jmin_val_t *cfg_val = jmin_obj_get(dom, "config");
    char *normalized = cfg_val != NULL ? jmin_serialize(cfg_val) : NULL;
    jmin_free(dom);
    if (normalized == NULL) {
        snprintf(errbuf, errcap, "out of memory");
        return NULL;
    }
    return normalized;
}

static bool exec_cmd_ok(PGconn *conn, const char *sql) {
    PGresult *r = PQexec(conn, sql);
    if (r == NULL) {
        return false;
    }
    ExecStatusType st = PQresultStatus(r);
    PQclear(r);
    return st == PGRES_COMMAND_OK || st == PGRES_TUPLES_OK;
}

static bool create_bank_indexes(PGconn *conn, const char *bank_id, int64_t dim) {
    char idx_name[64];
    char sql[512];
    if (!format_hnsw_kind_index_name(bank_id, "chunk", idx_name)) {
        return false;
    }
    snprintf(
        sql, sizeof(sql),
        "CREATE INDEX CONCURRENTLY IF NOT EXISTS \"%s\" "
        "ON memory_items USING hnsw ((embedding::vector(%" PRId64 ")) vector_cosine_ops) "
        "WITH (m = 16, ef_construction = 64) "
        "WHERE bank_id = '%s' AND kind = 'chunk'",
        idx_name, dim, bank_id
    );
    if (!exec_cmd_ok(conn, sql)) {
        return false;
    }

    static const char *const stems[2] = {"body_tsv", "exact_tsv"};
    for (size_t i = 0; i < 2u; i++) {
        if (!format_lexical_kind_index_name(stems[i], bank_id, "chunk", idx_name)) {
            return false;
        }
        snprintf(
            sql, sizeof(sql),
            "CREATE INDEX CONCURRENTLY IF NOT EXISTS \"%s\" "
            "ON memory_items USING gin (%s) "
            "WHERE bank_id = '%s' AND kind = 'chunk'",
            idx_name, stems[i], bank_id
        );
        if (!exec_cmd_ok(conn, sql)) {
            return false;
        }
    }
    return true;
}

/* =========================================================================
 * GET /banks
 * ========================================================================= */

void prospecta_ep_handle_banks_list(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    (void)req;
    const prospecta_ep_retain_banks_ctx_t *ctx = (const prospecta_ep_retain_banks_ctx_t *)user_data;
    if (ctx == NULL || ctx->pool == NULL) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || conn == NULL) {
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }

    PGresult *pg = PQexec(
        conn,
        "SELECT bank_id, embedding_dim, embedding_model_id, mission, retain_mission, "
        "to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"'), "
        "to_char(updated_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"'), "
        "COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') "
        "FROM banks ORDER BY bank_id"
    );
    if (pg == NULL || PQresultStatus(pg) != PGRES_TUPLES_OK) {
        if (pg != NULL) PQclear(pg);
        prospecta_pg_pool_release(ctx->pool, conn);
        prospecta_http_res_set_error(res, 500, "failed to list banks");
        return;
    }

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"banks\":[");
    int nrows = PQntuples(pg);
    for (int i = 0; i < nrows; i++) {
        if (i > 0) jmin_sb_append_char(&sb, ',');
        append_bank_row_json(&sb, pg, i);
    }
    jmin_sb_append(&sb, "]}");
    PQclear(pg);
    prospecta_pg_pool_release(ctx->pool, conn);

    if (sb.oom) {
        jmin_sb_free(&sb);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

/* =========================================================================
 * POST /banks
 * ========================================================================= */

void prospecta_ep_handle_banks_create(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    const prospecta_ep_retain_banks_ctx_t *ctx = (const prospecta_ep_retain_banks_ctx_t *)user_data;
    if (ctx == NULL || ctx->pool == NULL) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }

    jmin_err_t jerr;
    jmin_val_t *body = jmin_parse(req->body ? req->body : "", req->body_len, &jerr);
    if (body == NULL || jmin_type(body) != JMIN_OBJ) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "request body must be a JSON object");
        return;
    }

    const jmin_val_t *v_bank = jmin_obj_get(body, "bank_id");
    const char *bank_id = jmin_as_str(v_bank, NULL);
    if (bank_id == NULL || bank_id[0] == '\0') {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "bank_id is required");
        return;
    }
    if (!check_bank_id(bank_id)) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "Invalid bank_id");
        return;
    }

    const char *profile = "task_domain";
    const jmin_val_t *v_prof = jmin_obj_get(body, "profile");
    if (v_prof != NULL) {
        profile = jmin_as_str(v_prof, NULL);
        if (profile == NULL) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "profile must be a string");
            return;
        }
        if (!check_bank_profile(profile)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "Invalid bank profile");
            return;
        }
    }

    char *validated_cfg = NULL;
    const jmin_val_t *v_cfg = jmin_obj_get(body, "profile_config");
    if (v_cfg != NULL && !jmin_is_null(v_cfg)) {
        if (jmin_type(v_cfg) != JMIN_OBJ) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "profile_config must be a JSON object");
            return;
        }
        char *raw_cfg = jmin_serialize(v_cfg);
        if (raw_cfg == NULL) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 500, "out of memory");
            return;
        }
        char errbuf[256];
        validated_cfg = validate_profile_cfg_via_core(raw_cfg, profile, errbuf, sizeof(errbuf));
        free(raw_cfg);
        if (validated_cfg == NULL) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, errbuf);
            return;
        }
    }

    const char *opt_fields[3] = {"embedding_model_id", "mission", "retain_mission"};
    const char *opt_vals[3] = {NULL, NULL, NULL};
    for (size_t i = 0; i < 3u; i++) {
        const jmin_val_t *vf = jmin_obj_get(body, opt_fields[i]);
        if (vf != NULL && !jmin_is_null(vf)) {
            opt_vals[i] = jmin_as_str(vf, NULL);
            if (opt_vals[i] == NULL) {
                char errbuf[96];
                snprintf(errbuf, sizeof(errbuf), "%s must be a string", opt_fields[i]);
                free(validated_cfg);
                jmin_free(body);
                prospecta_http_res_set_error(res, 400, errbuf);
                return;
            }
        }
    }

    int64_t dim = 0;
    const jmin_val_t *v_dim = jmin_obj_get(body, "embedding_dim");
    if (v_dim == NULL || jmin_is_null(v_dim)) {
        if (ctx->default_embedding_dim > 0u) {
            dim = (int64_t)ctx->default_embedding_dim;
        } else if (ctx->embed_client != NULL) {
            const char *probe = "dimension probe";
            prospecta_embed_result_t eres;
            prospecta_embed_status_t est = prospecta_embed_texts(ctx->embed_client, &probe, 1u, &eres);
            if (est != PROSPECTA_EMBED_OK || eres.dims == 0u || eres.dims > (size_t)INT32_MAX) {
                prospecta_embed_result_free(&eres);
                free(validated_cfg);
                jmin_free(body);
                prospecta_http_res_set_error(res, 503, "no embedder available to determine embedding_dim");
                return;
            }
            dim = (int64_t)eres.dims;
            prospecta_embed_result_free(&eres);
        } else {
            free(validated_cfg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 503, "no embedder available to determine embedding_dim");
            return;
        }
    } else {
        if (jmin_type(v_dim) != JMIN_NUM || !v_dim->u.num.is_int ||
            !jmin_as_i64(v_dim, &dim) || dim <= 0 || dim > INT32_MAX) {
            free(validated_cfg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "embedding_dim must be a positive integer");
            return;
        }
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || conn == NULL) {
        free(validated_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }

    const char *chk_params[1] = {bank_id};
    PGresult *chk = PQexecParams(
        conn, "SELECT embedding_dim FROM banks WHERE bank_id = $1",
        1, NULL, chk_params, NULL, NULL, 0
    );
    if (chk == NULL || PQresultStatus(chk) != PGRES_TUPLES_OK) {
        if (chk != NULL) PQclear(chk);
        prospecta_pg_pool_release(ctx->pool, conn);
        free(validated_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to check bank");
        return;
    }

    if (PQntuples(chk) > 0) {
        int64_t existing_dim = strtoll(PQgetvalue(chk, 0, 0), NULL, 10);
        PQclear(chk);
        if (existing_dim != dim) {
            char errbuf[256];
            snprintf(
                errbuf, sizeof(errbuf),
                "Bank '%s' exists with embedding_dim=%" PRId64 ", refusing to recreate with embedding_dim=%" PRId64,
                bank_id, existing_dim, dim
            );
            prospecta_pg_pool_release(ctx->pool, conn);
            free(validated_cfg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 409, errbuf);
            return;
        }
        send_bank_by_id(conn, ctx->pool, bank_id, res);
        free(validated_cfg);
        jmin_free(body);
        return;
    }
    PQclear(chk);

    char dim_buf[32];
    snprintf(dim_buf, sizeof(dim_buf), "%" PRId64, dim);
    static const char *const def_channel_cfg =
        "[{\"name\":\"hybrid_chunk\",\"enabled\":true,\"weight\":1,\"params\":{}}]";
    static const char *const def_recall_cfg =
        "{\"rerank\":{\"enabled\":true,\"stage\":\"cross_encoder\"}}";

    const char *ins_params[9] = {
        bank_id,
        dim_buf,
        opt_vals[0],
        opt_vals[1],
        opt_vals[2],
        def_channel_cfg,
        def_recall_cfg,
        profile,
        validated_cfg != NULL ? validated_cfg : "{}"
    };
    PGresult *ins = PQexecParams(
        conn,
        "INSERT INTO banks (bank_id, embedding_dim, embedding_model_id, mission, retain_mission, "
        "channel_config, recall_config, profile, profile_config) "
        "VALUES ($1, $2::int, $3, $4, $5, $6::jsonb, $7::jsonb, $8, $9::jsonb) "
        "ON CONFLICT (bank_id) DO NOTHING RETURNING bank_id, embedding_dim",
        9, NULL, ins_params, NULL, NULL, 0
    );
    if (ins == NULL || PQresultStatus(ins) != PGRES_TUPLES_OK) {
        if (ins != NULL) PQclear(ins);
        prospecta_pg_pool_release(ctx->pool, conn);
        free(validated_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to create bank");
        return;
    }
    bool inserted = PQntuples(ins) > 0;
    PQclear(ins);

    if (!inserted) {
        PGresult *rechk = PQexecParams(
            conn, "SELECT embedding_dim FROM banks WHERE bank_id = $1",
            1, NULL, chk_params, NULL, NULL, 0
        );
        if (rechk == NULL || PQresultStatus(rechk) != PGRES_TUPLES_OK || PQntuples(rechk) == 0) {
            if (rechk != NULL) PQclear(rechk);
            prospecta_pg_pool_release(ctx->pool, conn);
            free(validated_cfg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 500, "failed to verify bank");
            return;
        }
        int64_t existing_dim = strtoll(PQgetvalue(rechk, 0, 0), NULL, 10);
        PQclear(rechk);
        if (existing_dim != dim) {
            char errbuf[256];
            snprintf(
                errbuf, sizeof(errbuf),
                "Bank '%s' exists with embedding_dim=%" PRId64 ", refusing to recreate with embedding_dim=%" PRId64,
                bank_id, existing_dim, dim
            );
            prospecta_pg_pool_release(ctx->pool, conn);
            free(validated_cfg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 409, errbuf);
            return;
        }
    } else if (!create_bank_indexes(conn, bank_id, dim)) {
        prospecta_pg_pool_release(ctx->pool, conn);
        free(validated_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to create bank indexes");
        return;
    }

    send_bank_by_id(conn, ctx->pool, bank_id, res);
    free(validated_cfg);
    jmin_free(body);
}

/* =========================================================================
 * GET /banks/profile?bank=
 * ========================================================================= */

void prospecta_ep_handle_bank_profile_get(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    const prospecta_ep_retain_banks_ctx_t *ctx = (const prospecta_ep_retain_banks_ctx_t *)user_data;
    if (ctx == NULL || ctx->pool == NULL) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }

    char bank_buf[512];
    const char *target_bank = ctx_default_bank(ctx);
    if (req->query != NULL && prospecta_http_query_param(req->query, "bank", bank_buf, sizeof(bank_buf))) {
        if (bank_buf[0] == '\0') {
            prospecta_http_res_set_error(res, 400, "bank must be a non-empty string");
            return;
        }
        if (!check_bank_id(bank_buf)) {
            prospecta_http_res_set_error(res, 400, "Invalid bank_id");
            return;
        }
        target_bank = bank_buf;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || conn == NULL) {
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }

    const char *params[1] = {target_bank};
    PGresult *pg = PQexecParams(
        conn,
        "SELECT bank_id, COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') "
        "FROM banks WHERE bank_id = $1",
        1, NULL, params, NULL, NULL, 0
    );
    if (pg == NULL || PQresultStatus(pg) != PGRES_TUPLES_OK) {
        if (pg != NULL) PQclear(pg);
        prospecta_pg_pool_release(ctx->pool, conn);
        prospecta_http_res_set_error(res, 500, "failed to read bank profile");
        return;
    }
    if (PQntuples(pg) == 0) {
        PQclear(pg);
        prospecta_pg_pool_release(ctx->pool, conn);
        char errbuf[160];
        snprintf(errbuf, sizeof(errbuf), "no such bank: %.128s", target_bank);
        prospecta_http_res_set_error(res, 404, errbuf);
        return;
    }

    const char *found_id = PQgetvalue(pg, 0, 0);
    const char *profile = PQgetvalue(pg, 0, 1);
    const char *stored_cfg = PQgetisnull(pg, 0, 2) ? "{}" : PQgetvalue(pg, 0, 2);
    if (stored_cfg[0] == '\0') {
        stored_cfg = "{}";
    }

    char *eff_raw = prospecta_effective_profile_config(profile, stored_cfg);
    jmin_val_t *eff_dom = eff_raw != NULL ? jmin_parse_cstr(eff_raw, NULL) : NULL;
    prospecta_core_free(eff_raw);

    const jmin_val_t *eff_obj = eff_dom != NULL ? jmin_obj_get(eff_dom, "effective") : NULL;
    char *eff_json = eff_obj != NULL ? jmin_serialize(eff_obj) : NULL;
    jmin_free(eff_dom);

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"bank_id\":");
    jmin_sb_append_json_str(&sb, found_id);
    jmin_sb_append(&sb, ",\"profile\":");
    jmin_sb_append_json_str(&sb, profile);
    jmin_sb_append(&sb, ",\"profile_config\":");
    jmin_sb_append(&sb, stored_cfg);
    jmin_sb_append(&sb, ",\"effective_profile_config\":");
    jmin_sb_append(&sb, eff_json != NULL ? eff_json : "{}");
    jmin_sb_append_char(&sb, '}');

    free(eff_json);
    PQclear(pg);
    prospecta_pg_pool_release(ctx->pool, conn);

    if (sb.oom) {
        jmin_sb_free(&sb);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

/* =========================================================================
 * POST /banks/profile
 * ========================================================================= */

static bool json_vals_equal(const jmin_val_t *a, const jmin_val_t *b) {
    if (a == NULL && b == NULL) return true;
    if (a == NULL || b == NULL) return false;
    if (jmin_type(a) != jmin_type(b)) return false;
    if (jmin_is_null(a)) return true;
    if (jmin_type(a) == JMIN_STR) {
        size_t la = 0, lb = 0;
        const char *sa = jmin_as_str(a, &la);
        const char *sb = jmin_as_str(b, &lb);
        return la == lb && memcmp(sa, sb, la) == 0;
    }
    char *ja = jmin_serialize(a);
    char *jb = jmin_serialize(b);
    bool eq = (ja != NULL && jb != NULL && strcmp(ja, jb) == 0);
    free(ja);
    free(jb);
    return eq;
}

void prospecta_ep_handle_bank_profile_set(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    const prospecta_ep_retain_banks_ctx_t *ctx = (const prospecta_ep_retain_banks_ctx_t *)user_data;
    if (ctx == NULL || ctx->pool == NULL) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }

    jmin_err_t jerr;
    jmin_val_t *body = jmin_parse(req->body ? req->body : "", req->body_len, &jerr);
    if (body == NULL || jmin_type(body) != JMIN_OBJ) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "request body must be a JSON object");
        return;
    }

    const jmin_val_t *v_bid = jmin_obj_get(body, "bank_id");
    const jmin_val_t *v_bank = jmin_obj_get(body, "bank");
    if (v_bid != NULL && v_bank != NULL && !json_vals_equal(v_bid, v_bank)) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "bank and bank_id cannot differ");
        return;
    }

    const jmin_val_t *raw_bank = v_bid != NULL ? v_bid : v_bank;
    const char *bank_id = ctx_default_bank(ctx);
    if (raw_bank != NULL && !jmin_is_null(raw_bank)) {
        const char *s = jmin_as_str(raw_bank, NULL);
        if (s == NULL || s[0] == '\0') {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "bank must be a non-empty string");
            return;
        }
        if (!check_bank_id(s)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "Invalid bank_id");
            return;
        }
        bank_id = s;
    }

    const jmin_val_t *v_prof = jmin_obj_get(body, "profile");
    const jmin_val_t *v_cfg = jmin_obj_get(body, "profile_config");
    bool has_profile = (v_prof != NULL && !jmin_is_null(v_prof));
    bool has_config = (v_cfg != NULL && !jmin_is_null(v_cfg));
    if (!has_profile && !has_config) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "profile or profile_config is required");
        return;
    }

    const char *new_profile = NULL;
    if (has_profile) {
        new_profile = jmin_as_str(v_prof, NULL);
        if (new_profile == NULL) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "profile must be a string");
            return;
        }
        if (!check_bank_profile(new_profile)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "Invalid bank profile");
            return;
        }
    }

    char *raw_cfg = NULL;
    if (has_config) {
        if (jmin_type(v_cfg) != JMIN_OBJ) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "profile_config must be a JSON object");
            return;
        }
        raw_cfg = jmin_serialize(v_cfg);
        if (raw_cfg == NULL) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 500, "out of memory");
            return;
        }
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || conn == NULL) {
        free(raw_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }

    if (!exec_cmd_ok(conn, "BEGIN")) {
        prospecta_pg_pool_discard(ctx->pool, conn);
        free(raw_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to begin transaction");
        return;
    }

    const char *sel_params[1] = {bank_id};
    PGresult *sel = PQexecParams(
        conn,
        "SELECT COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') "
        "FROM banks WHERE bank_id = $1",
        1, NULL, sel_params, NULL, NULL, 0
    );
    if (sel == NULL || PQresultStatus(sel) != PGRES_TUPLES_OK) {
        if (sel != NULL) PQclear(sel);
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_release(ctx->pool, conn);
        free(raw_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to read bank");
        return;
    }
    if (PQntuples(sel) == 0) {
        PQclear(sel);
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_release(ctx->pool, conn);
        char errbuf[160];
        snprintf(errbuf, sizeof(errbuf), "no such bank: %.128s", bank_id);
        free(raw_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 404, errbuf);
        return;
    }

    const char *eff_profile = has_profile ? new_profile : PQgetvalue(sel, 0, 0);
    const char *existing_cfg = PQgetisnull(sel, 0, 1) ? "{}" : PQgetvalue(sel, 0, 1);
    const char *cfg_to_validate = has_config ? raw_cfg : (existing_cfg[0] != '\0' ? existing_cfg : "{}");

    char errbuf[256];
    char *validated_cfg = validate_profile_cfg_via_core(cfg_to_validate, eff_profile, errbuf, sizeof(errbuf));
    PQclear(sel);
    free(raw_cfg);
    if (validated_cfg == NULL) {
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_release(ctx->pool, conn);
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, errbuf);
        return;
    }

    PGresult *upd = NULL;
    if (has_profile) {
        const char *upd_params[3] = {new_profile, validated_cfg, bank_id};
        upd = PQexecParams(
            conn,
            "UPDATE banks SET profile = $1, profile_config = $2::jsonb, updated_at = now() "
            "WHERE bank_id = $3",
            3, NULL, upd_params, NULL, NULL, 0
        );
    } else {
        const char *upd_params[2] = {validated_cfg, bank_id};
        upd = PQexecParams(
            conn,
            "UPDATE banks SET profile_config = $1::jsonb, updated_at = now() "
            "WHERE bank_id = $2",
            2, NULL, upd_params, NULL, NULL, 0
        );
    }
    free(validated_cfg);

    if (upd == NULL || PQresultStatus(upd) != PGRES_COMMAND_OK) {
        if (upd != NULL) PQclear(upd);
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_release(ctx->pool, conn);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to update bank profile");
        return;
    }
    const char *tuples = PQcmdTuples(upd);
    bool updated_any = (tuples != NULL && tuples[0] != '\0' && strcmp(tuples, "0") != 0);
    PQclear(upd);

    if (!updated_any) {
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_release(ctx->pool, conn);
        snprintf(errbuf, sizeof(errbuf), "no such bank: %.128s", bank_id);
        jmin_free(body);
        prospecta_http_res_set_error(res, 404, errbuf);
        return;
    }

    if (!exec_cmd_ok(conn, "COMMIT")) {
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_release(ctx->pool, conn);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to commit bank profile update");
        return;
    }

    send_bank_by_id(conn, ctx->pool, bank_id, res);
    jmin_free(body);
}
