#define _POSIX_C_SOURCE 200809L

#include "ep_parity.h"
#include "engine_http.h"
#include "json_min.h"

#include <ctype.h>
#include <libpq-fe.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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
 * Transport only. The engine validates input, resolves scope and runs providers.
 * ========================================================================= */
static void retrieval(const prospecta_http_request_t *req, prospecta_http_response_t *res,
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

static void handle_search(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    retrieval(req, res, data, "notes.search");
}

static void handle_recall(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    retrieval(req, res, data, "notes.recall");
}

static void handle_expand(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    retrieval(req, res, data, "notes.expand");
}

static void handle_ask(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    retrieval(req, res, data, "notes.ask");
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
    if (prospecta_http_server_route(srv, "POST", "/reconcile", handle_reconcile, ctx) != 0) return -1;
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
