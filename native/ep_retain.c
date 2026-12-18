#define _POSIX_C_SOURCE 200809L

#include "ep_retain_banks.h"
#include "engine_http.h"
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

static const char *ctx_default_bank(const prospecta_ep_retain_banks_ctx_t *ctx) {
    if (ctx != NULL && ctx->default_bank_id != NULL && ctx->default_bank_id[0] != '\0') {
        return ctx->default_bank_id;
    }
    return "default";
}

static engine_host_t host(const prospecta_ep_retain_banks_ctx_t *ctx, PGconn *borrowed) {
    return (engine_host_t){ctx->pool, borrowed, ctx->embed_client, ctx->default_embedding_dim};
}

void prospecta_ep_handle_retain(const prospecta_http_request_t *req, prospecta_http_response_t *res,
                                void *user_data) {
    const prospecta_ep_retain_banks_ctx_t *ctx = user_data;
    if (!res) return;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }
    if (!req) {
        prospecta_http_res_set_error(res, 400, "invalid request");
        return;
    }
    engine_host_t h = host(ctx, NULL);
    engine_http(&h, "notes.retain", ctx_default_bank(ctx), req->body, req->body_len, res);
}

/* Bridge the two existing in-process callers to the same command wire. */
static char *retain_id(void *data, PGconn *conn, const char *bank, const char *source,
                       const char *content, const char *tags, const char *metadata,
                       int *status, char **error) {
    const prospecta_ep_retain_banks_ctx_t *ctx = data;
    if (error) *error = NULL;
    if (status) *status = 503;
    if (!ctx || !ctx->pool) return NULL;
    engine_host_t h = host(ctx, conn);
    jmin_sb_t request;
    jmin_sb_init(&request);
    jmin_sb_append(&request, "{\"source\":");
    jmin_sb_append_json_str_or_null(&request, source);
    jmin_sb_append(&request, ",\"content\":");
    jmin_sb_append_json_str_or_null(&request, content);
    jmin_sb_append(&request, ",\"tags\":");
    jmin_sb_append(&request, tags);
    jmin_sb_append(&request, ",\"metadata\":");
    jmin_sb_append(&request, metadata);
    jmin_sb_append(&request, conn ? "}" : ",\"create\":true}");
    char *reply = NULL;
    int rc = request.oom ? 503 : prospecta_engine_run(&h, conn ? "notes.promote" : "notes.retain",
        bank ? bank : "", request.data, request.len, &reply);
    jmin_sb_free(&request);
    if (rc != 200) {
        if (status) *status = (rc == 400 || rc == 409) ? rc : 503;
        if (error) *error = reply;
        else free(reply);
        return NULL;
    }
    jmin_val_t *result = jmin_parse_cstr(reply, NULL);
    free(reply);
    char *id = dup_str(jmin_obj_get_str(result, "document_id", NULL));
    jmin_free(result);
    if (id && status) *status = 0;
    return id;
}

char *prospecta_promote_in_transaction(
    void *data, const char *target, const char *origin_bank, const char *origin_id,
    const char *source, const char *content, const char *tags, const char *metadata,
    char **error, PGconn *conn) {
    (void)origin_bank; (void)origin_id; /* Already bound by the locked promotion claim. */
    if (!conn || !tags || !metadata) return NULL;
    return retain_id(data, conn, target, source, content, tags, metadata, NULL, error);
}

char *prospecta_ep_retain_note(void *data, const char *bank, const char *text, const char *source,
                               int *status, char **error) {
    return retain_id(data, NULL, bank, source, text, "[]", "{}", status, error);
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
