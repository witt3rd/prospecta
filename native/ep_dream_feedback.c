#define _POSIX_C_SOURCE 200809L

#include "ep_dream_feedback.h"
#include "engine_http.h"
static const char *ctx_default_bank(const prospecta_ep_dream_feedback_ctx_t *ctx) {
    if (ctx && ctx->default_bank_id && ctx->default_bank_id[0] != '\0') {
        return ctx->default_bank_id;
    }
    return "default";
}

void prospecta_ep_handle_feedback(const prospecta_http_request_t *req, prospecta_http_response_t *res,
                                   void *user_data) {
    const prospecta_ep_dream_feedback_ctx_t *ctx = user_data;
    if (!req || !res) return;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }
    engine_host_t host = {.pool = ctx->pool};
    engine_http(&host, "feedback.record", ctx_default_bank(ctx), req->body, req->body_len, res);
}

void prospecta_ep_handle_accounting(const prospecta_http_request_t *req, prospecta_http_response_t *res,
                                     void *user_data) {
    const prospecta_ep_dream_feedback_ctx_t *ctx = user_data;
    if (!req || !res) return;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }
    engine_host_t host = {.pool = ctx->pool};
    const char *query = req->query ? req->query : "";
    if (strstr(query, "%00")) {
        prospecta_http_res_set_error(res, 400, "invalid query parameter");
        return;
    }
    size_t size = strlen(query) + 1;
    char *field = malloc(size);
    if (!field) {
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    jmin_sb_t request;
    jmin_sb_init(&request);
    jmin_sb_append(&request, "{\"bank\":");
    jmin_sb_append_json_str_or_null(&request, prospecta_http_query_param(query, "bank", field, size) ? field : NULL);
    jmin_sb_append(&request, ",\"limit\":");
    jmin_sb_append_json_str_or_null(&request, prospecta_http_query_param(query, "limit", field, size) ? field : NULL);
    jmin_sb_append_char(&request, '}');
    free(field);
    if (request.oom) prospecta_http_res_set_error(res, 500, "out of memory");
    else engine_http(&host, "accounting.summary", ctx_default_bank(ctx), request.data, request.len, res);
    jmin_sb_free(&request);
}

void prospecta_ep_handle_dream(const prospecta_http_request_t *req, prospecta_http_response_t *res,
                                void *user_data) {
    const prospecta_ep_dream_feedback_ctx_t *ctx = user_data;
    if (!req || !res) return;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }
    engine_host_t host = {.pool = ctx->pool, .embed = ctx->embed_client};
    engine_http(&host, "dream.run", ctx_default_bank(ctx), req->body_len ? req->body : "{}",
                req->body_len ? req->body_len : 2, res);
}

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
