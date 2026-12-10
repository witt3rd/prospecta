#ifndef PROSPECTA_EP_LOOKUP_LUNG_H
#define PROSPECTA_EP_LOOKUP_LUNG_H

#include "embed_client.h"
#include "http_server.h"
#include "pg_pool.h"

#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Optional callback invoked by POST /lung-memory/1 when `op == "retain"`.
 *
 * Implementations should retain `text` under `(bank_id, source)` (creating `bank_id`
 * if it does not yet exist) and return a newly allocated NUL-terminated document UUID
 * string (freed via free()). On failure, return NULL and optionally set `*out_status`
 * (e.g. 400 for malformed input, 409 for dimension conflict, 503 for provider error)
 * and `*out_err` (newly allocated, freed via free()).
 */
typedef char *(*prospecta_ep_lung_retain_fn)(
    void *user_data,
    const char *bank_id,
    const char *text,
    const char *source,
    int *out_status,
    char **out_err
);

/**
 * Configuration / shared dependencies for the /lookup and /lung-memory/1 handlers.
 */
typedef struct prospecta_ep_lookup_lung_ctx {
    prospecta_pg_pool_t *pool;             /* Required Postgres connection pool. */
    prospecta_embed_client_t *embed_client;/* Optional embeddings client for semantic retrieval / retain. */
    const char *default_bank_id;           /* Default bank when `bank` is omitted; NULL -> "default". */
    bool zdr_attested;                     /* True iff PROSPECTA_ZDR_ATTESTED == "1". */
    prospecta_ep_lung_retain_fn retain_fn; /* Optional callback for lung-memory/1 op="retain". */
    void *retain_user_data;                /* Opaque user data passed to `retain_fn`. */
} prospecta_ep_lookup_lung_ctx_t;

/**
 * HTTP route handler for POST /lookup.
 * Supports both `{"questions": [...], ...}` and `{"task": {"title", "ask", ...}, ...}`.
 * `user_data` must point to a valid `prospecta_ep_lookup_lung_ctx_t`.
 */
void prospecta_ep_handle_lookup(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
);

/**
 * HTTP route handler for POST /lung-memory/1.
 * Supports `recall`, `search`, `retain`, `delete_bank`, `record_feedback`, `accounting`,
 * `doc_get`, `doc_put`, `doc_list`, and `doc_history`.
 * `user_data` must point to a valid `prospecta_ep_lookup_lung_ctx_t`.
 */
void prospecta_ep_handle_lung_memory(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
);

/**
 * Register POST /lookup and POST /lung-memory/1 on `srv`.
 * `ctx` must outlive `srv` (or until `srv` is destroyed).
 * Returns 0 on success, -1 on invalid arguments or route registration failure.
 */
int prospecta_ep_lookup_lung_register(
    prospecta_http_server_t *srv,
    prospecta_ep_lookup_lung_ctx_t *ctx
);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_EP_LOOKUP_LUNG_H */
