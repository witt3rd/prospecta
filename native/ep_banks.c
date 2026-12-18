/* HTTP binding only. The same commands run without HTTP via engine.h. */
#include "ep_retain_banks.h"
#include "engine.h"
#include <stdlib.h>
#include <string.h>

static void dispatch(const char *command, const prospecta_http_request_t *req,
                     prospecta_http_response_t *res, void *data, bool query_bank) {
    const prospecta_ep_retain_banks_ctx_t *ctx = data;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }
    const char *bank = ctx->default_bank_id && *ctx->default_bank_id ? ctx->default_bank_id : "default";
    char *param = NULL;
    if (query_bank && req->query) {
        size_t size = strlen(req->query) + 1;
        param = malloc(size);
        if (!param) {
            prospecta_http_res_set_error(res, 500, "out of memory");
            return;
        }
        if (prospecta_http_query_param(req->query, "bank", param, size)) bank = param;
    }
    engine_host_t host = {ctx->pool, NULL, ctx->embed_client, ctx->default_embedding_dim};
    char *reply = NULL;
    int code = prospecta_engine_run(&host, command, bank, req->body, req->body_len, &reply);
    free(param);
    if (code == 200 && reply) prospecta_http_res_set_json_owned(res, code, reply, strlen(reply));
    else {
        prospecta_http_res_set_error(res, code, reply ? reply : "engine unavailable");
        free(reply);
    }
}

void prospecta_ep_handle_banks_list(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    dispatch("banks.list", req, res, data, false);
}
void prospecta_ep_handle_banks_create(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    dispatch("banks.create", req, res, data, false);
}
void prospecta_ep_handle_bank_profile_get(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    dispatch("banks.profile", req, res, data, true);
}
void prospecta_ep_handle_bank_profile_set(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data) {
    dispatch("banks.change", req, res, data, false);
}
