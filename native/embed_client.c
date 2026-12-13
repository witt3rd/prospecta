#define _POSIX_C_SOURCE 200809L
#include "embed_client.h"

#include <curl/curl.h>
#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <math.h>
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

typedef struct json_vec {
    float *vals;
    size_t len;
    size_t cap;
    size_t index;
    bool has_index;
} json_vec_t;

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

static bool strbuf_append_c(strbuf_t *sb, char c) {
    return strbuf_append_n(sb, &c, 1u);
}

static bool strbuf_append_json_string(strbuf_t *sb, const char *s) {
    if (!strbuf_append_c(sb, '"')) {
        return false;
    }
    for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; p++) {
        unsigned char ch = *p;
        switch (ch) {
        case '"':
            if (!strbuf_append_n(sb, "\\\"", 2u)) return false;
            break;
        case '\\':
            if (!strbuf_append_n(sb, "\\\\", 2u)) return false;
            break;
        case '\b':
            if (!strbuf_append_n(sb, "\\b", 2u)) return false;
            break;
        case '\f':
            if (!strbuf_append_n(sb, "\\f", 2u)) return false;
            break;
        case '\n':
            if (!strbuf_append_n(sb, "\\n", 2u)) return false;
            break;
        case '\r':
            if (!strbuf_append_n(sb, "\\r", 2u)) return false;
            break;
        case '\t':
            if (!strbuf_append_n(sb, "\\t", 2u)) return false;
            break;
        default:
            if (ch < 0x20u) {
                char esc[7];
                int n = snprintf(esc, sizeof(esc), "\\u%04x", (unsigned int)ch);
                if (n != 6 || !strbuf_append_n(sb, esc, 6u)) {
                    return false;
                }
            } else {
                if (!strbuf_append_c(sb, (char)ch)) {
                    return false;
                }
            }
            break;
        }
    }
    return strbuf_append_c(sb, '"');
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

/* =========================================================================
 * Minimal strict JSON parser for OpenAI POST /v1/embeddings responses
 * ========================================================================= */

typedef struct json_cursor {
    const char *p;
    const char *end;
} json_cursor_t;

static void json_skip_ws(json_cursor_t *c) {
    while (c->p < c->end) {
        unsigned char ch = (unsigned char)*c->p;
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
            c->p++;
        } else {
            break;
        }
    }
}

static bool json_consume(json_cursor_t *c, char ch) {
    json_skip_ws(c);
    if (c->p < c->end && *c->p == ch) {
        c->p++;
        return true;
    }
    return false;
}

static bool json_parse_string_buf(json_cursor_t *c, strbuf_t *out) {
    json_skip_ws(c);
    if (c->p >= c->end || *c->p != '"') {
        return false;
    }
    c->p++;
    if (out != NULL) {
        out->len = 0u;
        if (out->data != NULL) {
            out->data[0] = '\0';
        }
    }
    while (c->p < c->end) {
        unsigned char ch = (unsigned char)*c->p++;
        if (ch == '"') {
            if (out != NULL && out->data == NULL) {
                if (!strbuf_append_n(out, "", 0u)) {
                    return false;
                }
            }
            return true;
        }
        if (ch < 0x20u) {
            return false;
        }
        if (ch != '\\') {
            if (out != NULL && !strbuf_append_c(out, (char)ch)) {
                return false;
            }
            continue;
        }
        if (c->p >= c->end) {
            return false;
        }
        unsigned char esc = (unsigned char)*c->p++;
        char decoded = '\0';
        switch (esc) {
        case '"': decoded = '"'; break;
        case '\\': decoded = '\\'; break;
        case '/': decoded = '/'; break;
        case 'b': decoded = '\b'; break;
        case 'f': decoded = '\f'; break;
        case 'n': decoded = '\n'; break;
        case 'r': decoded = '\r'; break;
        case 't': decoded = '\t'; break;
        case 'u': {
            if (c->end - c->p < 4) {
                return false;
            }
            uint32_t cp = 0u;
            for (int i = 0; i < 4; i++) {
                unsigned char h = (unsigned char)c->p[i];
                cp <<= 4;
                if (h >= '0' && h <= '9') cp |= (uint32_t)(h - '0');
                else if (h >= 'a' && h <= 'f') cp |= (uint32_t)(h - 'a' + 10);
                else if (h >= 'A' && h <= 'F') cp |= (uint32_t)(h - 'A' + 10);
                else return false;
            }
            c->p += 4;
            if (cp >= 0xD800u && cp <= 0xDBFFu) {
                if (c->end - c->p >= 6 && c->p[0] == '\\' && c->p[1] == 'u') {
                    uint32_t low = 0u;
                    bool ok = true;
                    for (int i = 0; i < 4; i++) {
                        unsigned char h = (unsigned char)c->p[2 + i];
                        low <<= 4;
                        if (h >= '0' && h <= '9') low |= (uint32_t)(h - '0');
                        else if (h >= 'a' && h <= 'f') low |= (uint32_t)(h - 'a' + 10);
                        else if (h >= 'A' && h <= 'F') low |= (uint32_t)(h - 'A' + 10);
                        else { ok = false; break; }
                    }
                    if (ok && low >= 0xDC00u && low <= 0xDFFFu) {
                        c->p += 6;
                        cp = 0x10000u + (((cp - 0xD800u) << 10) | (low - 0xDC00u));
                    }
                }
            }
            if (out != NULL) {
                if (cp == 0u) {
                    return false;
                } else if (cp <= 0x7Fu) {
                    if (!strbuf_append_c(out, (char)cp)) return false;
                } else if (cp <= 0x7FFu) {
                    char utf8[2] = {
                        (char)(0xC0u | (cp >> 6)),
                        (char)(0x80u | (cp & 0x3Fu)),
                    };
                    if (!strbuf_append_n(out, utf8, 2u)) return false;
                } else if (cp <= 0xFFFFu) {
                    char utf8[3] = {
                        (char)(0xE0u | (cp >> 12)),
                        (char)(0x80u | ((cp >> 6) & 0x3Fu)),
                        (char)(0x80u | (cp & 0x3Fu)),
                    };
                    if (!strbuf_append_n(out, utf8, 3u)) return false;
                } else if (cp <= 0x10FFFFu) {
                    char utf8[4] = {
                        (char)(0xF0u | (cp >> 18)),
                        (char)(0x80u | ((cp >> 12) & 0x3Fu)),
                        (char)(0x80u | ((cp >> 6) & 0x3Fu)),
                        (char)(0x80u | (cp & 0x3Fu)),
                    };
                    if (!strbuf_append_n(out, utf8, 4u)) return false;
                } else {
                    return false;
                }
            }
            continue;
        }
        default:
            return false;
        }
        if (out != NULL && !strbuf_append_c(out, decoded)) {
            return false;
        }
    }
    return false;
}

static bool json_parse_double(json_cursor_t *c, double *out_val) {
    json_skip_ws(c);
    if (c->p >= c->end) {
        return false;
    }
    const char *start = c->p;
    if (*c->p == '-') {
        c->p++;
    }
    if (c->p >= c->end || !isdigit((unsigned char)*c->p)) {
        return false;
    }
    if (*c->p == '0') {
        c->p++;
    } else {
        while (c->p < c->end && isdigit((unsigned char)*c->p)) {
            c->p++;
        }
    }
    if (c->p < c->end && *c->p == '.') {
        c->p++;
        if (c->p >= c->end || !isdigit((unsigned char)*c->p)) {
            return false;
        }
        while (c->p < c->end && isdigit((unsigned char)*c->p)) {
            c->p++;
        }
    }
    if (c->p < c->end && (*c->p == 'e' || *c->p == 'E')) {
        c->p++;
        if (c->p < c->end && (*c->p == '+' || *c->p == '-')) {
            c->p++;
        }
        if (c->p >= c->end || !isdigit((unsigned char)*c->p)) {
            return false;
        }
        while (c->p < c->end && isdigit((unsigned char)*c->p)) {
            c->p++;
        }
    }
    size_t n = (size_t)(c->p - start);
    if (n >= 128u) {
        return false;
    }
    char buf[128];
    memcpy(buf, start, n);
    buf[n] = '\0';
    errno = 0;
    char *endptr = NULL;
    double val = strtod(buf, &endptr);
    if (errno == ERANGE || endptr != buf + n || !isfinite(val)) {
        return false;
    }
    *out_val = val;
    return true;
}

static bool json_parse_size(json_cursor_t *c, size_t *out_val) {
    json_skip_ws(c);
    if (c->p >= c->end || !isdigit((unsigned char)*c->p)) {
        return false;
    }
    size_t val = 0u;
    if (*c->p == '0') {
        c->p++;
        if (c->p < c->end && isdigit((unsigned char)*c->p)) {
            return false;
        }
    } else {
        while (c->p < c->end && isdigit((unsigned char)*c->p)) {
            size_t d = (size_t)(*c->p - '0');
            if (val > (SIZE_MAX - d) / 10u) {
                return false;
            }
            val = val * 10u + d;
            c->p++;
        }
    }
    *out_val = val;
    return true;
}

static bool json_skip_value(json_cursor_t *c, int depth) {
    if (depth > 64) {
        return false;
    }
    json_skip_ws(c);
    if (c->p >= c->end) {
        return false;
    }
    char ch = *c->p;
    if (ch == '"') {
        return json_parse_string_buf(c, NULL);
    }
    if (ch == '{') {
        c->p++;
        if (json_consume(c, '}')) {
            return true;
        }
        for (;;) {
            if (!json_parse_string_buf(c, NULL)) return false;
            if (!json_consume(c, ':')) return false;
            if (!json_skip_value(c, depth + 1)) return false;
            if (json_consume(c, '}')) return true;
            if (!json_consume(c, ',')) return false;
        }
    }
    if (ch == '[') {
        c->p++;
        if (json_consume(c, ']')) {
            return true;
        }
        for (;;) {
            if (!json_skip_value(c, depth + 1)) return false;
            if (json_consume(c, ']')) return true;
            if (!json_consume(c, ',')) return false;
        }
    }
    if (ch == 't') {
        if (c->end - c->p >= 4 && memcmp(c->p, "true", 4) == 0) {
            c->p += 4;
            return true;
        }
        return false;
    }
    if (ch == 'f') {
        if (c->end - c->p >= 5 && memcmp(c->p, "false", 5) == 0) {
            c->p += 5;
            return true;
        }
        return false;
    }
    if (ch == 'n') {
        if (c->end - c->p >= 4 && memcmp(c->p, "null", 4) == 0) {
            c->p += 4;
            return true;
        }
        return false;
    }
    double dummy = 0.0;
    return json_parse_double(c, &dummy);
}

static bool json_parse_float_array(json_cursor_t *c, json_vec_t *vec) {
    if (!json_consume(c, '[')) {
        return false;
    }
    if (json_consume(c, ']')) {
        return true;
    }
    for (;;) {
        double d = 0.0;
        if (!json_parse_double(c, &d)) {
            return false;
        }
        if (vec->len == vec->cap) {
            size_t new_cap = vec->cap == 0u ? 16u : vec->cap * 2u;
            if (new_cap > SIZE_MAX / sizeof(float)) {
                return false;
            }
            float *next = realloc(vec->vals, new_cap * sizeof(float));
            if (next == NULL) {
                return false;
            }
            vec->vals = next;
            vec->cap = new_cap;
        }
        vec->vals[vec->len++] = (float)d;
        if (json_consume(c, ']')) {
            return true;
        }
        if (!json_consume(c, ',')) {
            return false;
        }
    }
}

static bool json_parse_embedding_item(json_cursor_t *c, json_vec_t *vec, bool *has_embedding) {
    if (!json_consume(c, '{')) {
        return false;
    }
    *has_embedding = false;
    if (json_consume(c, '}')) {
        return true;
    }
    strbuf_t key = {0};
    for (;;) {
        if (!json_parse_string_buf(c, &key)) {
            strbuf_free(&key);
            return false;
        }
        if (!json_consume(c, ':')) {
            strbuf_free(&key);
            return false;
        }
        if (key.len == 9u && memcmp(key.data, "embedding", 9u) == 0) {
            if (*has_embedding || !json_parse_float_array(c, vec)) {
                strbuf_free(&key);
                return false;
            }
            *has_embedding = true;
        } else if (key.len == 5u && memcmp(key.data, "index", 5u) == 0) {
            size_t idx = 0u;
            if (!json_parse_size(c, &idx)) {
                strbuf_free(&key);
                return false;
            }
            vec->index = idx;
            vec->has_index = true;
        } else {
            if (!json_skip_value(c, 0)) {
                strbuf_free(&key);
                return false;
            }
        }
        if (json_consume(c, '}')) {
            strbuf_free(&key);
            return true;
        }
        if (!json_consume(c, ',')) {
            strbuf_free(&key);
            return false;
        }
    }
}

static prospecta_embed_status_t parse_embeddings_response(
    const char *body,
    size_t body_len,
    size_t expected_count,
    size_t *inout_dims,
    float *dst_vectors,
    float **allocated_vectors,
    char **err_msg
) {
    json_cursor_t c = { .p = body, .end = body + body_len };
    if (!json_consume(&c, '{')) {
        *err_msg = dup_cstr("response JSON is not an object");
        return PROSPECTA_EMBED_ERR_PARSE;
    }

    json_vec_t *items = calloc(expected_count, sizeof(json_vec_t));
    if (items == NULL) {
        *err_msg = dup_cstr("out of memory allocating embedding items");
        return PROSPECTA_EMBED_ERR_OOM;
    }
    bool *seen = calloc(expected_count, sizeof(bool));
    if (seen == NULL) {
        free(items);
        *err_msg = dup_cstr("out of memory allocating seen bitmap");
        return PROSPECTA_EMBED_ERR_OOM;
    }

    prospecta_embed_status_t status = PROSPECTA_EMBED_OK;
    bool has_data = false;
    size_t parsed_count = 0u;
    strbuf_t key = {0};

    if (!json_consume(&c, '}')) {
        for (;;) {
            if (!json_parse_string_buf(&c, &key)) {
                status = PROSPECTA_EMBED_ERR_PARSE;
                *err_msg = dup_cstr("malformed JSON key in response");
                goto cleanup;
            }
            if (!json_consume(&c, ':')) {
                status = PROSPECTA_EMBED_ERR_PARSE;
                *err_msg = dup_cstr("expected ':' in response object");
                goto cleanup;
            }
            if (key.len == 4u && memcmp(key.data, "data", 4u) == 0) {
                if (has_data) {
                    status = PROSPECTA_EMBED_ERR_PARSE;
                    *err_msg = dup_cstr("duplicate 'data' field in response");
                    goto cleanup;
                }
                has_data = true;
                if (!json_consume(&c, '[')) {
                    status = PROSPECTA_EMBED_ERR_PARSE;
                    *err_msg = dup_cstr("'data' field is not an array");
                    goto cleanup;
                }
                if (!json_consume(&c, ']')) {
                    for (;;) {
                        json_vec_t item = {0};
                        bool has_embedding = false;
                        if (!json_parse_embedding_item(&c, &item, &has_embedding)) {
                            free(item.vals);
                            status = PROSPECTA_EMBED_ERR_PARSE;
                            *err_msg = dup_cstr("malformed item in 'data' array");
                            goto cleanup;
                        }
                        if (!has_embedding) {
                            free(item.vals);
                            status = PROSPECTA_EMBED_ERR_SHAPE;
                            *err_msg = dup_cstr("missing 'embedding' in 'data' item");
                            goto cleanup;
                        }
                        if (parsed_count >= expected_count) {
                            free(item.vals);
                            status = PROSPECTA_EMBED_ERR_SHAPE;
                            *err_msg = dup_cstr("response returned more embeddings than requested");
                            goto cleanup;
                        }
                        size_t slot = item.has_index ? item.index : parsed_count;
                        if (slot >= expected_count) {
                            free(item.vals);
                            status = PROSPECTA_EMBED_ERR_SHAPE;
                            *err_msg = dup_cstr("embedding 'index' out of batch range");
                            goto cleanup;
                        }
                        if (seen[slot]) {
                            free(item.vals);
                            status = PROSPECTA_EMBED_ERR_SHAPE;
                            *err_msg = dup_cstr("duplicate embedding 'index' in batch");
                            goto cleanup;
                        }
                        seen[slot] = true;
                        items[slot] = item;
                        parsed_count++;
                        if (json_consume(&c, ']')) {
                            break;
                        }
                        if (!json_consume(&c, ',')) {
                            status = PROSPECTA_EMBED_ERR_PARSE;
                            *err_msg = dup_cstr("expected ',' or ']' in 'data' array");
                            goto cleanup;
                        }
                    }
                }
            } else {
                if (!json_skip_value(&c, 0)) {
                    status = PROSPECTA_EMBED_ERR_PARSE;
                    *err_msg = dup_cstr("malformed JSON value in response");
                    goto cleanup;
                }
            }
            if (json_consume(&c, '}')) {
                break;
            }
            if (!json_consume(&c, ',')) {
                status = PROSPECTA_EMBED_ERR_PARSE;
                *err_msg = dup_cstr("expected ',' or '}' in response object");
                goto cleanup;
            }
        }
    }

    json_skip_ws(&c);
    if (c.p != c.end) {
        status = PROSPECTA_EMBED_ERR_PARSE;
        *err_msg = dup_cstr("trailing content after JSON response");
        goto cleanup;
    }

    if (!has_data || parsed_count != expected_count) {
        status = PROSPECTA_EMBED_ERR_SHAPE;
        *err_msg = dup_cstr("response embedding count does not match batch size");
        goto cleanup;
    }

    size_t dims = *inout_dims;
    for (size_t i = 0u; i < expected_count; i++) {
        if (!seen[i] || items[i].len == 0u) {
            status = PROSPECTA_EMBED_ERR_SHAPE;
            *err_msg = dup_cstr("empty or missing embedding vector");
            goto cleanup;
        }
        if (dims == 0u) {
            dims = items[i].len;
        } else if (items[i].len != dims) {
            status = PROSPECTA_EMBED_ERR_SHAPE;
            *err_msg = dup_cstr("inconsistent embedding dimensions");
            goto cleanup;
        }
    }

    float *target = dst_vectors;
    if (target == NULL) {
        if (expected_count > SIZE_MAX / dims || expected_count * dims > SIZE_MAX / sizeof(float)) {
            status = PROSPECTA_EMBED_ERR_OOM;
            *err_msg = dup_cstr("embedding buffer size overflow");
            goto cleanup;
        }
        target = malloc(expected_count * dims * sizeof(float));
        if (target == NULL) {
            status = PROSPECTA_EMBED_ERR_OOM;
            *err_msg = dup_cstr("out of memory allocating embedding vectors");
            goto cleanup;
        }
        *allocated_vectors = target;
    }

    for (size_t i = 0u; i < expected_count; i++) {
        memcpy(target + i * dims, items[i].vals, dims * sizeof(float));
    }
    *inout_dims = dims;

cleanup:
    strbuf_free(&key);
    for (size_t i = 0u; i < expected_count; i++) {
        free(items[i].vals);
    }
    free(items);
    free(seen);
    return status;
}

/* =========================================================================
 * Public API
 * ========================================================================= */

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

static bool build_request_body(
    const char *model,
    const char *const *texts,
    size_t count,
    strbuf_t *out_req
) {
    if (!strbuf_append_n(out_req, "{\"model\":", 9u)) return false;
    if (!strbuf_append_json_string(out_req, model)) return false;
    if (!strbuf_append_n(out_req, ",\"input\":[", 10u)) return false;
    for (size_t i = 0u; i < count; i++) {
        if (i > 0u && !strbuf_append_c(out_req, ',')) return false;
        if (!strbuf_append_json_string(out_req, texts[i])) return false;
    }
    return strbuf_append_n(out_req, "]}", 2u);
}

prospecta_embed_status_t prospecta_embed_texts(
    prospecta_embed_client_t *client,
    const char *const *texts,
    size_t count,
    prospecta_embed_result_t *out_result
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
    size_t dims = 0u;
    size_t offset = 0u;

    while (offset < count) {
        size_t batch_count = count - offset;
        if (batch_count > (size_t)client->batch_size) {
            batch_count = (size_t)client->batch_size;
        }

        strbuf_t req = {0};
        strbuf_t resp = {0};
        if (!build_request_body(client->model, texts + offset, batch_count, &req)) {
            strbuf_free(&req);
            free(all_vectors);
            out_result->status = PROSPECTA_EMBED_ERR_OOM;
            out_result->error_message = dup_cstr("out of memory building JSON request");
            curl_easy_cleanup(curl);
            return out_result->status;
        }

        curl_easy_reset(curl);
        curl_easy_setopt(curl, CURLOPT_URL, client->endpoint_url);
        curl_easy_setopt(curl, CURLOPT_HTTPHEADER, client->headers);
        curl_easy_setopt(curl, CURLOPT_POST, 1L);
        curl_easy_setopt(curl, CURLOPT_POSTFIELDS, req.data);
        curl_easy_setopt(curl, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)req.len);
        curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, curl_write_cb);
        curl_easy_setopt(curl, CURLOPT_WRITEDATA, &resp);
        curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
        curl_easy_setopt(curl, CURLOPT_TIMEOUT_MS, (long)client->timeout_ms);
        curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT_MS, (long)client->connect_timeout_ms);

        CURLcode rc = curl_easy_perform(curl);
        long http_status = 0L;
        if (rc == CURLE_OK) {
            curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &http_status);
        }
        strbuf_free(&req);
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
        float *dst = all_vectors != NULL ? all_vectors + offset * dims : NULL;
        char *parse_err = NULL;
        prospecta_embed_status_t p_status = parse_embeddings_response(
            resp.data != NULL ? resp.data : "",
            resp.len,
            batch_count,
            &dims,
            dst,
            &batch_alloc,
            &parse_err
        );
        strbuf_free(&resp);

        if (p_status != PROSPECTA_EMBED_OK) {
            free(batch_alloc);
            free(all_vectors);
            out_result->http_status = http_status;
            out_result->status = p_status;
            out_result->error_message = parse_err;
            curl_easy_cleanup(curl);
            return out_result->status;
        }

        if (all_vectors == NULL) {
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
