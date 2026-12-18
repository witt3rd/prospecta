#define _POSIX_C_SOURCE 200809L

#include "ep_parity.h"
#include "engine_http.h"
#include "json_min.h"

static void dispatch(const prospecta_http_request_t *req, prospecta_http_response_t *res,
                      void *user_data, const char *command) {
    prospecta_ep_parity_ctx_t *ctx = user_data;
    if (!ctx || !ctx->lookup_ctx) {
        prospecta_http_res_set_error(res, 500, "lookup context not configured");
        return;
    }
    const prospecta_ep_lookup_ctx_t *lookup = ctx->lookup_ctx;
    engine_host_t host = {.pool = lookup->pool, .embed = lookup->embed_client};
    const char *bank = lookup->default_bank_id;
    engine_http(&host, command, bank && *bank ? bank : "default", req->body, req->body_len, res);
}

static void handle_index(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    dispatch(req, res, data, "source.index");
}

static void handle_remove(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    dispatch(req, res, data, "source.remove");
}

static void handle_reconcile(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    dispatch(req, res, data, "source.reconcile");
}

static void handle_coverage(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    const prospecta_ep_parity_ctx_t *ctx = data;
    engine_host_t host = {.pool = ctx ? ctx->pool : NULL};
    const char *keys[] = {"bank", "kind", "project", NULL};
    engine_http_query(&host, "source.coverage", ctx && ctx->default_bank_id ? ctx->default_bank_id : "default",
                      req->query, keys, res);
}

static void handle_search(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    dispatch(req, res, data, "notes.search");
}

static void handle_recall(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    dispatch(req, res, data, "notes.recall");
}

static void handle_expand(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    dispatch(req, res, data, "notes.expand");
}

static void handle_ask(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    dispatch(req, res, data, "notes.ask");
}

/* =========================================================================
 * Queryable Memory: POST /epochs/put, POST /epochs/get, POST /ghost-probe
 * ========================================================================= */

static void archive_command(const char *op, const prospecta_http_request_t *req,
                            prospecta_http_response_t *res, void *data) {
    const prospecta_ep_parity_ctx_t *ctx = data;
    const char *bank = ctx && ctx->default_bank_id ? ctx->default_bank_id : "prospecta";
    engine_host_t host = {.pool = ctx ? ctx->pool : NULL};
    engine_http(&host, op, bank, req->body, req->body_len, res);
}

static void handle_epoch_put(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    archive_command("epochs.put", req, res, data);
}

static void handle_epoch_get(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    archive_command("epochs.get", req, res, data);
}

static void handle_ghost_probe(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    archive_command("ghost.probe", req, res, data);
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
    if (prospecta_http_server_route_ex(srv, "POST", "/reconcile", handle_reconcile, ctx, 0u, true) != 0) return -1;
    if (prospecta_http_server_route(srv, "GET", "/coverage", handle_coverage, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/search", handle_search, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/recall", handle_recall, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/ask", handle_ask, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/expand", handle_expand, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/epochs/put", handle_epoch_put, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/epochs/get", handle_epoch_get, ctx) != 0) return -1;
    if (prospecta_http_server_route(srv, "POST", "/ghost-probe", handle_ghost_probe, ctx) != 0) return -1;
    return 0;
}
