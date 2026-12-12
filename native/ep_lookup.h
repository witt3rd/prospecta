#ifndef PROSPECTA_EP_LOOKUP_H
#define PROSPECTA_EP_LOOKUP_H

#include "embed_client.h"
#include "http_server.h"
#include "pg_pool.h"

#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Configuration / shared dependencies for the /lookup and /docs/{get,put,list,history} handlers.
 */
typedef struct prospecta_ep_lookup_ctx {
    prospecta_pg_pool_t *pool;             /* Required Postgres connection pool. */
    prospecta_embed_client_t *embed_client;/* Optional embeddings client for semantic retrieval. */
    const char *default_bank_id;           /* Default bank when `bank` is omitted; NULL -> "default". */
    bool zdr_attested;                     /* True iff PROSPECTA_ZDR_ATTESTED == "1". */
} prospecta_ep_lookup_ctx_t;

/**
 * HTTP route handler for POST /lookup.
 * Supports both `{"questions": [...], ...}` and `{"task": {"title", "ask", ...}, ...}`.
 * `user_data` must point to a valid `prospecta_ep_lookup_ctx_t`.
 */
void prospecta_ep_handle_lookup(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
);

/**
 * Register POST /lookup and POST /docs/{get,put,list,history} on `srv`.
 * `ctx` must outlive `srv` (or until `srv` is destroyed).
 * Returns 0 on success, -1 on invalid arguments or route registration failure.
 */
int prospecta_ep_lookup_register(
    prospecta_http_server_t *srv,
    prospecta_ep_lookup_ctx_t *ctx
);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_EP_LOOKUP_H */
