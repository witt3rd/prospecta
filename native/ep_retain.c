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

static bool exec_cmd_ok(PGconn *conn, const char *sql) {
    PGresult *r = PQexec(conn, sql);
    if (r == NULL) {
        return false;
    }
    bool ok = PQresultStatus(r) == PGRES_COMMAND_OK && !strcmp(PQcmdStatus(r), sql);
    PQclear(r);
    return ok;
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
    } else if (!prospecta_create_bank_indexes(conn, bank_id, dim)) {
        snprintf(errbuf, errcap, "failed to create bank indexes");
        return 500;
    }

    *out_dim = dim;
    return 0;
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
    PGconn *outer,
    retain_outcome_t *out,
    char *errbuf,
    size_t errcap
) {
    memset(out, 0, sizeof(*out));

    PGconn *conn = outer;
    if (!outer && (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || conn == NULL)) {
        snprintf(errbuf, errcap, "database busy, try again");
        return 503;
    }

    int64_t bank_dim = 0;
    int bank_rc = resolve_or_create_bank(conn, ctx, bank_id, create_bank, &bank_dim, errbuf, errcap);
    if (bank_rc != 0) {
        if (!outer) prospecta_pg_pool_release(ctx->pool, conn);
        return bank_rc;
    }

    char content_hash[65];
    if (!prospecta_ep_retain_sha256_hex(content, content_len, content_hash)) {
        if (!outer) prospecta_pg_pool_release(ctx->pool, conn);
        snprintf(errbuf, errcap, "digest unavailable");
        return 500;
    }

    /* Serialize caller metadata & tags and extract body/frontmatter fields */
    char *meta_json = (v_meta != NULL) ? jmin_serialize(v_meta) : dup_str("{}");
    char *tags_json = (v_tags != NULL) ? jmin_serialize(v_tags) : dup_str("[]");
    if (meta_json == NULL || tags_json == NULL) {
        free(meta_json);
        free(tags_json);
        if (!outer) prospecta_pg_pool_release(ctx->pool, conn);
        snprintf(errbuf, errcap, "out of memory");
        return 500;
    }

    char *tags_pg = prospecta_retain_pg_text_array_from_json(tags_json);
    if (tags_pg == NULL) {
        free(meta_json);
        free(tags_json);
        if (!outer) prospecta_pg_pool_release(ctx->pool, conn);
        snprintf(errbuf, errcap, "invalid tags array");
        return 400;
    }

    char *projection_json = prospecta_retain_projection(content, meta_json);
    jmin_val_t *projection = jmin_parse_cstr(projection_json, NULL);
    prospecta_core_free(projection_json);
    const char *body_text = jmin_obj_get_str(projection, "body", NULL);
    int64_t body_offset = jmin_obj_get_i64(projection, "offset", -1);
    char *doc_meta_json = jmin_serialize(jmin_obj_get(projection, "metadata"));
    if (!body_text || body_offset < 0 || !doc_meta_json) {
        jmin_free(projection);
        free(doc_meta_json);
        free(tags_pg);
        free(meta_json);
        free(tags_json);
        if (!outer) prospecta_pg_pool_release(ctx->pool, conn);
        snprintf(errbuf, errcap, "failed to project note fields");
        return 500;
    }

    char today_iso[11];
    prospecta_ep_retain_today_iso(today_iso);

    if (!outer && !exec_cmd_ok(conn, "BEGIN")) {
        jmin_free(projection);
        free(doc_meta_json);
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
        .created_on = jmin_obj_get_str(projection, "created_on", NULL),
        .today = today_iso,
        .person = jmin_obj_get_str(projection, "person", NULL),
        .source_kind = jmin_obj_get_str(projection, "source_kind", NULL),
        .update_mode = "append",
        .expected_dim = (bank_dim > 0 && bank_dim <= (int64_t)UINT32_MAX) ? (uint32_t)bank_dim : 0u,
        .chunk_max_chars = PROSPECTA_RETAIN_CHUNK_MAX_CHARS,
        .chunk_overlap = PROSPECTA_RETAIN_CHUNK_OVERLAP,
    };

    prospecta_retain_db_result_t db_res;
    prospecta_retain_db_status_t st = prospecta_retain_db_execute(conn, ctx->embed_client, &db_in, &db_res);

    jmin_free(projection);
    free(doc_meta_json);
    free(tags_pg);
    free(meta_json);
    free(tags_json);

    if (st != PROSPECTA_RETAIN_DB_OK) {
        if (!outer) exec_cmd_ok(conn, "ROLLBACK");
        if (!outer) prospecta_pg_pool_release(ctx->pool, conn);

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

    if (!outer && !exec_cmd_ok(conn, "COMMIT")) {
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_discard(ctx->pool, conn);
        prospecta_retain_db_result_free(&db_res);
        snprintf(errbuf, errcap, "failed to commit retain transaction");
        return 500;
    }

    if (!outer) prospecta_pg_pool_release(ctx->pool, conn);
    snprintf(out->document_id, sizeof(out->document_id), "%s", db_res.document_id);
    out->status = db_res.unchanged ? "unchanged" : db_res.replaced ? "replaced" : "created";
    prospecta_retain_db_result_free(&db_res);
    return 0;
}

char *prospecta_promote_in_transaction(
    void *user_data, const char *target, const char *origin_bank, const char *origin_id,
    const char *source, const char *content, const char *tags_json, const char *metadata_json,
    char **out_err, PGconn *conn)
{
    (void)origin_bank; (void)origin_id; /* Lean promotion claim attached the origin fields. */
    jmin_val_t *tags = jmin_parse_cstr(tags_json, NULL);
    jmin_val_t *meta = jmin_parse_cstr(metadata_json, NULL);
    retain_outcome_t out;
    char error[512] = "invalid promotion payload";
    int rc = conn && tags && meta && content && source
        ? execute_retain_flow(user_data, target, source, content, strlen(content), false,
                              tags, meta, conn, &out, error, sizeof(error)) : 500;
    jmin_free(tags);
    jmin_free(meta);
    if (rc != 0) {
        *out_err = dup_str(error);
        return NULL;
    }
    if (!prospecta_dream_accept_target(out.status)) {
        *out_err = dup_str("promotion target already exists");
        return NULL; /* caller rolls back the entire dream */
    }
    return dup_str(out.document_id);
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

    jmin_val_t *request = prospecta_retain_request(body, ctx_default_bank(ctx));
    jmin_free(body);
    const char *error = jmin_as_str(request, NULL);
    if (error) {
        prospecta_http_res_set_error(res, 400, error);
        jmin_free(request);
        return;
    }
    size_t content_len = 0;
    const char *content = jmin_as_str(jmin_obj_get(request, "content"), &content_len);
    const char *bank_id = jmin_obj_get_str(request, "bank", NULL);
    const char *source = jmin_obj_get_str(request, "source", NULL);
    bool create_bank = jmin_obj_get_bool(request, "create", false);
    const jmin_val_t *v_tags = jmin_obj_get(request, "tags");
    const jmin_val_t *v_meta = jmin_obj_get(request, "metadata");
    retain_outcome_t outcome;
    char errbuf[256];
    int rc = execute_retain_flow(
        ctx, bank_id, source, content, content_len, create_bank,
        v_tags, v_meta, NULL, &outcome, errbuf, sizeof(errbuf)
    );
    jmin_free(request);
    if (rc != 0) {
        prospecta_http_res_set_error(res, rc, errbuf);
        return;
    }
    char *json = prospecta_retain_reply(outcome.document_id, outcome.status);
    if (json) prospecta_http_res_set_json_owned(res, 200, json, strlen(json));
    else prospecta_http_res_set_error(res, 500, "retain reply unavailable");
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
    if (bank_id == NULL || !prospecta_source_is_valid_bank_id(bank_id)) {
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
        NULL, NULL, NULL, &outcome, errbuf, sizeof(errbuf)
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
