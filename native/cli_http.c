#define _POSIX_C_SOURCE 200809L
#include "cli_http.h"

#include <curl/curl.h>
#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#define PROSPECTA_CLI_HTTP_DEFAULT_TIMEOUT_MS 30000u
#define PROSPECTA_CLI_HTTP_DEFAULT_CONNECT_TIMEOUT_MS 10000u

struct prospecta_cli_http_client {
    char *base_url;
    char *auth_header;
    uint32_t timeout_ms;
    uint32_t connect_timeout_ms;
    CURL *curl;
    struct curl_slist *json_headers;
    struct curl_slist *get_headers;
};

static pthread_once_t g_cli_curl_once = PTHREAD_ONCE_INIT;
static int g_cli_curl_ok = 0;

static void cli_init_curl_once(void) {
    if (curl_global_init(CURL_GLOBAL_DEFAULT) == CURLE_OK) {
        g_cli_curl_ok = 1;
    }
}

static bool cli_ensure_curl_global(void) {
    pthread_once(&g_cli_curl_once, cli_init_curl_once);
    return g_cli_curl_ok != 0;
}

static char *cli_dup_n(const char *s, size_t len) {
    char *out = malloc(len + 1u);
    if (out == nullptr) {
        return nullptr;
    }
    if (len > 0u) {
        memcpy(out, s, len);
    }
    out[len] = '\0';
    return out;
}

static char *cli_dup_cstr(const char *s) {
    if (s == nullptr) {
        return nullptr;
    }
    return cli_dup_n(s, strlen(s));
}

static char *cli_dup_prefix_detail(const char *prefix, const char *detail) {
    if (detail == nullptr || detail[0] == '\0') {
        return cli_dup_cstr(prefix);
    }
    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, prefix);
    jmin_sb_append(&sb, detail);
    return jmin_sb_take(&sb);
}

static char *normalize_base_url(const char *raw) {
    if (raw == nullptr || raw[0] == '\0') {
        return nullptr;
    }
    size_t len = strlen(raw);
    while (len > 0u && raw[len - 1u] == '/') {
        len--;
    }
    if (len == 0u) {
        return nullptr;
    }
    return cli_dup_n(raw, len);
}

static size_t cli_curl_write_cb(void *ptr, size_t size, size_t nmemb, void *userdata) {
    jmin_sb_t *sb = (jmin_sb_t *)userdata;
    if (size != 0u && nmemb > SIZE_MAX / size) {
        sb->oom = true;
        return 0u;
    }
    size_t total = size * nmemb;
    if (!jmin_sb_append_n(sb, (const char *)ptr, total)) {
        return 0u;
    }
    return total;
}

prospecta_cli_http_client_t *prospecta_cli_http_client_create(
    const prospecta_cli_http_config_t *config
) {
    if (config == nullptr || config->base_url == nullptr || config->base_url[0] == '\0') {
        return nullptr;
    }
    if (!cli_ensure_curl_global()) {
        return nullptr;
    }

    prospecta_cli_http_client_t *client = calloc(1u, sizeof(*client));
    if (client == nullptr) {
        return nullptr;
    }

    client->base_url = normalize_base_url(config->base_url);
    if (client->base_url == nullptr) {
        prospecta_cli_http_client_destroy(client);
        return nullptr;
    }

    client->timeout_ms = config->timeout_ms != 0u
        ? config->timeout_ms
        : PROSPECTA_CLI_HTTP_DEFAULT_TIMEOUT_MS;
    client->connect_timeout_ms = config->connect_timeout_ms != 0u
        ? config->connect_timeout_ms
        : PROSPECTA_CLI_HTTP_DEFAULT_CONNECT_TIMEOUT_MS;

    if (config->bearer_token != nullptr && config->bearer_token[0] != '\0') {
        client->auth_header = cli_dup_prefix_detail("Authorization: Bearer ", config->bearer_token);
        if (client->auth_header == nullptr) {
            prospecta_cli_http_client_destroy(client);
            return nullptr;
        }
    }

    client->curl = curl_easy_init();
    if (client->curl == nullptr) {
        prospecta_cli_http_client_destroy(client);
        return nullptr;
    }

    struct curl_slist *jh = curl_slist_append(nullptr, "Content-Type: application/json");
    if (jh == nullptr) {
        prospecta_cli_http_client_destroy(client);
        return nullptr;
    }
    struct curl_slist *jh2 = curl_slist_append(jh, "Accept: application/json");
    if (jh2 == nullptr) {
        curl_slist_free_all(jh);
        prospecta_cli_http_client_destroy(client);
        return nullptr;
    }
    jh = jh2;
    if (client->auth_header != nullptr) {
        struct curl_slist *jh3 = curl_slist_append(jh, client->auth_header);
        if (jh3 == nullptr) {
            curl_slist_free_all(jh);
            prospecta_cli_http_client_destroy(client);
            return nullptr;
        }
        jh = jh3;
    }
    client->json_headers = jh;

    struct curl_slist *gh = curl_slist_append(nullptr, "Accept: application/json");
    if (gh == nullptr) {
        prospecta_cli_http_client_destroy(client);
        return nullptr;
    }
    if (client->auth_header != nullptr) {
        struct curl_slist *gh2 = curl_slist_append(gh, client->auth_header);
        if (gh2 == nullptr) {
            curl_slist_free_all(gh);
            prospecta_cli_http_client_destroy(client);
            return nullptr;
        }
        gh = gh2;
    }
    client->get_headers = gh;

    return client;
}

void prospecta_cli_http_client_destroy(prospecta_cli_http_client_t *client) {
    if (client == nullptr) {
        return;
    }
    if (client->json_headers != nullptr) {
        curl_slist_free_all(client->json_headers);
    }
    if (client->get_headers != nullptr) {
        curl_slist_free_all(client->get_headers);
    }
    if (client->curl != nullptr) {
        curl_easy_cleanup(client->curl);
    }
    free(client->auth_header);
    free(client->base_url);
    free(client);
}

const char *prospecta_cli_http_client_base_url(const prospecta_cli_http_client_t *client) {
    return client != nullptr ? client->base_url : nullptr;
}

void prospecta_cli_http_response_free(prospecta_cli_http_response_t *res) {
    if (res == nullptr) {
        return;
    }
    jmin_free(res->json);
    free(res->body);
    free(res->error_message);
    memset(res, 0, sizeof(*res));
}

static char *build_request_url(const char *base_url, const char *path) {
    if (base_url == nullptr || path == nullptr || path[0] == '\0') {
        return nullptr;
    }
    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, base_url);
    if (path[0] != '/') {
        jmin_sb_append_char(&sb, '/');
    }
    jmin_sb_append(&sb, path);
    return jmin_sb_take(&sb);
}

static prospecta_cli_http_status_t perform_request(
    prospecta_cli_http_client_t *client,
    const char *path,
    const char *post_body,
    bool is_post,
    prospecta_cli_http_response_t *out_res
) {
    if (out_res == nullptr) {
        return PROSPECTA_CLI_HTTP_ERR_INVALID_ARG;
    }
    memset(out_res, 0, sizeof(*out_res));

    if (client == nullptr || path == nullptr || path[0] == '\0') {
        out_res->status = PROSPECTA_CLI_HTTP_ERR_INVALID_ARG;
        out_res->error_message = cli_dup_cstr("invalid HTTP client or path");
        return out_res->status;
    }

    char *url = build_request_url(client->base_url, path);
    if (url == nullptr) {
        out_res->status = PROSPECTA_CLI_HTTP_ERR_OOM;
        out_res->error_message = cli_dup_cstr("out of memory building URL");
        return out_res->status;
    }

    const char *payload = is_post ? (post_body != nullptr ? post_body : "{}") : nullptr;
    size_t payload_len = payload != nullptr ? strlen(payload) : 0u;

    jmin_sb_t resp_sb;
    jmin_sb_init_cap(&resp_sb, 512u);
    if (resp_sb.oom) {
        free(url);
        jmin_sb_free(&resp_sb);
        out_res->status = PROSPECTA_CLI_HTTP_ERR_OOM;
        out_res->error_message = cli_dup_cstr("out of memory allocating response buffer");
        return out_res->status;
    }

    curl_easy_reset(client->curl);
    curl_easy_setopt(client->curl, CURLOPT_URL, url);
    curl_easy_setopt(client->curl, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(client->curl, CURLOPT_TIMEOUT_MS, (long)client->timeout_ms);
    curl_easy_setopt(client->curl, CURLOPT_CONNECTTIMEOUT_MS, (long)client->connect_timeout_ms);
    curl_easy_setopt(client->curl, CURLOPT_WRITEFUNCTION, cli_curl_write_cb);
    curl_easy_setopt(client->curl, CURLOPT_WRITEDATA, &resp_sb);

    if (is_post) {
        curl_easy_setopt(client->curl, CURLOPT_HTTPHEADER, client->json_headers);
        curl_easy_setopt(client->curl, CURLOPT_POST, 1L);
        curl_easy_setopt(client->curl, CURLOPT_POSTFIELDS, payload);
        curl_easy_setopt(client->curl, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)payload_len);
    } else {
        curl_easy_setopt(client->curl, CURLOPT_HTTPHEADER, client->get_headers);
        curl_easy_setopt(client->curl, CURLOPT_HTTPGET, 1L);
    }

    CURLcode cc = curl_easy_perform(client->curl);
    long http_code = 0;
    if (cc == CURLE_OK) {
        curl_easy_getinfo(client->curl, CURLINFO_RESPONSE_CODE, &http_code);
    }
    free(url);

    if (resp_sb.oom) {
        jmin_sb_free(&resp_sb);
        out_res->status = PROSPECTA_CLI_HTTP_ERR_OOM;
        out_res->error_message = cli_dup_cstr("out of memory reading HTTP response");
        return out_res->status;
    }

    if (cc != CURLE_OK) {
        jmin_sb_free(&resp_sb);
        out_res->curl_code = (uint32_t)cc;
        out_res->status = (cc == CURLE_OPERATION_TIMEDOUT)
            ? PROSPECTA_CLI_HTTP_ERR_TIMEOUT
            : PROSPECTA_CLI_HTTP_ERR_TRANSPORT;
        out_res->error_message = cli_dup_prefix_detail("HTTP request failed: ", curl_easy_strerror(cc));
        return out_res->status;
    }

    out_res->http_status = http_code;
    out_res->body_len = resp_sb.len;
    out_res->body = jmin_sb_take(&resp_sb);
    if (out_res->body == nullptr) {
        out_res->status = PROSPECTA_CLI_HTTP_ERR_OOM;
        out_res->error_message = cli_dup_cstr("out of memory finalizing response body");
        return out_res->status;
    }

    if (out_res->body_len > 0u) {
        out_res->json = jmin_parse(out_res->body, out_res->body_len, nullptr);
    }

    if (http_code < 200 || http_code >= 300) {
        out_res->status = PROSPECTA_CLI_HTTP_ERR_STATUS;
        const char *detail = nullptr;
        if (out_res->json != nullptr) {
            detail = jmin_obj_get_str(out_res->json, "error", nullptr);
            if (detail == nullptr) {
                detail = jmin_obj_get_str(out_res->json, "detail", nullptr);
            }
        }
        if (detail != nullptr && detail[0] != '\0') {
            out_res->error_message = cli_dup_cstr(detail);
        } else {
            jmin_sb_t err_sb;
            jmin_sb_init(&err_sb);
            jmin_sb_append_fmt(&err_sb, "HTTP %ld", http_code);
            if (out_res->body_len > 0u && out_res->body_len <= 256u) {
                jmin_sb_append(&err_sb, ": ");
                jmin_sb_append(&err_sb, out_res->body);
            }
            out_res->error_message = jmin_sb_take(&err_sb);
        }
        return out_res->status;
    }

    if (out_res->body_len > 0u && out_res->json == nullptr) {
        /* 2xx non-JSON response (e.g. plain text) is still allowed, or caller checks json */
        const char *p = out_res->body;
        while (*p != '\0' && isspace((unsigned char)*p)) {
            p++;
        }
        if (*p == '{' || *p == '[') {
            out_res->status = PROSPECTA_CLI_HTTP_ERR_PARSE;
            out_res->error_message = cli_dup_cstr("failed to parse JSON response body");
            return out_res->status;
        }
    }

    out_res->status = PROSPECTA_CLI_HTTP_OK;
    return PROSPECTA_CLI_HTTP_OK;
}

prospecta_cli_http_status_t prospecta_cli_http_get(
    prospecta_cli_http_client_t *client,
    const char *path,
    prospecta_cli_http_response_t *out_res
) {
    return perform_request(client, path, nullptr, false, out_res);
}

prospecta_cli_http_status_t prospecta_cli_http_post_json(
    prospecta_cli_http_client_t *client,
    const char *path,
    const char *json_body,
    prospecta_cli_http_response_t *out_res
) {
    return perform_request(client, path, json_body, true, out_res);
}

const char *prospecta_cli_http_status_str(prospecta_cli_http_status_t status) {
    switch (status) {
    case PROSPECTA_CLI_HTTP_OK:
        return "ok";
    case PROSPECTA_CLI_HTTP_ERR_INVALID_ARG:
        return "invalid_arg";
    case PROSPECTA_CLI_HTTP_ERR_OOM:
        return "oom";
    case PROSPECTA_CLI_HTTP_ERR_CURL_INIT:
        return "curl_init";
    case PROSPECTA_CLI_HTTP_ERR_TRANSPORT:
        return "transport";
    case PROSPECTA_CLI_HTTP_ERR_TIMEOUT:
        return "timeout";
    case PROSPECTA_CLI_HTTP_ERR_STATUS:
        return "http_status";
    case PROSPECTA_CLI_HTTP_ERR_PARSE:
        return "parse";
    default:
        return "unknown";
    }
}

const char *prospecta_cli_http_error_detail(const prospecta_cli_http_response_t *res) {
    if (res == nullptr) {
        return "unknown error";
    }
    if (res->json != nullptr) {
        const char *err = jmin_obj_get_str(res->json, "error", nullptr);
        if (err != nullptr && err[0] != '\0') {
            return err;
        }
        const char *det = jmin_obj_get_str(res->json, "detail", nullptr);
        if (det != nullptr && det[0] != '\0') {
            return det;
        }
    }
    if (res->error_message != nullptr && res->error_message[0] != '\0') {
        return res->error_message;
    }
    return prospecta_cli_http_status_str(res->status);
}

const char *prospecta_cli_env_or_default(const char *name, const char *def_val) {
    if (name == nullptr) {
        return def_val;
    }
    const char *val = getenv(name);
    if (val == nullptr || val[0] == '\0') {
        return def_val;
    }
    return val;
}
