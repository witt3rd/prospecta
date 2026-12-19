#include "ep_lookup.h"
#include "engine_http.h"

static const char *ctx_default_bank(const prospecta_ep_lookup_ctx_t *ctx) {
    if (ctx && ctx->default_bank_id && ctx->default_bank_id[0] != '\0') {
        return ctx->default_bank_id;
    }
    return "default";
}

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

static void handle_docs_route(const prospecta_http_request_t *req,
                              prospecta_http_response_t *res, void *user_data) {
    const prospecta_ep_lookup_ctx_t *ctx = user_data;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 500, "service misconfigured");
        return;
    }
    const char *op = !strcmp(req->path, "/docs/put") ? "docs.put" :
                     !strcmp(req->path, "/docs/get") ? "docs.get" :
                     !strcmp(req->path, "/docs/index-status") ? "docs.index_status" :
                     !strcmp(req->path, "/docs/list") ? "docs.list" : "docs.history";
    const char *bank = ctx->default_bank_id;
    engine_host_t host = {.pool = ctx->pool, .embed = ctx->embed_client};
    engine_http_ex(&host, op, bank && *bank ? bank : "prospecta", req->body_len ? req->body : "{}",
                   req->body_len ? req->body_len : 2, res, ctx->zdr_attested);
}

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
    if (prospecta_http_server_route(srv, "POST", "/docs/index-status", handle_docs_route, ctx) != 0 ||
        prospecta_http_server_route(srv, "POST", "/docs/history", handle_docs_route, ctx) != 0) {
        return -1;
    }
    return 0;
}
