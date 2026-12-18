#define _POSIX_C_SOURCE 200809L

#include "ep_parity.h"
#include "ep_retain_crypto.h"
#include "json_min.h"
#include "prospecta_core.h"

#include <ctype.h>
#include <libpq-fe.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool queryable_memory_enabled_env(void) {
    const char *raw = getenv("PROSPECTA_QUERYABLE_MEMORY");
    if (raw == NULL || raw[0] == '\0') {
        return false;
    }
    return strcmp(raw, "1") == 0 ||
           strcmp(raw, "true") == 0 ||
           strcmp(raw, "TRUE") == 0 ||
           strcmp(raw, "yes") == 0 ||
           strcmp(raw, "on") == 0;
}

static const char *resolve_bank_id(
    const jmin_val_t *obj,
    const prospecta_ep_parity_ctx_t *ctx,
    prospecta_http_response_t *res
) {
    const char *bank = ctx->default_bank_id != NULL ? ctx->default_bank_id : "prospecta";
    const jmin_val_t *bv = jmin_obj_get(obj, "bank");
    if (bv == NULL) {
        bv = jmin_obj_get(obj, "bank_id");
    }
    if (bv != NULL && !jmin_is_null(bv)) {
        const char *s = jmin_as_str(bv, NULL);
        if (s == NULL || s[0] == '\0') {
            prospecta_http_res_set_error(res, 400, "bank must be a non-empty string");
            return NULL;
        }
        bank = s;
    }
    if (prospecta_source_is_valid_bank_id(bank) != 1) {
        prospecta_http_res_set_error(res, 400, "invalid bank id");
        return NULL;
    }
    return bank;
}

static jmin_val_t *parse_json_object_body(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res
) {
    if (req->body == NULL || req->body_len == 0u) {
        prospecta_http_res_set_error(res, 400, "request body is required");
        return NULL;
    }
    jmin_err_t err = {0};
    jmin_val_t *root = jmin_parse(req->body, req->body_len, &err);
    if (root == NULL) {
        prospecta_http_res_set_error(res, 400, "invalid JSON body");
        return NULL;
    }
    if (jmin_type(root) != JMIN_OBJ) {
        jmin_free(root);
        prospecta_http_res_set_error(res, 400, "JSON body must be an object");
        return NULL;
    }
    return root;
}

/* =========================================================================
 * Source indexer routes: POST /index, POST /remove, POST /reconcile, GET /coverage
 * ========================================================================= */

static void handle_no_source_indexer(prospecta_http_response_t *res) {
    prospecta_http_res_set_error(res, 409, "no source configured (set PROSPECTA_SOURCE_SCHEMA)");
}

static void handle_index(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    (void)user_data;
    jmin_val_t *root = parse_json_object_body(req, res);
    if (root == NULL) {
        return;
    }
    const char *kind = jmin_obj_get_str(root, "kind", NULL);
    if (kind == NULL || kind[0] == '\0') {
        jmin_free(root);
        prospecta_http_res_set_error(res, 400, "kind is required");
        return;
    }
    jmin_free(root);
    handle_no_source_indexer(res);
}

static void handle_remove(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    (void)user_data;
    jmin_val_t *root = parse_json_object_body(req, res);
    if (root == NULL) {
        return;
    }
    const char *kind = jmin_obj_get_str(root, "kind", NULL);
    const char *record_id = jmin_obj_get_str(root, "record_id", NULL);
    if (kind == NULL || kind[0] == '\0' || record_id == NULL || record_id[0] == '\0') {
        jmin_free(root);
        prospecta_http_res_set_error(res, 400, "kind and record_id are required");
        return;
    }
    jmin_free(root);
    handle_no_source_indexer(res);
}

static void handle_reconcile(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    (void)user_data;
    jmin_val_t *root = parse_json_object_body(req, res);
    if (root == NULL) {
        return;
    }
    const jmin_val_t *refs = jmin_obj_get(root, "references");
    if (refs == NULL || jmin_type(refs) != JMIN_ARR || jmin_arr_len(refs) == 0u) {
        jmin_free(root);
        prospecta_http_res_set_error(res, 400, "references must be a non-empty list of objects");
        return;
    }
    jmin_free(root);
    handle_no_source_indexer(res);
}

static void handle_coverage(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    (void)req;
    (void)user_data;
    handle_no_source_indexer(res);
}

/* =========================================================================
 * Retrieval convenience routes: POST /search, POST /recall, POST /ask
 * Delegates directly to prospecta_ep_handle_lookup (zero duplicate policy logic).
 * ========================================================================= */

static void delegate_to_lookup(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    prospecta_ep_parity_ctx_t *ctx,
    const char *single_key
) {
    if (ctx == NULL || ctx->lookup_ctx == NULL) {
        prospecta_http_res_set_error(res, 500, "lookup context not configured");
        return;
    }
    jmin_val_t *root = parse_json_object_body(req, res);
    if (root == NULL) {
        return;
    }
    if (jmin_obj_get(root, "questions") != NULL || jmin_obj_get(root, "task") != NULL) {
        jmin_free(root);
        prospecta_ep_handle_lookup(req, res, ctx->lookup_ctx);
        return;
    }
    const char *q = jmin_obj_get_str(root, single_key, NULL);
    if (q == NULL && strcmp(single_key, "query") != 0) {
        q = jmin_obj_get_str(root, "query", NULL);
    }
    if (q == NULL || q[0] == '\0') {
        jmin_free(root);
        prospecta_http_res_set_error(res, 400, "query/question or questions is required");
        return;
    }

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"questions\":[");
    jmin_sb_append_json_str(&sb, q);
    jmin_sb_append(&sb, "]");
    size_t n = jmin_obj_len(root);
    for (size_t i = 0; i < n; i++) {
        size_t klen = 0;
        const char *k = jmin_obj_key_at(root, i, &klen);
        const jmin_val_t *v = jmin_obj_val_at(root, i);
        if (strcmp(k, "query") == 0 || strcmp(k, "question") == 0) {
            continue;
        }
        jmin_sb_append_char(&sb, ',');
        jmin_sb_append_json_str_n(&sb, k, klen);
        jmin_sb_append_char(&sb, ':');
        jmin_serialize_sb(v, &sb);
    }
    jmin_sb_append_char(&sb, '}');
    jmin_free(root);

    size_t body_len = sb.len;
    char *rewritten = jmin_sb_take(&sb);
    if (rewritten == NULL) {
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    prospecta_http_request_t sub_req = *req;
    sub_req.body = rewritten;
    sub_req.body_len = body_len;
    prospecta_ep_handle_lookup(&sub_req, res, ctx->lookup_ctx);
    free(rewritten);
}

static void handle_search(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    delegate_to_lookup(req, res, (prospecta_ep_parity_ctx_t *)user_data, "query");
}

static void handle_recall(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    delegate_to_lookup(req, res, (prospecta_ep_parity_ctx_t *)user_data, "query");
}

static void handle_ask(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    delegate_to_lookup(req, res, (prospecta_ep_parity_ctx_t *)user_data, "question");
}

/* =========================================================================
 * Queryable Memory: POST /epochs/put, POST /epochs/get, POST /ghost-probe
 * ========================================================================= */

static void append_pg_text_array_literal(jmin_sb_t *sb, const jmin_val_t *arr) {
    jmin_sb_append_char(sb, '{');
    if (arr != NULL && jmin_type(arr) == JMIN_ARR) {
        size_t n = jmin_arr_len(arr);
        bool first = true;
        for (size_t i = 0; i < n; i++) {
            const char *s = jmin_as_str(jmin_arr_get(arr, i), NULL);
            if (s == NULL) {
                continue;
            }
            if (!first) {
                jmin_sb_append_char(sb, ',');
            }
            first = false;
            jmin_sb_append_char(sb, '"');
            for (const char *p = s; *p != '\0'; p++) {
                if (*p == '"' || *p == '\\') {
                    jmin_sb_append_char(sb, '\\');
                }
                jmin_sb_append_char(sb, *p);
            }
            jmin_sb_append_char(sb, '"');
        }
    }
    jmin_sb_append_char(sb, '}');
}

static void handle_epoch_put(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    prospecta_ep_parity_ctx_t *ctx = (prospecta_ep_parity_ctx_t *)user_data;
    jmin_val_t *root = parse_json_object_body(req, res);
    if (root == NULL) {
        return;
    }

    const char *bank_id = resolve_bank_id(root, ctx, res);
    if (bank_id == NULL) {
        jmin_free(root);
        return;
    }

    const char *agent_id = jmin_obj_get_str(root, "agent_id", NULL);
    const char *session_id = jmin_obj_get_str(root, "session_id", NULL);
    int64_t epoch_seq = 0;
    const jmin_val_t *seq_v = jmin_obj_get(root, "epoch_seq");
    const jmin_val_t *turns_v = jmin_obj_get(root, "turns");
    if (agent_id == NULL || agent_id[0] == '\0' ||
        session_id == NULL || session_id[0] == '\0' ||
        seq_v == NULL || !jmin_as_i64(seq_v, &epoch_seq) || epoch_seq < 0 ||
        turns_v == NULL || jmin_type(turns_v) != JMIN_ARR) {
        jmin_free(root);
        prospecta_http_res_set_error(res, 400, "agent_id, session_id, non-negative epoch_seq, and turns array are required");
        return;
    }

    const char *raw_wire_uri = jmin_obj_get_str(root, "raw_wire_uri", "");
    int64_t max_tool_chars = jmin_obj_get_i64(root, "max_tool_chars", 2000);
    const char *visibility_scope = jmin_obj_get_str(root, "visibility_scope", "shared");
    const jmin_val_t *acl_principals_v = jmin_obj_get(root, "acl_principals");
    const char *scope_id = jmin_obj_get_str(root, "scope_id", NULL);
    const char *standing = jmin_obj_get_str(root, "standing", "active");
    const jmin_val_t *prov_v = jmin_obj_get(root, "provenance_refs");

    /* Call Lean 4.36 EpochSkeletal FFI (0 LLM calls). */
    jmin_sb_t ffi_req;
    jmin_sb_init(&ffi_req);
    jmin_sb_append(&ffi_req, "{\"agent_id\":");
    jmin_sb_append_json_str(&ffi_req, agent_id);
    jmin_sb_append(&ffi_req, ",\"session_id\":");
    jmin_sb_append_json_str(&ffi_req, session_id);
    jmin_sb_append(&ffi_req, ",\"epoch_seq\":");
    jmin_sb_append_json_i64(&ffi_req, epoch_seq);
    jmin_sb_append(&ffi_req, ",\"raw_wire_uri\":");
    jmin_sb_append_json_str(&ffi_req, raw_wire_uri);
    jmin_sb_append(&ffi_req, ",\"max_tool_chars\":");
    jmin_sb_append_json_i64(&ffi_req, max_tool_chars);
    jmin_sb_append(&ffi_req, ",\"turns\":");
    jmin_serialize_sb(turns_v, &ffi_req);
    jmin_sb_append_char(&ffi_req, '}');

    char *ffi_req_str = jmin_sb_take(&ffi_req);
    if (ffi_req_str == NULL) {
        jmin_free(root);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }

    char *ffi_resp_str = prospecta_epoch_skeletonize_json(ffi_req_str);
    free(ffi_req_str);
    if (ffi_resp_str == NULL) {
        jmin_free(root);
        prospecta_http_res_set_error(res, 500, "Lean EpochSkeletal FFI failed");
        return;
    }

    jmin_val_t *skel = jmin_parse_cstr(ffi_resp_str, NULL);
    prospecta_core_free(ffi_resp_str);
    if (skel == NULL || strcmp(jmin_obj_get_str(skel, "status", ""), "ok") != 0) {
        const char *err_msg = skel != NULL ? jmin_obj_get_str(skel, "error", "skeletonize failed") : "skeletonize failed";
        prospecta_http_res_set_error(res, 400, err_msg);
        jmin_free(skel);
        jmin_free(root);
        return;
    }

    /* Render deterministic skeletal_text from Lean output turns. */
    jmin_sb_t text_sb;
    jmin_sb_init(&text_sb);
    const jmin_val_t *out_turns = jmin_obj_get(skel, "turns");
    size_t nt = jmin_arr_len(out_turns);
    for (size_t i = 0; i < nt; i++) {
        const jmin_val_t *t = jmin_arr_get(out_turns, i);
        if (i > 0) {
            jmin_sb_append_char(&text_sb, '\n');
        }
        jmin_sb_append_fmt(
            &text_sb,
            "[%s#%lld] %s",
            jmin_obj_get_str(t, "role", "user"),
            (long long)jmin_obj_get_i64(t, "turn_index", (int64_t)i),
            jmin_obj_get_str(t, "content", "")
        );
    }
    size_t skeletal_len = text_sb.len;
    char *skeletal_text = jmin_sb_take(&text_sb);
    if (skeletal_text == NULL) {
        jmin_free(skel);
        jmin_free(root);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }

    int64_t token_estimate = skeletal_len == 0 ? 0 : (int64_t)((skeletal_len + 3u) / 4u);
    if (skeletal_len > 0 && token_estimate < 1) {
        token_estimate = 1;
    }
    char sha256_hex[65];
    if (!prospecta_ep_retain_sha256_hex(skeletal_text, skeletal_len, sha256_hex)) {
        free(skeletal_text);
        jmin_free(skel);
        jmin_free(root);
        prospecta_http_res_set_error(res, 500, "digest unavailable");
        return;
    }

    const jmin_val_t *esc_v = jmin_obj_get(skel, "escape_pointers");
    char *esc_json = esc_v != NULL ? jmin_serialize(esc_v) : strdup("[]");
    char *prov_json = prov_v != NULL ? jmin_serialize(prov_v) : strdup("[]");

    jmin_sb_t pg_acl_sb;
    jmin_sb_init(&pg_acl_sb);
    append_pg_text_array_literal(&pg_acl_sb, acl_principals_v);
    char *pg_acl_str = jmin_sb_take(&pg_acl_sb);

    PGconn *pconn = NULL;
    if (!pg_acl_str || !prov_json || !esc_json || !ctx->pool ||
        prospecta_pg_pool_acquire(ctx->pool, &pconn) != PROSPECTA_PG_POOL_OK || !pconn) {
        free(pg_acl_str);
        free(prov_json);
        free(esc_json);
        free(skeletal_text);
        jmin_free(skel);
        jmin_free(root);
        prospecta_http_res_set_error(res, 503, "epoch storage unavailable");
        return;
    }
    {
        char seq_buf[32];
        char tok_buf[32];
        snprintf(seq_buf, sizeof(seq_buf), "%lld", (long long)epoch_seq);
        snprintf(tok_buf, sizeof(tok_buf), "%lld", (long long)token_estimate);
        const char *params[14] = {
            bank_id,
            agent_id,
            session_id,
            seq_buf,
            skeletal_text,
            tok_buf,
            esc_json != NULL ? esc_json : "[]",
            (raw_wire_uri != NULL && raw_wire_uri[0] != '\0') ? raw_wire_uri : NULL,
            sha256_hex,
            visibility_scope,
            pg_acl_str != NULL ? pg_acl_str : "{}",
            scope_id,
            standing,
            prov_json != NULL ? prov_json : "[]",
        };
        PGresult *pg_res = PQexecParams(
            pconn,
            "INSERT INTO skeletal_epochs ("
            "  bank_id, agent_id, session_id, epoch_seq,"
            "  skeletal_text, token_estimate, escape_pointers, raw_wire_uri,"
            "  content_sha256, visibility_scope, acl_principals, scope_id,"
            "  standing, provenance_refs"
            ") VALUES ("
            "  $1, $2, $3, $4::int,"
            "  $5, $6::int, $7::jsonb, $8,"
            "  $9, $10, $11::text[], $12,"
            "  $13, $14::jsonb"
            ") ON CONFLICT (bank_id, agent_id, session_id, epoch_seq) DO UPDATE SET "
            "  skeletal_text = EXCLUDED.skeletal_text,"
            "  token_estimate = EXCLUDED.token_estimate,"
            "  escape_pointers = EXCLUDED.escape_pointers,"
            "  raw_wire_uri = EXCLUDED.raw_wire_uri,"
            "  content_sha256 = EXCLUDED.content_sha256,"
            "  visibility_scope = EXCLUDED.visibility_scope,"
            "  acl_principals = EXCLUDED.acl_principals,"
            "  scope_id = EXCLUDED.scope_id,"
            "  standing = EXCLUDED.standing,"
            "  provenance_refs = EXCLUDED.provenance_refs",
            14,
            NULL,
            params,
            NULL,
            NULL,
            0
        );
        if (!pg_res || PQresultStatus(pg_res) != PGRES_COMMAND_OK ||
            strcmp(PQcmdTuples(pg_res), "1") != 0) {
            PQclear(pg_res);
            prospecta_pg_pool_release(ctx->pool, pconn);
            prospecta_http_res_set_error(res, 500, "epoch_put DB error");
            free(pg_acl_str);
            free(prov_json);
            free(esc_json);
            free(skeletal_text);
            jmin_free(skel);
            jmin_free(root);
            return;
        }
        PQclear(pg_res);
        prospecta_pg_pool_release(ctx->pool, pconn);
    }

    jmin_sb_t out;
    jmin_sb_init(&out);
    jmin_sb_append(&out, "{\"bank_id\":");
    jmin_sb_append_json_str(&out, bank_id);
    jmin_sb_append(&out, ",\"agent_id\":");
    jmin_sb_append_json_str(&out, agent_id);
    jmin_sb_append(&out, ",\"session_id\":");
    jmin_sb_append_json_str(&out, session_id);
    jmin_sb_append(&out, ",\"epoch_seq\":");
    jmin_sb_append_json_i64(&out, epoch_seq);
    jmin_sb_append(&out, ",\"skeletal_text\":");
    jmin_sb_append_json_str(&out, skeletal_text);
    jmin_sb_append(&out, ",\"token_estimate\":");
    jmin_sb_append_json_i64(&out, token_estimate);
    jmin_sb_append(&out, ",\"escape_pointers\":");
    jmin_sb_append(&out, esc_json != NULL ? esc_json : "[]");
    jmin_sb_append(&out, ",\"raw_wire_uri\":");
    jmin_sb_append_json_str_or_null(&out, (raw_wire_uri != NULL && raw_wire_uri[0] != '\0') ? raw_wire_uri : NULL);
    jmin_sb_append(&out, ",\"content_sha256\":");
    jmin_sb_append_json_str(&out, sha256_hex);
    jmin_sb_append(&out, ",\"visibility_scope\":");
    jmin_sb_append_json_str(&out, visibility_scope);
    jmin_sb_append(&out, ",\"standing\":");
    jmin_sb_append_json_str(&out, standing);
    jmin_sb_append_char(&out, '}');

    char *out_str = jmin_sb_take(&out);
    prospecta_http_res_set_json(res, 200, out_str != NULL ? out_str : "{}");
    free(out_str);
    free(pg_acl_str);
    free(prov_json);
    free(esc_json);
    free(skeletal_text);
    jmin_free(skel);
    jmin_free(root);
}

static bool lean_can_see_epoch(
    const jmin_val_t *acl_v,
    const char *visibility_scope,
    const char *acl_principals_json,
    const char *scope_id,
    const char *standing,
    const char *provenance_json,
    const jmin_val_t *retracted_v
) {
    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"acl\":");
    if (acl_v != NULL && jmin_type(acl_v) == JMIN_OBJ) {
        jmin_serialize_sb(acl_v, &sb);
    } else {
        jmin_sb_append(&sb, "{\"principal\":\"anonymous\",\"authorized_scopes\":[],\"allow_shared\":true}");
    }
    jmin_sb_append(&sb, ",\"scope\":{\"kind\":");
    jmin_sb_append_json_str(&sb, visibility_scope != NULL ? visibility_scope : "shared");
    jmin_sb_append(&sb, ",\"principals\":");
    jmin_sb_append(&sb, acl_principals_json != NULL ? acl_principals_json : "[]");
    jmin_sb_append(&sb, ",\"scope_id\":");
    jmin_sb_append_json_str_or_null(&sb, scope_id);
    jmin_sb_append(&sb, "},\"standing\":");
    jmin_sb_append_json_str(&sb, standing != NULL ? standing : "active");
    jmin_sb_append(&sb, ",\"provenance\":");
    jmin_sb_append(&sb, provenance_json != NULL ? provenance_json : "[]");
    jmin_sb_append(&sb, ",\"retracted_sources\":");
    if (retracted_v != NULL && jmin_type(retracted_v) == JMIN_ARR) {
        jmin_serialize_sb(retracted_v, &sb);
    } else {
        jmin_sb_append(&sb, "[]");
    }
    jmin_sb_append_char(&sb, '}');

    char *req_str = jmin_sb_take(&sb);
    if (req_str == NULL) {
        return false;
    }
    char *resp_str = prospecta_ghost_can_see_epoch_json(req_str);
    free(req_str);
    if (resp_str == NULL) {
        return false;
    }
    jmin_val_t *resp = jmin_parse_cstr(resp_str, NULL);
    prospecta_core_free(resp_str);
    bool allowed = resp != NULL &&
                   strcmp(jmin_obj_get_str(resp, "status", ""), "ok") == 0 &&
                   jmin_obj_get_bool(resp, "allowed", false);
    jmin_free(resp);
    return allowed;
}

static void handle_epoch_get(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    prospecta_ep_parity_ctx_t *ctx = (prospecta_ep_parity_ctx_t *)user_data;
    jmin_val_t *root = parse_json_object_body(req, res);
    if (root == NULL) {
        return;
    }

    const char *bank_id = resolve_bank_id(root, ctx, res);
    if (bank_id == NULL) {
        jmin_free(root);
        return;
    }

    const char *agent_id = jmin_obj_get_str(root, "agent_id", NULL);
    const char *session_id = jmin_obj_get_str(root, "session_id", NULL);
    int64_t epoch_seq = 0;
    const jmin_val_t *seq_v = jmin_obj_get(root, "epoch_seq");
    if (agent_id == NULL || agent_id[0] == '\0' ||
        session_id == NULL || session_id[0] == '\0' ||
        seq_v == NULL || !jmin_as_i64(seq_v, &epoch_seq) || epoch_seq < 0) {
        jmin_free(root);
        prospecta_http_res_set_error(res, 400, "agent_id, session_id, and non-negative epoch_seq are required");
        return;
    }

    PGconn *pconn = NULL;
    if (ctx->pool == NULL || prospecta_pg_pool_acquire(ctx->pool, &pconn) != PROSPECTA_PG_POOL_OK) {
        jmin_free(root);
        prospecta_http_res_set_error(res, 503, "database unavailable");
        return;
    }

    char seq_buf[32];
    snprintf(seq_buf, sizeof(seq_buf), "%lld", (long long)epoch_seq);
    const char *params[4] = {bank_id, agent_id, session_id, seq_buf};
    PGresult *pg_res = PQexecParams(
        pconn,
        "SELECT bank_id, agent_id, session_id, epoch_seq,"
        "       skeletal_text, token_estimate, escape_pointers::text, raw_wire_uri,"
        "       content_sha256, visibility_scope, COALESCE(to_json(acl_principals)::text, '[]'), scope_id,"
        "       standing, provenance_refs::text "
        "FROM skeletal_epochs "
        "WHERE bank_id = $1 AND agent_id = $2 AND session_id = $3 AND epoch_seq = $4::int "
        "AND NOT EXISTS (SELECT FROM retracted_sources r WHERE r.bank_id = $1 "
        "AND skeletal_epochs.provenance_refs @> jsonb_build_array(jsonb_build_object('source_key', r.source_key)))",
        4,
        NULL,
        params,
        NULL,
        NULL,
        0
    );
    if (PQresultStatus(pg_res) != PGRES_TUPLES_OK) {
        PQclear(pg_res);
        prospecta_pg_pool_release(ctx->pool, pconn);
        jmin_free(root);
        prospecta_http_res_set_error(res, 500, "epoch_get query failed");
        return;
    }
    if (PQntuples(pg_res) == 0) {
        PQclear(pg_res);
        prospecta_pg_pool_release(ctx->pool, pconn);
        jmin_free(root);
        prospecta_http_res_set_error(res, 404, "epoch not found");
        return;
    }

    const char *vis_scope = PQgetvalue(pg_res, 0, 9);
    const char *acl_json = PQgetvalue(pg_res, 0, 10);
    const char *scope_id = PQgetisnull(pg_res, 0, 11) ? NULL : PQgetvalue(pg_res, 0, 11);
    const char *standing = PQgetvalue(pg_res, 0, 12);
    const char *prov_json = PQgetvalue(pg_res, 0, 13);

    bool allowed = lean_can_see_epoch(
        jmin_obj_get(root, "acl"),
        vis_scope,
        acl_json,
        scope_id,
        standing,
        prov_json,
        jmin_obj_get(root, "retracted_sources")
    );
    if (!allowed) {
        PQclear(pg_res);
        prospecta_pg_pool_release(ctx->pool, pconn);
        jmin_free(root);
        prospecta_http_res_set_error(res, 404, "epoch not found");
        return;
    }

    jmin_sb_t out;
    jmin_sb_init(&out);
    jmin_sb_append(&out, "{\"epoch\":{\"bank_id\":");
    jmin_sb_append_json_str(&out, PQgetvalue(pg_res, 0, 0));
    jmin_sb_append(&out, ",\"agent_id\":");
    jmin_sb_append_json_str(&out, PQgetvalue(pg_res, 0, 1));
    jmin_sb_append(&out, ",\"session_id\":");
    jmin_sb_append_json_str(&out, PQgetvalue(pg_res, 0, 2));
    jmin_sb_append(&out, ",\"epoch_seq\":");
    jmin_sb_append_json_i64(&out, strtoll(PQgetvalue(pg_res, 0, 3), NULL, 10));
    jmin_sb_append(&out, ",\"skeletal_text\":");
    jmin_sb_append_json_str(&out, PQgetvalue(pg_res, 0, 4));
    jmin_sb_append(&out, ",\"token_estimate\":");
    jmin_sb_append_json_i64(&out, strtoll(PQgetvalue(pg_res, 0, 5), NULL, 10));
    jmin_sb_append(&out, ",\"escape_pointers\":");
    jmin_sb_append(&out, PQgetvalue(pg_res, 0, 6));
    jmin_sb_append(&out, ",\"raw_wire_uri\":");
    jmin_sb_append_json_str_or_null(&out, PQgetisnull(pg_res, 0, 7) ? NULL : PQgetvalue(pg_res, 0, 7));
    jmin_sb_append(&out, ",\"content_sha256\":");
    jmin_sb_append_json_str(&out, PQgetvalue(pg_res, 0, 8));
    jmin_sb_append(&out, ",\"visibility_scope\":");
    jmin_sb_append_json_str(&out, vis_scope);
    jmin_sb_append(&out, ",\"acl_principals\":");
    jmin_sb_append(&out, acl_json);
    jmin_sb_append(&out, ",\"scope_id\":");
    jmin_sb_append_json_str_or_null(&out, scope_id);
    jmin_sb_append(&out, ",\"standing\":");
    jmin_sb_append_json_str(&out, standing);
    jmin_sb_append(&out, ",\"provenance_refs\":");
    jmin_sb_append(&out, prov_json);
    jmin_sb_append(&out, "}}");

    PQclear(pg_res);
    prospecta_pg_pool_release(ctx->pool, pconn);
    jmin_free(root);

    char *out_str = jmin_sb_take(&out);
    prospecta_http_res_set_json(res, 200, out_str != NULL ? out_str : "{}");
    free(out_str);
}

static void handle_ghost_probe(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    prospecta_ep_parity_ctx_t *ctx = (prospecta_ep_parity_ctx_t *)user_data;
    jmin_val_t *root = parse_json_object_body(req, res);
    if (root == NULL) {
        return;
    }

    const char *bank_id = resolve_bank_id(root, ctx, res);
    if (bank_id == NULL) {
        jmin_free(root);
        return;
    }

    const jmin_val_t *questions_v = jmin_obj_get(root, "questions");
    const char *engine_req = jmin_obj_get_str(root, "engine", "auto");
    bool has_questions = questions_v != NULL && jmin_type(questions_v) == JMIN_ARR && jmin_arr_len(questions_v) > 0u;
    const char *chosen_engine = (strcmp(engine_req, "A") == 0 || (strcmp(engine_req, "auto") == 0 && !has_questions)) ? "A" : "C";

    const bool enabled = queryable_memory_enabled_env();
    const jmin_val_t *epochs_v = jmin_obj_get(root, "epochs");
    /* Inline probe evaluation is available, but no stored-epoch inference backend yet. */
    if (!enabled || !epochs_v || jmin_type(epochs_v) != JMIN_ARR || jmin_arr_len(epochs_v) == 0) {
        jmin_sb_t out;
        jmin_sb_init(&out);
        jmin_sb_append(&out, "{\"engine\":");
        jmin_sb_append_json_str(&out, chosen_engine);
        jmin_sb_append(&out, ",\"answers\":[],\"clues\":[],\"escalated\":[],\"citations\":[],\"degraded\":true,\"reason\":");
        jmin_sb_append_json_str(&out, enabled ? "archive_probe_unavailable" : "feature_disabled");
        jmin_sb_append_char(&out, '}');
        char *out_str = jmin_sb_take(&out);
        prospecta_http_res_set_json(res, 200, out_str != NULL ? out_str : "{}");
        free(out_str);
        jmin_free(root);
        return;
    }

    /* Filter inline epochs (if provided) through Lean can_ghost_see_epoch BEFORE any probe. */
    const jmin_val_t *acl_v = jmin_obj_get(root, "acl");
    const jmin_val_t *retracted_v = jmin_obj_get(root, "retracted_sources");
    int64_t visible_count = 0;
    if (epochs_v != NULL && jmin_type(epochs_v) == JMIN_ARR) {
        size_t ne = jmin_arr_len(epochs_v);
        for (size_t i = 0; i < ne; i++) {
            const jmin_val_t *ep = jmin_arr_get(epochs_v, i);
            char *acl_p = jmin_obj_get(ep, "acl_principals") != NULL
                              ? jmin_serialize(jmin_obj_get(ep, "acl_principals"))
                              : strdup("[]");
            char *prov_p = jmin_obj_get(ep, "provenance_refs") != NULL
                               ? jmin_serialize(jmin_obj_get(ep, "provenance_refs"))
                               : strdup("[]");
            if (lean_can_see_epoch(
                    acl_v,
                    jmin_obj_get_str(ep, "visibility_scope", "shared"),
                    acl_p,
                    jmin_obj_get_str(ep, "scope_id", NULL),
                    jmin_obj_get_str(ep, "standing", "active"),
                    prov_p,
                    retracted_v)) {
                visible_count++;
            }
            free(acl_p);
            free(prov_p);
        }
    }

    /* Approach C: compile MCQ probe via Lean GhostProbe FFI. */
    char *compiled_json = NULL;
    if (strcmp(chosen_engine, "C") == 0 && has_questions) {
        jmin_sb_t c_req;
        jmin_sb_init(&c_req);
        jmin_sb_append(&c_req, "{\"questions\":");
        jmin_serialize_sb(questions_v, &c_req);
        jmin_sb_append_char(&c_req, '}');
        char *c_req_str = jmin_sb_take(&c_req);
        if (c_req_str != NULL) {
            compiled_json = prospecta_ghost_probe_compile_json(c_req_str);
            free(c_req_str);
        }
    }

    /* Optional escalation evaluation via Lean GhostProbe FFI if epoch_answers provided. */
    char *escalated_json = NULL;
    const jmin_val_t *answers_v = jmin_obj_get(root, "epoch_answers");
    if (answers_v != NULL && jmin_type(answers_v) == JMIN_ARR && jmin_arr_len(answers_v) > 0u) {
        jmin_sb_t e_req;
        jmin_sb_init(&e_req);
        jmin_sb_append(&e_req, "{\"needs_analysis_threshold_pct\":");
        jmin_sb_append_json_i64(&e_req, jmin_obj_get_i64(root, "needs_analysis_threshold_pct", 20));
        jmin_sb_append(&e_req, ",\"entropy_threshold_pct\":");
        jmin_sb_append_json_i64(&e_req, jmin_obj_get_i64(root, "entropy_threshold_pct", 50));
        jmin_sb_append(&e_req, ",\"epoch_answers\":");
        jmin_serialize_sb(answers_v, &e_req);
        jmin_sb_append_char(&e_req, '}');
        char *e_req_str = jmin_sb_take(&e_req);
        if (e_req_str != NULL) {
            char *e_resp_str = prospecta_ghost_probe_escalate_json(e_req_str);
            free(e_req_str);
            if (e_resp_str != NULL) {
                jmin_val_t *e_resp = jmin_parse_cstr(e_resp_str, NULL);
                prospecta_core_free(e_resp_str);
                if (e_resp != NULL && strcmp(jmin_obj_get_str(e_resp, "status", ""), "ok") == 0) {
                    const jmin_val_t *esc_arr = jmin_obj_get(e_resp, "escalated");
                    if (esc_arr != NULL) {
                        escalated_json = jmin_serialize(esc_arr);
                    }
                }
                jmin_free(e_resp);
            }
        }
    }

    jmin_sb_t out;
    jmin_sb_init(&out);
    jmin_sb_append(&out, "{\"engine\":");
    jmin_sb_append_json_str(&out, chosen_engine);
    jmin_sb_append(&out, ",\"visible_epoch_count\":");
    jmin_sb_append_json_i64(&out, visible_count);
    if (compiled_json != NULL) {
        jmin_sb_append(&out, ",\"compiled_probe\":");
        jmin_sb_append(&out, compiled_json);
    }
    jmin_sb_append(&out, ",\"answers\":[],\"clues\":[],\"escalated\":");
    jmin_sb_append(&out, escalated_json != NULL ? escalated_json : "[]");
    jmin_sb_append(&out, ",\"citations\":[],\"degraded\":false}");

    char *out_str = jmin_sb_take(&out);
    prospecta_http_res_set_json(res, 200, out_str != NULL ? out_str : "{}");
    free(out_str);
    free(escalated_json);
    if (compiled_json != NULL) {
        prospecta_core_free(compiled_json);
    }
    jmin_free(root);
}

int prospecta_ep_parity_register(
    prospecta_http_server_t *srv,
    prospecta_ep_parity_ctx_t *ctx
) {
    if (srv == NULL || ctx == NULL) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "POST", "/index", handle_index, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/remove", handle_remove, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/reconcile", handle_reconcile, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "GET", "/coverage", handle_coverage, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/search", handle_search, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/recall", handle_recall, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/ask", handle_ask, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/epochs/put", handle_epoch_put, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/epochs/get", handle_epoch_get, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/ghost-probe", handle_ghost_probe, ctx) != 0) return -1;
    return 0;
}
