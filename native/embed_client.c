#define _POSIX_C_SOURCE 200809L
#include "embed_client.h"

#include <curl/curl.h>
#include "prospecta_core.h"
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define PROSPECTA_EMBED_DEFAULT_BATCH_SIZE 64u
#define PROSPECTA_EMBED_DEFAULT_TIMEOUT_MS 30000u
#define PROSPECTA_EMBED_DEFAULT_CONNECT_TIMEOUT_MS 10000u

struct prospecta_embed_client {
    char *endpoint_url;
    char *auth_header;
    char *model;
    uint32_t batch_size;
    uint32_t timeout_ms;
    uint32_t connect_timeout_ms;
    struct curl_slist *headers;
};

typedef struct strbuf {
    char *data;
    size_t len;
    size_t cap;
} strbuf_t;

static pthread_once_t g_curl_global_once = PTHREAD_ONCE_INIT;
static int g_curl_global_ok = 0;

static void init_curl_global_once(void) {
    if (curl_global_init(CURL_GLOBAL_DEFAULT) == CURLE_OK) {
        g_curl_global_ok = 1;
    }
}

static bool ensure_curl_global(void) {
    pthread_once(&g_curl_global_once, init_curl_global_once);
    return g_curl_global_ok != 0;
}

static char *dup_cstr(const char *s) {
    if (s == NULL) {
        return NULL;
    }
    size_t len = strlen(s);
    char *out = malloc(len + 1u);
    if (out != NULL) {
        memcpy(out, s, len + 1u);
    }
    return out;
}

static char *dup_printf(const char *prefix, const char *detail) {
    if (detail == NULL) {
        return dup_cstr(prefix);
    }
    size_t p_len = strlen(prefix);
    size_t d_len = strlen(detail);
    char *out = malloc(p_len + d_len + 1u);
    if (out == NULL) {
        return NULL;
    }
    memcpy(out, prefix, p_len);
    memcpy(out + p_len, detail, d_len + 1u);
    return out;
}

static bool strbuf_reserve(strbuf_t *sb, size_t extra) {
    if (extra > SIZE_MAX - sb->len - 1u) {
        return false;
    }
    size_t needed = sb->len + extra + 1u;
    if (needed <= sb->cap) {
        return true;
    }
    size_t new_cap = sb->cap == 0u ? 256u : sb->cap;
    while (new_cap < needed) {
        if (new_cap > SIZE_MAX / 2u) {
            new_cap = needed;
            break;
        }
        new_cap *= 2u;
    }
    char *next = realloc(sb->data, new_cap);
    if (next == NULL) {
        return false;
    }
    sb->data = next;
    sb->cap = new_cap;
    return true;
}

static bool strbuf_append_n(strbuf_t *sb, const char *s, size_t n) {
    if (!strbuf_reserve(sb, n)) {
        return false;
    }
    if (n > 0u) {
        memcpy(sb->data + sb->len, s, n);
        sb->len += n;
    }
    sb->data[sb->len] = '\0';
    return true;
}

static void strbuf_free(strbuf_t *sb) {
    free(sb->data);
    sb->data = NULL;
    sb->len = 0u;
    sb->cap = 0u;
}

static char *build_endpoint_url(const char *base_url) {
    if (base_url == NULL || base_url[0] == '\0') {
        return NULL;
    }
    size_t len = strlen(base_url);
    while (len > 0u && base_url[len - 1u] == '/') {
        len--;
    }
    if (len == 0u) {
        return NULL;
    }

    const char *suffix = "/embeddings";
    if (len >= 3u && memcmp(base_url + len - 3u, "/v1", 3u) == 0) {
        suffix = "/embeddings";
    } else if (len >= 11u && memcmp(base_url + len - 11u, "/embeddings", 11u) == 0) {
        suffix = "";
    } else {
        suffix = "/v1/embeddings";
    }

    size_t s_len = strlen(suffix);
    char *out = malloc(len + s_len + 1u);
    if (out == NULL) {
        return NULL;
    }
    memcpy(out, base_url, len);
    memcpy(out + len, suffix, s_len);
    out[len + s_len] = '\0';
    return out;
}

static size_t curl_write_cb(char *ptr, size_t size, size_t nmemb, void *userdata) {
    if (size != 0u && nmemb > SIZE_MAX / size) {
        return 0u;
    }
    size_t total = size * nmemb;
    strbuf_t *sb = (strbuf_t *)userdata;
    if (!strbuf_append_n(sb, ptr, total)) {
        return 0u;
    }
    return total;
}

/* Shared transport only. Do not follow redirects or log provider bodies. */
static CURLcode post_json(CURL *curl, const char *url, struct curl_slist *headers,
                          const char *req, long timeout, long connect_timeout,
                          strbuf_t *resp, long *http_status) {
    curl_easy_reset(curl);
    curl_easy_setopt(curl, CURLOPT_URL, url);
    curl_easy_setopt(curl, CURLOPT_HTTPHEADER, headers);
    curl_easy_setopt(curl, CURLOPT_POST, 1L);
    curl_easy_setopt(curl, CURLOPT_POSTFIELDS, req);
    curl_easy_setopt(curl, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)strlen(req));
    curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, curl_write_cb);
    curl_easy_setopt(curl, CURLOPT_WRITEDATA, resp);
    curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(curl, CURLOPT_TIMEOUT_MS, timeout);
    curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT_MS, connect_timeout);
    CURLcode rc = curl_easy_perform(curl);
    if (rc == CURLE_OK) curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, http_status);
    return rc;
}

char *prospecta_provider_post(const char *url, const char *key, const char *body,
                             long timeout, long *status, size_t *length) {
    *status = 0;
    *length = 0;
    if (!url || !body || timeout <= 0 || !ensure_curl_global()) return NULL;
    bool local = strncmp(url, "http://127.0.0.1:", strlen("http://127.0.0.1:")) == 0;
    if (local) {
        const char *port = url + strlen("http://127.0.0.1:");
        size_t digits = strspn(port, "0123456789");
        if (!digits || port[digits] != '/' || (key && *key)) return NULL;
    } else if (strncmp(url, "https://", 8) != 0) return NULL;
    if (key && strpbrk(key, "\r\n")) return NULL;
    struct curl_slist *headers = curl_slist_append(NULL, "Content-Type: application/json");
    if (!headers) return NULL;
    if (key && *key) {
        char *auth = dup_printf("Authorization: Bearer ", key);
        struct curl_slist *more = auth ? curl_slist_append(headers, auth) : NULL;
        free(auth);
        if (!more) { curl_slist_free_all(headers); return NULL; }
        headers = more;
    }
    CURL *curl = curl_easy_init();
    strbuf_t resp = {0};
    if (curl) {
        post_json(curl, url, headers, body, timeout, timeout, &resp, status);
        curl_easy_cleanup(curl);
    }
    curl_slist_free_all(headers);
    if (*status < 200 || *status >= 300 || !resp.len || memchr(resp.data, 0, resp.len)) {
        strbuf_free(&resp);
        return NULL;
    }
    *length = resp.len;
    return resp.data;
}

prospecta_embed_client_t *prospecta_embed_client_create(const prospecta_embed_config_t *config) {
    if (config == NULL || config->base_url == NULL || config->model == NULL ||
        config->base_url[0] == '\0' || config->model[0] == '\0') {
        return NULL;
    }
    if (!ensure_curl_global()) {
        return NULL;
    }

    prospecta_embed_client_t *client = calloc(1u, sizeof(*client));
    if (client == NULL) {
        return NULL;
    }

    client->endpoint_url = build_endpoint_url(config->base_url);
    client->model = dup_cstr(config->model);
    if (client->endpoint_url == NULL || client->model == NULL) {
        prospecta_embed_client_destroy(client);
        return NULL;
    }

    if (config->api_key != NULL && config->api_key[0] != '\0') {
        client->auth_header = dup_printf("Authorization: Bearer ", config->api_key);
        if (client->auth_header == NULL) {
            prospecta_embed_client_destroy(client);
            return NULL;
        }
    }

    client->batch_size = config->batch_size > 0u ? config->batch_size : PROSPECTA_EMBED_DEFAULT_BATCH_SIZE;
    client->timeout_ms = config->timeout_ms > 0u ? config->timeout_ms : PROSPECTA_EMBED_DEFAULT_TIMEOUT_MS;
    client->connect_timeout_ms = config->connect_timeout_ms > 0u
        ? config->connect_timeout_ms
        : PROSPECTA_EMBED_DEFAULT_CONNECT_TIMEOUT_MS;

    struct curl_slist *headers = NULL;
    struct curl_slist *tmp = curl_slist_append(headers, "Content-Type: application/json");
    if (tmp == NULL) {
        prospecta_embed_client_destroy(client);
        return NULL;
    }
    headers = tmp;

    tmp = curl_slist_append(headers, "Accept: application/json");
    if (tmp == NULL) {
        curl_slist_free_all(headers);
        prospecta_embed_client_destroy(client);
        return NULL;
    }
    headers = tmp;

    if (client->auth_header != NULL) {
        tmp = curl_slist_append(headers, client->auth_header);
        if (tmp == NULL) {
            curl_slist_free_all(headers);
            prospecta_embed_client_destroy(client);
            return NULL;
        }
        headers = tmp;
    }
    client->headers = headers;

    return client;
}

void prospecta_embed_client_destroy(prospecta_embed_client_t *client) {
    if (client == NULL) {
        return;
    }
    if (client->headers != NULL) {
        curl_slist_free_all(client->headers);
    }
    free(client->endpoint_url);
    free(client->auth_header);
    free(client->model);
    free(client);
}

const char *prospecta_embed_client_model(const prospecta_embed_client_t *client) {
    return client ? client->model : NULL;
}

const char *prospecta_embed_client_endpoint(const prospecta_embed_client_t *client) {
    return client != NULL ? client->endpoint_url : NULL;
}

void prospecta_embed_result_free(prospecta_embed_result_t *result) {
    if (result == NULL) {
        return;
    }
    free(result->vectors);
    free(result->error_message);
    memset(result, 0, sizeof(*result));
}

const char *prospecta_embed_status_str(prospecta_embed_status_t status) {
    switch (status) {
    case PROSPECTA_EMBED_OK: return "ok";
    case PROSPECTA_EMBED_ERR_INVALID_ARG: return "invalid_arg";
    case PROSPECTA_EMBED_ERR_OOM: return "oom";
    case PROSPECTA_EMBED_ERR_CURL_INIT: return "curl_init";
    case PROSPECTA_EMBED_ERR_TRANSPORT: return "transport";
    case PROSPECTA_EMBED_ERR_TIMEOUT: return "timeout";
    case PROSPECTA_EMBED_ERR_HTTP: return "http";
    case PROSPECTA_EMBED_ERR_PARSE: return "parse";
    case PROSPECTA_EMBED_ERR_SHAPE: return "shape";
    default: return "unknown";
    }
}

prospecta_embed_status_t prospecta_embed_texts(
    prospecta_embed_client_t *client,
    const char *const *texts,
    size_t count,
    prospecta_embed_result_t *out_result
) {
    return prospecta_embed_texts_at_width(client, texts, count, 0, out_result);
}

prospecta_embed_status_t prospecta_embed_with_budget(prospecta_embed_client_t *client,
    const char *const *texts, size_t count, uint32_t width, uint32_t budget, prospecta_embed_result_t *out) {
    prospecta_embed_client_t local = *client;
    if (budget < local.timeout_ms) local.timeout_ms = budget;
    return prospecta_embed_texts_at_width(&local, texts, count, width, out);
}

prospecta_embed_status_t prospecta_embed_texts_at_width(
    prospecta_embed_client_t *client, const char *const *texts, size_t count,
    uint32_t width, prospecta_embed_result_t *out_result
) {
    if (out_result == NULL) {
        return PROSPECTA_EMBED_ERR_INVALID_ARG;
    }
    memset(out_result, 0, sizeof(*out_result));

    if (client == NULL) {
        out_result->status = PROSPECTA_EMBED_ERR_INVALID_ARG;
        out_result->error_message = dup_cstr("client must not be NULL");
        return out_result->status;
    }
    if (count == 0u) {
        out_result->status = PROSPECTA_EMBED_OK;
        return PROSPECTA_EMBED_OK;
    }
    if (texts == NULL) {
        out_result->status = PROSPECTA_EMBED_ERR_INVALID_ARG;
        out_result->error_message = dup_cstr("texts must not be NULL when count > 0");
        return out_result->status;
    }
    for (size_t i = 0u; i < count; i++) {
        if (texts[i] == NULL) {
            out_result->status = PROSPECTA_EMBED_ERR_INVALID_ARG;
            out_result->error_message = dup_cstr("text element must not be NULL");
            return out_result->status;
        }
    }

    CURL *curl = curl_easy_init();
    if (curl == NULL) {
        out_result->status = PROSPECTA_EMBED_ERR_CURL_INIT;
        out_result->error_message = dup_cstr("curl_easy_init failed");
        return out_result->status;
    }

    float *all_vectors = NULL;
    size_t dims = width;
    size_t offset = 0u;

    while (offset < count) {
        size_t batch_count = count - offset;
        if (batch_count > (size_t)client->batch_size) {
            batch_count = (size_t)client->batch_size;
        }

        strbuf_t resp = {0};
        char *req = prospecta_embed_request(client->endpoint_url, client->model, texts + offset, batch_count, width);
        if (!req || !*req) {
            out_result->status = req ? PROSPECTA_EMBED_ERR_INVALID_ARG : PROSPECTA_EMBED_ERR_OOM;
            prospecta_core_free(req);
            free(all_vectors);
            out_result->error_message = dup_cstr("cannot encode embedding batch");
            curl_easy_cleanup(curl);
            return out_result->status;
        }

        long http_status = 0;
        CURLcode rc = post_json(curl, client->endpoint_url, client->headers, req,
                                client->timeout_ms, client->connect_timeout_ms, &resp, &http_status);
        prospecta_core_free(req);
        out_result->batches_sent++;

        if (rc != CURLE_OK) {
            strbuf_free(&resp);
            free(all_vectors);
            out_result->curl_code = (uint32_t)rc;
            out_result->status = (rc == CURLE_OPERATION_TIMEDOUT)
                ? PROSPECTA_EMBED_ERR_TIMEOUT
                : PROSPECTA_EMBED_ERR_TRANSPORT;
            out_result->error_message = dup_cstr(curl_easy_strerror(rc));
            curl_easy_cleanup(curl);
            return out_result->status;
        }

        if (http_status < 200L || http_status >= 300L) {
            out_result->http_status = http_status;
            out_result->status = PROSPECTA_EMBED_ERR_HTTP;
            if (resp.len > 0u) {
                size_t snippet_len = resp.len > 512u ? 512u : resp.len;
                char *msg = malloc(snippet_len + 1u);
                if (msg != NULL) {
                    memcpy(msg, resp.data, snippet_len);
                    msg[snippet_len] = '\0';
                    out_result->error_message = msg;
                }
            } else {
                out_result->error_message = dup_cstr("HTTP error response");
            }
            strbuf_free(&resp);
            free(all_vectors);
            curl_easy_cleanup(curl);
            return out_result->status;
        }

        float *batch_alloc = NULL;
        prospecta_embed_status_t p_status = prospecta_embed_response(
            resp.data ? resp.data : "", resp.len, client->model, texts + offset,
            batch_count, &dims, &batch_alloc);
        strbuf_free(&resp);

        if (p_status != PROSPECTA_EMBED_OK) {
            free(batch_alloc);
            free(all_vectors);
            out_result->http_status = http_status;
            out_result->status = p_status;
            out_result->error_message = dup_cstr(prospecta_embed_status_str(p_status));
            curl_easy_cleanup(curl);
            return out_result->status;
        }

        if (all_vectors != NULL) {
            memcpy(all_vectors + offset * dims, batch_alloc, batch_count * dims * sizeof(float));
            free(batch_alloc);
        } else {
            if (count == batch_count) {
                all_vectors = batch_alloc;
            } else {
                if (count > SIZE_MAX / dims || count * dims > SIZE_MAX / sizeof(float)) {
                    free(batch_alloc);
                    out_result->status = PROSPECTA_EMBED_ERR_OOM;
                    out_result->error_message = dup_cstr("total embedding buffer size overflow");
                    curl_easy_cleanup(curl);
                    return out_result->status;
                }
                all_vectors = malloc(count * dims * sizeof(float));
                if (all_vectors == NULL) {
                    free(batch_alloc);
                    out_result->status = PROSPECTA_EMBED_ERR_OOM;
                    out_result->error_message = dup_cstr("out of memory allocating total vectors");
                    curl_easy_cleanup(curl);
                    return out_result->status;
                }
                memcpy(all_vectors, batch_alloc, batch_count * dims * sizeof(float));
                free(batch_alloc);
            }
        }

        offset += batch_count;
    }

    out_result->status = PROSPECTA_EMBED_OK;
    out_result->http_status = 200L;
    out_result->count = count;
    out_result->dims = dims;
    out_result->vectors = all_vectors;
    curl_easy_cleanup(curl);
    return PROSPECTA_EMBED_OK;
}

bool prospecta_embed_from_env(prospecta_embed_client_t **out) {
    const char *embed_url = getenv("PROSPECTA_EMBED_BASE_URL");
    const char *embed_model = getenv("PROSPECTA_EMBED_MODEL");
    const char *openrouter_key = getenv("OPENROUTER_API_KEY");
    const char *openai_key = getenv("OPENAI_API_KEY");
    const char *api_key = NULL;
    if (embed_url == NULL || embed_url[0] == '\0') {
        if (openrouter_key != NULL && openrouter_key[0] != '\0') {
            embed_url = "https://openrouter.ai/api/v1";
            api_key = openrouter_key;
        } else if (openai_key != NULL && openai_key[0] != '\0') {
            embed_url = "https://api.openai.com/v1";
            api_key = openai_key;
        }
    } else {
        api_key = (openrouter_key != NULL && openrouter_key[0] != '\0')
            ? openrouter_key
            : ((openai_key != NULL && openai_key[0] != '\0') ? openai_key : NULL);
    }
    if (embed_url != NULL && embed_url[0] != '\0' && embed_model != NULL && embed_model[0] != '\0') {
        prospecta_embed_config_t ecfg = {
            .base_url = embed_url,
            .api_key = api_key,
            .model = embed_model,
            .batch_size = 64u,
            .timeout_ms = 30000u,
            .connect_timeout_ms = 10000u,
        };
        *out = prospecta_embed_client_create(&ecfg);
        return *out != NULL;
    }
    *out = NULL;
    return true;
}
