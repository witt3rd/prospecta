#ifndef PROSPECTA_HTTP_SERVER_H
#define PROSPECTA_HTTP_SERVER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * HTTP header name/value pair (both NUL-terminated).
 */
typedef struct {
    const char *name;
    const char *value;
} prospecta_http_header_t;

/**
 * Parsed incoming HTTP/1.x request passed to route handlers.
 */
typedef struct {
    const char *method;
    const char *target;
    const char *path;
    const char *query;
    const prospecta_http_header_t *headers;
    size_t num_headers;
    const char *body;
    size_t body_len;
} prospecta_http_request_t;

/* The compiled HTTP parser owns the borrowed request strings. */
void *prospecta_http_head(const void *bytes, size_t length, prospecta_http_request_t *req,
                          size_t *body_len, bool *keep_alive);
void prospecta_http_head_drop(void *head);

/**
 * Outgoing HTTP/1.x response populated by route handlers.
 */
typedef struct {
    int status;
    const char *content_type;
    char *body;
    size_t body_len;
    bool owns_body;
} prospecta_http_response_t;

char *prospecta_http_error_json(const char *message);
char *prospecta_http_reply_head(const prospecta_http_response_t *res, bool keep, bool head, size_t *send_len);

/**
 * Route handler callback.
 */
typedef void (*prospecta_http_route_fn)(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
);

/**
 * Configuration for creating a prospecta HTTP/1.1 server.
 */
typedef struct {
    const char *host;           /* Bind address; NULL defaults to "127.0.0.1". */
    uint16_t port;              /* Bind port; 0 selects an ephemeral port. */
    const char *bearer_token;   /* Optional Bearer token; required for non-loopback host. */
    size_t num_workers;         /* Worker threads; 0 defaults to 8. */
    size_t queue_capacity;      /* Bounded connection queue; 0 defaults to 256. */
    int listen_backlog;         /* listen() backlog; <= 0 defaults to 512. */
    size_t max_body_bytes;      /* Default max request body; 0 defaults to 1 MiB. */
    size_t max_header_bytes;    /* Max request header block; 0 defaults to 64 KiB. */
    int read_timeout_ms;        /* Socket I/O timeout in ms; <= 0 defaults to 30000. */
    prospecta_http_route_fn default_handler; /* Optional fallback when no route matches. */
    void *default_user_data;    /* User data for default_handler. */
} prospecta_http_server_config_t;

typedef struct prospecta_http_server prospecta_http_server_t;

/**
 * Return true iff `host` is a recognized loopback address
 * ("127.0.0.1", "localhost", "::1", or "[::1]").
 */
bool prospecta_http_is_loopback(const char *host);

/**
 * Constant-time check that `auth_header` equals "Bearer <expected_token>".
 * If `expected_token` is NULL or empty, returns true.
 */
bool prospecta_http_check_bearer(const char *auth_header, const char *expected_token);

/**
 * Case-insensitive lookup of a request header by name.
 * Returns NULL if not present.
 */
const char *prospecta_http_req_header(const prospecta_http_request_t *req, const char *name);

/**
 * Extract and URL-decode a single query parameter from `query` (without leading '?').
 * Returns true if `key` is found and fits in `out_buf`, false otherwise.
 */
bool prospecta_http_query_param(
    const char *query,
    const char *key,
    char *out_buf,
    size_t out_cap
);

/**
 * Populate `res` with a copy of `json_str` and Content-Type "application/json".
 */
void prospecta_http_res_set_json(
    prospecta_http_response_t *res,
    int status,
    const char *json_str
);

/**
 * Populate `res` taking ownership of `owned_json` (which will be freed via free()).
 */
void prospecta_http_res_set_json_owned(
    prospecta_http_response_t *res,
    int status,
    char *owned_json,
    size_t len
);

/**
 * Populate `res` with `{"error":"<escaped message>"}` and the given HTTP status.
 */
void prospecta_http_res_set_error(
    prospecta_http_response_t *res,
    int status,
    const char *message
);

/**
 * Create, bind, and listen on an HTTP/1.1 server.
 * Enforces the loopback guard: refuses non-loopback `host` without a non-empty `bearer_token`.
 * Returns NULL on configuration error, loopback guard failure, or socket bind failure.
 */
prospecta_http_server_t *prospecta_http_server_create(const prospecta_http_server_config_t *cfg);

/**
 * Register a route for exact `(method, path)` dispatch.
 * Returns 0 on success, -1 on invalid arguments or allocation failure.
 */
int prospecta_http_server_route(
    prospecta_http_server_t *srv,
    const char *method,
    const char *path,
    prospecta_http_route_fn handler,
    void *user_data
);

/**
 * Register a route with per-route body limit control.
 * If `allow_unlimited_body` is true, `max_body_bytes` is bypassed for this route.
 * Otherwise if `max_body_override > 0`, it overrides the server default for this route.
 */
int prospecta_http_server_route_ex(
    prospecta_http_server_t *srv,
    const char *method,
    const char *path,
    prospecta_http_route_fn handler,
    void *user_data,
    size_t max_body_override,
    bool allow_unlimited_body
);

/**
 * Return the bound TCP port (useful when configured with port = 0).
 */
uint16_t prospecta_http_server_port(const prospecta_http_server_t *srv);

/**
 * Start worker threads and a background accept thread.
 * Returns 0 on success, -1 on failure.
 */
int prospecta_http_server_start(prospecta_http_server_t *srv);

/**
 * Start worker threads and run the accept loop on the calling thread until stop() is called.
 * Returns 0 on clean shutdown, -1 on error.
 */
int prospecta_http_server_run(prospecta_http_server_t *srv);

/**
 * Signal the server to stop accepting connections and wait for all workers to finish.
 * Idempotent and thread-safe.
 */
void prospecta_http_server_stop(prospecta_http_server_t *srv);

/**
 * Stop the server if running and free all resources. Passing NULL is a no-op.
 */
void prospecta_http_server_destroy(prospecta_http_server_t *srv);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_HTTP_SERVER_H */
