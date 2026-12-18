#ifndef PROSPECTA_EP_RETAIN_BANKS_H
#define PROSPECTA_EP_RETAIN_BANKS_H

#include "embed_client.h"
#include <libpq-fe.h>
#include "http_server.h"
#include "pg_pool.h"

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

bool prospecta_create_bank_indexes(PGconn *conn, const char *bank, int64_t dim);

/**
 * Configuration / shared dependencies for the /banks, /banks/profile,
 * /retain, and programmatic note-retain callback handlers.
 */
typedef struct prospecta_ep_retain_banks_ctx {
    prospecta_pg_pool_t *pool;              /* Required Postgres connection pool. */
    prospecta_embed_client_t *embed_client; /* Optional embeddings client for /retain and dim probe. */
    const char *default_bank_id;            /* Default bank when `bank` is omitted; NULL -> "default". */
    uint32_t default_embedding_dim;         /* Optional PROSPECTA_EMBEDDING_DIM override; 0 -> probe embed_client. */
} prospecta_ep_retain_banks_ctx_t;

/**
 * HTTP route handler for GET /banks.
 * Returns `{"banks": [...]}` ordered by `bank_id`.
 * `user_data` must point to a valid `prospecta_ep_retain_banks_ctx_t`.
 */
void prospecta_ep_handle_banks_list(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
);

/**
 * HTTP route handler for POST /banks.
 * Body: {"bank_id": "<id>", "embedding_dim"?: <int>, "embedding_model_id"?: <str>,
 *        "mission"?: <str>, "retain_mission"?: <str>, "profile"?: <str>, "profile_config"?: {...}}
 * `user_data` must point to a valid `prospecta_ep_retain_banks_ctx_t`.
 */
void prospecta_ep_handle_banks_create(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
);

/**
 * HTTP route handler for GET /banks/profile?bank=.
 * Returns `{"bank_id", "profile", "profile_config", "effective_profile_config"}`.
 * `user_data` must point to a valid `prospecta_ep_retain_banks_ctx_t`.
 */
void prospecta_ep_handle_bank_profile_get(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
);

/**
 * HTTP route handler for POST /banks/profile.
 * Body: {"bank" | "bank_id"?, "profile"?, "profile_config"?}
 * `user_data` must point to a valid `prospecta_ep_retain_banks_ctx_t`.
 */
void prospecta_ep_handle_bank_profile_set(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
);

/**
 * HTTP route handler for POST /retain.
 * Body: {"content": <str>, "source": <str>, "bank"?: <str>, "create"?: <bool>,
 *        "tags"?: [<str>, ...], "metadata"?: {"created_on"?: "YYYY-MM-DD", ...}}
 * Returns `{"document_id": "<uuid>", "status": "created"|"replaced"|"unchanged"}`.
 * `user_data` must point to a valid `prospecta_ep_retain_banks_ctx_t`.
 */
void prospecta_ep_handle_retain(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
);

/* Uses the caller-owned dream transaction. */
char *prospecta_promote_in_transaction(
    void *user_data, const char *target, const char *origin_bank, const char *origin_id,
    const char *source, const char *content, const char *tags_json, const char *metadata_json,
    char **out_err, PGconn *conn);

/**
 * Programmatic retain callback (used e.g. by dream promote_from_staging).
 *
 * Retains `text` under `(bank_id, source)` (creating `bank_id` if missing).
 *
 * Retains `text` under `(bank_id, source)` (creating `bank_id` if it does not yet exist)
 * and returns a newly allocated NUL-terminated document UUID string (freed via free()).
 * On failure, returns NULL and sets `*out_status` (400, 409, or 503) and `*out_err`
 * (newly allocated, freed via free()).
 * `user_data` must point to a valid `prospecta_ep_retain_banks_ctx_t`.
 */
char *prospecta_ep_retain_note(
    void *user_data,
    const char *bank_id,
    const char *text,
    const char *source,
    int *out_status,
    char **out_err
);

/**
 * Register GET /banks, POST /banks, GET /banks/profile, POST /banks/profile,
 * and POST /retain (unlimited body size via `prospecta_http_server_route_ex`) on `srv`.
 * `ctx` must outlive `srv` (or until `srv` is destroyed).
 * Returns 0 on success, -1 on invalid arguments or route registration failure.
 */
int prospecta_ep_retain_banks_register(
    prospecta_http_server_t *srv,
    prospecta_ep_retain_banks_ctx_t *ctx
);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_EP_RETAIN_BANKS_H */
