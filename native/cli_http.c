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

int prospecta_cli_http_exit_code(const prospecta_cli_http_response_t *res) {
    if (res == nullptr) {
        return 2;
    }
    if (res->status == PROSPECTA_CLI_HTTP_OK) {
        return 0;
    }
    if (res->status == PROSPECTA_CLI_HTTP_ERR_INVALID_ARG) {
        return 4;
    }
    if (res->status == PROSPECTA_CLI_HTTP_ERR_STATUS) {
        if (res->http_status == 403 || res->http_status == 404 || res->http_status == 409) {
            return 3;
        }
        if (res->http_status == 400 || res->http_status == 422) {
            return 4;
        }
    }
    return 2;
}

/* =========================================================================
 * Arg / File / URL / Output Helpers
 * ========================================================================= */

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

bool prospecta_cli_parse_i64(const char *s, int64_t min_val, int64_t max_val, int64_t *out) {
    if (s == nullptr || s[0] == '\0' || out == nullptr || min_val > max_val) {
        return false;
    }
    if (isspace((unsigned char)s[0])) {
        return false;
    }
    errno = 0;
    char *end = nullptr;
    long long v = strtoll(s, &end, 10);
    if (errno == ERANGE || end == s || end == nullptr || *end != '\0') {
        return false;
    }
    if ((int64_t)v < min_val || (int64_t)v > max_val) {
        return false;
    }
    *out = (int64_t)v;
    return true;
}

bool prospecta_cli_parse_f64(const char *s, double min_val, double max_val, double *out) {
    if (s == nullptr || s[0] == '\0' || out == nullptr || min_val > max_val) {
        return false;
    }
    if (isspace((unsigned char)s[0])) {
        return false;
    }
    errno = 0;
    char *end = nullptr;
    double v = strtod(s, &end);
    if (errno == ERANGE || end == s || end == nullptr || *end != '\0' || !isfinite(v)) {
        return false;
    }
    if (v < min_val || v > max_val) {
        return false;
    }
    *out = v;
    return true;
}

static bool is_unreserved(unsigned char c) {
    return (c >= 'A' && c <= 'Z') ||
           (c >= 'a' && c <= 'z') ||
           (c >= '0' && c <= '9') ||
           c == '-' || c == '_' || c == '.' || c == '~';
}

char *prospecta_cli_url_encode(const char *s) {
    if (s == nullptr) {
        return nullptr;
    }
    static const char hex[] = "0123456789ABCDEF";
    jmin_sb_t sb;
    jmin_sb_init(&sb);
    for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; p++) {
        if (is_unreserved(*p)) {
            if (!jmin_sb_append_char(&sb, (char)*p)) {
                jmin_sb_free(&sb);
                return nullptr;
            }
        } else {
            char enc[3] = {'%', hex[(*p >> 4u) & 0x0Fu], hex[*p & 0x0Fu]};
            if (!jmin_sb_append_n(&sb, enc, 3u)) {
                jmin_sb_free(&sb);
                return nullptr;
            }
        }
    }
    return jmin_sb_take(&sb);
}

char *prospecta_cli_read_file(const char *path, size_t *out_len) {
    if (out_len != nullptr) {
        *out_len = 0u;
    }
    if (path == nullptr || path[0] == '\0') {
        return nullptr;
    }
    FILE *fp = fopen(path, "rb");
    if (fp == nullptr) {
        return nullptr;
    }
    jmin_sb_t sb;
    jmin_sb_init_cap(&sb, 4096u);
    if (sb.oom) {
        fclose(fp);
        jmin_sb_free(&sb);
        return nullptr;
    }
    char buf[4096];
    for (;;) {
        size_t n = fread(buf, 1u, sizeof(buf), fp);
        if (n > 0u) {
            if (!jmin_sb_append_n(&sb, buf, n)) {
                fclose(fp);
                jmin_sb_free(&sb);
                return nullptr;
            }
        }
        if (n < sizeof(buf)) {
            if (ferror(fp)) {
                fclose(fp);
                jmin_sb_free(&sb);
                return nullptr;
            }
            break;
        }
    }
    fclose(fp);
    size_t total = sb.len;
    char *out = jmin_sb_take(&sb);
    if (out != nullptr && out_len != nullptr) {
        *out_len = total;
    }
    return out;
}

char *prospecta_cli_resolve_content_arg(const char *arg, size_t *out_len) {
    if (out_len != nullptr) {
        *out_len = 0u;
    }
    if (arg == nullptr) {
        return nullptr;
    }
    if (arg[0] == '@') {
        return prospecta_cli_read_file(arg + 1, out_len);
    }
    size_t len = strlen(arg);
    char *out = cli_dup_n(arg, len);
    if (out != nullptr && out_len != nullptr) {
        *out_len = len;
    }
    return out;
}

bool prospecta_cli_append_tags_json(jmin_sb_t *sb, const char *csv_tags) {
    if (sb == nullptr || sb->oom) {
        return false;
    }
    if (!jmin_sb_append_char(sb, '[')) {
        return false;
    }
    if (csv_tags != nullptr && csv_tags[0] != '\0') {
        const char *p = csv_tags;
        bool first = true;
        while (*p != '\0') {
            const char *comma = strchr(p, ',');
            const char *end = comma != nullptr ? comma : p + strlen(p);
            const char *s = p;
            const char *e = end;
            while (s < e && isspace((unsigned char)*s)) {
                s++;
            }
            while (e > s && isspace((unsigned char)e[-1])) {
                e--;
            }
            if (e > s) {
                if (!first && !jmin_sb_append_char(sb, ',')) {
                    return false;
                }
                if (!jmin_sb_append_json_str_n(sb, s, (size_t)(e - s))) {
                    return false;
                }
                first = false;
            }
            if (comma == nullptr) {
                break;
            }
            p = comma + 1;
        }
    }
    return jmin_sb_append_char(sb, ']');
}

char *prospecta_cli_redact_url(const char *url) {
    if (url == nullptr || url[0] == '\0') {
        return cli_dup_cstr("(unset)");
    }
    const char *scheme = strstr(url, "://");
    if (scheme == nullptr) {
        return cli_dup_cstr(url);
    }
    const char *auth_start = scheme + 3;
    const char *slash = strchr(auth_start, '/');
    const char *query = strchr(auth_start, '?');
    const char *auth_end = slash;
    if (query != nullptr && (auth_end == nullptr || query < auth_end)) {
        auth_end = query;
    }
    if (auth_end == nullptr) {
        auth_end = url + strlen(url);
    }
    const char *at = nullptr;
    for (const char *p = auth_start; p < auth_end; p++) {
        if (*p == '@') {
            at = p;
        }
    }
    if (at == nullptr) {
        return cli_dup_cstr(url);
    }
    const char *colon = nullptr;
    for (const char *p = auth_start; p < at; p++) {
        if (*p == ':') {
            colon = p;
            break;
        }
    }
    if (colon == nullptr) {
        return cli_dup_cstr(url);
    }

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append_n(&sb, url, (size_t)(colon - url));
    jmin_sb_append(&sb, ":****");
    jmin_sb_append(&sb, at);
    return jmin_sb_take(&sb);
}

static bool write_indent(jmin_sb_t *sb, int depth) {
    for (int i = 0; i < depth; i++) {
        if (!jmin_sb_append(sb, "  ")) {
            return false;
        }
    }
    return true;
}

static bool serialize_pretty_rec(const jmin_val_t *v, jmin_sb_t *sb, int depth) {
    if (v == nullptr || sb->oom) {
        return false;
    }
    switch (v->type) {
    case JMIN_NULL:
        return jmin_sb_append(sb, "null");
    case JMIN_BOOL:
        return jmin_sb_append_json_bool(sb, v->u.b);
    case JMIN_NUM:
        if (v->u.num.is_int) {
            return jmin_sb_append_json_i64(sb, v->u.num.i64);
        }
        return jmin_sb_append_json_f64(sb, v->u.num.f64);
    case JMIN_STR:
        return jmin_sb_append_json_str_n(sb, v->u.str.ptr, v->u.str.len);
    case JMIN_ARR:
        if (v->u.arr.len == 0u) {
            return jmin_sb_append(sb, "[]");
        }
        if (!jmin_sb_append(sb, "[\n")) {
            return false;
        }
        for (size_t i = 0u; i < v->u.arr.len; i++) {
            if (!write_indent(sb, depth + 1) ||
                !serialize_pretty_rec(v->u.arr.items[i], sb, depth + 1)) {
                return false;
            }
            if (i + 1u < v->u.arr.len && !jmin_sb_append_char(sb, ',')) {
                return false;
            }
            if (!jmin_sb_append_char(sb, '\n')) {
                return false;
            }
        }
        return write_indent(sb, depth) && jmin_sb_append_char(sb, ']');
    case JMIN_OBJ:
        if (v->u.obj.len == 0u) {
            return jmin_sb_append(sb, "{}");
        }
        if (!jmin_sb_append(sb, "{\n")) {
            return false;
        }
        for (size_t i = 0u; i < v->u.obj.len; i++) {
            if (!write_indent(sb, depth + 1) ||
                !jmin_sb_append_json_str_n(sb, v->u.obj.entries[i].key, v->u.obj.entries[i].key_len) ||
                !jmin_sb_append(sb, ": ") ||
                !serialize_pretty_rec(v->u.obj.entries[i].val, sb, depth + 1)) {
                return false;
            }
            if (i + 1u < v->u.obj.len && !jmin_sb_append_char(sb, ',')) {
                return false;
            }
            if (!jmin_sb_append_char(sb, '\n')) {
                return false;
            }
        }
        return write_indent(sb, depth) && jmin_sb_append_char(sb, '}');
    default:
        return false;
    }
}

bool prospecta_cli_print_json_pretty(FILE *out, const jmin_val_t *val) {
    if (out == nullptr || val == nullptr) {
        return false;
    }
    jmin_sb_t sb;
    jmin_sb_init(&sb);
    if (!serialize_pretty_rec(val, &sb, 0) || sb.oom) {
        jmin_sb_free(&sb);
        return false;
    }
    char *text = jmin_sb_take(&sb);
    if (text == nullptr) {
        return false;
    }
    fprintf(out, "%s\n", text);
    free(text);
    return true;
}

static const jmin_val_t *extract_results_array(const jmin_val_t *root) {
    if (root == nullptr) {
        return nullptr;
    }
    if (jmin_type(root) == JMIN_ARR) {
        return root;
    }
    const jmin_val_t *r = jmin_obj_get(root, "results");
    if (jmin_type(r) == JMIN_ARR) {
        return r;
    }
    const jmin_val_t *qs = jmin_obj_get(root, "questions");
    if (jmin_type(qs) == JMIN_ARR && jmin_arr_len(qs) > 0u) {
        const jmin_val_t *q0 = jmin_arr_get(qs, 0u);
        const jmin_val_t *qr = jmin_obj_get(q0, "results");
        if (jmin_type(qr) == JMIN_ARR) {
            return qr;
        }
    }
    const jmin_val_t *task = jmin_obj_get(root, "task");
    if (jmin_type(task) == JMIN_OBJ) {
        const jmin_val_t *tr = jmin_obj_get(task, "results");
        if (jmin_type(tr) == JMIN_ARR) {
            return tr;
        }
    }
    return nullptr;
}

void prospecta_cli_print_search_results(FILE *out, const jmin_val_t *json_root) {
    if (out == nullptr) {
        return;
    }
    const jmin_val_t *results = extract_results_array(json_root);
    size_t n = jmin_arr_len(results);
    if (n == 0u) {
        fprintf(out, "(no results)\n");
        return;
    }
    for (size_t i = 0u; i < n; i++) {
        const jmin_val_t *item = jmin_arr_get(results, i);
        const char *source = jmin_obj_get_str(item, "source", "(unknown)");
        const char *content = jmin_obj_get_str(item, "content", "");
        double score = jmin_obj_get_f64(item, "relevance_score",
                       jmin_obj_get_f64(item, "score", 0.0));
        fprintf(out, "--- [%zu] score=%.4f  source=%s\n%s\n\n", i + 1u, score, source, content);
    }
}

void prospecta_cli_print_banks(FILE *out, const jmin_val_t *json_root) {
    if (out == nullptr) {
        return;
    }
    const jmin_val_t *banks = jmin_obj_get(json_root, "banks");
    size_t n = jmin_arr_len(banks);
    if (n == 0u) {
        fprintf(out, "(no banks)\n");
        return;
    }
    for (size_t i = 0u; i < n; i++) {
        const jmin_val_t *b = jmin_arr_get(banks, i);
        const char *id = jmin_obj_get_str(b, "bank_id", "(unknown)");
        const char *profile = jmin_obj_get_str(b, "profile", "task_domain");
        int64_t dim = jmin_obj_get_i64(b, "embedding_dim", 0);
        const char *model = jmin_obj_get_str(b, "embedding_model_id", nullptr);
        fprintf(out, "  %-24s  dim=%-5lld  profile=%s", id, (long long)dim, profile);
        if (model != nullptr && model[0] != '\0') {
            fprintf(out, "  model=%s", model);
        }
        fprintf(out, "\n");
    }
}

void prospecta_cli_print_accounting(FILE *out, const jmin_val_t *json_root) {
    if (out == nullptr || json_root == nullptr) {
        return;
    }
    const jmin_val_t *acc = jmin_obj_get(json_root, "accounting");
    if (jmin_type(acc) != JMIN_OBJ) {
        acc = json_root;
    }
    const jmin_val_t *by_status = jmin_obj_get(acc, "by_status");
    fprintf(out, "accounting:\n");
    fprintf(out, "  notes_tracked     %lld\n", (long long)jmin_obj_get_i64(acc, "notes_tracked", 0));
    fprintf(out, "  considered        %lld\n", (long long)jmin_obj_get_i64(acc, "considered", 0));
    fprintf(out, "  recalled          %lld\n", (long long)jmin_obj_get_i64(acc, "recalled", 0));
    fprintf(out, "  used              %lld\n", (long long)jmin_obj_get_i64(acc, "used", 0));
    fprintf(out, "  harmful           %lld\n", (long long)jmin_obj_get_i64(acc, "harmful", 0));
    if (jmin_type(by_status) == JMIN_OBJ) {
        fprintf(out, "  status_unverified %lld\n", (long long)jmin_obj_get_i64(by_status, "unverified", 0));
        fprintf(out, "  status_verified   %lld\n", (long long)jmin_obj_get_i64(by_status, "verified", 0));
        fprintf(out, "  status_harmful    %lld\n", (long long)jmin_obj_get_i64(by_status, "harmful", 0));
        fprintf(out, "  status_superseded %lld\n", (long long)jmin_obj_get_i64(by_status, "superseded", 0));
    }
    const jmin_val_t *cands = jmin_obj_get(acc, "review_candidates");
    size_t nc = jmin_arr_len(cands);
    fprintf(out, "review_candidates: %zu\n", nc);
    for (size_t i = 0u; i < nc; i++) {
        const jmin_val_t *c = jmin_arr_get(cands, i);
        fprintf(
            out,
            "  %s %s source=%s status=%s considered=%lld recalled=%lld used=%lld harmful=%lld\n",
            jmin_obj_get_str(c, "bank_id", ""),
            jmin_obj_get_str(c, "document_id", ""),
            jmin_obj_get_str(c, "source", ""),
            jmin_obj_get_str(c, "verification_status", ""),
            (long long)jmin_obj_get_i64(c, "considered", 0),
            (long long)jmin_obj_get_i64(c, "recalled", 0),
            (long long)jmin_obj_get_i64(c, "used", 0),
            (long long)jmin_obj_get_i64(c, "harmful", 0)
        );
    }
}

void prospecta_cli_print_dream_report(FILE *out, const jmin_val_t *json_root) {
    if (out == nullptr || json_root == nullptr) {
        return;
    }
    bool dry_run = jmin_obj_get_bool(json_root, "dry_run", true);
    const char *bank_id = jmin_obj_get_str(json_root, "bank_id", "");
    const char *profile = jmin_obj_get_str(json_root, "profile", "");
    const jmin_val_t *s = jmin_obj_get(json_root, "summary");
    fprintf(
        out,
        "dream [%s] bank=%s profile=%s notes=%lld clusters=%lld proposals=%lld applied=%lld blocked=%lld\n",
        dry_run ? "dry-run" : "apply",
        bank_id,
        profile,
        (long long)jmin_obj_get_i64(s, "notes_scanned", 0),
        (long long)jmin_obj_get_i64(s, "clusters_found", 0),
        (long long)jmin_obj_get_i64(s, "total_proposals", 0),
        (long long)jmin_obj_get_i64(s, "applied_total", 0),
        (long long)jmin_obj_get_i64(s, "blocked", 0)
    );
    const jmin_val_t *proposals = jmin_obj_get(json_root, "proposals");
    size_t np = jmin_arr_len(proposals);
    for (size_t i = 0u; i < np; i++) {
        const jmin_val_t *p = jmin_arr_get(proposals, i);
        const char *kind = jmin_obj_get_str(p, "kind", "");
        const char *pid = jmin_obj_get_str(p, "proposal_id", "");
        const char *reason = jmin_obj_get_str(p, "reason", "");
        bool applied = jmin_obj_get_bool(p, "applied", false);
        const char *blocked = jmin_obj_get_str(p, "blocked_reason", nullptr);
        fprintf(
            out,
            "  [%s] id=%s reason=%s applied=%s",
            kind, pid, reason, applied ? "true" : "false"
        );
        if (blocked != nullptr && blocked[0] != '\0') {
            fprintf(out, " blocked=%s", blocked);
        }
        fprintf(out, "\n");
    }
}
