#ifndef PROSPECTA_CLI_HTTP_H
#define PROSPECTA_CLI_HTTP_H

#include "json_min.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#ifdef __cplusplus
extern "C" {
#endif

/* =========================================================================
 * HTTP/JSON Client (libcurl)
 * ========================================================================= */

typedef enum prospecta_cli_http_status {
    PROSPECTA_CLI_HTTP_OK = 0,
    PROSPECTA_CLI_HTTP_ERR_INVALID_ARG = 1,
    PROSPECTA_CLI_HTTP_ERR_OOM = 2,
    PROSPECTA_CLI_HTTP_ERR_CURL_INIT = 3,
    PROSPECTA_CLI_HTTP_ERR_TRANSPORT = 4,
    PROSPECTA_CLI_HTTP_ERR_TIMEOUT = 5,
    PROSPECTA_CLI_HTTP_ERR_STATUS = 6,
    PROSPECTA_CLI_HTTP_ERR_PARSE = 7
} prospecta_cli_http_status_t;

typedef struct prospecta_cli_http_config {
    const char *base_url;        /* e.g. "http://127.0.0.1:8080" (required) */
    const char *bearer_token;    /* optional; if non-NULL and non-empty, sends Bearer auth */
    uint32_t timeout_ms;         /* total request timeout in ms; 0 -> default (30000) */
    uint32_t connect_timeout_ms; /* connect timeout in ms; 0 -> default (10000) */
} prospecta_cli_http_config_t;

typedef struct prospecta_cli_http_client prospecta_cli_http_client_t;

typedef struct prospecta_cli_http_response {
    prospecta_cli_http_status_t status;
    long http_status;        /* HTTP status code (0 if no HTTP response) */
    uint32_t curl_code;      /* CURLcode on transport/timeout failure (0 otherwise) */
    char *body;              /* NUL-terminated response body (may be NULL on error) */
    size_t body_len;         /* length of `body` in bytes */
    jmin_val_t *json;        /* parsed JSON DOM if body is valid JSON, else NULL */
    char *error_message;     /* NUL-terminated error detail (NULL on 2xx OK) */
} prospecta_cli_http_response_t;

/**
 * Create a libcurl-backed HTTP/JSON client targeting `config->base_url`.
 * Returns NULL on invalid configuration or out-of-memory.
 */
prospecta_cli_http_client_t *prospecta_cli_http_client_create(
    const prospecta_cli_http_config_t *config
);

/**
 * Destroy a client and release its resources. Passing NULL is a no-op.
 */
void prospecta_cli_http_client_destroy(prospecta_cli_http_client_t *client);

/**
 * Return the normalized base URL (no trailing slash) owned by `client`, or NULL.
 */
const char *prospecta_cli_http_client_base_url(const prospecta_cli_http_client_t *client);

/**
 * Perform an HTTP GET to `<base_url><path>` (where `path` starts with '/').
 * Always initializes `*out_res`; caller must free with `prospecta_cli_http_response_free()`.
 * Parses response body into `out_res->json` when non-empty and valid JSON.
 * Returns `out_res->status` (PROSPECTA_CLI_HTTP_OK for 2xx, PROSPECTA_CLI_HTTP_ERR_STATUS for non-2xx).
 */
prospecta_cli_http_status_t prospecta_cli_http_get(
    prospecta_cli_http_client_t *client,
    const char *path,
    prospecta_cli_http_response_t *out_res
);

/**
 * Perform an HTTP POST with JSON body to `<base_url><path>`.
 * If `json_body` is NULL, sends `{}`.
 * Always initializes `*out_res`; caller must free with `prospecta_cli_http_response_free()`.
 */
prospecta_cli_http_status_t prospecta_cli_http_post_json(
    prospecta_cli_http_client_t *client,
    const char *path,
    const char *json_body,
    prospecta_cli_http_response_t *out_res
);

/**
 * Free buffers owned by `res` and zero its fields. Passing NULL is a no-op.
 */
void prospecta_cli_http_response_free(prospecta_cli_http_response_t *res);

/**
 * Return a static human-readable name for a status code.
 */
const char *prospecta_cli_http_status_str(prospecta_cli_http_status_t status);

/**
 * Extract the best human-readable error detail from an HTTP response:
 * checks `res->json["error"]` / `res->json["detail"]`, then `res->error_message`.
 * Returns a borrowed pointer (valid until `res` is freed) or static fallback.
 */
const char *prospecta_cli_http_error_detail(const prospecta_cli_http_response_t *res);

/**
 * Map an HTTP status code (e.g. 400/403/404/409/5xx) and client status to a
 * prospecta CLI exit code:
 *   - 0 on PROSPECTA_CLI_HTTP_OK
 *   - 3 on 403 / 404 / 409 (permission / missing bank or doc / conflict)
 *   - 4 on 400 / 422 (invalid argument / validation error)
 *   - 2 on transport, timeout, 5xx, or other error
 */
int prospecta_cli_http_exit_code(const prospecta_cli_http_response_t *res);

/* =========================================================================
 * Arg / File / URL / Output Helpers
 * ========================================================================= */

/**
 * Return `getenv(name)` if non-NULL and non-empty, else `def_val`.
 */
const char *prospecta_cli_env_or_default(const char *name, const char *def_val);

/**
 * Parse a signed 64-bit integer within `[min_val, max_val]`.
 */
bool prospecta_cli_parse_i64(const char *s, int64_t min_val, int64_t max_val, int64_t *out);

/**
 * Parse a finite double within `[min_val, max_val]`.
 */
bool prospecta_cli_parse_f64(const char *s, double min_val, double max_val, double *out);

/**
 * URL-encode `s` (RFC 3986 unreserved characters kept literal) into a newly
 * allocated NUL-terminated string (caller must free()). Returns NULL on OOM/NULL.
 */
char *prospecta_cli_url_encode(const char *s);

/**
 * Read a whole file into a newly allocated NUL-terminated buffer (caller must free()).
 * If `out_len` is non-NULL, stores the byte length. Returns NULL on I/O error or OOM.
 */
char *prospecta_cli_read_file(const char *path, size_t *out_len);

/**
 * Resolve a `retain` content argument: if `arg` starts with '@', read the file
 * at `arg + 1`; otherwise duplicate `arg`. Returns NULL on error/OOM.
 */
char *prospecta_cli_resolve_content_arg(const char *arg, size_t *out_len);

/**
 * Append a comma-separated tag list (e.g. "a, b , c") as a JSON array `[...]`
 * into `sb`. Empty tokens are skipped. Returns false on OOM.
 */
bool prospecta_cli_append_tags_json(jmin_sb_t *sb, const char *csv_tags);

/**
 * Redact password in a postgres:// / postgresql:// URL into a newly allocated
 * string (caller must free()): `postgres://user:secret@host/db` ->
 * `postgres://user:****@host/db`. If `url` is NULL or empty, returns `"(unset)"`.
 */
char *prospecta_cli_redact_url(const char *url);

/**
 * Pretty-print a `POST /lookup` or `POST /lung-memory/1` search response to `out`.
 */
void prospecta_cli_print_search_results(FILE *out, const jmin_val_t *json_root);

/**
 * Pretty-print a `GET /banks` response (`{"banks": [...]}`) to `out`.
 */
void prospecta_cli_print_banks(FILE *out, const jmin_val_t *json_root);

/**
 * Pretty-print a `GET /accounting` response to `out`.
 */
void prospecta_cli_print_accounting(FILE *out, const jmin_val_t *json_root);

/**
 * Pretty-print a `POST /dream` response to `out`.
 */
void prospecta_cli_print_dream_report(FILE *out, const jmin_val_t *json_root);

/**
 * Print a `jmin_val_t` as indented JSON (2-space indent) to `out`.
 */
bool prospecta_cli_print_json_pretty(FILE *out, const jmin_val_t *val);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_CLI_HTTP_H */
