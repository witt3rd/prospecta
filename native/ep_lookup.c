#define _POSIX_C_SOURCE 200809L

#include "ep_lookup.h"
#include "engine_http.h"
#include "ep_retain_db.h"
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

static const char *ctx_default_bank(const prospecta_ep_lookup_ctx_t *ctx) {
    if (ctx && ctx->default_bank_id && ctx->default_bank_id[0] != '\0') {
        return ctx->default_bank_id;
    }
    return "default";
}

static const char *ctx_retention(const prospecta_ep_lookup_ctx_t *ctx) {
    return (ctx && ctx->zdr_attested) ? "attested" : "unattested";
}

static bool check_bank_recall_allowed(
    const char *bank_id,
    const char *profile,
    const char *profile_cfg_json,
    char **out_reason,
    const char *action
) {
    if (prospecta_profile_recall_allowed(profile, profile_cfg_json)) return true;
    const char *prof = profile ? profile : "unknown";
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

/* =========================================================================
 * Bank lookup & recall-allowed checks
 * ========================================================================= */

typedef struct bank_info {
    bool query_failed;
    int embedding_dim;
    char *profile;
    char *profile_config;
} bank_info_t;

static void free_bank_info(bank_info_t *bi) {
    if (!bi) return;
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
    out->query_failed = !res || PQresultStatus(res) != PGRES_TUPLES_OK;
    if (out->query_failed || PQntuples(res) == 0) {
        PQclear(res);
        return false;
    }
    out->embedding_dim = (int)strtol(PQgetvalue(res, 0, 1), NULL, 10);
    out->profile = dup_str(PQgetvalue(res, 0, 2));
    out->profile_config = dup_str(PQgetvalue(res, 0, 3));
    PQclear(res);
    return true;
}

/* =========================================================================
 * POST /lookup
 * ========================================================================= */

void prospecta_ep_handle_lookup(const prospecta_http_request_t *req, prospecta_http_response_t *res,
                                 void *user_data) {
    const prospecta_ep_lookup_ctx_t *ctx = user_data;
    if (!req || !res) return;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }
    engine_host_t host = {.pool = ctx->pool, .embed = ctx->embed_client};
    engine_http(&host, "notes.lookup", ctx_default_bank(ctx), req->body, req->body_len, res);
}

/* =========================================================================
 * Versioned Docs error & bank-check helpers & ops
 * ========================================================================= */

static void send_doc_unavailable(
    prospecta_http_response_t *res,
    const prospecta_ep_lookup_ctx_t *ctx,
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

static bool docs_need_banks(
    PGconn *conn,
    const char *const *banks,
    size_t n_banks,
    bool check_recall,
    char **out_detail
) {
    for (size_t i = 0; i < n_banks; i++) {
        const char *b = banks[i];
        if (!prospecta_source_is_valid_bank_id(b)) {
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

/* =========================================================================
 * Versioned Docs core handlers (/docs/get, /docs/put, /docs/list, /docs/history)
 * ========================================================================= */

static void handle_doc_get(
    prospecta_http_response_t *res,
    prospecta_ep_lookup_ctx_t *ctx,
    const char *bank,
    const char *source,
    int64_t rev,
    int64_t offset,
    int64_t limit
) {
    if (!prospecta_source_is_valid_bank_id(bank)) {
        jmin_sb_t ds;
        jmin_sb_init(&ds);
        jmin_sb_append_fmt(&ds, "unknown bank: %s", bank);
        char *d = jmin_sb_take(&ds);
        send_doc_unavailable(res, ctx, 200, "scope", d);
        free(d);
        return;
    }
    if (is_blank_str(source)) {
        send_doc_unavailable(res, ctx, 200, "malformed", "source must be a non-empty string");
        return;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn) {
        send_doc_unavailable(res, ctx, 200, "timeout", NULL);
        return;
    }

    char *scope_detail = NULL;
    const char *banks[1] = { bank };
    if (!docs_need_banks(conn, banks, 1u, false, &scope_detail)) {
        prospecta_pg_pool_release(ctx->pool, conn);
        send_doc_unavailable(res, ctx, 200, "scope", scope_detail);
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
        send_doc_unavailable(res, ctx, 200, "provider", NULL);
        return;
    }
    if (PQntuples(hr) == 0) {
        PQclear(hr);
        prospecta_pg_pool_release(ctx->pool, conn);
        send_doc_unavailable(res, ctx, 200, "scope", "document not found");
        return;
    }
    const char *head[13];
    for (int i = 0; i < 10; ++i) head[i] = PQgetvalue(hr, 0, i);
    head[10] = bank;
    head[11] = source;
    head[12] = ctx_retention(ctx);
    PGresult *history = NULL;
    if (rev && rev < strtoll(head[1], NULL, 10)) {
        char target[32];
        snprintf(target, sizeof(target), "%lld", (long long)rev);
        const char *params[] = {bank, source, target, head[1], head[0]};
        history = PQexecParams(conn,
            "SELECT rev, content_sha256, size_bytes, reverse_delta, COALESCE(metadata::text, '{}'), "
            "to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"') "
            "FROM document_revisions WHERE bank_id=$1 AND source=$2 AND rev >= $3::int "
            "AND rev < $4::int AND document_id=$5::uuid ORDER BY rev DESC",
            5, NULL, params, NULL, NULL, 0);
        if (!history || PQresultStatus(history) != PGRES_TUPLES_OK) {
            PQclear(history);
            PQclear(hr);
            prospecta_pg_pool_release(ctx->pool, conn);
            send_doc_unavailable(res, ctx, 200, "provider", NULL);
            return;
        }
    }
    prospecta_pg_pool_release(ctx->pool, conn);
    size_t n = history ? (size_t)PQntuples(history) : 0;
    const char **rows = n ? calloc(n, 6 * sizeof(*rows)) : NULL;
    char *reply = NULL;
    if (!n || rows) {
        for (size_t i = 0; i < n; ++i)
            for (int j = 0; j < 6; ++j) rows[i*6+j] = PQgetvalue(history, (int)i, j);
        reply = prospecta_doc_read_reply(head, rows, n, rev, offset, limit);
    }
    free(rows);
    PQclear(history);
    PQclear(hr);
    if (reply) prospecta_http_res_set_json_owned(res, 200, reply, strlen(reply));
    else send_doc_unavailable(res, ctx, 500, "provider", NULL);
}

static void handle_doc_put(
    prospecta_http_response_t *res,
    prospecta_ep_lookup_ctx_t *ctx,
    const char *bank,
    const char *source,
    const char *content,
    bool has_expected_rev,
    int64_t expected_rev,
    const jmin_val_t *v_meta,
    const jmin_val_t *v_tags,
    const char *author,
    const char *message
) {
    if (!prospecta_source_is_valid_bank_id(bank)) {
        jmin_sb_t ds;
        jmin_sb_init(&ds);
        jmin_sb_append_fmt(&ds, "unknown bank: %s", bank);
        char *d = jmin_sb_take(&ds);
        send_doc_unavailable(res, ctx, 200, "scope", d);
        free(d);
        return;
    }
    if (is_blank_str(source)) {
        send_doc_unavailable(res, ctx, 200, "malformed", "source must be a non-empty string");
        return;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn) {
        send_doc_unavailable(res, ctx, 200, "timeout", NULL);
        return;
    }

    bank_info_t info;
    if (!pg_get_bank_info(conn, bank, &info)) {
        prospecta_pg_pool_release(ctx->pool, conn);
        send_doc_unavailable(res, ctx, 200, "scope", "unknown bank");
        return;
    }
    int width = info.embedding_dim;
    free_bank_info(&info);

    char *meta_json = v_meta ? jmin_serialize(v_meta) : dup_str("{}");
    jmin_sb_t tags;
    jmin_sb_init(&tags);
    if (v_tags) append_pg_text_array_literal(&tags, v_tags);
    else jmin_sb_append(&tags, "{}");
    char *tags_pg = jmin_sb_take(&tags);
    char *doc_id = NULL, *reply = NULL;
    jmin_val_t *plan = NULL;
    int code = 200;
    const char *failure = NULL;
    PGresult *r = PQexec(conn, "BEGIN");
    if (!r || PQresultStatus(r) != PGRES_COMMAND_OK || !meta_json || !tags_pg) goto rollback;
    PQclear(r);
    const char *key[] = {bank, source};
    r = PQexecParams(conn,
        "SELECT pg_advisory_xact_lock(hashtextextended('doc_put:' || $1::text || ':' || $2::text, 0))",
        2, NULL, key, NULL, NULL, 0);
    if (!r || PQresultStatus(r) != PGRES_TUPLES_OK) goto rollback;
    PQclear(r);
    r = PQexecParams(conn,
        "SELECT h.document_id::text, h.head_rev, h.content_hash, d.original_text "
        "FROM doc_heads h JOIN documents d ON d.id = h.document_id "
        "WHERE h.bank_id = $1 AND h.source = $2 FOR UPDATE OF h,d",
        2, NULL, key, NULL, NULL, 0);
    if (!r || PQresultStatus(r) != PGRES_TUPLES_OK) goto rollback;
    bool exists = PQntuples(r) == 1;
    const char *previous = exists ? PQgetvalue(r, 0, 1) : "0";
    if (exists && !(doc_id = dup_str(PQgetvalue(r, 0, 0)))) goto rollback;
    const char *mode = getenv("PROSPECTA_DOCS_REINDEX_MODE");
    const char *fields[] = {content, exists ? PQgetvalue(r, 0, 2) : "", exists ? PQgetvalue(r, 0, 3) : "",
                            mode ? mode : "", bank, source, ctx_retention(ctx)};
    char *json = prospecta_doc_write_plan(fields, strtoull(previous, NULL, 10), expected_rev,
                                         has_expected_rev, v_meta || v_tags);
    plan = jmin_parse_cstr(json, NULL);
    prospecta_core_free(json);
    if (!plan) goto rollback;
    const jmin_val_t *conflict = jmin_obj_get(plan, "conflict");
    if (conflict) { reply = jmin_serialize(conflict); goto rollback; }
    const char *err = jmin_obj_get_str(plan, "error", NULL);
    if (err) {
        code = strcmp(err, "integrity") == 0 ? 500 : 503;
        failure = code == 500 ? "head integrity check failed" : "document indexing failed; retry the write";
        goto rollback;
    }
    const jmin_val_t *steps = jmin_obj_get(plan, "steps");
    const char *digest = jmin_obj_get_str(plan, "digest", NULL);
    const char *status = jmin_obj_get_str(plan, "status", NULL);
    int64_t rev = jmin_obj_get_i64(plan, "rev", 0), bytes = jmin_obj_get_i64(plan, "bytes", -1);
    if (!digest || !status || rev < 1 || bytes < 0 || jmin_type(steps) != JMIN_ARR) goto rollback;
    char rev_buf[32], size_buf[32];
    snprintf(rev_buf, sizeof(rev_buf), "%lld", (long long)rev);
    snprintf(size_buf, sizeof(size_buf), "%lld", (long long)bytes);
    if (width <= 0) goto rollback;
    const prospecta_retain_db_input_t input = {
        .bank_id = bank, .source = source, .content = content, .content_hash = digest,
        .tags_pg_array = tags_pg, .doc_metadata_json = meta_json, .item_metadata_json = meta_json,
        .expected_dim = (uint32_t)width, .chunk_overlap = PROSPECTA_RETAIN_CHUNK_OVERLAP,
    };
    const char *revision[] = {size_buf, rev_buf, author, message, previous, jmin_obj_get_str(plan, "delta", NULL)};
    prospecta_retain_db_result_t result = {0};
    if (doc_id) snprintf(result.document_id, sizeof(result.document_id), "%s", doc_id);
    prospecta_retain_db_status_t st = prospecta_execute_write_steps(conn, ctx->embed_client, steps,
                                                                   &input, revision, &result);
    if (st == PROSPECTA_RETAIN_DB_OK && !doc_id) doc_id = dup_str(result.document_id);
    prospecta_retain_db_result_free(&result);
    if (st != PROSPECTA_RETAIN_DB_OK) {
        if (st != PROSPECTA_RETAIN_DB_ERR_PG) {
            code = 503;
            failure = "document indexing failed; retry the write";
        }
        goto rollback;
    }
    if (!doc_id) goto rollback;
    time_t now = time(NULL);
    struct tm utc;
    char stamp[64];
    if (!gmtime_r(&now, &utc) || !strftime(stamp, sizeof(stamp), "%Y-%m-%dT%H:%M:%S+00:00", &utc)) goto rollback;
    const char *result_fields[] = {bank, source, doc_id, stamp, author ? author : "", digest, status, ctx_retention(ctx)};
    reply = prospecta_doc_write_reply(result_fields, rev, bytes);
    if (!reply) goto rollback;
    PQclear(r);
    r = PQexec(conn, "COMMIT");
    if (!r || PQresultStatus(r) != PGRES_COMMAND_OK || strcmp(PQcmdStatus(r), "COMMIT") != 0) {
        free(reply);
        reply = NULL;
        prospecta_pg_pool_discard(ctx->pool, conn);
    } else prospecta_pg_pool_release(ctx->pool, conn);
    goto done;
rollback:
    PQclear(r);
    r = PQexec(conn, "ROLLBACK");
    if (r && PQresultStatus(r) == PGRES_COMMAND_OK) prospecta_pg_pool_release(ctx->pool, conn);
    else prospecta_pg_pool_discard(ctx->pool, conn);
done:
    PQclear(r);
    jmin_free(plan);
    free(doc_id);
    free(meta_json);
    free(tags_pg);
    if (reply) prospecta_http_res_set_json_owned(res, 200, reply, strlen(reply));
    else send_doc_unavailable(res, ctx, code, "provider", failure);
}

static void handle_doc_page(
    prospecta_http_response_t *res,
    prospecta_ep_lookup_ctx_t *ctx,
    const char *bank,
    bool history,
    const char *filter,
    int64_t limit,
    int64_t offset
) {
    if (!prospecta_source_is_valid_bank_id(bank)) {
        jmin_sb_t ds;
        jmin_sb_init(&ds);
        jmin_sb_append_fmt(&ds, "unknown bank: %s", bank);
        char *d = jmin_sb_take(&ds);
        send_doc_unavailable(res, ctx, 200, "scope", d);
        free(d);
        return;
    }
    if (history && is_blank_str(filter)) {
        send_doc_unavailable(res, ctx, 200, "malformed", "source must be a non-empty string");
        return;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn) {
        send_doc_unavailable(res, ctx, 200, "timeout", NULL);
        return;
    }

    char *scope_detail = NULL;
    const char *banks[1] = { bank };
    if (!docs_need_banks(conn, banks, 1u, false, &scope_detail)) {
        prospecta_pg_pool_release(ctx->pool, conn);
        send_doc_unavailable(res, ctx, 200, "scope", scope_detail);
        free(scope_detail);
        return;
    }

    char lim_buf[32], off_buf[32];
    snprintf(lim_buf, sizeof(lim_buf), "%lld", (long long)limit);
    snprintf(off_buf, sizeof(off_buf), "%lld", (long long)offset);
    const char *params[] = {bank, filter ? filter : "", lim_buf, off_buf};
    const char *sql = history ?
        "SELECT bank_id, source, rev, document_id::text, content_sha256, size_bytes, "
        "author, message, COALESCE(metadata::text, '{}'), "
        "to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"') "
        "FROM document_revisions WHERE bank_id = $1 AND source = $2 "
        "ORDER BY rev DESC LIMIT $3::int OFFSET $4::bigint" :
        "SELECT bank_id, source, document_id::text, head_rev, content_hash, size_bytes, "
        "COALESCE(metadata::text, '{}'), COALESCE(array_to_json(tags)::text, '[]'), "
        "to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"'), "
        "to_char(updated_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"') "
        "FROM doc_heads WHERE bank_id = $1 AND starts_with(source, $2) "
        "ORDER BY source ASC LIMIT $3::int OFFSET $4::bigint";
    PGresult *pg = PQexecParams(conn, sql, 4, NULL, params, NULL, NULL, 0);
    prospecta_pg_pool_release(ctx->pool, conn);
    char *reply = NULL;
    if (pg && PQresultStatus(pg) == PGRES_TUPLES_OK && PQnfields(pg) == 10) {
        size_t n = (size_t)PQntuples(pg);
        const char **cells = n ? calloc(n, 10 * sizeof(*cells)) : NULL;
        if (!n || cells) {
            for (size_t i = 0; i < n; ++i)
                for (int j = 0; j < 10; ++j)
                    if (!PQgetisnull(pg, (int)i, j)) cells[10*i+j] = PQgetvalue(pg, (int)i, j);
            reply = prospecta_doc_page_reply(cells, n, ctx_retention(ctx), history, offset);
        }
        free(cells);
    }
    PQclear(pg);
    if (reply) prospecta_http_res_set_json_owned(res, 200, reply, strlen(reply));
    else send_doc_unavailable(res, ctx, 200, "provider", NULL);
}

/* =========================================================================
 * First-class Prospecta versioned-doc HTTP routes:
 *   POST /docs/get     {"bank"?, "source", "rev"?, "offset"?, "limit"?}
 *   POST /docs/put     {"bank"?, "source", "content", "expected_rev"?, "metadata"?, "tags"?, "author"?, "message"?}
 *   POST /docs/list    {"bank"?, "prefix"?, "limit"?, "offset"?}
 *   POST /docs/history {"bank"?, "source", "limit"?, "offset"?}
 * ========================================================================= */

static void handle_docs_route(const prospecta_http_request_t *req,
                              prospecta_http_response_t *res, void *user_data) {
    prospecta_ep_lookup_ctx_t *ctx = user_data;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 500, "service misconfigured");
        return;
    }
    jmin_val_t *raw = req->body_len ? jmin_parse(req->body, req->body_len, NULL) : jmin_parse_cstr("{}", NULL);
    if (!raw) {
        prospecta_http_res_set_error(res, 400, "body must be a JSON object");
        return;
    }
    const char *fallback = ctx->default_bank_id;
    jmin_val_t *body = prospecta_doc_request(raw, req->path, fallback && *fallback ? fallback : "prospecta");
    jmin_free(raw);
    const char *error = jmin_as_str(body, NULL);
    if (error) {
        prospecta_http_res_set_error(res, 400, error);
        jmin_free(body);
        return;
    }
    const char *bank = jmin_obj_get_str(body, "bank", NULL);
    const char *source = jmin_obj_get_str(body, "source", NULL);
    int64_t offset = jmin_obj_get_i64(body, "offset", 0);
    int64_t limit = jmin_obj_get_i64(body, "limit", 0);
    if (!strcmp(req->path, "/docs/put")) {
        int64_t expected = 0;
        bool cas = jmin_as_strict_i64(jmin_obj_get(body, "expected_rev"), &expected);
        handle_doc_put(res, ctx, bank, source, jmin_obj_get_str(body, "content", NULL), cas, expected,
            jmin_obj_get(body, "metadata"), jmin_obj_get(body, "tags"),
            jmin_obj_get_str(body, "author", NULL), jmin_obj_get_str(body, "message", NULL));
    } else if (!strcmp(req->path, "/docs/get")) {
        int64_t rev = jmin_obj_get_i64(body, "rev", 0);
        handle_doc_get(res, ctx, bank, source, rev, offset, limit);
    } else {
        bool history = !strcmp(req->path, "/docs/history");
        handle_doc_page(res, ctx, bank, history, history ? source : jmin_obj_get_str(body, "prefix", NULL), limit, offset);
    }
    jmin_free(body);
}

/* =========================================================================
 * Route registration
 * ========================================================================= */

int prospecta_ep_lookup_register(
    prospecta_http_server_t *srv,
    prospecta_ep_lookup_ctx_t *ctx
) {
    if (!srv || !ctx) return -1;
    if (prospecta_http_server_route(srv, "POST", "/lookup", prospecta_ep_handle_lookup, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "POST", "/docs/get", handle_docs_route, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route_ex(
            srv, "POST", "/docs/put", handle_docs_route, ctx, 0u, true) != 0) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "POST", "/docs/list", handle_docs_route, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "POST", "/docs/history", handle_docs_route, ctx) != 0) {
        return -1;
    }
    return 0;
}
