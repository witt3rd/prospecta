#ifndef PROSPECTA_EMBED_CLIENT_H
#define PROSPECTA_EMBED_CLIENT_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum prospecta_embed_status {
    PROSPECTA_EMBED_OK = 0,
    PROSPECTA_EMBED_ERR_INVALID_ARG = 1,
    PROSPECTA_EMBED_ERR_OOM = 2,
    PROSPECTA_EMBED_ERR_CURL_INIT = 3,
    PROSPECTA_EMBED_ERR_TRANSPORT = 4,
    PROSPECTA_EMBED_ERR_TIMEOUT = 5,
    PROSPECTA_EMBED_ERR_HTTP = 6,
    PROSPECTA_EMBED_ERR_PARSE = 7,
    PROSPECTA_EMBED_ERR_SHAPE = 8
} prospecta_embed_status_t;

typedef struct prospecta_embed_config {
    const char *base_url;        /* e.g. "http://127.0.0.1:8080/v1" or "http://127.0.0.1:8080" */
    const char *api_key;         /* optional; if non-NULL and non-empty, sends Bearer auth */
    const char *model;           /* required non-empty model identifier */
    uint32_t batch_size;         /* 0 -> default (64) */
    uint32_t timeout_ms;         /* total per-batch HTTP timeout in ms; 0 -> default (30000) */
    uint32_t connect_timeout_ms; /* connect timeout in ms; 0 -> default (10000) */
} prospecta_embed_config_t;

typedef struct prospecta_embed_client prospecta_embed_client_t;

/* Caller owns the client. Success with NULL means embedding is disabled. */
bool prospecta_embed_from_env(prospecta_embed_client_t **out);

/* Host-only URL and credential, response bytes owned by caller. */
char *prospecta_provider_post(const char *url, const char *key, const char *body,
                             long timeout, long *status, size_t *length);

typedef struct prospecta_embed_result {
    prospecta_embed_status_t status;
    long http_status;       /* HTTP status code (0 if no HTTP response) */
    uint32_t curl_code;     /* CURLcode on transport/timeout failure (0 otherwise) */
    size_t count;           /* number of input texts embedded */
    size_t dims;            /* embedding vector dimension */
    float *vectors;         /* contiguous row-major array of size count * dims */
    size_t batches_sent;    /* number of HTTP POST batches performed */
    char *error_message;    /* NUL-terminated error detail (NULL on OK) */
} prospecta_embed_result_t;

/**
 * Create an OpenAI-compatible POST /v1/embeddings client.
 * Returns NULL on invalid configuration or out-of-memory.
 */
prospecta_embed_client_t *prospecta_embed_client_create(const prospecta_embed_config_t *config);

/**
 * Destroy a client and release its resources. Passing NULL is a no-op.
 */
void prospecta_embed_client_destroy(prospecta_embed_client_t *client);

/**
 * Return the resolved POST endpoint URL owned by `client`, or NULL if `client` is NULL.
 */
const char *prospecta_embed_client_model(const prospecta_embed_client_t *client);
const char *prospecta_embed_client_endpoint(const prospecta_embed_client_t *client);

/**
 * Embed `count` NUL-terminated UTF-8 strings in batches.
 * Always initializes `*out_result`; caller must free it with `prospecta_embed_result_free()`.
 * Returns `out_result->status`.
 */
prospecta_embed_status_t prospecta_embed_with_budget(prospecta_embed_client_t *client,
    const char *const *texts, size_t count, uint32_t width, uint32_t budget, prospecta_embed_result_t *out);
prospecta_embed_status_t prospecta_embed_texts_at_width(
    prospecta_embed_client_t *client, const char *const *texts, size_t count,
    uint32_t width, prospecta_embed_result_t *out_result);

/* Provider-default width for bank creation probes and existing ABI callers. */
prospecta_embed_status_t prospecta_embed_texts(
    prospecta_embed_client_t *client,
    const char *const *texts,
    size_t count,
    prospecta_embed_result_t *out_result
);

/**
 * Free buffers owned by `result` and zero its fields. Passing NULL is a no-op.
 */
void prospecta_embed_result_free(prospecta_embed_result_t *result);

/**
 * Return a static human-readable name for a status code.
 */
const char *prospecta_embed_status_str(prospecta_embed_status_t status);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_EMBED_CLIENT_H */
