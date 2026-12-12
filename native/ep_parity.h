#ifndef PROSPECTA_EP_PARITY_H
#define PROSPECTA_EP_PARITY_H

#include "ep_lookup_lung.h"
#include "http_server.h"
#include "pg_pool.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct prospecta_ep_parity_ctx {
    prospecta_pg_pool_t *pool;
    const char *default_bank_id;
    prospecta_ep_lookup_lung_ctx_t *lookup_ctx;
} prospecta_ep_parity_ctx_t;

/**
 * Register remaining parity routes on `srv`:
 *   - Source indexer routes: POST /index, POST /remove, POST /reconcile, GET /coverage
 *   - Retrieval convenience routes: POST /search, POST /recall, POST /ask
 *   - v1.4.0 Queryable Memory routes: POST /epoch/put, POST /epoch/get, POST /ghost-probe
 *     (plus /epochs/put, /epochs/get, /ghost_probe aliases)
 */
int prospecta_ep_parity_register(
    prospecta_http_server_t *srv,
    prospecta_ep_parity_ctx_t *ctx
);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_EP_PARITY_H */
