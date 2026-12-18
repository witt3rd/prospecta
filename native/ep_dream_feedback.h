#ifndef PROSPECTA_EP_DREAM_FEEDBACK_H
#define PROSPECTA_EP_DREAM_FEEDBACK_H

#include "http_server.h"
#include "pg_pool.h"

#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Optional callback invoked by POST /dream when applying a `promote_from_staging`
 * proposal (dry_run=false).
 *
 * Implementations should retain the note into `target_bank_id` and return a newly
 * allocated NUL-terminated promoted document UUID string (freed via free()), or
 * NULL if promotion failed (optionally setting `*out_err` to a newly allocated
 * error string, also freed via free()).
 */
typedef char *(*prospecta_ep_promote_fn)(
    void *user_data,
    const char *target_bank_id,
    const char *source_bank_id,
    const char *document_id,
    const char *source,
    const char *content,
    const char *tags_json,
    const char *metadata_json,
    char **out_err, PGconn *transaction
);

/**
 * Configuration / shared dependencies for the /feedback, /accounting, and /dream handlers.
 */
typedef struct prospecta_ep_dream_feedback_ctx {
    prospecta_pg_pool_t *pool;          /* Required Postgres connection pool. */
    const char *default_bank_id;        /* Default bank when `bank` is omitted; NULL -> "default". */
    prospecta_ep_promote_fn promote_fn; /* Optional callback for staging promotion. */
    void *promote_user_data;            /* Opaque user data passed to `promote_fn`. */
} prospecta_ep_dream_feedback_ctx_t;

/**
 * HTTP route handler for POST /feedback.
 * Body: {"document_id": "<uuid>", "signal": "<signal>", "bank"?: "<bank_id>", "context"?: {...}}
 * `user_data` must point to a valid `prospecta_ep_dream_feedback_ctx_t`.
 */
void prospecta_ep_handle_feedback(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
);

/**
 * HTTP route handler for GET /accounting?bank=&limit=.
 * `user_data` must point to a valid `prospecta_ep_dream_feedback_ctx_t`.
 */
void prospecta_ep_handle_accounting(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
);

/**
 * HTTP route handler for POST /dream.
 * Body: {"bank"?, "target_bank"?, "dry_run"?, "cosine_threshold"?, "jaccard_threshold"?,
 *        "promote_used_min"?, "limit"?, "include_superseded"?, "include_harmful"?, "as_of_date"?}
 * `user_data` must point to a valid `prospecta_ep_dream_feedback_ctx_t`.
 */
void prospecta_ep_handle_dream(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
);

/**
 * Register POST /feedback, GET /accounting, and POST /dream on `srv`.
 * `ctx` must outlive `srv` (or until `srv` is destroyed).
 * Returns 0 on success, -1 on invalid arguments or route registration failure.
 */
int prospecta_ep_dream_feedback_register(
    prospecta_http_server_t *srv,
    prospecta_ep_dream_feedback_ctx_t *ctx
);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_EP_DREAM_FEEDBACK_H */
