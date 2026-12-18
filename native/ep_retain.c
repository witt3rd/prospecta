#define _POSIX_C_SOURCE 200809L

#include "ep_retain_banks.h"
#include "ep_retain_crypto.h"
#include "ep_retain_db.h"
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
 * Internal helpers: strings, validation, date check, MD5 index naming
 * ========================================================================= */

static char *dup_str(const char *s) {
    if (s == NULL) {
        return NULL;
    }
    size_t n = strlen(s);
    char *p = malloc(n + 1u);
    if (p != NULL) {
        memcpy(p, s, n + 1u);
    }
    return p;
}

static bool is_blank_str(const char *s) {
    if (s == NULL) {
        return true;
    }
    for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; p++) {
        if (!isspace(*p)) {
            return false;
        }
    }
    return true;
}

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
    for (size_t i = 0u; i < n; i++) {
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

static bool is_valid_iso_date(const char *s) {
    if (s == NULL || strlen(s) != 10u) {
        return false;
    }
    for (size_t i = 0u; i < 10u; i++) {
        if (i == 4u || i == 7u) {
            if (s[i] != '-') {
                return false;
            }
        } else if (!isdigit((unsigned char)s[i])) {
            return false;
        }
    }
    int year = (s[0] - '0') * 1000 + (s[1] - '0') * 100 + (s[2] - '0') * 10 + (s[3] - '0');
    int month = (s[5] - '0') * 10 + (s[6] - '0');
    int day = (s[8] - '0') * 10 + (s[9] - '0');
    if (year < 1 || month < 1 || month > 12 || day < 1) {
        return false;
    }
    static const int mdays[12] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    int maxd = mdays[month - 1];
    if (month == 2 && ((year % 4 == 0 && year % 100 != 0) || (year % 400 == 0))) {
        maxd = 29;
    }
    return day <= maxd;
}

static bool is_allowed_retain_meta_key(const char *k, size_t klen) {
    static const char *const allowed[4] = {"created_on", "project", "person", "kind"};
    for (size_t i = 0u; i < 4u; i++) {
        size_t alen = strlen(allowed[i]);
        if (klen == alen && memcmp(k, allowed[i], alen) == 0) {
            return true;
        }
    }
    return false;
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
    for (size_t i = 0u; i < 16u; i++) {
        m[i] = ((uint32_t)block[i * 4u]) |
               ((uint32_t)block[i * 4u + 1u] << 8) |
               ((uint32_t)block[i * 4u + 2u] << 16) |
               ((uint32_t)block[i * 4u + 3u] << 24);
    }
    uint32_t a = state[0], b = state[1], c = state[2], d = state[3];
    for (size_t i = 0u; i < 64u; i++) {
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
    for (size_t i = 0u; i < 8u; i++) {
        bits[i] = (uint8_t)((bit_len >> (i * 8u)) & 0xffu);
    }
    size_t idx = (size_t)(ctx->count & 63u);
    size_t pad_len = (idx < 56u) ? (56u - idx) : (120u - idx);
    uint8_t pad[64] = {0x80u};
    md5_update(ctx, pad, pad_len);
    md5_update(ctx, bits, 8u);
    for (size_t i = 0u; i < 4u; i++) {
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
    for (size_t i = 0u; i < 4u; i++) {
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
    for (size_t i = 0u; i < 2u; i++) {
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
 * Bank resolution (check existing or auto-create when create=true)
 * ========================================================================= */

static int resolve_or_create_bank(
    PGconn *conn,
    const prospecta_ep_retain_banks_ctx_t *ctx,
    const char *bank_id,
    bool create,
    int64_t *out_dim,
    char *errbuf,
    size_t errcap
) {
    const char *chk_params[1] = {bank_id};
    PGresult *chk = PQexecParams(
        conn,
        "SELECT embedding_dim FROM banks WHERE bank_id = $1",
        1, NULL, chk_params, NULL, NULL, 0
    );
    if (chk == NULL || PQresultStatus(chk) != PGRES_TUPLES_OK) {
        if (chk != NULL) {
            PQclear(chk);
        }
        snprintf(errbuf, errcap, "failed to check bank");
        return 500;
    }

    if (PQntuples(chk) > 0) {
        int64_t existing_dim = strtoll(PQgetvalue(chk, 0, 0), NULL, 10);
        PQclear(chk);
        if (ctx->embed_client == NULL) {
            snprintf(errbuf, errcap, "no embedder available; configure PROSPECTA_EMBEDDER");
            return 503;
        }
        if (ctx->default_embedding_dim > 0u && existing_dim != (int64_t)ctx->default_embedding_dim) {
            snprintf(
                errbuf, errcap,
                "bank %.64s has embedding_dim %" PRId64 "; the service's embedder makes %" PRIu32,
                bank_id, existing_dim, ctx->default_embedding_dim
            );
            return 409;
        }
        *out_dim = existing_dim;
        return 0;
    }
    PQclear(chk);

    if (!create) {
        snprintf(errbuf, errcap, "no such bank: %.128s", bank_id);
        return 404;
    }

    int64_t dim = 0;
    if (ctx->default_embedding_dim > 0u) {
        dim = (int64_t)ctx->default_embedding_dim;
    } else if (ctx->embed_client != NULL) {
        const char *probe = "dimension probe";
        prospecta_embed_result_t eres;
        prospecta_embed_status_t est = prospecta_embed_texts(ctx->embed_client, &probe, 1u, &eres);
        if (est != PROSPECTA_EMBED_OK || eres.dims == 0u || eres.dims > (size_t)INT32_MAX) {
            prospecta_embed_result_free(&eres);
            snprintf(errbuf, errcap, "no embedder available to create a bank");
            return 503;
        }
        dim = (int64_t)eres.dims;
        prospecta_embed_result_free(&eres);
    } else {
        snprintf(errbuf, errcap, "no embedder available to create a bank");
        return 503;
    }

    if (ctx->embed_client == NULL) {
        snprintf(errbuf, errcap, "no embedder available; configure PROSPECTA_EMBEDDER");
        return 503;
    }

    char dim_buf[32];
    snprintf(dim_buf, sizeof(dim_buf), "%" PRId64, dim);
    static const char *const def_channel_cfg =
        "[{\"name\":\"hybrid_chunk\",\"enabled\":true,\"weight\":1,\"params\":{}}]";
    static const char *const def_recall_cfg =
        "{\"rerank\":{\"enabled\":true,\"stage\":\"cross_encoder\"}}";

    const char *ins_params[5] = {
        bank_id,
        dim_buf,
        def_channel_cfg,
        def_recall_cfg,
        "task_domain"
    };
    PGresult *ins = PQexecParams(
        conn,
        "INSERT INTO banks (bank_id, embedding_dim, channel_config, recall_config, profile, profile_config) "
        "VALUES ($1, $2::int, $3::jsonb, $4::jsonb, $5, '{}'::jsonb) "
        "ON CONFLICT (bank_id) DO NOTHING RETURNING bank_id, embedding_dim",
        5, NULL, ins_params, NULL, NULL, 0
    );
    if (ins == NULL || PQresultStatus(ins) != PGRES_TUPLES_OK) {
        if (ins != NULL) {
            PQclear(ins);
        }
        snprintf(errbuf, errcap, "failed to create bank");
        return 500;
    }
    bool inserted = PQntuples(ins) > 0;
    PQclear(ins);

    if (!inserted) {
        PGresult *rechk = PQexecParams(
            conn, "SELECT embedding_dim FROM banks WHERE bank_id = $1",
            1, NULL, chk_params, NULL, NULL, 0
        );
        if (rechk == NULL || PQresultStatus(rechk) != PGRES_TUPLES_OK || PQntuples(rechk) == 0) {
            if (rechk != NULL) {
                PQclear(rechk);
            }
            snprintf(errbuf, errcap, "failed to verify bank");
            return 500;
        }
        int64_t existing_dim = strtoll(PQgetvalue(rechk, 0, 0), NULL, 10);
        PQclear(rechk);
        if (existing_dim != dim) {
            snprintf(
                errbuf, errcap,
                "Bank '%.64s' exists with embedding_dim=%" PRId64 ", refusing to recreate with embedding_dim=%" PRId64,
                bank_id, existing_dim, dim
            );
            return 409;
        }
    } else if (!create_bank_indexes(conn, bank_id, dim)) {
        snprintf(errbuf, errcap, "failed to create bank indexes");
        return 500;
    }

    *out_dim = dim;
    return 0;
}

/* =========================================================================
 * Idempotence check against prior documents at (bank_id, source)
 * ========================================================================= */

static bool tags_match_json(const char *have_tags_json, const jmin_val_t *want_tags) {
    jmin_val_t *have_dom = jmin_parse_cstr(have_tags_json ? have_tags_json : "[]", NULL);
    if (have_dom == NULL || jmin_type(have_dom) != JMIN_ARR) {
        jmin_free(have_dom);
        return false;
    }
    size_t want_n = want_tags != NULL ? jmin_arr_len(want_tags) : 0u;
    size_t have_n = jmin_arr_len(have_dom);
    if (have_n != want_n) {
        jmin_free(have_dom);
        return false;
    }
    for (size_t i = 0u; i < want_n; i++) {
        size_t hl = 0u, wl = 0u;
        const char *hs = jmin_as_str(jmin_arr_get(have_dom, i), &hl);
        const char *ws = jmin_as_str(jmin_arr_get(want_tags, i), &wl);
        if (hs == NULL || ws == NULL || hl != wl || memcmp(hs, ws, hl) != 0) {
            jmin_free(have_dom);
            return false;
        }
    }
    jmin_free(have_dom);
    return true;
}

static bool metadata_matches_json(const char *have_meta_json, const jmin_val_t *want_meta) {
    if (want_meta == NULL || jmin_obj_len(want_meta) == 0u) {
        return true;
    }
    jmin_val_t *have_dom = jmin_parse_cstr(have_meta_json ? have_meta_json : "{}", NULL);
    if (have_dom == NULL || jmin_type(have_dom) != JMIN_OBJ) {
        jmin_free(have_dom);
        return false;
    }
    size_t n = jmin_obj_len(want_meta);
    for (size_t i = 0u; i < n; i++) {
        const char *k = jmin_obj_key_at(want_meta, i, NULL);
        const jmin_val_t *wv = jmin_obj_val_at(want_meta, i);
        const jmin_val_t *hv = jmin_obj_get(have_dom, k);
        size_t wl = 0u, hl = 0u;
        const char *ws = jmin_as_str(wv, &wl);
        const char *hs = jmin_as_str(hv, &hl);
        if (ws == NULL || hs == NULL || wl != hl || memcmp(ws, hs, wl) != 0) {
            jmin_free(have_dom);
            return false;
        }
    }
    jmin_free(have_dom);
    return true;
}

/* =========================================================================
 * Core retain execution shared by POST /retain and prospecta_ep_retain_note
 * ========================================================================= */

typedef struct {
    char document_id[37];
    const char *status; /* "created" | "replaced" | "unchanged" */
} retain_outcome_t;

static int execute_retain_flow(
    const prospecta_ep_retain_banks_ctx_t *ctx,
    const char *bank_id,
    const char *source,
    const char *content,
    size_t content_len,
    bool create_bank,
    const jmin_val_t *v_tags,
    const jmin_val_t *v_meta,
    retain_outcome_t *out,
    char *errbuf,
    size_t errcap
) {
    memset(out, 0, sizeof(*out));

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || conn == NULL) {
        snprintf(errbuf, errcap, "database busy, try again");
        return 503;
    }

    int64_t bank_dim = 0;
    int bank_rc = resolve_or_create_bank(conn, ctx, bank_id, create_bank, &bank_dim, errbuf, errcap);
    if (bank_rc != 0) {
        prospecta_pg_pool_release(ctx->pool, conn);
        return bank_rc;
    }

    char content_hash[65];
    if (!prospecta_ep_retain_sha256_hex(content, content_len, content_hash)) {
        prospecta_pg_pool_release(ctx->pool, conn);
        snprintf(errbuf, errcap, "digest unavailable");
        return 500;
    }

    /* Check prior documents at (bank_id, source) for unchanged short-circuit and replaced status */
    const char *prior_params[2] = {bank_id, source};
    PGresult *prior = PQexecParams(
        conn,
        "SELECT id::text, content_hash, "
        "       COALESCE(array_to_json(tags)::text, '[]'), "
        "       COALESCE(document_metadata::text, '{}') "
        "FROM documents WHERE bank_id = $1 AND source = $2 AND NOT versioned",
        2, NULL, prior_params, NULL, NULL, 0
    );
    if (prior == NULL || PQresultStatus(prior) != PGRES_TUPLES_OK) {
        if (prior != NULL) {
            PQclear(prior);
        }
        prospecta_pg_pool_release(ctx->pool, conn);
        snprintf(errbuf, errcap, "failed to query prior documents");
        return 500;
    }

    int n_prior = PQntuples(prior);
    bool has_prior = (n_prior > 0);
    for (int i = 0; i < n_prior; i++) {
        const char *phash = PQgetvalue(prior, i, 1);
        if (strcmp(phash, content_hash) == 0) {
            const char *htags = PQgetvalue(prior, i, 2);
            const char *hmeta = PQgetvalue(prior, i, 3);
            if (tags_match_json(htags, v_tags) && metadata_matches_json(hmeta, v_meta)) {
                snprintf(out->document_id, sizeof(out->document_id), "%s", PQgetvalue(prior, i, 0));
                out->status = "unchanged";
                PQclear(prior);
                prospecta_pg_pool_release(ctx->pool, conn);
                return 0;
            }
            break;
        }
    }
    PQclear(prior);

    /* Serialize caller metadata & tags and extract body/frontmatter fields */
    char *meta_json = (v_meta != NULL) ? jmin_serialize(v_meta) : dup_str("{}");
    char *tags_json = (v_tags != NULL) ? jmin_serialize(v_tags) : dup_str("[]");
    if (meta_json == NULL || tags_json == NULL) {
        free(meta_json);
        free(tags_json);
        prospecta_pg_pool_release(ctx->pool, conn);
        snprintf(errbuf, errcap, "out of memory");
        return 500;
    }

    char *tags_pg = prospecta_retain_pg_text_array_from_json(tags_json);
    if (tags_pg == NULL) {
        free(meta_json);
        free(tags_json);
        prospecta_pg_pool_release(ctx->pool, conn);
        snprintf(errbuf, errcap, "invalid tags array");
        return 400;
    }

    char *body_text = NULL;
    size_t body_offset = 0u;
    if (prospecta_ep_retain_body_and_offset(content, &body_text, &body_offset) != 0) {
        free(tags_pg);
        free(meta_json);
        free(tags_json);
        prospecta_pg_pool_release(ctx->pool, conn);
        snprintf(errbuf, errcap, "failed to extract body");
        return 500;
    }

    char *doc_meta_json = NULL;
    if (prospecta_ep_retain_doc_metadata(meta_json, content, &doc_meta_json) != 0) {
        free(body_text);
        free(tags_pg);
        free(meta_json);
        free(tags_json);
        prospecta_pg_pool_release(ctx->pool, conn);
        snprintf(errbuf, errcap, "failed to build document_metadata");
        return 500;
    }

    prospecta_ep_retain_filter_fields_t ff = {0};
    if (prospecta_ep_retain_filter_fields(meta_json, content, &ff) != 0) {
        free(doc_meta_json);
        free(body_text);
        free(tags_pg);
        free(meta_json);
        free(tags_json);
        prospecta_pg_pool_release(ctx->pool, conn);
        snprintf(errbuf, errcap, "failed to extract filter fields");
        return 500;
    }

    char today_iso[11];
    prospecta_ep_retain_today_iso(today_iso);

    if (!exec_cmd_ok(conn, "BEGIN")) {
        prospecta_ep_retain_filter_fields_free(&ff);
        free(doc_meta_json);
        free(body_text);
        free(tags_pg);
        free(meta_json);
        free(tags_json);
        prospecta_pg_pool_discard(ctx->pool, conn);
        snprintf(errbuf, errcap, "failed to begin transaction");
        return 500;
    }

    prospecta_retain_db_input_t db_in = {
        .bank_id = bank_id,
        .source = source,
        .content = content,
        .body = body_text,
        .body_offset = (uint64_t)body_offset,
        .content_hash = content_hash,
        .tags_pg_array = tags_pg,
        .tags_json = tags_json,
        .doc_metadata_json = doc_meta_json,
        .item_metadata_json = meta_json,
        .created_on = ff.created_on,
        .today = today_iso,
        .person = ff.person,
        .source_kind = ff.source_kind,
        .update_mode = "append",
        .expected_dim = (bank_dim > 0 && bank_dim <= (int64_t)UINT32_MAX) ? (uint32_t)bank_dim : 0u,
        .chunk_max_chars = PROSPECTA_RETAIN_CHUNK_MAX_CHARS,
        .chunk_overlap = PROSPECTA_RETAIN_CHUNK_OVERLAP,
    };

    prospecta_retain_db_result_t db_res;
    prospecta_retain_db_status_t st = prospecta_retain_db_execute(conn, ctx->embed_client, &db_in, &db_res);

    prospecta_ep_retain_filter_fields_free(&ff);
    free(doc_meta_json);
    free(body_text);
    free(tags_pg);
    free(meta_json);
    free(tags_json);

    if (st != PROSPECTA_RETAIN_DB_OK) {
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_release(ctx->pool, conn);

        int http_status = 500;
        if (st == PROSPECTA_RETAIN_DB_ERR_CONFLICT) {
            http_status = 409;
            snprintf(
                errbuf, errcap,
                "the same content is already stored under source '%.128s'",
                db_res.conflict_source ? db_res.conflict_source : ""
            );
        } else if (st == PROSPECTA_RETAIN_DB_ERR_INVALID_ARG) {
            http_status = 400;
            snprintf(errbuf, errcap, "%s", db_res.error_message ? db_res.error_message : "invalid retain input");
        } else if (st == PROSPECTA_RETAIN_DB_ERR_EMBED) {
            if (db_res.error_message != NULL &&
                strncmp(db_res.error_message, "embedding dimension mismatch", 28u) == 0) {
                http_status = 409;
            } else {
                http_status = 503;
            }
            snprintf(errbuf, errcap, "%s", db_res.error_message ? db_res.error_message : "embedding failed");
        } else {
            http_status = 500;
            snprintf(errbuf, errcap, "%s", db_res.error_message ? db_res.error_message : "retain failed");
        }
        prospecta_retain_db_result_free(&db_res);
        return http_status;
    }

    if (!exec_cmd_ok(conn, "COMMIT")) {
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_discard(ctx->pool, conn);
        prospecta_retain_db_result_free(&db_res);
        snprintf(errbuf, errcap, "failed to commit retain transaction");
        return 500;
    }

    prospecta_pg_pool_release(ctx->pool, conn);
    snprintf(out->document_id, sizeof(out->document_id), "%s", db_res.document_id);
    out->status = (has_prior || db_res.replaced) ? "replaced" : "created";
    prospecta_retain_db_result_free(&db_res);
    return 0;
}

/* =========================================================================
 * POST /retain HTTP handler
 * ========================================================================= */

void prospecta_ep_handle_retain(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    if (res == NULL) {
        return;
    }
    const prospecta_ep_retain_banks_ctx_t *ctx = (const prospecta_ep_retain_banks_ctx_t *)user_data;
    if (ctx == NULL || ctx->pool == NULL) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }
    if (req == NULL) {
        prospecta_http_res_set_error(res, 400, "invalid request");
        return;
    }

    jmin_err_t jerr;
    jmin_val_t *body = jmin_parse(req->body ? req->body : "", req->body_len, &jerr);
    if (body == NULL || jmin_type(body) != JMIN_OBJ) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "request body must be a JSON object");
        return;
    }

    size_t content_len = 0u;
    const char *content = jmin_as_str(jmin_obj_get(body, "content"), &content_len);
    if (content == NULL || is_blank_str(content)) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "content is required (non-empty string)");
        return;
    }

    const char *source = jmin_as_str(jmin_obj_get(body, "source"), NULL);
    if (source == NULL || source[0] == '\0') {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "source is required (non-empty string): it is the note's key");
        return;
    }

    const jmin_val_t *v_meta = jmin_obj_get(body, "metadata");
    if (v_meta != NULL && !jmin_is_null(v_meta)) {
        if (jmin_type(v_meta) != JMIN_OBJ) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "metadata must be an object with only created_on, project, person, kind");
            return;
        }
        size_t n_meta = jmin_obj_len(v_meta);
        for (size_t i = 0u; i < n_meta; i++) {
            size_t klen = 0u;
            const char *k = jmin_obj_key_at(v_meta, i, &klen);
            if (!is_allowed_retain_meta_key(k, klen)) {
                jmin_free(body);
                prospecta_http_res_set_error(res, 400, "metadata must be an object with only created_on, project, person, kind");
                return;
            }
            const jmin_val_t *mv = jmin_obj_val_at(v_meta, i);
            const char *ms = jmin_as_str(mv, NULL);
            if (ms == NULL || ms[0] == '\0') {
                char errbuf[128];
                snprintf(errbuf, sizeof(errbuf), "metadata.%s must be a non-empty string", k);
                jmin_free(body);
                prospecta_http_res_set_error(res, 400, errbuf);
                return;
            }
            if (strcmp(k, "created_on") == 0 && !is_valid_iso_date(ms)) {
                jmin_free(body);
                prospecta_http_res_set_error(res, 400, "metadata.created_on must be a YYYY-MM-DD date");
                return;
            }
        }
    } else {
        v_meta = NULL;
    }

    const jmin_val_t *v_tags = jmin_obj_get(body, "tags");
    if (v_tags != NULL) {
        if (jmin_type(v_tags) != JMIN_ARR) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "tags must be a list of strings");
            return;
        }
        size_t n_tags = jmin_arr_len(v_tags);
        for (size_t i = 0u; i < n_tags; i++) {
            if (jmin_type(jmin_arr_get(v_tags, i)) != JMIN_STR) {
                jmin_free(body);
                prospecta_http_res_set_error(res, 400, "tags must be a list of strings");
                return;
            }
        }
    }

    bool create_bank = false;
    const jmin_val_t *v_create = jmin_obj_get(body, "create");
    if (v_create != NULL) {
        if (!jmin_as_bool(v_create, &create_bank)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "create must be true or false");
            return;
        }
    }

    const char *bank_id = ctx_default_bank(ctx);
    const jmin_val_t *v_bank = jmin_obj_get(body, "bank");
    if (v_bank != NULL && !jmin_is_null(v_bank)) {
        const char *b = jmin_as_str(v_bank, NULL);
        if (b == NULL || b[0] == '\0') {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "bank must be a non-empty string");
            return;
        }
        if (!check_bank_id(b)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "Invalid bank_id");
            return;
        }
        bank_id = b;
    }

    retain_outcome_t outcome;
    char errbuf[256];
    int rc = execute_retain_flow(
        ctx, bank_id, source, content, content_len, create_bank,
        v_tags, v_meta, &outcome, errbuf, sizeof(errbuf)
    );
    jmin_free(body);

    if (rc != 0) {
        prospecta_http_res_set_error(res, rc, errbuf);
        return;
    }

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"document_id\":");
    jmin_sb_append_json_str(&sb, outcome.document_id);
    jmin_sb_append(&sb, ",\"status\":");
    jmin_sb_append_json_str(&sb, outcome.status);
    jmin_sb_append_char(&sb, '}');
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
 * Programmatic note-retain callback
 * ========================================================================= */

char *prospecta_ep_retain_note(
    void *user_data,
    const char *bank_id,
    const char *text,
    const char *source,
    int *out_status,
    char **out_err
) {
    if (out_status != NULL) {
        *out_status = 0;
    }
    if (out_err != NULL) {
        *out_err = NULL;
    }

    const prospecta_ep_retain_banks_ctx_t *ctx = (const prospecta_ep_retain_banks_ctx_t *)user_data;
    if (ctx == NULL || ctx->pool == NULL) {
        if (out_status != NULL) *out_status = 503;
        if (out_err != NULL) *out_err = dup_str("database pool not configured");
        return NULL;
    }
    if (bank_id == NULL || !check_bank_id(bank_id)) {
        if (out_status != NULL) *out_status = 400;
        if (out_err != NULL) *out_err = dup_str("Invalid bank_id");
        return NULL;
    }
    if (text == NULL || is_blank_str(text)) {
        if (out_status != NULL) *out_status = 400;
        if (out_err != NULL) *out_err = dup_str("content is required (non-empty string)");
        return NULL;
    }
    if (source == NULL || source[0] == '\0') {
        if (out_status != NULL) *out_status = 400;
        if (out_err != NULL) *out_err = dup_str("source is required (non-empty string)");
        return NULL;
    }

    retain_outcome_t outcome;
    char errbuf[256];
    int rc = execute_retain_flow(
        ctx, bank_id, source, text, strlen(text), true,
        NULL, NULL, &outcome, errbuf, sizeof(errbuf)
    );
    if (rc != 0) {
        if (out_status != NULL) {
            *out_status = (rc == 400 || rc == 409) ? rc : 503;
        }
        if (out_err != NULL) {
            *out_err = dup_str(errbuf);
        }
        return NULL;
    }

    char *doc_id = dup_str(outcome.document_id);
    if (doc_id == NULL) {
        if (out_status != NULL) *out_status = 503;
        if (out_err != NULL) *out_err = dup_str("out of memory");
        return NULL;
    }
    return doc_id;
}

/* =========================================================================
 * Route registration
 * ========================================================================= */

int prospecta_ep_retain_banks_register(
    prospecta_http_server_t *srv,
    prospecta_ep_retain_banks_ctx_t *ctx
) {
    if (srv == NULL || ctx == NULL) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "GET", "/banks", prospecta_ep_handle_banks_list, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "POST", "/banks", prospecta_ep_handle_banks_create, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "GET", "/banks/profile", prospecta_ep_handle_bank_profile_get, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "POST", "/banks/profile", prospecta_ep_handle_bank_profile_set, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route_ex(srv, "POST", "/retain", prospecta_ep_handle_retain, ctx, 0u, true) != 0) {
        return -1;
    }
    return 0;
}
