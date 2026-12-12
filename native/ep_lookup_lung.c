#define _POSIX_C_SOURCE 200809L

#include "ep_lookup_lung.h"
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

#define LUNG_SCRATCH_PREFIX "lung-scratch-"
#define LUNG_SEARCH_LIMIT 10
#define LOOKUP_MAX_QUESTIONS 50
#define LOOKUP_MAX_LIMIT 100

/* =========================================================================
 * Internal helpers: strings, UUID, dates, SHA-256, JSON helpers
 * ========================================================================= */

static char *dup_str(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s);
    char *p = malloc(n + 1u);
    if (!p) return NULL;
    memcpy(p, s, n + 1u);
    return p;
}

static bool is_blank_str(const char *s) {
    if (!s) return true;
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        if (!isspace(*p)) return false;
    }
    return true;
}

static const char *ctx_default_bank(const prospecta_ep_lookup_lung_ctx_t *ctx) {
    if (ctx && ctx->default_bank_id && ctx->default_bank_id[0] != '\0') {
        return ctx->default_bank_id;
    }
    return "default";
}

static const char *ctx_retention(const prospecta_ep_lookup_lung_ctx_t *ctx) {
    return (ctx && ctx->zdr_attested) ? "attested" : "unattested";
}

static bool is_valid_bank_id_fallback(const char *s) {
    if (!s || !s[0]) return false;
    size_t n = strlen(s);
    if (n > 63) return false;
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        if (isalnum(c) || c == '_' || c == '-') continue;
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

static bool is_leap_year(int y) {
    return (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0);
}

static int days_in_month(int y, int m) {
    static const int dm[12] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    if (m == 2 && is_leap_year(y)) return 29;
    return dm[m - 1];
}

static bool parse_strict_iso_date(const char *s) {
    if (!s || strlen(s) != 10) return false;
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
    return true;
}

/* =========================================================================
 * SHA-256 (for doc_put / doc_get content_hash verification)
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

static void sha256_hex(const char *text, size_t len, char out_hex[65]) {
    uint8_t digest[32];
    sha256_bytes((const uint8_t *)(text ? text : ""), len, digest);
    static const char hex[] = "0123456789abcdef";
    for (int i = 0; i < 32; i++) {
        out_hex[i * 2 + 0] = hex[(digest[i] >> 4) & 0xf];
        out_hex[i * 2 + 1] = hex[digest[i] & 0xf];
    }
    out_hex[64] = '\0';
}

/* =========================================================================
 * ProfilePolicy helpers (delegating to libprospecta_core)
 * ========================================================================= */

static bool check_bank_recall_allowed(
    const char *bank_id,
    const char *profile,
    const char *profile_cfg_json,
    char **out_reason,
    const char *action
) {
    const char *prof = (profile && profile[0]) ? profile : "task_domain";
    const char *cfg = (profile_cfg_json && profile_cfg_json[0]) ? profile_cfg_json : "{}";
    bool allowed = true;

    if (prospecta_core_init() == 0) {
        char *eff_json = prospecta_effective_profile_config(prof, cfg);
        if (eff_json) {
            jmin_val_t *dom = jmin_parse_cstr(eff_json, NULL);
            if (dom) {
                const jmin_val_t *v = jmin_obj_get(dom, "recall_allowed");
                if (v) {
                    bool b = true;
                    if (jmin_as_bool(v, &b)) {
                        allowed = b;
                    }
                }
                jmin_free(dom);
            }
            prospecta_core_free(eff_json);
        }
    } else {
        if (strcmp(prof, "staging") == 0) {
            allowed = false;
        }
        jmin_val_t *dom = jmin_parse_cstr(cfg, NULL);
        if (dom) {
            const jmin_val_t *v = jmin_obj_get(dom, "recall_allowed");
            bool b = allowed;
            if (v && jmin_as_bool(v, &b)) {
                allowed = b;
            }
            jmin_free(dom);
        }
    }

    if (allowed) {
        return true;
    }

    if (out_reason) {
        jmin_sb_t sb;
        jmin_sb_init(&sb);
        if (strcmp(prof, "staging") == 0) {
            jmin_sb_append_fmt(&sb, "staging bank cannot be %s for recall: %s", action, bank_id);
        } else {
            jmin_sb_append_fmt(
                &sb,
                "%s bank cannot be %s for recall (recall_allowed=false): %s",
                prof, action, bank_id
            );
        }
        *out_reason = jmin_sb_take(&sb);
    }
    return false;
}

static bool is_strict_int_val(const jmin_val_t *v, int64_t *out) {
    if (!v || jmin_type(v) != JMIN_NUM || !v->u.num.is_int) return false;
    if (out) *out = v->u.num.i64;
    return true;
}

static bool is_str_array(const jmin_val_t *v) {
    if (!v || jmin_type(v) != JMIN_ARR) return false;
    size_t n = jmin_arr_len(v);
    for (size_t i = 0; i < n; i++) {
        if (jmin_type(jmin_arr_get(v, i)) != JMIN_STR) return false;
    }
    return true;
}

static void append_pg_text_array_literal(jmin_sb_t *sb, const jmin_val_t *arr) {
    jmin_sb_append_char(sb, '{');
    size_t n = jmin_arr_len(arr);
    for (size_t i = 0; i < n; i++) {
        if (i > 0) jmin_sb_append_char(sb, ',');
        const char *s = jmin_as_str(jmin_arr_get(arr, i), NULL);
        if (!s) s = "";
        jmin_sb_append_char(sb, '"');
        for (const char *p = s; *p; p++) {
            if (*p == '"' || *p == '\\') {
                jmin_sb_append_char(sb, '\\');
            }
            jmin_sb_append_char(sb, *p);
        }
        jmin_sb_append_char(sb, '"');
    }
    jmin_sb_append_char(sb, '}');
}

static void append_vec_literal(jmin_sb_t *sb, const float *vec, size_t dims) {
    jmin_sb_append_char(sb, '[');
    for (size_t i = 0; i < dims; i++) {
        if (i > 0) jmin_sb_append_char(sb, ',');
        jmin_sb_append_fmt(sb, "%.9g", (double)vec[i]);
    }
    jmin_sb_append_char(sb, ']');
}

/* =========================================================================
 * Stage 1 hybrid_chunk retrieval in C23 (matching queries.py stage1_search)
 * ========================================================================= */

typedef struct stage1_hit {
    char *item_id;
    char *document_id;
    char *source;
    char *content;
    char *original_chunk;
    char *metadata_json;
    char *created_on;
    bool has_sem;
    int64_t sem_rank;
    bool has_stem;
    int64_t stem_rank;
    bool has_exact;
    int64_t exact_rank;
    bool has_date;
    int64_t date_rank;
    double rrf_score;
    char *exact_snippet;
    char *match_kind;
    char *md_kind;
    char *md_record_id;
    bool has_md_revision;
    int64_t md_revision;
    char *md_project;
} stage1_hit_t;

static void free_stage1_hits(stage1_hit_t *hits, size_t n) {
    if (!hits) return;
    for (size_t i = 0; i < n; i++) {
        free(hits[i].item_id);
        free(hits[i].document_id);
        free(hits[i].source);
        free(hits[i].content);
        free(hits[i].original_chunk);
        free(hits[i].metadata_json);
        free(hits[i].created_on);
        free(hits[i].exact_snippet);
        free(hits[i].match_kind);
        free(hits[i].md_kind);
        free(hits[i].md_record_id);
        free(hits[i].md_project);
    }
    free(hits);
}

static bool has_websearch_operators(const char *q) {
    if (!q) return false;
    for (size_t i = 0; q[i]; i++) {
        if (q[i] == '"') return true;
        if (q[i] == '-' && (i == 0 || isspace((unsigned char)q[i - 1])) &&
            (isalnum((unsigned char)q[i + 1]) || q[i + 1] == '_')) {
            return true;
        }
        if (q[i] == 'O' && q[i + 1] == 'R' &&
            (i == 0 || isspace((unsigned char)q[i - 1])) &&
            (q[i + 2] == '\0' || isspace((unsigned char)q[i + 2]))) {
            return true;
        }
    }
    return false;
}

static char *compute_match_kind_str(bool exact, bool lexical, bool semantic, bool date) {
    if (prospecta_core_init() == 0) {
        char *raw = prospecta_cited_match_kind(
            exact ? 1u : 0u,
            lexical ? 1u : 0u,
            semantic ? 1u : 0u,
            date ? 1u : 0u
        );
        if (raw) {
            jmin_val_t *dom = jmin_parse_cstr(raw, NULL);
            prospecta_core_free(raw);
            if (dom) {
                const jmin_val_t *v = jmin_obj_get(dom, "match_kind");
                const char *mk = jmin_as_str(v, NULL);
                char *res = mk ? dup_str(mk) : NULL;
                jmin_free(dom);
                return res;
            }
        }
    }
    if (exact && semantic) return dup_str("exact+semantic");
    if (exact) return dup_str("exact");
    if (lexical) return dup_str("lexical");
    if (semantic) return dup_str("semantic");
    if (date) return dup_str("date");
    return NULL;
}

static bool run_stage1_search(
    PGconn *conn,
    prospecta_embed_client_t *embed_client,
    const char *bank_id,
    int embedding_dim,
    const char *query_text,
    const char *date_from,
    const char *date_to,
    const char *excluded_pg_arr,
    bool include_superseded,
    const char *meta_filter_json,
    int fused_limit,
    stage1_hit_t **out_hits,
    size_t *out_n,
    char **out_err
) {
    *out_hits = NULL;
    *out_n = 0;

    PGresult *begin_res = PQexec(conn, "BEGIN");
    if (!begin_res || PQresultStatus(begin_res) != PGRES_COMMAND_OK) {
        if (begin_res) PQclear(begin_res);
        if (out_err) *out_err = dup_str("failed to begin stage1 transaction");
        return false;
    }
    PQclear(begin_res);

    const char *mode_params[2] = { query_text, query_text };
    PGresult *mode_res = PQexecParams(
        conn,
        "SELECT numnode(websearch_to_tsquery('english', $1)) = 0, "
        "       numnode(websearch_to_tsquery('simple', $2)) = 0",
        2, NULL, mode_params, NULL, NULL, 0
    );
    if (!mode_res || PQresultStatus(mode_res) != PGRES_TUPLES_OK || PQntuples(mode_res) == 0) {
        if (mode_res) PQclear(mode_res);
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        if (out_err) *out_err = dup_str("failed to classify stage1 query");
        return false;
    }
    bool no_stem = (strcmp(PQgetvalue(mode_res, 0, 0), "t") == 0);
    bool no_simple = (strcmp(PQgetvalue(mode_res, 0, 1), "t") == 0);
    PQclear(mode_res);

    bool date_mode = false;
    if (no_stem) {
        if (date_from != NULL || date_to != NULL) {
            date_mode = true;
        } else if (no_simple) {
            PGresult *rb = PQexec(conn, "ROLLBACK");
            if (rb) PQclear(rb);
            return true;
        }
    }

    char limit_buf[32];
    snprintf(limit_buf, sizeof(limit_buf), "%d", fused_limit > 0 ? fused_limit : 50);
    const char *inc_sup_str = include_superseded ? "true" : "false";

    PGresult *pg = NULL;
    if (date_mode) {
        const char *p7[7] = {
            bank_id, date_from, date_to, excluded_pg_arr, inc_sup_str, meta_filter_json, limit_buf
        };
        pg = PQexecParams(
            conn,
            "WITH win AS ("
            "  SELECT m.id, m.document_id, d.source, m.content, m.original_chunk, m.metadata,"
            "         COALESCE(d.created_on, d.created_at::date) AS created_on,"
            "         d.created_at AS note_created_at, m.ordinal"
            "  FROM memory_items m JOIN documents d ON d.id = m.document_id"
            "  WHERE m.bank_id = $1 AND m.kind = 'chunk'"
            "    AND ($2::date IS NULL OR COALESCE(d.created_on, d.created_at::date) >= $2::date)"
            "    AND ($3::date IS NULL OR COALESCE(d.created_on, d.created_at::date) <= $3::date)"
            "    AND ($4::text[] IS NULL OR d.source IS NULL OR NOT (d.source = ANY($4::text[])))"
            "    AND ($5::boolean OR NOT EXISTS ("
            "          SELECT 1 FROM note_accounting na"
            "          WHERE na.bank_id = m.bank_id AND na.document_id = m.document_id"
            "            AND na.verification_status = 'superseded'))"
            "    AND ($6::jsonb IS NULL OR m.metadata @> ($6::jsonb - '_allow'))"
            "    AND ($6::jsonb->'_allow' IS NULL OR ("
            "          ($6::jsonb->'_allow'->'audience_key' IS NULL OR COALESCE(m.metadata->>'audience_key','') IN"
            "              (SELECT jsonb_array_elements_text($6::jsonb->'_allow'->'audience_key')))"
            "          AND ($6::jsonb->'_allow'->'project' IS NULL OR COALESCE(m.metadata->>'project','') IN"
            "              (SELECT jsonb_array_elements_text($6::jsonb->'_allow'->'project')))))"
            "  ORDER BY COALESCE(d.created_on, d.created_at::date) DESC, d.created_at DESC, m.document_id, m.ordinal, m.id"
            "  LIMIT $7::int"
            ")"
            "SELECT id::text, document_id::text, COALESCE(source, ''), content, original_chunk,"
            "       metadata::text, to_char(created_on, 'YYYY-MM-DD'),"
            "       NULL::bigint, NULL::bigint, NULL::bigint,"
            "       (1.0 / (60 + ROW_NUMBER() OVER w))::float8,"
            "       NULL::text, ROW_NUMBER() OVER w AS date_rank "
            "FROM win "
            "WINDOW w AS (ORDER BY created_on DESC, note_created_at DESC, document_id, ordinal, id) "
            "ORDER BY date_rank",
            7, NULL, p7, NULL, NULL, 0
        );
    } else {
        jmin_sb_t vec_sb;
        jmin_sb_init(&vec_sb);
        bool have_vec = false;
        size_t vec_dim = (embedding_dim > 0) ? (size_t)embedding_dim : 0u;
        if (embed_client) {
            prospecta_embed_result_t eres;
            const char *texts[1] = { query_text };
            if (prospecta_embed_texts(embed_client, texts, 1u, &eres) == PROSPECTA_EMBED_OK &&
                eres.count == 1u && eres.dims > 0u && eres.vectors != NULL) {
                append_vec_literal(&vec_sb, eres.vectors, eres.dims);
                if (!vec_sb.oom) {
                    have_vec = true;
                    vec_dim = eres.dims;
                }
            }
            prospecta_embed_result_free(&eres);
        }

        if (have_vec) {
            PGresult *r1 = PQexec(conn, "SET LOCAL hnsw.iterative_scan = relaxed_order");
            if (r1) PQclear(r1);
            PGresult *r2 = PQexec(conn, "SET LOCAL hnsw.ef_search = 100");
            if (r2) PQclear(r2);
        }

        const char *stem_expr = has_websearch_operators(query_text)
            ? "websearch_to_tsquery('english', $2)"
            : "(SELECT COALESCE(string_agg(t.quoted, ' | '), '')::tsquery FROM ("
              "SELECT '''' || replace(replace(w.lexeme, '\\', '\\\\'), '''', '''''') || '''' AS quoted "
              "FROM unnest(to_tsvector('english', $2)) AS w ORDER BY w.lexeme) t)";

        jmin_sb_t sql;
        jmin_sb_init(&sql);
        jmin_sb_append(&sql, "WITH q AS (SELECT ");
        jmin_sb_append(&sql, stem_expr);
        jmin_sb_append(&sql, " AS stem, websearch_to_tsquery('simple', $2) AS exact), ");

        if (have_vec) {
            jmin_sb_append_fmt(
                &sql,
                "semantic_hits AS ("
                "  SELECT m.id, ROW_NUMBER() OVER (ORDER BY m.embedding::vector(%zu) <=> $9::vector(%zu)) AS rank_ix"
                "  FROM memory_items m JOIN documents d ON d.id = m.document_id"
                "  WHERE m.bank_id = $1 AND m.kind = 'chunk'"
                "    AND ($3::date IS NULL OR COALESCE(d.created_on, d.created_at::date) >= $3::date)"
                "    AND ($4::date IS NULL OR COALESCE(d.created_on, d.created_at::date) <= $4::date)"
                "    AND ($5::text[] IS NULL OR d.source IS NULL OR NOT (d.source = ANY($5::text[])))"
                "    AND ($6::boolean OR NOT EXISTS (SELECT 1 FROM note_accounting na WHERE na.bank_id = m.bank_id AND na.document_id = m.document_id AND na.verification_status = 'superseded'))"
                "    AND ($7::jsonb IS NULL OR m.metadata @> ($7::jsonb - '_allow'))"
                "    AND ($7::jsonb->'_allow' IS NULL OR (($7::jsonb->'_allow'->'audience_key' IS NULL OR COALESCE(m.metadata->>'audience_key','') IN (SELECT jsonb_array_elements_text($7::jsonb->'_allow'->'audience_key'))) AND ($7::jsonb->'_allow'->'project' IS NULL OR COALESCE(m.metadata->>'project','') IN (SELECT jsonb_array_elements_text($7::jsonb->'_allow'->'project')))))"
                "  ORDER BY m.embedding::vector(%zu) <=> $9::vector(%zu) LIMIT 25"
                "), ",
                vec_dim, vec_dim, vec_dim, vec_dim
            );
        } else {
            jmin_sb_append(&sql, "semantic_hits AS (SELECT NULL::uuid AS id, NULL::bigint AS rank_ix WHERE FALSE), ");
        }

        jmin_sb_append(&sql,
            "stemmed_hits AS ("
            "  SELECT m.id, ROW_NUMBER() OVER (ORDER BY ts_rank_cd(m.body_tsv, (SELECT stem FROM q)) DESC, COALESCE(d.created_on, d.created_at::date) DESC, m.id) AS rank_ix"
            "  FROM memory_items m JOIN documents d ON d.id = m.document_id"
            "  WHERE m.bank_id = $1 AND m.kind = 'chunk' AND m.body_tsv @@ (SELECT stem FROM q)"
            "    AND ($3::date IS NULL OR COALESCE(d.created_on, d.created_at::date) >= $3::date)"
            "    AND ($4::date IS NULL OR COALESCE(d.created_on, d.created_at::date) <= $4::date)"
            "    AND ($5::text[] IS NULL OR d.source IS NULL OR NOT (d.source = ANY($5::text[])))"
            "    AND ($6::boolean OR NOT EXISTS (SELECT 1 FROM note_accounting na WHERE na.bank_id = m.bank_id AND na.document_id = m.document_id AND na.verification_status = 'superseded'))"
            "    AND ($7::jsonb IS NULL OR m.metadata @> ($7::jsonb - '_allow'))"
            "    AND ($7::jsonb->'_allow' IS NULL OR (($7::jsonb->'_allow'->'audience_key' IS NULL OR COALESCE(m.metadata->>'audience_key','') IN (SELECT jsonb_array_elements_text($7::jsonb->'_allow'->'audience_key'))) AND ($7::jsonb->'_allow'->'project' IS NULL OR COALESCE(m.metadata->>'project','') IN (SELECT jsonb_array_elements_text($7::jsonb->'_allow'->'project')))))"
            "  ORDER BY ts_rank_cd(m.body_tsv, (SELECT stem FROM q)) DESC, COALESCE(d.created_on, d.created_at::date) DESC, m.id LIMIT 20"
            "), "
            "exact_hits AS ("
            "  SELECT m.id, ROW_NUMBER() OVER (ORDER BY ts_rank_cd(m.exact_tsv, (SELECT exact FROM q), 4) DESC, COALESCE(d.created_on, d.created_at::date) DESC, m.id) AS rank_ix"
            "  FROM memory_items m JOIN documents d ON d.id = m.document_id"
            "  WHERE m.bank_id = $1 AND m.kind = 'chunk' AND m.exact_tsv @@ (SELECT exact FROM q)"
            "    AND ($3::date IS NULL OR COALESCE(d.created_on, d.created_at::date) >= $3::date)"
            "    AND ($4::date IS NULL OR COALESCE(d.created_on, d.created_at::date) <= $4::date)"
            "    AND ($5::text[] IS NULL OR d.source IS NULL OR NOT (d.source = ANY($5::text[])))"
            "    AND ($6::boolean OR NOT EXISTS (SELECT 1 FROM note_accounting na WHERE na.bank_id = m.bank_id AND na.document_id = m.document_id AND na.verification_status = 'superseded'))"
            "    AND ($7::jsonb IS NULL OR m.metadata @> ($7::jsonb - '_allow'))"
            "    AND ($7::jsonb->'_allow' IS NULL OR (($7::jsonb->'_allow'->'audience_key' IS NULL OR COALESCE(m.metadata->>'audience_key','') IN (SELECT jsonb_array_elements_text($7::jsonb->'_allow'->'audience_key'))) AND ($7::jsonb->'_allow'->'project' IS NULL OR COALESCE(m.metadata->>'project','') IN (SELECT jsonb_array_elements_text($7::jsonb->'_allow'->'project')))))"
            "  ORDER BY ts_rank_cd(m.exact_tsv, (SELECT exact FROM q), 4) DESC, COALESCE(d.created_on, d.created_at::date) DESC, m.id LIMIT 20"
            "), "
            "fused AS ("
            "  SELECT COALESCE(s.id, st.id, ex.id) AS id,"
            "         s.rank_ix AS sem_rank, st.rank_ix AS stem_rank, ex.rank_ix AS exact_rank,"
            "         (COALESCE(0.45 / (60 + s.rank_ix), 0.0) + COALESCE(0.25 / (60 + st.rank_ix), 0.0) + COALESCE(0.30 / (60 + ex.rank_ix), 0.0))::float8 AS rrf_score"
            "  FROM semantic_hits s"
            "  FULL OUTER JOIN stemmed_hits st ON s.id = st.id"
            "  FULL OUTER JOIN exact_hits ex ON COALESCE(s.id, st.id) = ex.id"
            "  ORDER BY rrf_score DESC, COALESCE(s.id, st.id, ex.id) LIMIT $8::int"
            ") "
            "SELECT c.id::text, c.document_id::text, COALESCE(d.source, ''), c.content, c.original_chunk,"
            "       c.metadata::text, to_char(COALESCE(d.created_on, d.created_at::date), 'YYYY-MM-DD'),"
            "       f.sem_rank, f.stem_rank, f.exact_rank, f.rrf_score,"
            "       CASE"
            "         WHEN f.exact_rank IS NOT NULL THEN ts_headline('simple', c.original_chunk, (SELECT exact FROM q), 'StartSel=<<, StopSel=>>, MaxWords=35, MinWords=15, MaxFragments=2, FragmentDelimiter=\" … \"')"
            "         WHEN f.stem_rank IS NOT NULL THEN ts_headline('english', c.original_chunk, (SELECT stem FROM q), 'StartSel=<<, StopSel=>>, MaxWords=35, MinWords=15, MaxFragments=2, FragmentDelimiter=\" … \"')"
            "       END AS exact_snippet,"
            "       NULL::bigint AS date_rank "
            "FROM fused f JOIN memory_items c ON c.id = f.id JOIN documents d ON d.id = c.document_id "
            "ORDER BY f.rrf_score DESC, c.id"
        );

        if (sql.oom) {
            jmin_sb_free(&sql);
            jmin_sb_free(&vec_sb);
            PGresult *rb = PQexec(conn, "ROLLBACK");
            if (rb) PQclear(rb);
            if (out_err) *out_err = dup_str("out of memory");
            return false;
        }

        const char *params[9] = {
            bank_id, query_text, date_from, date_to, excluded_pg_arr,
            inc_sup_str, meta_filter_json, limit_buf,
            have_vec ? vec_sb.data : NULL
        };
        pg = PQexecParams(conn, sql.data, have_vec ? 9 : 8, NULL, params, NULL, NULL, 0);
        jmin_sb_free(&sql);
        jmin_sb_free(&vec_sb);
    }

    if (!pg || PQresultStatus(pg) != PGRES_TUPLES_OK) {
        if (out_err) *out_err = dup_str(PQerrorMessage(conn));
        if (pg) PQclear(pg);
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        return false;
    }

    int nrows = PQntuples(pg);
    stage1_hit_t *hits = nrows > 0 ? calloc((size_t)nrows, sizeof(stage1_hit_t)) : NULL;
    if (nrows > 0 && !hits) {
        PQclear(pg);
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        if (out_err) *out_err = dup_str("out of memory");
        return false;
    }

    for (int i = 0; i < nrows; i++) {
        stage1_hit_t *h = &hits[i];
        h->item_id = dup_str(PQgetvalue(pg, i, 0));
        h->document_id = dup_str(PQgetvalue(pg, i, 1));
        h->source = dup_str(PQgetvalue(pg, i, 2));
        h->content = dup_str(PQgetvalue(pg, i, 3));
        h->original_chunk = dup_str(PQgetvalue(pg, i, 4));
        h->metadata_json = dup_str(PQgetisnull(pg, i, 5) ? "{}" : PQgetvalue(pg, i, 5));
        h->created_on = PQgetisnull(pg, i, 6) ? NULL : dup_str(PQgetvalue(pg, i, 6));
        if (!PQgetisnull(pg, i, 7)) {
            h->has_sem = true;
            h->sem_rank = strtoll(PQgetvalue(pg, i, 7), NULL, 10);
        }
        if (!PQgetisnull(pg, i, 8)) {
            h->has_stem = true;
            h->stem_rank = strtoll(PQgetvalue(pg, i, 8), NULL, 10);
        }
        if (!PQgetisnull(pg, i, 9)) {
            h->has_exact = true;
            h->exact_rank = strtoll(PQgetvalue(pg, i, 9), NULL, 10);
        }
        h->rrf_score = strtod(PQgetvalue(pg, i, 10), NULL);
        h->exact_snippet = PQgetisnull(pg, i, 11) ? NULL : dup_str(PQgetvalue(pg, i, 11));
        if (!PQgetisnull(pg, i, 12)) {
            h->has_date = true;
            h->date_rank = strtoll(PQgetvalue(pg, i, 12), NULL, 10);
        }
        h->match_kind = compute_match_kind_str(h->has_exact, h->has_stem, h->has_sem, h->has_date);

        jmin_val_t *md = jmin_parse_cstr(h->metadata_json, NULL);
        if (md && jmin_type(md) == JMIN_OBJ) {
            const char *k = jmin_as_str(jmin_obj_get(md, "kind"), NULL);
            const char *rid = jmin_as_str(jmin_obj_get(md, "record_id"), NULL);
            const char *proj = jmin_as_str(jmin_obj_get(md, "project"), NULL);
            int64_t rev = 0;
            if (k) h->md_kind = dup_str(k);
            if (rid) h->md_record_id = dup_str(rid);
            if (proj) h->md_project = dup_str(proj);
            if (is_strict_int_val(jmin_obj_get(md, "revision"), &rev)) {
                h->has_md_revision = true;
                h->md_revision = rev;
            }
        }
        jmin_free(md);
    }

    PQclear(pg);
    PGresult *rb = PQexec(conn, "ROLLBACK");
    if (rb) PQclear(rb);

    *out_hits = hits;
    *out_n = (size_t)nrows;
    return true;
}

/* =========================================================================
 * Bank lookup & recall-allowed checks
 * ========================================================================= */

typedef struct bank_info {
    char *bank_id;
    int embedding_dim;
    char *profile;
    char *profile_config;
} bank_info_t;

static void free_bank_info(bank_info_t *bi) {
    if (!bi) return;
    free(bi->bank_id);
    free(bi->profile);
    free(bi->profile_config);
    memset(bi, 0, sizeof(*bi));
}

static bool pg_get_bank_info(PGconn *conn, const char *bank_id, bank_info_t *out) {
    memset(out, 0, sizeof(*out));
    const char *p[1] = { bank_id };
    PGresult *res = PQexecParams(
        conn,
        "SELECT bank_id, embedding_dim, COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') "
        "FROM banks WHERE bank_id = $1",
        1, NULL, p, NULL, NULL, 0
    );
    if (!res || PQresultStatus(res) != PGRES_TUPLES_OK || PQntuples(res) == 0) {
        if (res) PQclear(res);
        return false;
    }
    out->bank_id = dup_str(PQgetvalue(res, 0, 0));
    out->embedding_dim = (int)strtol(PQgetvalue(res, 0, 1), NULL, 10);
    out->profile = dup_str(PQgetvalue(res, 0, 2));
    out->profile_config = dup_str(PQgetvalue(res, 0, 3));
    PQclear(res);
    return true;
}

/* =========================================================================
 * POST /lookup
 * ========================================================================= */

typedef struct lookup_ranked_item {
    bool is_chunk;
    char *kind;
    char *record_id;
    bool has_revision;
    int64_t revision;
    char *source;
    char *document_id;
    char *content;
    double score;
    char *created_on;
    char *match_kind;
    char *exact_snippet;
    char *project;
} lookup_ranked_item_t;

static void free_lookup_ranked(lookup_ranked_item_t *items, size_t n) {
    if (!items) return;
    for (size_t i = 0; i < n; i++) {
        free(items[i].kind);
        free(items[i].record_id);
        free(items[i].source);
        free(items[i].document_id);
        free(items[i].content);
        free(items[i].created_on);
        free(items[i].match_kind);
        free(items[i].exact_snippet);
        free(items[i].project);
    }
    free(items);
}

static int cmp_lookup_ranked_desc(const void *a, const void *b) {
    const lookup_ranked_item_t *ia = (const lookup_ranked_item_t *)a;
    const lookup_ranked_item_t *ib = (const lookup_ranked_item_t *)b;
    if (ib->score > ia->score) return 1;
    if (ib->score < ia->score) return -1;
    return 0;
}

static bool dedupe_stage1_for_lookup(
    const stage1_hit_t *hits,
    size_t n_hits,
    int limit,
    lookup_ranked_item_t **out_items,
    size_t *out_n
) {
    *out_items = NULL;
    *out_n = 0;
    if (n_hits == 0) return true;

    lookup_ranked_item_t *items = calloc(n_hits, sizeof(lookup_ranked_item_t));
    if (!items) return false;
    size_t count = 0;

    for (size_t i = 0; i < n_hits; i++) {
        const stage1_hit_t *h = &hits[i];
        bool is_chunk = (!h->md_record_id || !h->md_kind);
        ssize_t match_idx = -1;
        for (size_t j = 0; j < count; j++) {
            if (is_chunk) {
                if (items[j].is_chunk && strcmp(items[j].document_id, h->document_id) == 0) {
                    match_idx = (ssize_t)j;
                    break;
                }
            } else {
                if (!items[j].is_chunk &&
                    strcmp(items[j].kind, h->md_kind) == 0 &&
                    strcmp(items[j].record_id, h->md_record_id) == 0 &&
                    items[j].has_revision == h->has_md_revision &&
                    (!items[j].has_revision || items[j].revision == h->md_revision)) {
                    match_idx = (ssize_t)j;
                    break;
                }
            }
        }

        if (match_idx >= 0) {
            if (h->rrf_score <= items[match_idx].score) {
                continue;
            }
            lookup_ranked_item_t *dst = &items[match_idx];
            free(dst->kind); free(dst->record_id); free(dst->source);
            free(dst->document_id); free(dst->content); free(dst->created_on);
            free(dst->match_kind); free(dst->exact_snippet); free(dst->project);
            memset(dst, 0, sizeof(*dst));
            dst->is_chunk = is_chunk;
            dst->kind = dup_str(is_chunk ? "chunk" : h->md_kind);
            dst->record_id = is_chunk ? NULL : dup_str(h->md_record_id);
            dst->has_revision = !is_chunk && h->has_md_revision;
            dst->revision = h->md_revision;
            dst->source = dup_str(h->source);
            dst->document_id = dup_str(h->document_id);
            dst->content = dup_str(h->original_chunk);
            dst->score = h->rrf_score;
            dst->created_on = h->created_on ? dup_str(h->created_on) : NULL;
            dst->match_kind = h->match_kind ? dup_str(h->match_kind) : NULL;
            dst->exact_snippet = h->exact_snippet ? dup_str(h->exact_snippet) : NULL;
            dst->project = h->md_project ? dup_str(h->md_project) : NULL;
        } else {
            lookup_ranked_item_t *dst = &items[count++];
            dst->is_chunk = is_chunk;
            dst->kind = dup_str(is_chunk ? "chunk" : h->md_kind);
            dst->record_id = is_chunk ? NULL : dup_str(h->md_record_id);
            dst->has_revision = !is_chunk && h->has_md_revision;
            dst->revision = h->md_revision;
            dst->source = dup_str(h->source);
            dst->document_id = dup_str(h->document_id);
            dst->content = dup_str(h->original_chunk);
            dst->score = h->rrf_score;
            dst->created_on = h->created_on ? dup_str(h->created_on) : NULL;
            dst->match_kind = h->match_kind ? dup_str(h->match_kind) : NULL;
            dst->exact_snippet = h->exact_snippet ? dup_str(h->exact_snippet) : NULL;
            dst->project = h->md_project ? dup_str(h->md_project) : NULL;
        }
    }

    qsort(items, count, sizeof(lookup_ranked_item_t), cmp_lookup_ranked_desc);
    if (limit > 0 && count > (size_t)limit) {
        for (size_t i = (size_t)limit; i < count; i++) {
            free(items[i].kind); free(items[i].record_id); free(items[i].source);
            free(items[i].document_id); free(items[i].content); free(items[i].created_on);
            free(items[i].match_kind); free(items[i].exact_snippet); free(items[i].project);
        }
        count = (size_t)limit;
    }

    *out_items = items;
    *out_n = count;
    return true;
}

static void append_cited_rag_block(
    jmin_sb_t *sb,
    const stage1_hit_t *hits,
    size_t n_hits,
    const char *own_project,
    const char *query_str
) {
    if (n_hits == 0) return;
    jmin_sb_append(sb, "## Recalled Project Context\n\n");
    jmin_sb_append(sb, "Searches run (an item's header names the searches that found it):\n");
    jmin_sb_append_fmt(sb, "(1) %s\n\n", query_str);
    jmin_sb_append(sb, "When you use an item below in your response, cite it as [n], its number.");
    for (size_t i = 0; i < n_hits; i++) {
        const stage1_hit_t *h = &hits[i];
        jmin_sb_append_fmt(
            sb,
            "\n\n[%zu] source=%s | date=%s",
            i + 1u,
            (h->source && h->source[0]) ? h->source : "",
            h->created_on ? h->created_on : "unknown"
        );
        const char *k = (h->md_kind && h->md_kind[0]) ? h->md_kind : "chunk";
        jmin_sb_append_fmt(sb, " | kind=%s", k);
        if (h->match_kind) {
            jmin_sb_append_fmt(sb, " | match=%s", h->match_kind);
        }
        jmin_sb_append(sb, " | found_by=1");
        if (own_project && own_project[0] && h->md_project && strcmp(h->md_project, own_project) != 0) {
            jmin_sb_append_fmt(sb, " | project=%s (another project)", h->md_project);
        }
        if (h->exact_snippet && h->exact_snippet[0]) {
            jmin_sb_append_fmt(sb, "\n    Exact match snippet: \"%s\"", h->exact_snippet);
        }
        jmin_sb_append_char(sb, '\n');
        const char *txt = h->original_chunk ? h->original_chunk : "";
        jmin_sb_append(sb, "    ");
        for (const char *p = txt; *p; p++) {
            jmin_sb_append_char(sb, *p);
            if (*p == '\n') {
                jmin_sb_append(sb, "    ");
            }
        }
    }
}

void prospecta_ep_handle_lookup(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    prospecta_ep_lookup_lung_ctx_t *ctx = (prospecta_ep_lookup_lung_ctx_t *)user_data;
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

    /* Validate recall options common to questions and task */
    const char *date_from = NULL;
    const char *date_to = NULL;
    const jmin_val_t *v_df = jmin_obj_get(body, "date_from");
    if (v_df && !jmin_is_null(v_df)) {
        date_from = jmin_as_str(v_df, NULL);
        if (!date_from || !parse_strict_iso_date(date_from)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "date_from must be a YYYY-MM-DD date");
            return;
        }
    }
    const jmin_val_t *v_dt = jmin_obj_get(body, "date_to");
    if (v_dt && !jmin_is_null(v_dt)) {
        date_to = jmin_as_str(v_dt, NULL);
        if (!date_to || !parse_strict_iso_date(date_to)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "date_to must be a YYYY-MM-DD date");
            return;
        }
    }

    char *excluded_pg = NULL;
    const jmin_val_t *v_excl = jmin_obj_get(body, "excluded_sources");
    if (v_excl && !jmin_is_null(v_excl)) {
        if (!is_str_array(v_excl)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "excluded_sources must be a list of strings");
            return;
        }
        jmin_sb_t esb;
        jmin_sb_init(&esb);
        append_pg_text_array_literal(&esb, v_excl);
        excluded_pg = jmin_sb_take(&esb);
    }

    bool include_superseded = false;
    const jmin_val_t *v_inc = jmin_obj_get(body, "include_superseded");
    if (v_inc) {
        if (jmin_type(v_inc) != JMIN_BOOL) {
            free(excluded_pg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "include_superseded must be true or false");
            return;
        }
        jmin_as_bool(v_inc, &include_superseded);
    }

    for (int k = 0; k < 2; k++) {
        const char *mkey = (k == 0) ? "reranker_model" : "decision_model";
        const jmin_val_t *vm = jmin_obj_get(body, mkey);
        if (vm && !jmin_is_null(vm)) {
            const char *ms = jmin_as_str(vm, NULL);
            if (!ms || ms[0] == '\0') {
                char errbuf[96];
                snprintf(errbuf, sizeof(errbuf), "%s must be a non-empty string", mkey);
                free(excluded_pg);
                jmin_free(body);
                prospecta_http_res_set_error(res, 400, errbuf);
                return;
            }
        }
    }

    const jmin_val_t *v_task = jmin_obj_get(body, "task");
    bool is_task = (v_task != NULL && !jmin_is_null(v_task));

    /* Validate task or questions before acquiring DB connection where possible */
    const char *task_title = NULL;
    const char *task_ask = NULL;
    const char *task_done = NULL;
    const char *task_project = NULL;
    int64_t limit = 10;
    bool explain = false;
    char *meta_filter_json = NULL;

    if (is_task) {
        if (jmin_type(v_task) != JMIN_OBJ) {
            free(excluded_pg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "task needs a title and an ask (non-empty strings)");
            return;
        }
        task_title = jmin_as_str(jmin_obj_get(v_task, "title"), NULL);
        task_ask = jmin_as_str(jmin_obj_get(v_task, "ask"), NULL);
        if (!task_title || is_blank_str(task_title) || !task_ask || is_blank_str(task_ask)) {
            free(excluded_pg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "task needs a title and an ask (non-empty strings)");
            return;
        }
        const jmin_val_t *vd = jmin_obj_get(v_task, "done");
        if (vd && !jmin_is_null(vd)) {
            task_done = jmin_as_str(vd, NULL);
            if (!task_done) {
                free(excluded_pg);
                jmin_free(body);
                prospecta_http_res_set_error(res, 400, "task.done must be a string");
                return;
            }
        }
        const jmin_val_t *vp = jmin_obj_get(v_task, "project");
        if (vp && !jmin_is_null(vp)) {
            task_project = jmin_as_str(vp, NULL);
            if (!task_project) {
                free(excluded_pg);
                jmin_free(body);
                prospecta_http_res_set_error(res, 400, "task.project must be a string");
                return;
            }
        }
        if (jmin_obj_get(body, "limit") != NULL) {
            free(excluded_pg);
            jmin_free(body);
            prospecta_http_res_set_error(
                res, 400,
                "limit does not apply to a task: its block is sized by relevance (max_tokens is the safety valve)"
            );
            return;
        }
        const jmin_val_t *v_mt = jmin_obj_get(body, "max_tokens");
        if (v_mt) {
            int64_t mt = 0;
            if (!is_strict_int_val(v_mt, &mt) || mt < 0) {
                free(excluded_pg);
                jmin_free(body);
                prospecta_http_res_set_error(res, 400, "max_tokens must be an integer >= 0 (0: no valve)");
                return;
            }
        }
    } else {
        const jmin_val_t *v_qs = jmin_obj_get(body, "questions");
        if (!v_qs || jmin_type(v_qs) != JMIN_ARR || jmin_arr_len(v_qs) == 0) {
            free(excluded_pg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "questions must be a non-empty list of strings");
            return;
        }
        size_t nqs = jmin_arr_len(v_qs);
        for (size_t i = 0; i < nqs; i++) {
            const char *qs = jmin_as_str(jmin_arr_get(v_qs, i), NULL);
            if (!qs || is_blank_str(qs)) {
                free(excluded_pg);
                jmin_free(body);
                prospecta_http_res_set_error(res, 400, "questions must be a non-empty list of strings");
                return;
            }
        }
        if (nqs > LOOKUP_MAX_QUESTIONS) {
            free(excluded_pg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "at most 50 questions per call");
            return;
        }

        const jmin_val_t *v_lim = jmin_obj_get(body, "limit");
        if (v_lim) {
            if (!is_strict_int_val(v_lim, &limit) || limit < 1 || limit > LOOKUP_MAX_LIMIT) {
                free(excluded_pg);
                jmin_free(body);
                prospecta_http_res_set_error(res, 400, "limit must be an integer 1..100");
                return;
            }
        }

        const jmin_val_t *v_exp = jmin_obj_get(body, "explain");
        if (v_exp) {
            if (jmin_type(v_exp) != JMIN_BOOL) {
                free(excluded_pg);
                jmin_free(body);
                prospecta_http_res_set_error(res, 400, "explain must be true or false");
                return;
            }
            jmin_as_bool(v_exp, &explain);
        }

        static const char *flt_keys[4] = {"kind", "project", "person", "audience_key"};
        jmin_sb_t msb;
        jmin_sb_init(&msb);
        jmin_sb_append_char(&msb, '{');
        bool mfirst = true;
        for (int i = 0; i < 4; i++) {
            const jmin_val_t *fv = jmin_obj_get(body, flt_keys[i]);
            if (fv && !jmin_is_null(fv)) {
                const char *fs = jmin_as_str(fv, NULL);
                if (!fs) {
                    jmin_sb_free(&msb);
                    free(excluded_pg);
                    jmin_free(body);
                    prospecta_http_res_set_error(res, 400, "filters must be strings");
                    return;
                }
                if (!mfirst) jmin_sb_append_char(&msb, ',');
                jmin_sb_append_json_str(&msb, flt_keys[i]);
                jmin_sb_append_char(&msb, ':');
                jmin_sb_append_json_str(&msb, fs);
                mfirst = false;
            }
        }
        const jmin_val_t *v_aa = jmin_obj_get(body, "allowed_audience_keys");
        const jmin_val_t *v_ap = jmin_obj_get(body, "allowed_projects");
        if ((v_aa && !jmin_is_null(v_aa) && !is_str_array(v_aa)) ||
            (v_ap && !jmin_is_null(v_ap) && !is_str_array(v_ap))) {
            jmin_sb_free(&msb);
            free(excluded_pg);
            jmin_free(body);
            prospecta_http_res_set_error(
                res, 400,
                (v_aa && !jmin_is_null(v_aa) && !is_str_array(v_aa))
                    ? "allowed_audience_keys must be a list of strings"
                    : "allowed_projects must be a list of strings"
            );
            return;
        }
        if ((v_aa && !jmin_is_null(v_aa)) || (v_ap && !jmin_is_null(v_ap))) {
            if (!mfirst) jmin_sb_append_char(&msb, ',');
            jmin_sb_append(&msb, "\"_allow\":{");
            bool afirst = true;
            if (v_aa && !jmin_is_null(v_aa)) {
                jmin_sb_append(&msb, "\"audience_key\":");
                jmin_serialize_sb(v_aa, &msb);
                afirst = false;
            }
            if (v_ap && !jmin_is_null(v_ap)) {
                if (!afirst) jmin_sb_append_char(&msb, ',');
                jmin_sb_append(&msb, "\"project\":");
                jmin_serialize_sb(v_ap, &msb);
            }
            jmin_sb_append_char(&msb, '}');
            mfirst = false;
        }
        jmin_sb_append_char(&msb, '}');
        if (!mfirst) {
            meta_filter_json = jmin_sb_take(&msb);
        } else {
            jmin_sb_free(&msb);
        }
    }

    PGconn *conn = NULL;
    prospecta_pg_pool_status_t pst = prospecta_pg_pool_acquire(ctx->pool, &conn);
    if (pst != PROSPECTA_PG_POOL_OK || !conn) {
        free(meta_filter_json);
        free(excluded_pg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }

    bank_info_t bi;
    bool bank_found = pg_get_bank_info(conn, bank_id, &bi);
    if (!bank_found && strcmp(bank_id, def_bank) != 0) {
        prospecta_pg_pool_release(ctx->pool, conn);
        char errbuf[192];
        snprintf(errbuf, sizeof(errbuf), "no such bank: %.128s", bank_id);
        free(meta_filter_json);
        free(excluded_pg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 404, errbuf);
        return;
    }

    if (bank_found) {
        char *refusal = NULL;
        if (!check_bank_recall_allowed(bank_id, bi.profile, bi.profile_config, &refusal, "queried")) {
            prospecta_pg_pool_release(ctx->pool, conn);
            free_bank_info(&bi);
            free(meta_filter_json);
            free(excluded_pg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 403, refusal ? refusal : "recall_allowed=false");
            free(refusal);
            return;
        }
    }

    int emb_dim = bank_found ? bi.embedding_dim : 0;
    free_bank_info(&bi);

    jmin_sb_t out;
    jmin_sb_init(&out);

    if (is_task) {
        jmin_sb_t qsb;
        jmin_sb_init(&qsb);
        jmin_sb_append(&qsb, task_title);
        jmin_sb_append_char(&qsb, '\n');
        jmin_sb_append(&qsb, task_ask);
        if (task_done && task_done[0]) {
            jmin_sb_append(&qsb, "\nDone when: ");
            jmin_sb_append(&qsb, task_done);
        }
        if (task_project && task_project[0]) {
            jmin_sb_append(&qsb, "\nProject: ");
            jmin_sb_append(&qsb, task_project);
        }
        char *task_q = jmin_sb_take(&qsb);

        stage1_hit_t *hits = NULL;
        size_t n_hits = 0;
        char *err = NULL;
        bool ok = run_stage1_search(
            conn, ctx->embed_client, bank_id, emb_dim,
            task_q ? task_q : task_ask,
            date_from, date_to, excluded_pg, include_superseded, NULL,
            25, &hits, &n_hits, &err
        );
        prospecta_pg_pool_release(ctx->pool, conn);

        if (!ok) {
            free(task_q);
            free(meta_filter_json);
            free(excluded_pg);
            jmin_free(body);
            jmin_sb_free(&out);
            prospecta_http_res_set_error(res, 500, err ? err : "task lookup failed");
            free(err);
            return;
        }

        jmin_sb_t ctx_sb;
        jmin_sb_init(&ctx_sb);
        append_cited_rag_block(&ctx_sb, hits, n_hits, task_project, task_q ? task_q : task_ask);
        char *ctx_block = jmin_sb_take(&ctx_sb);

        jmin_sb_append(&out, "{\"task\":{\"queries\":[");
        jmin_sb_append_json_str(&out, task_q ? task_q : task_ask);
        jmin_sb_append(&out, "],\"context\":");
        jmin_sb_append_json_str(&out, ctx_block ? ctx_block : "");
        jmin_sb_append(&out, ",\"searches\":[{\"query\":");
        jmin_sb_append_json_str(&out, task_q ? task_q : task_ask);
        jmin_sb_append(&out, ",\"terms\":[],\"date_from\":");
        jmin_sb_append_json_str_or_null(&out, date_from);
        jmin_sb_append(&out, ",\"date_to\":");
        jmin_sb_append_json_str_or_null(&out, date_to);
        jmin_sb_append(&out, "}],\"results\":[");
        for (size_t i = 0; i < n_hits; i++) {
            const stage1_hit_t *h = &hits[i];
            if (i > 0) jmin_sb_append_char(&out, ',');
            jmin_sb_append(&out, "{\"source\":");
            jmin_sb_append_json_str(&out, h->source ? h->source : "");
            jmin_sb_append(&out, ",\"created_on\":");
            jmin_sb_append_json_str_or_null(&out, h->created_on);
            jmin_sb_append(&out, ",\"kind\":");
            jmin_sb_append_json_str(&out, (h->md_kind && h->md_kind[0]) ? h->md_kind : "chunk");
            jmin_sb_append(&out, ",\"record_id\":");
            jmin_sb_append_json_str_or_null(&out, h->md_record_id);
            jmin_sb_append(&out, ",\"revision\":");
            if (h->has_md_revision) {
                jmin_sb_append_json_i64(&out, h->md_revision);
            } else {
                jmin_sb_append(&out, "null");
            }
            jmin_sb_append(&out, ",\"project\":");
            jmin_sb_append_json_str_or_null(&out, h->md_project);
            jmin_sb_append(&out, ",\"match_kind\":");
            jmin_sb_append_json_str_or_null(&out, h->match_kind);
            jmin_sb_append(&out, ",\"exact_snippet\":");
            jmin_sb_append_json_str_or_null(&out, h->exact_snippet);
            jmin_sb_append(&out, ",\"relevance_score\":");
            jmin_sb_append_json_f64(&out, h->rrf_score);
            jmin_sb_append(&out, ",\"found_by\":[1]}");
        }
        jmin_sb_append(&out, "],\"fallbacks\":[],\"error\":null}}");

        free(ctx_block);
        free(task_q);
        free_stage1_hits(hits, n_hits);
    } else {
        const jmin_val_t *v_qs = jmin_obj_get(body, "questions");
        size_t nqs = jmin_arr_len(v_qs);
        jmin_sb_append(&out, "{\"results\":[");

        for (size_t qi = 0; qi < nqs; qi++) {
            const char *q = jmin_as_str(jmin_arr_get(v_qs, qi), NULL);
            stage1_hit_t *hits = NULL;
            size_t n_hits = 0;
            char *err = NULL;
            if (!run_stage1_search(
                    conn, ctx->embed_client, bank_id, emb_dim,
                    q, date_from, date_to, excluded_pg, include_superseded,
                    meta_filter_json, (int)(limit * 3), &hits, &n_hits, &err)) {
                prospecta_pg_pool_release(ctx->pool, conn);
                free(meta_filter_json);
                free(excluded_pg);
                jmin_free(body);
                jmin_sb_free(&out);
                prospecta_http_res_set_error(res, 500, err ? err : "lookup query failed");
                free(err);
                return;
            }

            lookup_ranked_item_t *ranked = NULL;
            size_t n_ranked = 0;
            if (!dedupe_stage1_for_lookup(hits, n_hits, (int)limit, &ranked, &n_ranked)) {
                free_stage1_hits(hits, n_hits);
                prospecta_pg_pool_release(ctx->pool, conn);
                free(meta_filter_json);
                free(excluded_pg);
                jmin_free(body);
                jmin_sb_free(&out);
                prospecta_http_res_set_error(res, 500, "out of memory");
                return;
            }

            if (qi > 0) jmin_sb_append_char(&out, ',');
            jmin_sb_append(&out, "{\"question\":");
            jmin_sb_append_json_str(&out, q);
            if (explain) {
                jmin_sb_append(&out, ",\"channels_run\":[\"hybrid_chunk\"],\"channels_failed\":[]");
            }
            jmin_sb_append(&out, ",\"results\":[");
            for (size_t ri = 0; ri < n_ranked; ri++) {
                const lookup_ranked_item_t *r = &ranked[ri];
                if (ri > 0) jmin_sb_append_char(&out, ',');
                jmin_sb_append(&out, "{\"kind\":");
                jmin_sb_append_json_str(&out, r->kind);
                jmin_sb_append(&out, ",\"record_id\":");
                jmin_sb_append_json_str_or_null(&out, r->record_id);
                jmin_sb_append(&out, ",\"revision\":");
                if (r->has_revision) {
                    jmin_sb_append_json_i64(&out, r->revision);
                } else {
                    jmin_sb_append(&out, "null");
                }
                if (r->is_chunk) {
                    jmin_sb_append(&out, ",\"source\":");
                    jmin_sb_append_json_str(&out, r->source ? r->source : "");
                    jmin_sb_append(&out, ",\"document_id\":");
                    jmin_sb_append_json_str(&out, r->document_id ? r->document_id : "");
                    jmin_sb_append(&out, ",\"content\":");
                    jmin_sb_append_json_str(&out, r->content ? r->content : "");
                }
                jmin_sb_append(&out, ",\"score\":");
                jmin_sb_append_json_f64(&out, r->score);
                jmin_sb_append(&out, ",\"created_on\":");
                jmin_sb_append_json_str_or_null(&out, r->created_on);
                jmin_sb_append(&out, ",\"match_kind\":");
                jmin_sb_append_json_str_or_null(&out, r->match_kind);
                jmin_sb_append(&out, ",\"exact_snippet\":");
                jmin_sb_append_json_str_or_null(&out, r->exact_snippet);
                jmin_sb_append(&out, ",\"relevance_score\":");
                jmin_sb_append_json_f64(&out, r->score);
                if (explain) {
                    jmin_sb_append(&out, ",\"channels\":[{\"channel\":\"hybrid_chunk\",\"rank\":");
                    jmin_sb_append_json_i64(&out, (int64_t)(ri + 1u));
                    jmin_sb_append(&out, ",\"score\":");
                    jmin_sb_append_json_f64(&out, r->score);
                    jmin_sb_append(&out, ",\"weight\":1}]");
                }
                jmin_sb_append_char(&out, '}');
            }
            jmin_sb_append(&out, "]}");

            free_lookup_ranked(ranked, n_ranked);
            free_stage1_hits(hits, n_hits);
        }
        prospecta_pg_pool_release(ctx->pool, conn);
        jmin_sb_append(&out, "]}");
    }

    free(meta_filter_json);
    free(excluded_pg);
    jmin_free(body);

    if (out.oom) {
        jmin_sb_free(&out);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    size_t rlen = out.len;
    char *rjson = jmin_sb_take(&out);
    prospecta_http_res_set_json_owned(res, 200, rjson, rlen);
}

/* =========================================================================
 * POST /lung-memory/1 helpers & ops
 * ========================================================================= */

static void send_lung_unavailable(
    prospecta_http_response_t *res,
    const prospecta_ep_lookup_lung_ctx_t *ctx,
    int http_status,
    const char *reason,
    const char *detail
) {
    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"status\":\"unavailable\",\"reason\":");
    jmin_sb_append_json_str(&sb, reason);
    if (detail != NULL) {
        jmin_sb_append(&sb, ",\"detail\":");
        jmin_sb_append_json_str(&sb, detail);
    }
    jmin_sb_append(&sb, ",\"retention\":");
    jmin_sb_append_json_str(&sb, ctx_retention(ctx));
    jmin_sb_append_char(&sb, '}');
    if (sb.oom) {
        jmin_sb_free(&sb);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, http_status, json, len);
}

static bool lung_need_banks(
    PGconn *conn,
    const char *const *banks,
    size_t n_banks,
    bool check_recall,
    char **out_detail
) {
    for (size_t i = 0; i < n_banks; i++) {
        const char *b = banks[i];
        if (!check_bank_id(b)) {
            if (out_detail) {
                jmin_sb_t sb;
                jmin_sb_init(&sb);
                jmin_sb_append_fmt(&sb, "unknown bank: %s", b ? b : "");
                *out_detail = jmin_sb_take(&sb);
            }
            return false;
        }
        bank_info_t bi;
        if (!pg_get_bank_info(conn, b, &bi)) {
            if (out_detail) {
                jmin_sb_t sb;
                jmin_sb_init(&sb);
                jmin_sb_append_fmt(&sb, "unknown bank: %s", b);
                *out_detail = jmin_sb_take(&sb);
            }
            return false;
        }
        if (check_recall) {
            char *refusal = NULL;
            bool ok = check_bank_recall_allowed(b, bi.profile, bi.profile_config, &refusal, "attached");
            if (!ok) {
                free_bank_info(&bi);
                if (out_detail) *out_detail = refusal;
                else free(refusal);
                return false;
            }
            free(refusal);
        }
        free_bank_info(&bi);
    }
    return true;
}

static bool lung_signal_effects(
    const char *signal,
    int *d_cons,
    int *d_rec,
    int *d_used,
    int *d_harm,
    const char **next_status
) {
    if (!signal) return false;
    if (strcmp(signal, "considered") == 0) { *d_cons = 1; *d_rec = 0; *d_used = 0; *d_harm = 0; *next_status = NULL; return true; }
    if (strcmp(signal, "recalled") == 0) { *d_cons = 0; *d_rec = 1; *d_used = 0; *d_harm = 0; *next_status = NULL; return true; }
    if (strcmp(signal, "used") == 0) { *d_cons = 0; *d_rec = 0; *d_used = 1; *d_harm = 0; *next_status = NULL; return true; }
    if (strcmp(signal, "harmful") == 0) { *d_cons = 0; *d_rec = 0; *d_used = 0; *d_harm = 1; *next_status = "harmful"; return true; }
    if (strcmp(signal, "verified") == 0 ||
        strcmp(signal, "unverified") == 0 ||
        strcmp(signal, "superseded") == 0) {
        *d_cons = 0; *d_rec = 0; *d_used = 0; *d_harm = 0; *next_status = signal;
        return true;
    }
    return false;
}

static void lung_record_best_effort_accounting(
    PGconn *conn,
    const char *op,
    const char *const *cons_banks,
    const char *const *cons_docs,
    size_t n_cons,
    const char *const *rec_banks,
    const char *const *rec_docs,
    size_t n_rec
) {
    if (n_cons == 0 && n_rec == 0) return;

    jmin_sb_t ctx_sb;
    jmin_sb_init(&ctx_sb);
    jmin_sb_append(&ctx_sb, "{\"op\":");
    jmin_sb_append_json_str(&ctx_sb, op);
    jmin_sb_append(&ctx_sb, ",\"source\":\"lung-memory/1\"}");
    char *ctx_json = jmin_sb_take(&ctx_sb);
    if (!ctx_json) return;

    PGresult *br = PQexec(conn, "BEGIN");
    if (!br || PQresultStatus(br) != PGRES_COMMAND_OK) {
        if (br) PQclear(br);
        free(ctx_json);
        return;
    }
    PQclear(br);

    for (size_t pass = 0; pass < 2; pass++) {
        const char *const *banks = (pass == 0) ? cons_banks : rec_banks;
        const char *const *docs = (pass == 0) ? cons_docs : rec_docs;
        size_t n = (pass == 0) ? n_cons : n_rec;
        const char *sig = (pass == 0) ? "considered" : "recalled";
        const char *dc = (pass == 0) ? "1" : "0";
        const char *dr = (pass == 0) ? "0" : "1";

        for (size_t i = 0; i < n; i++) {
            char uuid_buf[37];
            if (!parse_uuid_canonical(docs[i], uuid_buf)) continue;
            const char *fb_p[4] = { banks[i], uuid_buf, sig, ctx_json };
            PGresult *r1 = PQexecParams(
                conn,
                "INSERT INTO recall_feedback (bank_id, document_id, signal, context) "
                "VALUES ($1, $2::uuid, $3, $4::jsonb)",
                4, NULL, fb_p, NULL, NULL, 0
            );
            if (r1) PQclear(r1);

            const char *na_p[4] = { banks[i], uuid_buf, dc, dr };
            PGresult *r2 = PQexecParams(
                conn,
                "INSERT INTO note_accounting (bank_id, document_id, considered, recalled, used, harmful, verification_status, last_feedback_at) "
                "VALUES ($1, $2::uuid, $3::int, $4::int, 0, 0, 'unverified', now()) "
                "ON CONFLICT (bank_id, document_id) DO UPDATE SET "
                "  considered = note_accounting.considered + EXCLUDED.considered, "
                "  recalled = note_accounting.recalled + EXCLUDED.recalled, "
                "  last_feedback_at = now()",
                4, NULL, na_p, NULL, NULL, 0
            );
            if (r2) PQclear(r2);
        }
    }

    PGresult *cm = PQexec(conn, "COMMIT");
    if (cm) PQclear(cm);
    free(ctx_json);
}

static void handle_lung_recall_or_search(
    prospecta_http_response_t *res,
    prospecta_ep_lookup_lung_ctx_t *ctx,
    const char *op,
    const char *qtext,
    const jmin_val_t *v_banks
) {
    size_t n_raw = jmin_arr_len(v_banks);
    const char **banks = n_raw > 0 ? calloc(n_raw, sizeof(char *)) : NULL;
    size_t n_banks = 0;
    for (size_t i = 0; i < n_raw; i++) {
        const char *b = jmin_as_str(jmin_arr_get(v_banks, i), NULL);
        bool dup = false;
        for (size_t j = 0; j < n_banks; j++) {
            if (strcmp(banks[j], b) == 0) { dup = true; break; }
        }
        if (!dup) banks[n_banks++] = b;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn) {
        free(banks);
        send_lung_unavailable(res, ctx, 200, "timeout", NULL);
        return;
    }

    char *scope_detail = NULL;
    bool check_recall = (strcmp(op, "recall") == 0);
    if (!lung_need_banks(conn, banks, n_banks, check_recall, &scope_detail)) {
        prospecta_pg_pool_release(ctx->pool, conn);
        free(banks);
        send_lung_unavailable(res, ctx, 200, "scope", scope_detail);
        free(scope_detail);
        return;
    }

    jmin_sb_t recs;
    jmin_sb_init(&recs);
    jmin_sb_append(&recs, "{\"status\":\"ok\",\"records\":[");

    size_t seen_cap = 64, n_seen = 0;
    char **seen_ids = calloc(seen_cap, sizeof(char *));
    size_t cons_cap = 64, n_cons = 0;
    char **cons_banks = calloc(cons_cap, sizeof(char *));
    char **cons_docs = calloc(cons_cap, sizeof(char *));
    size_t rec_cap = 64, n_rec = 0;
    char **rec_banks = calloc(rec_cap, sizeof(char *));
    char **rec_docs = calloc(rec_cap, sizeof(char *));
    bool first_rec = true;
    bool failed = false;

    for (size_t bi = 0; bi < n_banks; bi++) {
        bank_info_t binfo;
        if (!pg_get_bank_info(conn, banks[bi], &binfo)) {
            failed = true;
            send_lung_unavailable(res, ctx, 200, "scope", "unknown bank");
            break;
        }
        int emb_dim = binfo.embedding_dim;
        free_bank_info(&binfo);

        if (is_blank_str(qtext)) {
            continue;
        }

        stage1_hit_t *hits = NULL;
        size_t n_hits = 0;
        char *serr = NULL;
        if (!run_stage1_search(
                conn, ctx->embed_client, banks[bi], emb_dim,
                qtext, NULL, NULL, NULL, false, NULL,
                LUNG_SEARCH_LIMIT * 3, &hits, &n_hits, &serr)) {
            free(serr);
            failed = true;
            send_lung_unavailable(res, ctx, 200, "provider", NULL);
            break;
        }

        /* Best chunk per document_id, up to LUNG_SEARCH_LIMIT */
        lookup_ranked_item_t *best = NULL;
        size_t n_best = 0;
        /* Use document_id deduplication */
        if (n_hits > 0) {
            best = calloc(n_hits, sizeof(lookup_ranked_item_t));
            for (size_t hi = 0; hi < n_hits; hi++) {
                const stage1_hit_t *h = &hits[hi];
                if (h->document_id && h->document_id[0]) {
                    if (n_cons == cons_cap) {
                        cons_cap *= 2u;
                        cons_banks = realloc(cons_banks, cons_cap * sizeof(char *));
                        cons_docs = realloc(cons_docs, cons_cap * sizeof(char *));
                    }
                    cons_banks[n_cons] = dup_str(banks[bi]);
                    cons_docs[n_cons] = dup_str(h->document_id);
                    n_cons++;
                }
                ssize_t found_ix = -1;
                for (size_t k = 0; k < n_best; k++) {
                    if (strcmp(best[k].document_id, h->document_id) == 0) {
                        found_ix = (ssize_t)k;
                        break;
                    }
                }
                if (found_ix >= 0) {
                    if (h->rrf_score > best[found_ix].score) {
                        free(best[found_ix].content);
                        free(best[found_ix].source);
                        free(best[found_ix].created_on);
                        best[found_ix].content = dup_str(h->original_chunk);
                        best[found_ix].source = dup_str(h->source);
                        best[found_ix].created_on = h->created_on ? dup_str(h->created_on) : NULL;
                        best[found_ix].score = h->rrf_score;
                    }
                } else {
                    best[n_best].document_id = dup_str(h->document_id);
                    best[n_best].content = dup_str(h->original_chunk);
                    best[n_best].source = dup_str(h->source);
                    best[n_best].created_on = h->created_on ? dup_str(h->created_on) : NULL;
                    best[n_best].score = h->rrf_score;
                    n_best++;
                }
            }
            qsort(best, n_best, sizeof(lookup_ranked_item_t), cmp_lookup_ranked_desc);
            if (n_best > LUNG_SEARCH_LIMIT) n_best = LUNG_SEARCH_LIMIT;
        }

        for (size_t k = 0; k < n_best; k++) {
            const char *doc_id = best[k].document_id;
            const char *src = best[k].source;
            const char *day = best[k].created_on;
            if (!doc_id || !doc_id[0] || !src || !src[0] || !day || !day[0]) {
                continue;
            }
            bool dup_id = false;
            for (size_t s = 0; s < n_seen; s++) {
                if (strcmp(seen_ids[s], doc_id) == 0) { dup_id = true; break; }
            }
            if (dup_id) continue;
            if (n_seen == seen_cap) {
                seen_cap *= 2u;
                seen_ids = realloc(seen_ids, seen_cap * sizeof(char *));
            }
            seen_ids[n_seen++] = dup_str(doc_id);

            if (n_rec == rec_cap) {
                rec_cap *= 2u;
                rec_banks = realloc(rec_banks, rec_cap * sizeof(char *));
                rec_docs = realloc(rec_docs, rec_cap * sizeof(char *));
            }
            rec_banks[n_rec] = dup_str(banks[bi]);
            rec_docs[n_rec] = dup_str(doc_id);
            n_rec++;

            if (!first_rec) jmin_sb_append_char(&recs, ',');
            jmin_sb_append(&recs, "{\"bank\":");
            jmin_sb_append_json_str(&recs, banks[bi]);
            jmin_sb_append(&recs, ",\"id\":");
            jmin_sb_append_json_str(&recs, doc_id);
            jmin_sb_append(&recs, ",\"text\":");
            jmin_sb_append_json_str(&recs, best[k].content ? best[k].content : "");
            jmin_sb_append(&recs, ",\"source\":");
            jmin_sb_append_json_str(&recs, src);
            jmin_sb_append(&recs, ",\"date\":");
            jmin_sb_append_json_str(&recs, day);
            jmin_sb_append_char(&recs, '}');
            first_rec = false;
        }

        if (best) {
            for (size_t k = 0; k < n_hits; k++) {
                free(best[k].document_id);
                free(best[k].content);
                free(best[k].source);
                free(best[k].created_on);
            }
            free(best);
        }
        free_stage1_hits(hits, n_hits);
    }

    if (!failed) {
        lung_record_best_effort_accounting(
            conn, op,
            (const char *const *)cons_banks, (const char *const *)cons_docs, n_cons,
            (const char *const *)rec_banks, (const char *const *)rec_docs, n_rec
        );
        jmin_sb_append(&recs, "],\"retention\":");
        jmin_sb_append_json_str(&recs, ctx_retention(ctx));
        jmin_sb_append_char(&recs, '}');
        if (recs.oom) {
            jmin_sb_free(&recs);
            send_lung_unavailable(res, ctx, 200, "provider", NULL);
        } else {
            size_t rlen = recs.len;
            char *rjson = jmin_sb_take(&recs);
            prospecta_http_res_set_json_owned(res, 200, rjson, rlen);
        }
    } else {
        jmin_sb_free(&recs);
    }

    prospecta_pg_pool_release(ctx->pool, conn);
    for (size_t i = 0; i < n_seen; i++) free(seen_ids[i]);
    free(seen_ids);
    for (size_t i = 0; i < n_cons; i++) { free(cons_banks[i]); free(cons_docs[i]); }
    free(cons_banks); free(cons_docs);
    for (size_t i = 0; i < n_rec; i++) { free(rec_banks[i]); free(rec_docs[i]); }
    free(rec_banks); free(rec_docs);
    free(banks);
}

static void handle_lung_retain(
    prospecta_http_response_t *res,
    prospecta_ep_lookup_lung_ctx_t *ctx,
    const char *bank,
    const char *text,
    const char *source
) {
    if (!check_bank_id(bank) || is_blank_str(text)) {
        send_lung_unavailable(res, ctx, 200, "malformed", NULL);
        return;
    }
    if (!ctx->retain_fn) {
        send_lung_unavailable(res, ctx, 200, "provider", "retain callback not configured");
        return;
    }
    int status_code = 0;
    char *err_msg = NULL;
    char *doc_id = ctx->retain_fn(ctx->retain_user_data, bank, text, source, &status_code, &err_msg);
    if (!doc_id) {
        const char *reason = (status_code == 400) ? "malformed" : "provider";
        send_lung_unavailable(res, ctx, 200, reason, err_msg);
        free(err_msg);
        return;
    }
    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"status\":\"retained\",\"id\":");
    jmin_sb_append_json_str(&sb, doc_id);
    jmin_sb_append(&sb, ",\"retention\":");
    jmin_sb_append_json_str(&sb, ctx_retention(ctx));
    jmin_sb_append_char(&sb, '}');
    free(doc_id);
    free(err_msg);
    if (sb.oom) {
        jmin_sb_free(&sb);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

static void handle_lung_delete_bank(
    prospecta_http_response_t *res,
    prospecta_ep_lookup_lung_ctx_t *ctx,
    const char *bank
) {
    if (strncmp(bank, LUNG_SCRATCH_PREFIX, strlen(LUNG_SCRATCH_PREFIX)) != 0) {
        send_lung_unavailable(
            res, ctx, 200, "scope",
            "delete_bank is only allowed for lung-scratch-* banks"
        );
        return;
    }
    if (!check_bank_id(bank)) {
        jmin_sb_t ds;
        jmin_sb_init(&ds);
        jmin_sb_append_fmt(&ds, "unknown bank: %s", bank);
        char *d = jmin_sb_take(&ds);
        send_lung_unavailable(res, ctx, 200, "scope", d);
        free(d);
        return;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn) {
        send_lung_unavailable(res, ctx, 200, "timeout", NULL);
        return;
    }

    char *scope_detail = NULL;
    const char *banks[1] = { bank };
    if (!lung_need_banks(conn, banks, 1u, false, &scope_detail)) {
        prospecta_pg_pool_release(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "scope", scope_detail);
        free(scope_detail);
        return;
    }

    /* Drop partial indexes if present (outside transaction), then delete docs & bank in one tx */
    char safe_bank[65];
    size_t blen = strlen(bank);
    for (size_t i = 0; i < blen && i < 64; i++) {
        safe_bank[i] = (bank[i] == '-') ? '_' : bank[i];
    }
    safe_bank[blen < 64 ? blen : 64] = '\0';

    static const char *const stems[3] = { "embedding", "body_tsv", "exact_tsv" };
    static const char *const suffixes[3] = { "idx", "gin", "gin" };
    for (int i = 0; i < 3; i++) {
        char idx_name[128];
        snprintf(idx_name, sizeof(idx_name), "memory_items_%s_%s_chunk_%s", stems[i], safe_bank, suffixes[i]);
        if (strlen(idx_name) <= 63) {
            char drop_sql[192];
            snprintf(drop_sql, sizeof(drop_sql), "DROP INDEX CONCURRENTLY IF EXISTS \"%s\"", idx_name);
            PGresult *dr = PQexec(conn, drop_sql);
            if (dr) PQclear(dr);
        }
    }

    PGresult *br = PQexec(conn, "BEGIN");
    if (!br || PQresultStatus(br) != PGRES_COMMAND_OK) {
        if (br) PQclear(br);
        prospecta_pg_pool_discard(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    PQclear(br);

    const char *bp[1] = { bank };
    PGresult *cnt_res = PQexecParams(conn, "SELECT count(*) FROM documents WHERE bank_id = $1", 1, NULL, bp, NULL, NULL, 0);
    int64_t docs_count = 0;
    if (cnt_res && PQresultStatus(cnt_res) == PGRES_TUPLES_OK && PQntuples(cnt_res) > 0) {
        docs_count = strtoll(PQgetvalue(cnt_res, 0, 0), NULL, 10);
    }
    if (cnt_res) PQclear(cnt_res);

    PGresult *dd = PQexecParams(conn, "DELETE FROM documents WHERE bank_id = $1", 1, NULL, bp, NULL, NULL, 0);
    if (!dd || PQresultStatus(dd) != PGRES_COMMAND_OK) {
        if (dd) PQclear(dd);
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        prospecta_pg_pool_release(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    PQclear(dd);

    PGresult *db = PQexecParams(conn, "DELETE FROM banks WHERE bank_id = $1", 1, NULL, bp, NULL, NULL, 0);
    if (!db || PQresultStatus(db) != PGRES_COMMAND_OK || strtol(PQcmdTuples(db), NULL, 10) == 0) {
        if (db) PQclear(db);
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        prospecta_pg_pool_release(ctx->pool, conn);
        jmin_sb_t ds;
        jmin_sb_init(&ds);
        jmin_sb_append_fmt(&ds, "unknown bank: %s", bank);
        char *d = jmin_sb_take(&ds);
        send_lung_unavailable(res, ctx, 200, "scope", d);
        free(d);
        return;
    }
    PQclear(db);

    PGresult *cm = PQexec(conn, "COMMIT");
    if (!cm || PQresultStatus(cm) != PGRES_COMMAND_OK) {
        if (cm) PQclear(cm);
        prospecta_pg_pool_discard(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    PQclear(cm);
    prospecta_pg_pool_release(ctx->pool, conn);

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"status\":\"deleted\",\"bank\":");
    jmin_sb_append_json_str(&sb, bank);
    jmin_sb_append(&sb, ",\"documents\":");
    jmin_sb_append_json_i64(&sb, docs_count);
    jmin_sb_append(&sb, ",\"retention\":");
    jmin_sb_append_json_str(&sb, ctx_retention(ctx));
    jmin_sb_append_char(&sb, '}');
    if (sb.oom) {
        jmin_sb_free(&sb);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

static void handle_lung_record_feedback(
    prospecta_http_response_t *res,
    prospecta_ep_lookup_lung_ctx_t *ctx,
    const char *bank,
    const char *raw_doc_id,
    const char *signal,
    const jmin_val_t *v_ctx
) {
    if (!check_bank_id(bank)) {
        jmin_sb_t ds;
        jmin_sb_init(&ds);
        jmin_sb_append_fmt(&ds, "unknown bank: %s", bank);
        char *d = jmin_sb_take(&ds);
        send_lung_unavailable(res, ctx, 200, "scope", d);
        free(d);
        return;
    }

    char doc_uuid[37];
    if (!parse_uuid_canonical(raw_doc_id, doc_uuid)) {
        jmin_sb_t ds;
        jmin_sb_init(&ds);
        jmin_sb_append_fmt(&ds, "invalid document_id: %s", raw_doc_id);
        char *d = jmin_sb_take(&ds);
        send_lung_unavailable(res, ctx, 200, "malformed", d);
        free(d);
        return;
    }

    int d_cons = 0, d_rec = 0, d_used = 0, d_harm = 0;
    const char *next_status = NULL;
    if (!lung_signal_effects(signal, &d_cons, &d_rec, &d_used, &d_harm, &next_status)) {
        jmin_sb_t ds;
        jmin_sb_init(&ds);
        jmin_sb_append_fmt(&ds, "invalid signal: %s", signal);
        char *d = jmin_sb_take(&ds);
        send_lung_unavailable(res, ctx, 200, "malformed", d);
        free(d);
        return;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn) {
        send_lung_unavailable(res, ctx, 200, "timeout", NULL);
        return;
    }

    char *scope_detail = NULL;
    const char *banks[1] = { bank };
    if (!lung_need_banks(conn, banks, 1u, false, &scope_detail)) {
        prospecta_pg_pool_release(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "scope", scope_detail);
        free(scope_detail);
        return;
    }

    char *ctx_json = v_ctx ? jmin_serialize(v_ctx) : dup_str("{}");
    if (!ctx_json) {
        prospecta_pg_pool_release(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }

    PGresult *br = PQexec(conn, "BEGIN");
    if (!br || PQresultStatus(br) != PGRES_COMMAND_OK) {
        if (br) PQclear(br);
        free(ctx_json);
        prospecta_pg_pool_discard(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    PQclear(br);

    const char *chk_p[2] = { bank, doc_uuid };
    PGresult *chk = PQexecParams(
        conn,
        "SELECT 1 FROM documents WHERE bank_id = $1 AND id = $2::uuid",
        2, NULL, chk_p, NULL, NULL, 0
    );
    if (!chk || PQresultStatus(chk) != PGRES_TUPLES_OK || PQntuples(chk) == 0) {
        if (chk) PQclear(chk);
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        prospecta_pg_pool_release(ctx->pool, conn);
        free(ctx_json);
        jmin_sb_t ds;
        jmin_sb_init(&ds);
        jmin_sb_append_fmt(&ds, "unknown document: %s", doc_uuid);
        char *d = jmin_sb_take(&ds);
        send_lung_unavailable(res, ctx, 200, "scope", d);
        free(d);
        return;
    }
    PQclear(chk);

    const char *fb_p[4] = { bank, doc_uuid, signal, ctx_json };
    PGresult *fb = PQexecParams(
        conn,
        "INSERT INTO recall_feedback (bank_id, document_id, signal, context) "
        "VALUES ($1, $2::uuid, $3, $4::jsonb) "
        "RETURNING id, to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"')",
        4, NULL, fb_p, NULL, NULL, 0
    );
    if (!fb || PQresultStatus(fb) != PGRES_TUPLES_OK || PQntuples(fb) == 0) {
        if (fb) PQclear(fb);
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        prospecta_pg_pool_release(ctx->pool, conn);
        free(ctx_json);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    int64_t fb_id = strtoll(PQgetvalue(fb, 0, 0), NULL, 10);
    char *fb_at = PQgetisnull(fb, 0, 1) ? NULL : dup_str(PQgetvalue(fb, 0, 1));
    PQclear(fb);
    free(ctx_json);

    char b1[16], b2[16], b3[16], b4[16];
    snprintf(b1, sizeof(b1), "%d", d_cons);
    snprintf(b2, sizeof(b2), "%d", d_rec);
    snprintf(b3, sizeof(b3), "%d", d_used);
    snprintf(b4, sizeof(b4), "%d", d_harm);
    const char *up_p[7] = { bank, doc_uuid, b1, b2, b3, b4, next_status };
    PGresult *up = PQexecParams(
        conn,
        "INSERT INTO note_accounting (bank_id, document_id, considered, recalled, used, harmful, verification_status, last_feedback_at) "
        "VALUES ($1, $2::uuid, $3::int, $4::int, $5::int, $6::int, COALESCE($7::text, 'unverified'), now()) "
        "ON CONFLICT (bank_id, document_id) DO UPDATE SET "
        "  considered = note_accounting.considered + EXCLUDED.considered, "
        "  recalled = note_accounting.recalled + EXCLUDED.recalled, "
        "  used = note_accounting.used + EXCLUDED.used, "
        "  harmful = note_accounting.harmful + EXCLUDED.harmful, "
        "  verification_status = CASE WHEN $7::text IS NOT NULL THEN $7::text ELSE note_accounting.verification_status END, "
        "  last_feedback_at = now() "
        "RETURNING bank_id, document_id::text, considered, recalled, used, harmful, verification_status, "
        "  to_char(last_feedback_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"')",
        7, NULL, up_p, NULL, NULL, 0
    );
    if (!up || PQresultStatus(up) != PGRES_TUPLES_OK || PQntuples(up) == 0) {
        free(fb_at);
        if (up) PQclear(up);
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        prospecta_pg_pool_release(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }

    PGresult *cm = PQexec(conn, "COMMIT");
    if (!cm || PQresultStatus(cm) != PGRES_COMMAND_OK) {
        if (cm) PQclear(cm);
        free(fb_at);
        PQclear(up);
        prospecta_pg_pool_discard(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    PQclear(cm);
    prospecta_pg_pool_release(ctx->pool, conn);

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"status\":\"ok\",\"accounting\":{\"feedback_id\":");
    jmin_sb_append_json_i64(&sb, fb_id);
    jmin_sb_append(&sb, ",\"feedback_at\":");
    jmin_sb_append_json_str_or_null(&sb, fb_at);
    jmin_sb_append(&sb, ",\"bank_id\":");
    jmin_sb_append_json_str(&sb, PQgetvalue(up, 0, 0));
    jmin_sb_append(&sb, ",\"document_id\":");
    jmin_sb_append_json_str(&sb, PQgetvalue(up, 0, 1));
    jmin_sb_append(&sb, ",\"considered\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(up, 0, 2), NULL, 10));
    jmin_sb_append(&sb, ",\"recalled\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(up, 0, 3), NULL, 10));
    jmin_sb_append(&sb, ",\"used\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(up, 0, 4), NULL, 10));
    jmin_sb_append(&sb, ",\"harmful\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(up, 0, 5), NULL, 10));
    jmin_sb_append(&sb, ",\"verification_status\":");
    jmin_sb_append_json_str(&sb, PQgetvalue(up, 0, 6));
    jmin_sb_append(&sb, ",\"last_feedback_at\":");
    jmin_sb_append_json_str_or_null(&sb, PQgetisnull(up, 0, 7) ? NULL : PQgetvalue(up, 0, 7));
    jmin_sb_append(&sb, "},\"retention\":");
    jmin_sb_append_json_str(&sb, ctx_retention(ctx));
    jmin_sb_append_char(&sb, '}');

    free(fb_at);
    PQclear(up);

    if (sb.oom) {
        jmin_sb_free(&sb);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

static void handle_lung_accounting(
    prospecta_http_response_t *res,
    prospecta_ep_lookup_lung_ctx_t *ctx,
    const jmin_val_t *v_banks_arr,
    const char *single_bank,
    int64_t limit
) {
    size_t n_banks = 0;
    const char **banks = NULL;
    if (v_banks_arr) {
        n_banks = jmin_arr_len(v_banks_arr);
        if (n_banks > 0) {
            banks = calloc(n_banks, sizeof(char *));
            for (size_t i = 0; i < n_banks; i++) {
                banks[i] = jmin_as_str(jmin_arr_get(v_banks_arr, i), NULL);
            }
        }
    } else if (single_bank) {
        n_banks = 1;
        banks = calloc(1, sizeof(char *));
        banks[0] = single_bank;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn) {
        free(banks);
        send_lung_unavailable(res, ctx, 200, "timeout", NULL);
        return;
    }

    if (n_banks > 0) {
        char *scope_detail = NULL;
        if (!lung_need_banks(conn, banks, n_banks, false, &scope_detail)) {
            prospecta_pg_pool_release(ctx->pool, conn);
            free(banks);
            send_lung_unavailable(res, ctx, 200, "scope", scope_detail);
            free(scope_detail);
            return;
        }
    }

    uint32_t harm_min = 1u, rec_min = 3u;
    if (prospecta_core_init() == 0) {
        uint32_t hm = prospecta_dream_review_harmful_min();
        uint32_t rm = prospecta_dream_review_recalled_without_use_min();
        if (hm > 0) harm_min = hm;
        if (rm > 0) rec_min = rm;
    }

    jmin_sb_t bank_arr_sb;
    jmin_sb_init(&bank_arr_sb);
    bool has_bank_filter = (v_banks_arr != NULL || single_bank != NULL);
    if (has_bank_filter) {
        jmin_sb_append_char(&bank_arr_sb, '{');
        for (size_t i = 0; i < n_banks; i++) {
            if (i > 0) jmin_sb_append_char(&bank_arr_sb, ',');
            jmin_sb_append_char(&bank_arr_sb, '"');
            jmin_sb_append(&bank_arr_sb, banks[i]);
            jmin_sb_append_char(&bank_arr_sb, '"');
        }
        jmin_sb_append_char(&bank_arr_sb, '}');
    }

    PGresult *agg = NULL;
    if (has_bank_filter) {
        const char *p[1] = { bank_arr_sb.data };
        agg = PQexecParams(
            conn,
            "SELECT COUNT(*)::bigint, COALESCE(SUM(considered),0)::bigint, COALESCE(SUM(recalled),0)::bigint,"
            "       COALESCE(SUM(used),0)::bigint, COALESCE(SUM(harmful),0)::bigint,"
            "       COUNT(*) FILTER (WHERE verification_status = 'unverified')::bigint,"
            "       COUNT(*) FILTER (WHERE verification_status = 'verified')::bigint,"
            "       COUNT(*) FILTER (WHERE verification_status = 'harmful')::bigint,"
            "       COUNT(*) FILTER (WHERE verification_status = 'superseded')::bigint "
            "FROM note_accounting WHERE bank_id = ANY($1::text[])",
            1, NULL, p, NULL, NULL, 0
        );
    } else {
        agg = PQexec(
            conn,
            "SELECT COUNT(*)::bigint, COALESCE(SUM(considered),0)::bigint, COALESCE(SUM(recalled),0)::bigint,"
            "       COALESCE(SUM(used),0)::bigint, COALESCE(SUM(harmful),0)::bigint,"
            "       COUNT(*) FILTER (WHERE verification_status = 'unverified')::bigint,"
            "       COUNT(*) FILTER (WHERE verification_status = 'verified')::bigint,"
            "       COUNT(*) FILTER (WHERE verification_status = 'harmful')::bigint,"
            "       COUNT(*) FILTER (WHERE verification_status = 'superseded')::bigint "
            "FROM note_accounting"
        );
    }
    if (!agg || PQresultStatus(agg) != PGRES_TUPLES_OK || PQntuples(agg) == 0) {
        if (agg) PQclear(agg);
        jmin_sb_free(&bank_arr_sb);
        prospecta_pg_pool_release(ctx->pool, conn);
        free(banks);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }

    char hm_buf[16], rm_buf[16], lim_buf[16];
    snprintf(hm_buf, sizeof(hm_buf), "%u", harm_min);
    snprintf(rm_buf, sizeof(rm_buf), "%u", rec_min);
    snprintf(lim_buf, sizeof(lim_buf), "%lld", (long long)limit);

    PGresult *cands = NULL;
    if (has_bank_filter) {
        const char *p[4] = { bank_arr_sb.data, hm_buf, rm_buf, lim_buf };
        cands = PQexecParams(
            conn,
            "SELECT na.bank_id, na.document_id::text, COALESCE(d.source, ''), na.considered, na.recalled, na.used, na.harmful,"
            "       na.verification_status, to_char(na.last_feedback_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"') "
            "FROM note_accounting na JOIN documents d ON d.id = na.document_id "
            "WHERE na.bank_id = ANY($1::text[]) "
            "  AND (na.harmful >= $2::int OR na.verification_status = 'harmful' "
            "       OR (na.recalled >= $3::int AND na.used = 0 AND na.verification_status = 'unverified')) "
            "ORDER BY na.harmful DESC, na.recalled DESC, na.bank_id, na.document_id LIMIT $4::int",
            4, NULL, p, NULL, NULL, 0
        );
    } else {
        const char *p[3] = { hm_buf, rm_buf, lim_buf };
        cands = PQexecParams(
            conn,
            "SELECT na.bank_id, na.document_id::text, COALESCE(d.source, ''), na.considered, na.recalled, na.used, na.harmful,"
            "       na.verification_status, to_char(na.last_feedback_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"') "
            "FROM note_accounting na JOIN documents d ON d.id = na.document_id "
            "WHERE (na.harmful >= $1::int OR na.verification_status = 'harmful' "
            "       OR (na.recalled >= $2::int AND na.used = 0 AND na.verification_status = 'unverified')) "
            "ORDER BY na.harmful DESC, na.recalled DESC, na.bank_id, na.document_id LIMIT $3::int",
            3, NULL, p, NULL, NULL, 0
        );
    }
    jmin_sb_free(&bank_arr_sb);

    if (!cands || PQresultStatus(cands) != PGRES_TUPLES_OK) {
        if (cands) PQclear(cands);
        PQclear(agg);
        prospecta_pg_pool_release(ctx->pool, conn);
        free(banks);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"status\":\"ok\",\"accounting\":{\"notes_tracked\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg, 0, 0), NULL, 10));
    jmin_sb_append(&sb, ",\"considered\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg, 0, 1), NULL, 10));
    jmin_sb_append(&sb, ",\"recalled\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg, 0, 2), NULL, 10));
    jmin_sb_append(&sb, ",\"used\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg, 0, 3), NULL, 10));
    jmin_sb_append(&sb, ",\"harmful\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg, 0, 4), NULL, 10));
    jmin_sb_append(&sb, ",\"by_status\":{\"unverified\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg, 0, 5), NULL, 10));
    jmin_sb_append(&sb, ",\"verified\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg, 0, 6), NULL, 10));
    jmin_sb_append(&sb, ",\"harmful\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg, 0, 7), NULL, 10));
    jmin_sb_append(&sb, ",\"superseded\":");
    jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(agg, 0, 8), NULL, 10));
    jmin_sb_append(&sb, "},\"review_candidates\":[");

    int nrows = PQntuples(cands);
    for (int i = 0; i < nrows; i++) {
        if (i > 0) jmin_sb_append_char(&sb, ',');
        int64_t cons = strtoll(PQgetvalue(cands, i, 3), NULL, 10);
        int64_t rec = strtoll(PQgetvalue(cands, i, 4), NULL, 10);
        int64_t used = strtoll(PQgetvalue(cands, i, 5), NULL, 10);
        int64_t harm = strtoll(PQgetvalue(cands, i, 6), NULL, 10);
        const char *vst = PQgetvalue(cands, i, 7);

        jmin_sb_append(&sb, "{\"bank_id\":");
        jmin_sb_append_json_str(&sb, PQgetvalue(cands, i, 0));
        jmin_sb_append(&sb, ",\"document_id\":");
        jmin_sb_append_json_str(&sb, PQgetvalue(cands, i, 1));
        jmin_sb_append(&sb, ",\"source\":");
        jmin_sb_append_json_str(&sb, PQgetvalue(cands, i, 2));
        jmin_sb_append(&sb, ",\"considered\":");
        jmin_sb_append_json_i64(&sb, cons);
        jmin_sb_append(&sb, ",\"recalled\":");
        jmin_sb_append_json_i64(&sb, rec);
        jmin_sb_append(&sb, ",\"used\":");
        jmin_sb_append_json_i64(&sb, used);
        jmin_sb_append(&sb, ",\"harmful\":");
        jmin_sb_append_json_i64(&sb, harm);
        jmin_sb_append(&sb, ",\"verification_status\":");
        jmin_sb_append_json_str(&sb, vst);
        jmin_sb_append(&sb, ",\"last_feedback_at\":");
        jmin_sb_append_json_str_or_null(&sb, PQgetisnull(cands, i, 8) ? NULL : PQgetvalue(cands, i, 8));
        jmin_sb_append(&sb, ",\"reasons\":[");
        bool rfirst = true;
        if (harm >= (int64_t)harm_min || strcmp(vst, "harmful") == 0) {
            jmin_sb_append(&sb, "\"harmful_feedback\"");
            rfirst = false;
        }
        if (rec >= (int64_t)rec_min && used == 0 && strcmp(vst, "unverified") == 0) {
            if (!rfirst) jmin_sb_append_char(&sb, ',');
            jmin_sb_append(&sb, "\"recalled_without_use\"");
        }
        jmin_sb_append(&sb, "]}");
    }

    jmin_sb_append(&sb, "]},\"retention\":");
    jmin_sb_append_json_str(&sb, ctx_retention(ctx));
    jmin_sb_append_char(&sb, '}');

    PQclear(cands);
    PQclear(agg);
    prospecta_pg_pool_release(ctx->pool, conn);
    free(banks);

    if (sb.oom) {
        jmin_sb_free(&sb);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

/* =========================================================================
 * Versioned Docs ops on /lung-memory/1 (doc_get, doc_put, doc_list, doc_history)
 * ========================================================================= */

static void handle_lung_doc_get(
    prospecta_http_response_t *res,
    prospecta_ep_lookup_lung_ctx_t *ctx,
    const char *bank,
    const char *source,
    bool has_rev,
    int64_t rev,
    bool has_offset,
    int64_t offset,
    bool has_limit,
    int64_t limit,
    bool lung_wire
) {
    if (!check_bank_id(bank)) {
        jmin_sb_t ds;
        jmin_sb_init(&ds);
        jmin_sb_append_fmt(&ds, "unknown bank: %s", bank);
        char *d = jmin_sb_take(&ds);
        send_lung_unavailable(res, ctx, 200, "scope", d);
        free(d);
        return;
    }
    if (is_blank_str(source)) {
        send_lung_unavailable(res, ctx, 200, "malformed", "source must be a non-empty string");
        return;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn) {
        send_lung_unavailable(res, ctx, 200, "timeout", NULL);
        return;
    }

    char *scope_detail = NULL;
    const char *banks[1] = { bank };
    if (!lung_need_banks(conn, banks, 1u, false, &scope_detail)) {
        prospecta_pg_pool_release(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "scope", scope_detail);
        free(scope_detail);
        return;
    }

    const char *hp[2] = { bank, source };
    PGresult *hr = PQexecParams(
        conn,
        "SELECT h.document_id::text, h.head_rev, h.content_hash, h.size_bytes, "
        "       COALESCE(h.metadata::text, '{}'), COALESCE(array_to_json(h.tags)::text, '[]'), "
        "       to_char(h.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"'), "
        "       to_char(h.updated_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"'), "
        "       d.original_text, d.versioned "
        "FROM doc_heads h JOIN documents d ON d.id = h.document_id "
        "WHERE h.bank_id = $1 AND h.source = $2",
        2, NULL, hp, NULL, NULL, 0
    );
    if (!hr || PQresultStatus(hr) != PGRES_TUPLES_OK) {
        if (hr) PQclear(hr);
        prospecta_pg_pool_release(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    if (PQntuples(hr) == 0) {
        PQclear(hr);
        prospecta_pg_pool_release(ctx->pool, conn);
        if (lung_wire) {
            jmin_sb_t sb;
            jmin_sb_init(&sb);
            jmin_sb_append(&sb, "{\"status\":\"not_found\",\"retention\":");
            jmin_sb_append_json_str(&sb, ctx_retention(ctx));
            jmin_sb_append_char(&sb, '}');
            size_t len = sb.len;
            char *json = jmin_sb_take(&sb);
            prospecta_http_res_set_json_owned(res, 200, json, len);
        } else {
            send_lung_unavailable(res, ctx, 200, "scope", "document not found");
        }
        return;
    }

    char *doc_id = dup_str(PQgetvalue(hr, 0, 0));
    int64_t head_rev = strtoll(PQgetvalue(hr, 0, 1), NULL, 10);
    char *head_hash = dup_str(PQgetvalue(hr, 0, 2));
    int64_t head_size = strtoll(PQgetvalue(hr, 0, 3), NULL, 10);
    char *head_meta = dup_str(PQgetvalue(hr, 0, 4));
    char *head_tags = dup_str(PQgetvalue(hr, 0, 5));
    char *created_at = PQgetisnull(hr, 0, 6) ? NULL : dup_str(PQgetvalue(hr, 0, 6));
    char *updated_at = PQgetisnull(hr, 0, 7) ? NULL : dup_str(PQgetvalue(hr, 0, 7));
    char *head_text = dup_str(PQgetvalue(hr, 0, 8));
    bool versioned = (strcmp(PQgetvalue(hr, 0, 9), "t") == 0);
    PQclear(hr);

    int64_t target_rev = has_rev ? rev : head_rev;
    if (target_rev > head_rev) {
        prospecta_pg_pool_release(ctx->pool, conn);
        free(doc_id); free(head_hash); free(head_meta); free(head_tags);
        free(created_at); free(updated_at); free(head_text);
        if (lung_wire) {
            jmin_sb_t sb;
            jmin_sb_init(&sb);
            jmin_sb_append(&sb, "{\"status\":\"not_found\",\"retention\":");
            jmin_sb_append_json_str(&sb, ctx_retention(ctx));
            jmin_sb_append_char(&sb, '}');
            size_t len = sb.len;
            char *json = jmin_sb_take(&sb);
            prospecta_http_res_set_json_owned(res, 200, json, len);
        } else {
            send_lung_unavailable(res, ctx, 200, "scope", "revision not found");
        }
        return;
    }

    char *out_text = NULL;
    char *out_hash = NULL;
    int64_t out_size = head_size;
    char *out_meta = NULL;
    char *out_created = NULL;

    if (target_rev == head_rev) {
        char actual_sha[65];
        sha256_hex(head_text, strlen(head_text), actual_sha);
        if (strcmp(actual_sha, head_hash) != 0) {
            prospecta_pg_pool_release(ctx->pool, conn);
            free(doc_id); free(head_hash); free(head_meta); free(head_tags);
            free(created_at); free(updated_at); free(head_text);
            send_lung_unavailable(res, ctx, 200, "provider", "integrity check failed");
            return;
        }
        out_text = head_text;
        out_hash = head_hash;
        out_meta = head_meta;
        out_created = created_at;
    } else {
        char trev_buf[32], hrev_buf[32];
        snprintf(trev_buf, sizeof(trev_buf), "%lld", (long long)target_rev);
        snprintf(hrev_buf, sizeof(hrev_buf), "%lld", (long long)head_rev);
        const char *rp[4] = { bank, source, trev_buf, hrev_buf };
        PGresult *rr = PQexecParams(
            conn,
            "SELECT rev, content_sha256, size_bytes, reverse_delta, COALESCE(metadata::text, '{}'), "
            "       to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"') "
            "FROM document_revisions "
            "WHERE bank_id = $1 AND source = $2 AND rev >= $3::int AND rev < $4::int "
            "ORDER BY rev DESC",
            4, NULL, rp, NULL, NULL, 0
        );
        if (!rr || PQresultStatus(rr) != PGRES_TUPLES_OK) {
            if (rr) PQclear(rr);
            prospecta_pg_pool_release(ctx->pool, conn);
            free(doc_id); free(head_hash); free(head_meta); free(head_tags);
            free(created_at); free(updated_at); free(head_text);
            send_lung_unavailable(res, ctx, 200, "provider", NULL);
            return;
        }

        int nrevs = PQntuples(rr);
        if ((int64_t)nrevs != (head_rev - target_rev)) {
            PQclear(rr);
            prospecta_pg_pool_release(ctx->pool, conn);
            free(doc_id); free(head_hash); free(head_meta); free(head_tags);
            free(created_at); free(updated_at); free(head_text);
            if (lung_wire) {
                jmin_sb_t sb;
                jmin_sb_init(&sb);
                jmin_sb_append(&sb, "{\"status\":\"not_found\",\"retention\":");
                jmin_sb_append_json_str(&sb, ctx_retention(ctx));
                jmin_sb_append_char(&sb, '}');
                size_t len = sb.len;
                char *json = jmin_sb_take(&sb);
                prospecta_http_res_set_json_owned(res, 200, json, len);
            } else {
                send_lung_unavailable(res, ctx, 200, "scope", "revision history incomplete");
            }
            return;
        }

        char *cur_text = head_text;
        for (int i = 0; i < nrevs; i++) {
            const char *delta_json = PQgetvalue(rr, i, 3);
            if (prospecta_core_init() != 0) {
                free(cur_text);
                PQclear(rr);
                prospecta_pg_pool_release(ctx->pool, conn);
                free(doc_id); free(head_hash); free(head_meta); free(head_tags);
                free(created_at); free(updated_at);
                send_lung_unavailable(res, ctx, 200, "provider", "core init failed");
                return;
            }
            char *resp_json = prospecta_doc_apply_reverse_delta(cur_text, delta_json);
            free(cur_text);
            if (!resp_json) {
                PQclear(rr);
                prospecta_pg_pool_release(ctx->pool, conn);
                free(doc_id); free(head_hash); free(head_meta); free(head_tags);
                free(created_at); free(updated_at);
                send_lung_unavailable(res, ctx, 200, "provider", "reverse delta failed");
                return;
            }
            jmin_val_t *dom = jmin_parse_cstr(resp_json, NULL);
            prospecta_core_free(resp_json);
            bool ok = false;
            jmin_as_bool(jmin_obj_get(dom, "ok"), &ok);
            const char *next_text = ok ? jmin_as_str(jmin_obj_get(dom, "text"), NULL) : NULL;
            if (!ok || !next_text) {
                jmin_free(dom);
                PQclear(rr);
                prospecta_pg_pool_release(ctx->pool, conn);
                free(doc_id); free(head_hash); free(head_meta); free(head_tags);
                free(created_at); free(updated_at);
                send_lung_unavailable(res, ctx, 200, "provider", "reverse delta decode failed");
                return;
            }
            cur_text = dup_str(next_text);
            jmin_free(dom);

            if (i == nrevs - 1) {
                out_hash = dup_str(PQgetvalue(rr, i, 1));
                out_size = strtoll(PQgetvalue(rr, i, 2), NULL, 10);
                out_meta = dup_str(PQgetvalue(rr, i, 4));
                out_created = PQgetisnull(rr, i, 5) ? NULL : dup_str(PQgetvalue(rr, i, 5));
            }
        }
        PQclear(rr);
        free(head_hash);
        free(head_meta);
        free(created_at);
        out_text = cur_text;

        char actual_sha[65];
        sha256_hex(out_text, strlen(out_text), actual_sha);
        if (!out_hash || strcmp(actual_sha, out_hash) != 0) {
            prospecta_pg_pool_release(ctx->pool, conn);
            free(doc_id); free(out_hash); free(out_meta); free(head_tags);
            free(out_created); free(updated_at); free(out_text);
            send_lung_unavailable(res, ctx, 200, "provider", "integrity check failed");
            return;
        }
    }

    prospecta_pg_pool_release(ctx->pool, conn);

    /* Delegate 1-indexed line-range slicing & line accounting to Lean core (zero C/Python duplication). */
    char *sliced_text = NULL;
    int64_t total_lines = 0;
    int64_t line_offset = has_offset ? offset : 1;
    int64_t lines_returned = 0;
    bool truncated = false;
    {
        jmin_sb_t sreq;
        jmin_sb_init(&sreq);
        jmin_sb_append(&sreq, "{\"text\":");
        jmin_sb_append_json_str(&sreq, out_text ? out_text : "");
        if (has_offset) {
            jmin_sb_append(&sreq, ",\"offset\":");
            jmin_sb_append_json_i64(&sreq, offset);
        }
        if (has_limit) {
            jmin_sb_append(&sreq, ",\"limit\":");
            jmin_sb_append_json_i64(&sreq, limit);
        }
        jmin_sb_append_char(&sreq, '}');
        char *sreq_json = jmin_sb_take(&sreq);
        if (!sreq_json || prospecta_core_init() != 0) {
            free(sreq_json);
            free(doc_id); free(out_hash); free(out_meta); free(head_tags);
            free(out_created); free(updated_at); free(out_text);
            send_lung_unavailable(res, ctx, 200, "provider", "core init failed");
            return;
        }
        char *sresp_json = prospecta_doc_slice_lines(sreq_json);
        free(sreq_json);
        if (!sresp_json) {
            free(doc_id); free(out_hash); free(out_meta); free(head_tags);
            free(out_created); free(updated_at); free(out_text);
            send_lung_unavailable(res, ctx, 200, "provider", "line slice failed");
            return;
        }
        jmin_val_t *sdom = jmin_parse_cstr(sresp_json, NULL);
        prospecta_core_free(sresp_json);
        bool sok = false;
        jmin_as_bool(jmin_obj_get(sdom, "ok"), &sok);
        const char *scont = sok ? jmin_as_str(jmin_obj_get(sdom, "content"), NULL) : NULL;
        if (!sok || !scont) {
            const char *serr = jmin_as_str(jmin_obj_get(sdom, "error"), NULL);
            char *err_dup = dup_str(serr ? serr : "line slice error");
            jmin_free(sdom);
            free(doc_id); free(out_hash); free(out_meta); free(head_tags);
            free(out_created); free(updated_at); free(out_text);
            send_lung_unavailable(res, ctx, 200, "malformed", err_dup);
            free(err_dup);
            return;
        }
        sliced_text = dup_str(scont);
        (void)jmin_as_i64(jmin_obj_get(sdom, "total_lines"), &total_lines);
        (void)jmin_as_i64(jmin_obj_get(sdom, "line_offset"), &line_offset);
        (void)jmin_as_i64(jmin_obj_get(sdom, "lines_returned"), &lines_returned);
        (void)jmin_as_bool(jmin_obj_get(sdom, "truncated"), &truncated);
        jmin_free(sdom);
    }
    free(out_text);
    out_text = sliced_text;

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"status\":\"ok\",\"doc\":{\"bank_id\":");
    jmin_sb_append_json_str(&sb, bank);
    jmin_sb_append(&sb, ",\"bank\":");
    jmin_sb_append_json_str(&sb, bank);
    jmin_sb_append(&sb, ",\"source\":");
    jmin_sb_append_json_str(&sb, source);
    jmin_sb_append(&sb, ",\"path\":");
    jmin_sb_append_json_str(&sb, source);
    jmin_sb_append(&sb, ",\"document_id\":");
    jmin_sb_append_json_str(&sb, doc_id);
    jmin_sb_append(&sb, ",\"rev\":");
    jmin_sb_append_json_i64(&sb, target_rev);
    jmin_sb_append(&sb, ",\"version\":");
    jmin_sb_append_json_i64(&sb, target_rev);
    jmin_sb_append(&sb, ",\"head_rev\":");
    jmin_sb_append_json_i64(&sb, head_rev);
    jmin_sb_append(&sb, ",\"content\":");
    jmin_sb_append_json_str(&sb, out_text ? out_text : "");
    jmin_sb_append(&sb, ",\"content_hash\":");
    jmin_sb_append_json_str(&sb, out_hash ? out_hash : "");
    jmin_sb_append(&sb, ",\"size_bytes\":");
    jmin_sb_append_json_i64(&sb, out_size);
    jmin_sb_append(&sb, ",\"total_lines\":");
    jmin_sb_append_json_i64(&sb, total_lines);
    jmin_sb_append(&sb, ",\"line_offset\":");
    jmin_sb_append_json_i64(&sb, line_offset);
    jmin_sb_append(&sb, ",\"lines_returned\":");
    jmin_sb_append_json_i64(&sb, lines_returned);
    jmin_sb_append(&sb, ",\"truncated\":");
    jmin_sb_append_json_bool(&sb, truncated);
    jmin_sb_append(&sb, ",\"metadata\":");
    jmin_sb_append(&sb, (out_meta && out_meta[0]) ? out_meta : "{}");
    jmin_sb_append(&sb, ",\"tags\":");
    jmin_sb_append(&sb, (head_tags && head_tags[0]) ? head_tags : "[]");
    jmin_sb_append(&sb, ",\"created_at\":");
    jmin_sb_append_json_str_or_null(&sb, out_created);
    jmin_sb_append(&sb, ",\"updated_at\":");
    jmin_sb_append_json_str_or_null(&sb, updated_at ? updated_at : out_created);
    jmin_sb_append(&sb, ",\"versioned\":");
    jmin_sb_append_json_bool(&sb, versioned);
    jmin_sb_append(&sb, "},\"retention\":");
    jmin_sb_append_json_str(&sb, ctx_retention(ctx));
    jmin_sb_append_char(&sb, '}');

    free(doc_id);
    free(out_hash);
    free(out_meta);
    free(head_tags);
    free(out_created);
    free(updated_at);
    free(out_text);

    if (sb.oom) {
        jmin_sb_free(&sb);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

static void handle_lung_doc_put(
    prospecta_http_response_t *res,
    prospecta_ep_lookup_lung_ctx_t *ctx,
    const char *bank,
    const char *source,
    const char *content,
    bool has_expected_rev,
    int64_t expected_rev,
    const jmin_val_t *v_meta,
    const jmin_val_t *v_tags,
    const char *author,
    const char *message,
    bool lung_wire
) {
    if (!check_bank_id(bank)) {
        jmin_sb_t ds;
        jmin_sb_init(&ds);
        jmin_sb_append_fmt(&ds, "unknown bank: %s", bank);
        char *d = jmin_sb_take(&ds);
        send_lung_unavailable(res, ctx, 200, "scope", d);
        free(d);
        return;
    }
    if (is_blank_str(source)) {
        send_lung_unavailable(res, ctx, 200, "malformed", "source must be a non-empty string");
        return;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn) {
        send_lung_unavailable(res, ctx, 200, "timeout", NULL);
        return;
    }

    char *scope_detail = NULL;
    const char *banks[1] = { bank };
    if (!lung_need_banks(conn, banks, 1u, false, &scope_detail)) {
        prospecta_pg_pool_release(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "scope", scope_detail);
        free(scope_detail);
        return;
    }

    size_t content_len = strlen(content);
    char content_hash[65];
    sha256_hex(content, content_len, content_hash);
    char size_buf[32];
    snprintf(size_buf, sizeof(size_buf), "%zu", content_len);

    char *meta_json = v_meta ? jmin_serialize(v_meta) : dup_str("{}");
    jmin_sb_t tags_sb;
    jmin_sb_init(&tags_sb);
    if (v_tags) {
        append_pg_text_array_literal(&tags_sb, v_tags);
    } else {
        jmin_sb_append(&tags_sb, "{}");
    }
    char *tags_pg = jmin_sb_take(&tags_sb);

    PGresult *br = PQexec(conn, "BEGIN");
    if (!br || PQresultStatus(br) != PGRES_COMMAND_OK) {
        if (br) PQclear(br);
        free(meta_json);
        free(tags_pg);
        prospecta_pg_pool_discard(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    PQclear(br);

    jmin_sb_t lock_key;
    jmin_sb_init(&lock_key);
    jmin_sb_append_fmt(&lock_key, "doc_put:%s:%s", bank, source);
    char *lk = jmin_sb_take(&lock_key);
    const char *lp[1] = { lk };
    PGresult *lr = PQexecParams(conn, "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", 1, NULL, lp, NULL, NULL, 0);
    if (lr) PQclear(lr);
    free(lk);

    const char *hp[2] = { bank, source };
    PGresult *hr = PQexecParams(
        conn,
        "SELECT h.document_id::text, h.head_rev, h.content_hash, d.original_text "
        "FROM doc_heads h JOIN documents d ON d.id = h.document_id "
        "WHERE h.bank_id = $1 AND h.source = $2",
        2, NULL, hp, NULL, NULL, 0
    );
    if (!hr || PQresultStatus(hr) != PGRES_TUPLES_OK) {
        if (hr) PQclear(hr);
        PGresult *rb = PQexec(conn, "ROLLBACK");
        if (rb) PQclear(rb);
        free(meta_json);
        free(tags_pg);
        prospecta_pg_pool_release(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }

    char *doc_id = NULL;
    int64_t out_rev = 1;
    const char *put_status = "created";

    if (PQntuples(hr) == 0) {
        PQclear(hr);
        if (has_expected_rev && expected_rev != 0) {
            PGresult *rb = PQexec(conn, "ROLLBACK");
            if (rb) PQclear(rb);
            free(meta_json);
            free(tags_pg);
            prospecta_pg_pool_release(ctx->pool, conn);

            jmin_sb_t csb;
            jmin_sb_init(&csb);
            if (lung_wire) {
                jmin_sb_append(&csb, "{\"status\":\"unavailable\",\"reason\":\"conflict\",\"detail\":\"revision conflict\",\"bank_id\":");
            } else {
                jmin_sb_append(&csb, "{\"status\":\"conflict\",\"detail\":\"revision conflict\",\"bank_id\":");
            }
            jmin_sb_append_json_str(&csb, bank);
            jmin_sb_append(&csb, ",\"bank\":");
            jmin_sb_append_json_str(&csb, bank);
            jmin_sb_append(&csb, ",\"source\":");
            jmin_sb_append_json_str(&csb, source);
            jmin_sb_append(&csb, ",\"path\":");
            jmin_sb_append_json_str(&csb, source);
            jmin_sb_append(&csb, ",\"expected_rev\":");
            jmin_sb_append_json_i64(&csb, expected_rev);
            jmin_sb_append(&csb, ",\"actual_rev\":0,\"retention\":");
            jmin_sb_append_json_str(&csb, ctx_retention(ctx));
            jmin_sb_append_char(&csb, '}');
            size_t len = csb.len;
            char *json = jmin_sb_take(&csb);
            prospecta_http_res_set_json_owned(res, 200, json, len);
            return;
        }

        const char *ins_doc[6] = { bank, source, content, content_hash, tags_pg, meta_json };
        PGresult *dr = PQexecParams(
            conn,
            "INSERT INTO documents (bank_id, source, original_text, content_hash, tags, document_metadata, versioned) "
            "VALUES ($1, $2, $3, $4, $5::text[], $6::jsonb, TRUE) RETURNING id::text",
            6, NULL, ins_doc, NULL, NULL, 0
        );
        if (!dr || PQresultStatus(dr) != PGRES_TUPLES_OK || PQntuples(dr) == 0) {
            if (dr) PQclear(dr);
            PGresult *rb = PQexec(conn, "ROLLBACK");
            if (rb) PQclear(rb);
            free(meta_json);
            free(tags_pg);
            prospecta_pg_pool_release(ctx->pool, conn);
            send_lung_unavailable(res, ctx, 200, "provider", NULL);
            return;
        }
        doc_id = dup_str(PQgetvalue(dr, 0, 0));
        PQclear(dr);

        const char *ins_hd[7] = { bank, source, doc_id, content_hash, size_buf, meta_json, tags_pg };
        PGresult *ih = PQexecParams(
            conn,
            "INSERT INTO doc_heads (bank_id, source, document_id, head_rev, content_hash, size_bytes, metadata, tags) "
            "VALUES ($1, $2, $3::uuid, 1, $4, $5::int, $6::jsonb, $7::text[])",
            7, NULL, ins_hd, NULL, NULL, 0
        );
        if (!ih || PQresultStatus(ih) != PGRES_COMMAND_OK) {
            if (ih) PQclear(ih);
            PGresult *rb = PQexec(conn, "ROLLBACK");
            if (rb) PQclear(rb);
            free(doc_id);
            free(meta_json);
            free(tags_pg);
            prospecta_pg_pool_release(ctx->pool, conn);
            send_lung_unavailable(res, ctx, 200, "provider", NULL);
            return;
        }
        PQclear(ih);

        const char *ins_rev[8] = { bank, source, doc_id, content_hash, size_buf, author, message, meta_json };
        PGresult *ir = PQexecParams(
            conn,
            "INSERT INTO document_revisions (bank_id, source, rev, document_id, content_sha256, size_bytes, reverse_delta, author, message, metadata) "
            "VALUES ($1, $2, 1, $3::uuid, $4, $5::int, '', $6, $7, $8::jsonb)",
            8, NULL, ins_rev, NULL, NULL, 0
        );
        if (!ir || PQresultStatus(ir) != PGRES_COMMAND_OK) {
            if (ir) PQclear(ir);
            PGresult *rb = PQexec(conn, "ROLLBACK");
            if (rb) PQclear(rb);
            free(doc_id);
            free(meta_json);
            free(tags_pg);
            prospecta_pg_pool_release(ctx->pool, conn);
            send_lung_unavailable(res, ctx, 200, "provider", NULL);
            return;
        }
        PQclear(ir);
    } else {
        doc_id = dup_str(PQgetvalue(hr, 0, 0));
        int64_t head_rev = strtoll(PQgetvalue(hr, 0, 1), NULL, 10);
        char *prev_hash = dup_str(PQgetvalue(hr, 0, 2));
        char *prev_text = dup_str(PQgetvalue(hr, 0, 3));
        PQclear(hr);

        if (has_expected_rev && expected_rev != head_rev) {
            PGresult *rb = PQexec(conn, "ROLLBACK");
            if (rb) PQclear(rb);
            free(doc_id); free(prev_hash); free(prev_text);
            free(meta_json); free(tags_pg);
            prospecta_pg_pool_release(ctx->pool, conn);

            jmin_sb_t csb;
            jmin_sb_init(&csb);
            if (lung_wire) {
                jmin_sb_append(&csb, "{\"status\":\"unavailable\",\"reason\":\"conflict\",\"detail\":\"revision conflict\",\"bank_id\":");
            } else {
                jmin_sb_append(&csb, "{\"status\":\"conflict\",\"detail\":\"revision conflict\",\"bank_id\":");
            }
            jmin_sb_append_json_str(&csb, bank);
            jmin_sb_append(&csb, ",\"bank\":");
            jmin_sb_append_json_str(&csb, bank);
            jmin_sb_append(&csb, ",\"source\":");
            jmin_sb_append_json_str(&csb, source);
            jmin_sb_append(&csb, ",\"path\":");
            jmin_sb_append_json_str(&csb, source);
            jmin_sb_append(&csb, ",\"expected_rev\":");
            jmin_sb_append_json_i64(&csb, expected_rev);
            jmin_sb_append(&csb, ",\"actual_rev\":");
            jmin_sb_append_json_i64(&csb, head_rev);
            jmin_sb_append(&csb, ",\"retention\":");
            jmin_sb_append_json_str(&csb, ctx_retention(ctx));
            jmin_sb_append_char(&csb, '}');
            size_t len = csb.len;
            char *json = jmin_sb_take(&csb);
            prospecta_http_res_set_json_owned(res, 200, json, len);
            return;
        }

        if (strcmp(prev_hash, content_hash) == 0 && !v_meta && !v_tags) {
            out_rev = head_rev;
            put_status = "unchanged";
            free(prev_hash);
            free(prev_text);
        } else {
            out_rev = head_rev + 1;
            put_status = "updated";

            if (prospecta_core_init() != 0) {
                PGresult *rb = PQexec(conn, "ROLLBACK");
                if (rb) PQclear(rb);
                free(doc_id); free(prev_hash); free(prev_text);
                free(meta_json); free(tags_pg);
                prospecta_pg_pool_release(ctx->pool, conn);
                send_lung_unavailable(res, ctx, 200, "provider", "core init failed");
                return;
            }
            char *rev_delta = prospecta_doc_compute_reverse_delta(content, prev_text);
            free(prev_hash);
            free(prev_text);
            if (!rev_delta) {
                PGresult *rb = PQexec(conn, "ROLLBACK");
                if (rb) PQclear(rb);
                free(doc_id);
                free(meta_json); free(tags_pg);
                prospecta_pg_pool_release(ctx->pool, conn);
                send_lung_unavailable(res, ctx, 200, "provider", "compute reverse delta failed");
                return;
            }

            char hrev_buf[32], nrev_buf[32];
            snprintf(hrev_buf, sizeof(hrev_buf), "%lld", (long long)head_rev);
            snprintf(nrev_buf, sizeof(nrev_buf), "%lld", (long long)out_rev);

            const char *ur_p[4] = { bank, source, hrev_buf, rev_delta };
            PGresult *ur = PQexecParams(
                conn,
                "UPDATE document_revisions SET reverse_delta = $4 WHERE bank_id = $1 AND source = $2 AND rev = $3::int",
                4, NULL, ur_p, NULL, NULL, 0
            );
            prospecta_core_free(rev_delta);
            if (!ur || PQresultStatus(ur) != PGRES_COMMAND_OK) {
                if (ur) PQclear(ur);
                PGresult *rb = PQexec(conn, "ROLLBACK");
                if (rb) PQclear(rb);
                free(doc_id); free(meta_json); free(tags_pg);
                prospecta_pg_pool_release(ctx->pool, conn);
                send_lung_unavailable(res, ctx, 200, "provider", NULL);
                return;
            }
            PQclear(ur);

            const char *ud_p[5] = { doc_id, content, content_hash, tags_pg, meta_json };
            PGresult *ud = PQexecParams(
                conn,
                "UPDATE documents SET original_text = $2, content_hash = $3, tags = $4::text[], "
                "document_metadata = $5::jsonb, versioned = TRUE, updated_at = now() WHERE id = $1::uuid",
                5, NULL, ud_p, NULL, NULL, 0
            );
            if (!ud || PQresultStatus(ud) != PGRES_COMMAND_OK) {
                if (ud) PQclear(ud);
                PGresult *rb = PQexec(conn, "ROLLBACK");
                if (rb) PQclear(rb);
                free(doc_id); free(meta_json); free(tags_pg);
                prospecta_pg_pool_release(ctx->pool, conn);
                send_lung_unavailable(res, ctx, 200, "provider", NULL);
                return;
            }
            PQclear(ud);

            const char *uh_p[7] = { bank, source, nrev_buf, content_hash, size_buf, meta_json, tags_pg };
            PGresult *uh = PQexecParams(
                conn,
                "UPDATE doc_heads SET head_rev = $3::int, content_hash = $4, size_bytes = $5::int, "
                "metadata = $6::jsonb, tags = $7::text[], updated_at = now() WHERE bank_id = $1 AND source = $2",
                7, NULL, uh_p, NULL, NULL, 0
            );
            if (!uh || PQresultStatus(uh) != PGRES_COMMAND_OK) {
                if (uh) PQclear(uh);
                PGresult *rb = PQexec(conn, "ROLLBACK");
                if (rb) PQclear(rb);
                free(doc_id); free(meta_json); free(tags_pg);
                prospecta_pg_pool_release(ctx->pool, conn);
                send_lung_unavailable(res, ctx, 200, "provider", NULL);
                return;
            }
            PQclear(uh);

            const char *ir_p[9] = { bank, source, nrev_buf, doc_id, content_hash, size_buf, author, message, meta_json };
            PGresult *ir = PQexecParams(
                conn,
                "INSERT INTO document_revisions (bank_id, source, rev, document_id, content_sha256, size_bytes, reverse_delta, author, message, metadata) "
                "VALUES ($1, $2, $3::int, $4::uuid, $5, $6::int, '', $7, $8, $9::jsonb)",
                9, NULL, ir_p, NULL, NULL, 0
            );
            if (!ir || PQresultStatus(ir) != PGRES_COMMAND_OK) {
                if (ir) PQclear(ir);
                PGresult *rb = PQexec(conn, "ROLLBACK");
                if (rb) PQclear(rb);
                free(doc_id); free(meta_json); free(tags_pg);
                prospecta_pg_pool_release(ctx->pool, conn);
                send_lung_unavailable(res, ctx, 200, "provider", NULL);
                return;
            }
            PQclear(ir);
        }
    }

    PGresult *cm = PQexec(conn, "COMMIT");
    if (!cm || PQresultStatus(cm) != PGRES_COMMAND_OK) {
        if (cm) PQclear(cm);
        free(doc_id); free(meta_json); free(tags_pg);
        prospecta_pg_pool_discard(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    PQclear(cm);
    prospecta_pg_pool_release(ctx->pool, conn);
    free(meta_json);
    free(tags_pg);

    time_t now_t = time(NULL);
    struct tm tm_utc;
    gmtime_r(&now_t, &tm_utc);
    char now_iso[64];
    strftime(now_iso, sizeof(now_iso), "%Y-%m-%dT%H:%M:%S+00:00", &tm_utc);

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"status\":\"ok\",\"doc\":{\"bank\":");
    jmin_sb_append_json_str(&sb, bank);
    jmin_sb_append(&sb, ",\"path\":");
    jmin_sb_append_json_str(&sb, source);
    jmin_sb_append(&sb, ",\"version\":");
    jmin_sb_append_json_i64(&sb, out_rev);
    jmin_sb_append(&sb, ",\"updated_at\":");
    jmin_sb_append_json_str(&sb, now_iso);
    if (author && author[0]) {
        jmin_sb_append(&sb, ",\"author\":");
        jmin_sb_append_json_str(&sb, author);
    }
    jmin_sb_append(&sb, "},\"result\":{\"bank_id\":");
    jmin_sb_append_json_str(&sb, bank);
    jmin_sb_append(&sb, ",\"source\":");
    jmin_sb_append_json_str(&sb, source);
    jmin_sb_append(&sb, ",\"document_id\":");
    jmin_sb_append_json_str(&sb, doc_id);
    jmin_sb_append(&sb, ",\"rev\":");
    jmin_sb_append_json_i64(&sb, out_rev);
    jmin_sb_append(&sb, ",\"content_hash\":");
    jmin_sb_append_json_str(&sb, content_hash);
    jmin_sb_append(&sb, ",\"size_bytes\":");
    jmin_sb_append_json_i64(&sb, (int64_t)content_len);
    jmin_sb_append(&sb, ",\"status\":");
    jmin_sb_append_json_str(&sb, put_status);
    jmin_sb_append(&sb, ",\"versioned\":true},\"retention\":");
    jmin_sb_append_json_str(&sb, ctx_retention(ctx));
    jmin_sb_append_char(&sb, '}');

    free(doc_id);
    if (sb.oom) {
        jmin_sb_free(&sb);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

static void handle_lung_doc_list(
    prospecta_http_response_t *res,
    prospecta_ep_lookup_lung_ctx_t *ctx,
    const char *bank,
    const char *prefix,
    int64_t limit,
    int64_t offset
) {
    if (!check_bank_id(bank)) {
        jmin_sb_t ds;
        jmin_sb_init(&ds);
        jmin_sb_append_fmt(&ds, "unknown bank: %s", bank);
        char *d = jmin_sb_take(&ds);
        send_lung_unavailable(res, ctx, 200, "scope", d);
        free(d);
        return;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn) {
        send_lung_unavailable(res, ctx, 200, "timeout", NULL);
        return;
    }

    char *scope_detail = NULL;
    const char *banks[1] = { bank };
    if (!lung_need_banks(conn, banks, 1u, false, &scope_detail)) {
        prospecta_pg_pool_release(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "scope", scope_detail);
        free(scope_detail);
        return;
    }

    char lim_buf[32], off_buf[32];
    snprintf(lim_buf, sizeof(lim_buf), "%lld", (long long)limit);
    snprintf(off_buf, sizeof(off_buf), "%lld", (long long)offset);

    PGresult *pg = NULL;
    if (prefix && prefix[0] != '\0') {
        jmin_sb_t pat;
        jmin_sb_init(&pat);
        for (const char *p = prefix; *p; p++) {
            if (*p == '\\' || *p == '%' || *p == '_') {
                jmin_sb_append_char(&pat, '\\');
            }
            jmin_sb_append_char(&pat, *p);
        }
        jmin_sb_append_char(&pat, '%');
        char *like_pat = jmin_sb_take(&pat);
        const char *p4[4] = { bank, like_pat, lim_buf, off_buf };
        pg = PQexecParams(
            conn,
            "SELECT bank_id, source, document_id::text, head_rev, content_hash, size_bytes, "
            "       COALESCE(metadata::text, '{}'), COALESCE(array_to_json(tags)::text, '[]'), "
            "       to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"'), "
            "       to_char(updated_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"') "
            "FROM doc_heads WHERE bank_id = $1 AND source LIKE $2 ESCAPE '\\' "
            "ORDER BY source ASC LIMIT $3::int OFFSET $4::int",
            4, NULL, p4, NULL, NULL, 0
        );
        free(like_pat);
    } else {
        const char *p3[3] = { bank, lim_buf, off_buf };
        pg = PQexecParams(
            conn,
            "SELECT bank_id, source, document_id::text, head_rev, content_hash, size_bytes, "
            "       COALESCE(metadata::text, '{}'), COALESCE(array_to_json(tags)::text, '[]'), "
            "       to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"'), "
            "       to_char(updated_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"') "
            "FROM doc_heads WHERE bank_id = $1 "
            "ORDER BY source ASC LIMIT $2::int OFFSET $3::int",
            3, NULL, p3, NULL, NULL, 0
        );
    }

    if (!pg || PQresultStatus(pg) != PGRES_TUPLES_OK) {
        if (pg) PQclear(pg);
        prospecta_pg_pool_release(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"status\":\"ok\",\"docs\":[");
    int nrows = PQntuples(pg);
    for (int i = 0; i < nrows; i++) {
        if (i > 0) jmin_sb_append_char(&sb, ',');
        const char *b = PQgetvalue(pg, i, 0);
        const char *s = PQgetvalue(pg, i, 1);
        int64_t hr = strtoll(PQgetvalue(pg, i, 3), NULL, 10);
        jmin_sb_append(&sb, "{\"bank_id\":");
        jmin_sb_append_json_str(&sb, b);
        jmin_sb_append(&sb, ",\"bank\":");
        jmin_sb_append_json_str(&sb, b);
        jmin_sb_append(&sb, ",\"source\":");
        jmin_sb_append_json_str(&sb, s);
        jmin_sb_append(&sb, ",\"path\":");
        jmin_sb_append_json_str(&sb, s);
        jmin_sb_append(&sb, ",\"document_id\":");
        jmin_sb_append_json_str(&sb, PQgetvalue(pg, i, 2));
        jmin_sb_append(&sb, ",\"head_rev\":");
        jmin_sb_append_json_i64(&sb, hr);
        jmin_sb_append(&sb, ",\"version\":");
        jmin_sb_append_json_i64(&sb, hr);
        jmin_sb_append(&sb, ",\"content_hash\":");
        jmin_sb_append_json_str(&sb, PQgetvalue(pg, i, 4));
        jmin_sb_append(&sb, ",\"size_bytes\":");
        jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(pg, i, 5), NULL, 10));
        jmin_sb_append(&sb, ",\"metadata\":");
        jmin_sb_append(&sb, PQgetvalue(pg, i, 6));
        jmin_sb_append(&sb, ",\"tags\":");
        jmin_sb_append(&sb, PQgetvalue(pg, i, 7));
        jmin_sb_append(&sb, ",\"created_at\":");
        jmin_sb_append_json_str_or_null(&sb, PQgetisnull(pg, i, 8) ? NULL : PQgetvalue(pg, i, 8));
        jmin_sb_append(&sb, ",\"updated_at\":");
        jmin_sb_append_json_str_or_null(&sb, PQgetisnull(pg, i, 9) ? NULL : PQgetvalue(pg, i, 9));
        jmin_sb_append_char(&sb, '}');
    }
    jmin_sb_append(&sb, "],\"retention\":");
    jmin_sb_append_json_str(&sb, ctx_retention(ctx));
    jmin_sb_append_char(&sb, '}');

    PQclear(pg);
    prospecta_pg_pool_release(ctx->pool, conn);

    if (sb.oom) {
        jmin_sb_free(&sb);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

static void handle_lung_doc_history(
    prospecta_http_response_t *res,
    prospecta_ep_lookup_lung_ctx_t *ctx,
    const char *bank,
    const char *source,
    int64_t limit,
    int64_t offset
) {
    if (!check_bank_id(bank)) {
        jmin_sb_t ds;
        jmin_sb_init(&ds);
        jmin_sb_append_fmt(&ds, "unknown bank: %s", bank);
        char *d = jmin_sb_take(&ds);
        send_lung_unavailable(res, ctx, 200, "scope", d);
        free(d);
        return;
    }
    if (is_blank_str(source)) {
        send_lung_unavailable(res, ctx, 200, "malformed", "source must be a non-empty string");
        return;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn) {
        send_lung_unavailable(res, ctx, 200, "timeout", NULL);
        return;
    }

    char *scope_detail = NULL;
    const char *banks[1] = { bank };
    if (!lung_need_banks(conn, banks, 1u, false, &scope_detail)) {
        prospecta_pg_pool_release(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "scope", scope_detail);
        free(scope_detail);
        return;
    }

    char lim_buf[32], off_buf[32];
    snprintf(lim_buf, sizeof(lim_buf), "%lld", (long long)limit);
    snprintf(off_buf, sizeof(off_buf), "%lld", (long long)offset);
    const char *p4[4] = { bank, source, lim_buf, off_buf };
    PGresult *pg = PQexecParams(
        conn,
        "SELECT bank_id, source, rev, document_id::text, content_sha256, size_bytes, "
        "       author, message, COALESCE(metadata::text, '{}'), "
        "       to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"') "
        "FROM document_revisions "
        "WHERE bank_id = $1 AND source = $2 "
        "ORDER BY rev DESC LIMIT $3::int OFFSET $4::int",
        4, NULL, p4, NULL, NULL, 0
    );
    if (!pg || PQresultStatus(pg) != PGRES_TUPLES_OK) {
        if (pg) PQclear(pg);
        prospecta_pg_pool_release(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }

    int nrows = PQntuples(pg);
    if (nrows == 0 && offset == 0) {
        PQclear(pg);
        prospecta_pg_pool_release(ctx->pool, conn);
        send_lung_unavailable(res, ctx, 200, "scope", "document not found");
        return;
    }

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"status\":\"ok\",\"versions\":[");
    for (int i = 0; i < nrows; i++) {
        if (i > 0) jmin_sb_append_char(&sb, ',');
        int64_t rev = strtoll(PQgetvalue(pg, i, 2), NULL, 10);
        jmin_sb_append(&sb, "{\"version\":");
        jmin_sb_append_json_i64(&sb, rev);
        jmin_sb_append(&sb, ",\"updated_at\":");
        jmin_sb_append_json_str_or_null(&sb, PQgetisnull(pg, i, 9) ? NULL : PQgetvalue(pg, i, 9));
        if (!PQgetisnull(pg, i, 6) && PQgetvalue(pg, i, 6)[0] != '\0') {
            jmin_sb_append(&sb, ",\"author\":");
            jmin_sb_append_json_str(&sb, PQgetvalue(pg, i, 6));
        }
        if (!PQgetisnull(pg, i, 7) && PQgetvalue(pg, i, 7)[0] != '\0') {
            jmin_sb_append(&sb, ",\"reason\":");
            jmin_sb_append_json_str(&sb, PQgetvalue(pg, i, 7));
        }
        jmin_sb_append_char(&sb, '}');
    }
    jmin_sb_append(&sb, "],\"history\":[");
    for (int i = 0; i < nrows; i++) {
        if (i > 0) jmin_sb_append_char(&sb, ',');
        jmin_sb_append(&sb, "{\"bank_id\":");
        jmin_sb_append_json_str(&sb, PQgetvalue(pg, i, 0));
        jmin_sb_append(&sb, ",\"source\":");
        jmin_sb_append_json_str(&sb, PQgetvalue(pg, i, 1));
        jmin_sb_append(&sb, ",\"rev\":");
        jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(pg, i, 2), NULL, 10));
        jmin_sb_append(&sb, ",\"document_id\":");
        jmin_sb_append_json_str(&sb, PQgetvalue(pg, i, 3));
        jmin_sb_append(&sb, ",\"content_sha256\":");
        jmin_sb_append_json_str(&sb, PQgetvalue(pg, i, 4));
        jmin_sb_append(&sb, ",\"size_bytes\":");
        jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(pg, i, 5), NULL, 10));
        jmin_sb_append(&sb, ",\"author\":");
        jmin_sb_append_json_str_or_null(&sb, PQgetisnull(pg, i, 6) ? NULL : PQgetvalue(pg, i, 6));
        jmin_sb_append(&sb, ",\"message\":");
        jmin_sb_append_json_str_or_null(&sb, PQgetisnull(pg, i, 7) ? NULL : PQgetvalue(pg, i, 7));
        jmin_sb_append(&sb, ",\"metadata\":");
        jmin_sb_append(&sb, PQgetvalue(pg, i, 8));
        jmin_sb_append(&sb, ",\"created_at\":");
        jmin_sb_append_json_str_or_null(&sb, PQgetisnull(pg, i, 9) ? NULL : PQgetvalue(pg, i, 9));
        jmin_sb_append_char(&sb, '}');
    }
    jmin_sb_append(&sb, "],\"retention\":");
    jmin_sb_append_json_str(&sb, ctx_retention(ctx));
    jmin_sb_append_char(&sb, '}');

    PQclear(pg);
    prospecta_pg_pool_release(ctx->pool, conn);

    if (sb.oom) {
        jmin_sb_free(&sb);
        send_lung_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

/* =========================================================================
 * POST /lung-memory/1 dispatcher
 * ========================================================================= */

void prospecta_ep_handle_lung_memory(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    prospecta_ep_lookup_lung_ctx_t *ctx = (prospecta_ep_lookup_lung_ctx_t *)user_data;
    if (!req || !res) return;
    if (!ctx || !ctx->pool) {
        send_lung_unavailable(res, ctx, 503, "provider", "database pool not configured");
        return;
    }

    jmin_err_t jerr;
    jmin_val_t *body = jmin_parse(req->body ? req->body : "", req->body_len, &jerr);
    if (!body || jmin_type(body) != JMIN_OBJ) {
        jmin_free(body);
        send_lung_unavailable(res, ctx, 400, "malformed", NULL);
        return;
    }

    const char *op = jmin_as_str(jmin_obj_get(body, "op"), NULL);
    if (!op) {
        jmin_free(body);
        send_lung_unavailable(res, ctx, 400, "malformed", NULL);
        return;
    }

    if (strcmp(op, "recall") == 0 || strcmp(op, "search") == 0) {
        const char *key = (strcmp(op, "recall") == 0) ? "task" : "query";
        const char *qtext = jmin_as_str(jmin_obj_get(body, key), NULL);
        const jmin_val_t *v_banks = jmin_obj_get(body, "banks");
        if (!qtext || !is_str_array(v_banks)) {
            jmin_free(body);
            send_lung_unavailable(res, ctx, 400, "malformed", NULL);
            return;
        }
        handle_lung_recall_or_search(res, ctx, op, qtext, v_banks);
        jmin_free(body);
        return;
    }

    if (strcmp(op, "delete_bank") == 0) {
        const char *bank = jmin_as_str(jmin_obj_get(body, "bank"), NULL);
        if (!bank || bank[0] == '\0') {
            jmin_free(body);
            send_lung_unavailable(res, ctx, 400, "malformed", NULL);
            return;
        }
        handle_lung_delete_bank(res, ctx, bank);
        jmin_free(body);
        return;
    }

    if (strcmp(op, "retain") == 0) {
        const char *bank = jmin_as_str(jmin_obj_get(body, "bank"), NULL);
        const char *text = jmin_as_str(jmin_obj_get(body, "text"), NULL);
        const char *source = jmin_as_str(jmin_obj_get(body, "source"), NULL);
        if (!bank || !text || !source || bank[0] == '\0' || source[0] == '\0') {
            jmin_free(body);
            send_lung_unavailable(res, ctx, 400, "malformed", NULL);
            return;
        }
        handle_lung_retain(res, ctx, bank, text, source);
        jmin_free(body);
        return;
    }

    if (strcmp(op, "record_feedback") == 0) {
        const char *bank = jmin_as_str(jmin_obj_get(body, "bank"), NULL);
        const char *doc_id = jmin_as_str(jmin_obj_get(body, "document_id"), NULL);
        const char *signal = jmin_as_str(jmin_obj_get(body, "signal"), NULL);
        const jmin_val_t *v_ctx = jmin_obj_get(body, "context");
        if (!bank || !doc_id || !signal || bank[0] == '\0' || doc_id[0] == '\0' || signal[0] == '\0' ||
            (v_ctx && !jmin_is_null(v_ctx) && jmin_type(v_ctx) != JMIN_OBJ)) {
            jmin_free(body);
            send_lung_unavailable(res, ctx, 400, "malformed", NULL);
            return;
        }
        handle_lung_record_feedback(res, ctx, bank, doc_id, signal, (v_ctx && !jmin_is_null(v_ctx)) ? v_ctx : NULL);
        jmin_free(body);
        return;
    }

    if (strcmp(op, "accounting") == 0) {
        const jmin_val_t *v_bank = jmin_obj_get(body, "bank");
        const jmin_val_t *v_banks = jmin_obj_get(body, "banks");
        const jmin_val_t *v_lim = jmin_obj_get(body, "limit");
        int64_t limit = 50;
        if (v_lim) {
            if (!is_strict_int_val(v_lim, &limit) || limit < 1 || limit > 500) {
                jmin_free(body);
                send_lung_unavailable(res, ctx, 400, "malformed", NULL);
                return;
            }
        }
        if (v_banks && !jmin_is_null(v_banks)) {
            if (!is_str_array(v_banks)) {
                jmin_free(body);
                send_lung_unavailable(res, ctx, 400, "malformed", NULL);
                return;
            }
            handle_lung_accounting(res, ctx, v_banks, NULL, limit);
            jmin_free(body);
            return;
        }
        const char *single_bank = NULL;
        if (v_bank && !jmin_is_null(v_bank)) {
            single_bank = jmin_as_str(v_bank, NULL);
            if (!single_bank || single_bank[0] == '\0') {
                jmin_free(body);
                send_lung_unavailable(res, ctx, 400, "malformed", NULL);
                return;
            }
        }
        handle_lung_accounting(res, ctx, NULL, single_bank, limit);
        jmin_free(body);
        return;
    }

    if (strcmp(op, "doc_get") == 0) {
        const char *bank = jmin_as_str(jmin_obj_get(body, "bank"), NULL);
        const jmin_val_t *v_src = jmin_obj_get(body, "source");
        const jmin_val_t *v_path = jmin_obj_get(body, "path");
        bool lung_wire = (v_path != NULL && v_src == NULL);
        const char *source = v_src ? jmin_as_str(v_src, NULL) : jmin_as_str(v_path, NULL);
        const jmin_val_t *v_rev = jmin_obj_get(body, "rev");
        if (!v_rev) v_rev = jmin_obj_get(body, "version");
        bool has_rev = false;
        int64_t rev = 0;
        if (v_rev && !jmin_is_null(v_rev)) {
            if (!is_strict_int_val(v_rev, &rev) || rev < 1) {
                jmin_free(body);
                send_lung_unavailable(res, ctx, 400, "malformed", NULL);
                return;
            }
            has_rev = true;
        }
        bool has_offset = false;
        int64_t offset = 1;
        const jmin_val_t *v_off = jmin_obj_get(body, "offset");
        if (v_off && !jmin_is_null(v_off)) {
            if (!is_strict_int_val(v_off, &offset) || offset < 1) {
                jmin_free(body);
                send_lung_unavailable(res, ctx, 400, "malformed", NULL);
                return;
            }
            has_offset = true;
        }
        bool has_limit = false;
        int64_t limit = 0;
        const jmin_val_t *v_lim = jmin_obj_get(body, "limit");
        if (v_lim && !jmin_is_null(v_lim)) {
            if (!is_strict_int_val(v_lim, &limit) || limit < 1) {
                jmin_free(body);
                send_lung_unavailable(res, ctx, 400, "malformed", NULL);
                return;
            }
            has_limit = true;
        }
        if (!bank || bank[0] == '\0' || !source || source[0] == '\0') {
            jmin_free(body);
            send_lung_unavailable(res, ctx, 400, "malformed", NULL);
            return;
        }
        handle_lung_doc_get(res, ctx, bank, source, has_rev, rev, has_offset, offset, has_limit, limit, lung_wire);
        jmin_free(body);
        return;
    }

    if (strcmp(op, "doc_put") == 0) {
        const char *bank = jmin_as_str(jmin_obj_get(body, "bank"), NULL);
        const jmin_val_t *v_src = jmin_obj_get(body, "source");
        const jmin_val_t *v_path = jmin_obj_get(body, "path");
        bool lung_wire = (v_path != NULL && v_src == NULL);
        const char *source = v_src ? jmin_as_str(v_src, NULL) : jmin_as_str(v_path, NULL);
        const jmin_val_t *v_cont = jmin_obj_get(body, "content");
        if (!v_cont) v_cont = jmin_obj_get(body, "text");
        const char *content = jmin_as_str(v_cont, NULL);
        const jmin_val_t *v_er = jmin_obj_get(body, "expected_rev");
        if (!v_er) v_er = jmin_obj_get(body, "expected_version");
        bool has_er = false;
        int64_t expected_rev = 0;
        if (v_er && !jmin_is_null(v_er)) {
            if (!is_strict_int_val(v_er, &expected_rev) || expected_rev < 0) {
                jmin_free(body);
                send_lung_unavailable(res, ctx, 400, "malformed", NULL);
                return;
            }
            has_er = true;
        }
        const jmin_val_t *v_meta = jmin_obj_get(body, "metadata");
        const jmin_val_t *v_tags = jmin_obj_get(body, "tags");
        const jmin_val_t *v_auth = jmin_obj_get(body, "author");
        const jmin_val_t *v_msg = jmin_obj_get(body, "message");
        if (!v_msg) v_msg = jmin_obj_get(body, "reason");
        const char *author = (v_auth && !jmin_is_null(v_auth)) ? jmin_as_str(v_auth, NULL) : NULL;
        const char *message = (v_msg && !jmin_is_null(v_msg)) ? jmin_as_str(v_msg, NULL) : NULL;
        if (!bank || bank[0] == '\0' || !source || source[0] == '\0' || !content ||
            (v_meta && !jmin_is_null(v_meta) && jmin_type(v_meta) != JMIN_OBJ) ||
            (v_tags && !jmin_is_null(v_tags) && !is_str_array(v_tags)) ||
            (v_auth && !jmin_is_null(v_auth) && !author) ||
            (v_msg && !jmin_is_null(v_msg) && !message)) {
            jmin_free(body);
            send_lung_unavailable(res, ctx, 400, "malformed", NULL);
            return;
        }
        handle_lung_doc_put(
            res, ctx, bank, source, content, has_er, expected_rev,
            (v_meta && !jmin_is_null(v_meta)) ? v_meta : NULL,
            (v_tags && !jmin_is_null(v_tags)) ? v_tags : NULL,
            author, message, lung_wire
        );
        jmin_free(body);
        return;
    }

    if (strcmp(op, "doc_list") == 0) {
        const char *bank = jmin_as_str(jmin_obj_get(body, "bank"), NULL);
        const jmin_val_t *v_pfx = jmin_obj_get(body, "prefix");
        const char *prefix = (v_pfx && !jmin_is_null(v_pfx)) ? jmin_as_str(v_pfx, NULL) : NULL;
        const jmin_val_t *v_lim = jmin_obj_get(body, "limit");
        const jmin_val_t *v_off = jmin_obj_get(body, "offset");
        int64_t limit = 100, offset = 0;
        if (v_lim && (!is_strict_int_val(v_lim, &limit) || limit < 1 || limit > 500)) {
            jmin_free(body);
            send_lung_unavailable(res, ctx, 400, "malformed", NULL);
            return;
        }
        if (v_off && (!is_strict_int_val(v_off, &offset) || offset < 0)) {
            jmin_free(body);
            send_lung_unavailable(res, ctx, 400, "malformed", NULL);
            return;
        }
        if (!bank || bank[0] == '\0' || (v_pfx && !jmin_is_null(v_pfx) && !prefix)) {
            jmin_free(body);
            send_lung_unavailable(res, ctx, 400, "malformed", NULL);
            return;
        }
        handle_lung_doc_list(res, ctx, bank, prefix, limit, offset);
        jmin_free(body);
        return;
    }

    if (strcmp(op, "doc_history") == 0) {
        const char *bank = jmin_as_str(jmin_obj_get(body, "bank"), NULL);
        const jmin_val_t *v_src = jmin_obj_get(body, "source");
        const jmin_val_t *v_path = jmin_obj_get(body, "path");
        const char *source = v_src ? jmin_as_str(v_src, NULL) : jmin_as_str(v_path, NULL);
        const jmin_val_t *v_lim = jmin_obj_get(body, "limit");
        const jmin_val_t *v_off = jmin_obj_get(body, "offset");
        int64_t limit = 50, offset = 0;
        if (v_lim && (!is_strict_int_val(v_lim, &limit) || limit < 1 || limit > 500)) {
            jmin_free(body);
            send_lung_unavailable(res, ctx, 400, "malformed", NULL);
            return;
        }
        if (v_off && (!is_strict_int_val(v_off, &offset) || offset < 0)) {
            jmin_free(body);
            send_lung_unavailable(res, ctx, 400, "malformed", NULL);
            return;
        }
        if (!bank || bank[0] == '\0' || !source || source[0] == '\0') {
            jmin_free(body);
            send_lung_unavailable(res, ctx, 400, "malformed", NULL);
            return;
        }
        handle_lung_doc_history(res, ctx, bank, source, limit, offset);
        jmin_free(body);
        return;
    }

    jmin_free(body);
    send_lung_unavailable(res, ctx, 400, "malformed", NULL);
}

/* =========================================================================
 * First-class Prospecta versioned-doc HTTP routes:
 *   POST /docs/get     {"bank"?, "source", "rev"?, "offset"?, "limit"?}
 *   POST /docs/put     {"bank"?, "source", "content", "expected_rev"?, "metadata"?, "tags"?, "author"?, "message"?}
 *   POST /docs/list    {"bank"?, "prefix"?, "limit"?, "offset"?}
 *   POST /docs/history {"bank"?, "source", "limit"?, "offset"?}
 * ========================================================================= */

static const char *resolve_doc_bank(const jmin_val_t *body, prospecta_ep_lookup_lung_ctx_t *ctx) {
    const jmin_val_t *v_bank = jmin_obj_get(body, "bank");
    if (!v_bank || jmin_is_null(v_bank)) {
        return (ctx->default_bank_id && ctx->default_bank_id[0]) ? ctx->default_bank_id : "prospecta";
    }
    return jmin_as_str(v_bank, NULL);
}

static void handle_docs_get_route(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    prospecta_ep_lookup_lung_ctx_t *ctx = (prospecta_ep_lookup_lung_ctx_t *)user_data;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 500, "service misconfigured");
        return;
    }
    jmin_val_t *body = NULL;
    if (req->body_len == 0) {
        body = jmin_parse_cstr("{}", NULL);
    } else {
        body = jmin_parse(req->body, req->body_len, NULL);
    }
    if (!body || jmin_type(body) != JMIN_OBJ) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "body must be a JSON object");
        return;
    }
    const char *bank = resolve_doc_bank(body, ctx);
    const char *source = jmin_as_str(jmin_obj_get(body, "source"), NULL);
    bool has_rev = false;
    int64_t rev = 0;
    const jmin_val_t *v_rev = jmin_obj_get(body, "rev");
    if (v_rev && !jmin_is_null(v_rev)) {
        if (!is_strict_int_val(v_rev, &rev) || rev < 1) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "rev must be an integer >= 1");
            return;
        }
        has_rev = true;
    }
    bool has_offset = false;
    int64_t offset = 1;
    const jmin_val_t *v_off = jmin_obj_get(body, "offset");
    if (v_off && !jmin_is_null(v_off)) {
        if (!is_strict_int_val(v_off, &offset) || offset < 1) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "offset must be an integer >= 1");
            return;
        }
        has_offset = true;
    }
    bool has_limit = false;
    int64_t limit = 0;
    const jmin_val_t *v_lim = jmin_obj_get(body, "limit");
    if (v_lim && !jmin_is_null(v_lim)) {
        if (!is_strict_int_val(v_lim, &limit) || limit < 1) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "limit must be an integer >= 1");
            return;
        }
        has_limit = true;
    }
    if (!bank || bank[0] == '\0' || !source || source[0] == '\0') {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "source is required (non-empty string)");
        return;
    }
    handle_lung_doc_get(res, ctx, bank, source, has_rev, rev, has_offset, offset, has_limit, limit, false);
    jmin_free(body);
}

static void handle_docs_put_route(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    prospecta_ep_lookup_lung_ctx_t *ctx = (prospecta_ep_lookup_lung_ctx_t *)user_data;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 500, "service misconfigured");
        return;
    }
    jmin_val_t *body = (req->body_len == 0) ? jmin_parse_cstr("{}", NULL) : jmin_parse(req->body, req->body_len, NULL);
    if (!body || jmin_type(body) != JMIN_OBJ) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "body must be a JSON object");
        return;
    }
    const char *bank = resolve_doc_bank(body, ctx);
    const char *source = jmin_as_str(jmin_obj_get(body, "source"), NULL);
    const char *content = jmin_as_str(jmin_obj_get(body, "content"), NULL);
    bool has_er = false;
    int64_t expected_rev = 0;
    const jmin_val_t *v_er = jmin_obj_get(body, "expected_rev");
    if (v_er && !jmin_is_null(v_er)) {
        if (!is_strict_int_val(v_er, &expected_rev) || expected_rev < 0) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "expected_rev must be an integer >= 0");
            return;
        }
        has_er = true;
    }
    const jmin_val_t *v_meta = jmin_obj_get(body, "metadata");
    const jmin_val_t *v_tags = jmin_obj_get(body, "tags");
    const jmin_val_t *v_auth = jmin_obj_get(body, "author");
    const jmin_val_t *v_msg = jmin_obj_get(body, "message");
    if ((v_meta && !jmin_is_null(v_meta) && jmin_type(v_meta) != JMIN_OBJ) ||
        (v_tags && !jmin_is_null(v_tags) && !is_str_array(v_tags)) ||
        (v_auth && !jmin_is_null(v_auth) && jmin_type(v_auth) != JMIN_STR) ||
        (v_msg && !jmin_is_null(v_msg) && jmin_type(v_msg) != JMIN_STR)) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "invalid metadata, tags, author, or message");
        return;
    }
    if (!bank || bank[0] == '\0' || !source || source[0] == '\0' || !content) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "source and content are required");
        return;
    }
    handle_lung_doc_put(
        res, ctx, bank, source, content, has_er, expected_rev,
        (v_meta && !jmin_is_null(v_meta)) ? v_meta : NULL,
        (v_tags && !jmin_is_null(v_tags)) ? v_tags : NULL,
        (v_auth && !jmin_is_null(v_auth)) ? jmin_as_str(v_auth, NULL) : NULL,
        (v_msg && !jmin_is_null(v_msg)) ? jmin_as_str(v_msg, NULL) : NULL,
        false
    );
    jmin_free(body);
}

static void handle_docs_list_route(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    prospecta_ep_lookup_lung_ctx_t *ctx = (prospecta_ep_lookup_lung_ctx_t *)user_data;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 500, "service misconfigured");
        return;
    }
    jmin_val_t *body = (req->body_len == 0) ? jmin_parse_cstr("{}", NULL) : jmin_parse(req->body, req->body_len, NULL);
    if (!body || jmin_type(body) != JMIN_OBJ) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "body must be a JSON object");
        return;
    }
    const char *bank = resolve_doc_bank(body, ctx);
    const jmin_val_t *v_pref = jmin_obj_get(body, "prefix");
    const jmin_val_t *v_lim = jmin_obj_get(body, "limit");
    const jmin_val_t *v_off = jmin_obj_get(body, "offset");
    int64_t limit = 100, offset = 0;
    if (v_pref && !jmin_is_null(v_pref) && jmin_type(v_pref) != JMIN_STR) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "prefix must be a string");
        return;
    }
    if (v_lim && !jmin_is_null(v_lim) && (!is_strict_int_val(v_lim, &limit) || limit < 1 || limit > 500)) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "limit must be an integer 1..500");
        return;
    }
    if (v_off && !jmin_is_null(v_off) && (!is_strict_int_val(v_off, &offset) || offset < 0)) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "offset must be an integer >= 0");
        return;
    }
    if (!bank || bank[0] == '\0') {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "bank must be a non-empty string");
        return;
    }
    handle_lung_doc_list(
        res, ctx, bank,
        (v_pref && !jmin_is_null(v_pref)) ? jmin_as_str(v_pref, NULL) : NULL,
        limit, offset
    );
    jmin_free(body);
}

static void handle_docs_history_route(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    prospecta_ep_lookup_lung_ctx_t *ctx = (prospecta_ep_lookup_lung_ctx_t *)user_data;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 500, "service misconfigured");
        return;
    }
    jmin_val_t *body = (req->body_len == 0) ? jmin_parse_cstr("{}", NULL) : jmin_parse(req->body, req->body_len, NULL);
    if (!body || jmin_type(body) != JMIN_OBJ) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "body must be a JSON object");
        return;
    }
    const char *bank = resolve_doc_bank(body, ctx);
    const char *source = jmin_as_str(jmin_obj_get(body, "source"), NULL);
    const jmin_val_t *v_lim = jmin_obj_get(body, "limit");
    const jmin_val_t *v_off = jmin_obj_get(body, "offset");
    int64_t limit = 50, offset = 0;
    if (v_lim && !jmin_is_null(v_lim) && (!is_strict_int_val(v_lim, &limit) || limit < 1 || limit > 500)) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "limit must be an integer 1..500");
        return;
    }
    if (v_off && !jmin_is_null(v_off) && (!is_strict_int_val(v_off, &offset) || offset < 0)) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "offset must be an integer >= 0");
        return;
    }
    if (!bank || bank[0] == '\0' || !source || source[0] == '\0') {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "source is required (non-empty string)");
        return;
    }
    handle_lung_doc_history(res, ctx, bank, source, limit, offset);
    jmin_free(body);
}

/* =========================================================================
 * Route registration
 * ========================================================================= */

int prospecta_ep_lookup_lung_register(
    prospecta_http_server_t *srv,
    prospecta_ep_lookup_lung_ctx_t *ctx
) {
    if (!srv || !ctx) return -1;
    if (prospecta_http_server_route(srv, "POST", "/lookup", prospecta_ep_handle_lookup, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "POST", "/docs/get", handle_docs_get_route, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route_ex(
            srv, "POST", "/docs/put", handle_docs_put_route, ctx, 0u, true) != 0) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "POST", "/docs/list", handle_docs_list_route, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "POST", "/docs/history", handle_docs_history_route, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route_ex(
            srv, "POST", "/lung-memory/1", prospecta_ep_handle_lung_memory, ctx, 0u, true) != 0) {
        return -1;
    }
    return 0;
}
