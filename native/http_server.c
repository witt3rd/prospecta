#define _POSIX_C_SOURCE 200809L

#include "http_server.h"

#include <arpa/inet.h>
#include <ctype.h>
#include <errno.h>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/types.h>
#include <unistd.h>

#define DEFAULT_HOST "127.0.0.1"
#define DEFAULT_NUM_WORKERS 8u
#define DEFAULT_QUEUE_CAPACITY 256u
#define DEFAULT_LISTEN_BACKLOG 512
#define DEFAULT_MAX_BODY_BYTES (1u << 20)
#define DEFAULT_MAX_HEADER_BYTES (64u << 10)
#define DEFAULT_READ_TIMEOUT_MS 30000
#define MAX_HEADERS 64u
#define INITIAL_ROUTES_CAP 16u

typedef struct {
    char *method;
    char *path;
    prospecta_http_route_fn handler;
    void *user_data;
    size_t max_body_override;
    bool allow_unlimited_body;
} route_entry_t;

struct prospecta_http_server {
    int listen_fd;
    uint16_t port;
    char *host;
    char *bearer_token;

    size_t num_workers;
    size_t queue_capacity;
    size_t max_body_bytes;
    size_t max_header_bytes;
    int read_timeout_ms;

    prospecta_http_route_fn default_handler;
    void *default_user_data;

    pthread_mutex_t routes_mu;
    route_entry_t *routes;
    size_t num_routes;
    size_t routes_cap;

    int *conn_queue;
    size_t q_head;
    size_t q_tail;
    size_t q_count;

    pthread_mutex_t mu;
    pthread_cond_t q_not_empty;
    pthread_cond_t q_not_full;

    bool stopping;
    bool workers_started;
    bool accept_thread_started;
    int wake_pipe[2];

    pthread_t *workers;
    pthread_t accept_thread;
};

/* =========================================================================
 * String / ASCII helpers
 * ========================================================================= */

static char *xstrdup(const char *s) {
    if (s == NULL) {
        return NULL;
    }
    size_t len = strlen(s);
    char *copy = malloc(len + 1u);
    if (copy != NULL) {
        memcpy(copy, s, len + 1u);
    }
    return copy;
}

static int ascii_strcasecmp(const char *a, const char *b) {
    if (a == NULL || b == NULL) {
        if (a == b) {
            return 0;
        }
        return a == NULL ? -1 : 1;
    }
    while (*a != '\0' && *b != '\0') {
        unsigned char ca = (unsigned char)tolower((unsigned char)*a);
        unsigned char cb = (unsigned char)tolower((unsigned char)*b);
        if (ca != cb) {
            return (int)ca - (int)cb;
        }
        a++;
        b++;
    }
    return (int)(unsigned char)tolower((unsigned char)*a) -
           (int)(unsigned char)tolower((unsigned char)*b);
}

static bool ascii_strncasecmp_eq(const char *a, const char *b, size_t n) {
    for (size_t i = 0; i < n; i++) {
        unsigned char ca = (unsigned char)tolower((unsigned char)a[i]);
        unsigned char cb = (unsigned char)tolower((unsigned char)b[i]);
        if (ca != cb) {
            return false;
        }
    }
    return true;
}

static bool header_has_token(const char *val, const char *token) {
    if (val == NULL || token == NULL) {
        return false;
    }
    size_t tlen = strlen(token);
    const char *p = val;
    while (*p != '\0') {
        while (*p == ' ' || *p == '\t' || *p == ',') {
            p++;
        }
        if (*p == '\0') {
            break;
        }
        const char *start = p;
        while (*p != '\0' && *p != ',') {
            p++;
        }
        const char *end = p;
        while (end > start && (end[-1] == ' ' || end[-1] == '\t')) {
            end--;
        }
        if ((size_t)(end - start) == tlen && ascii_strncasecmp_eq(start, token, tlen)) {
            return true;
        }
    }
    return false;
}

/* =========================================================================
 * Public Helpers: Loopback, Bearer, Headers, Query, Response Builders
 * ========================================================================= */

bool prospecta_http_is_loopback(const char *host) {
    if (host == NULL || host[0] == '\0') {
        return false;
    }
    if (strcmp(host, "127.0.0.1") == 0 ||
        ascii_strcasecmp(host, "localhost") == 0 ||
        strcmp(host, "::1") == 0 ||
        strcmp(host, "[::1]") == 0) {
        return true;
    }
    return false;
}

bool prospecta_http_check_bearer(const char *auth_header, const char *expected_token) {
    if (expected_token == NULL || expected_token[0] == '\0') {
        return true;
    }
    if (auth_header == NULL) {
        return false;
    }

    static const char prefix[] = "Bearer ";
    const size_t prefix_len = sizeof(prefix) - 1u;
    size_t tok_len = strlen(expected_token);
    size_t got_len = strlen(auth_header);
    size_t exp_len = prefix_len + tok_len;

    if (got_len != exp_len) {
        /* Perform dummy constant-time work over expected_token to avoid short-circuiting. */
        volatile unsigned char diff = 1u;
        for (size_t i = 0; i < tok_len; i++) {
            diff |= (unsigned char)expected_token[i] ^ (unsigned char)expected_token[i];
        }
        (void)diff;
        return false;
    }

    unsigned char diff = 0u;
    for (size_t i = 0; i < prefix_len; i++) {
        diff |= (unsigned char)auth_header[i] ^ (unsigned char)prefix[i];
    }
    for (size_t i = 0; i < tok_len; i++) {
        diff |= (unsigned char)auth_header[prefix_len + i] ^ (unsigned char)expected_token[i];
    }
    return diff == 0u;
}

const char *prospecta_http_req_header(const prospecta_http_request_t *req, const char *name) {
    if (req == NULL || name == NULL || req->headers == NULL) {
        return NULL;
    }
    for (size_t i = 0; i < req->num_headers; i++) {
        if (ascii_strcasecmp(req->headers[i].name, name) == 0) {
            return req->headers[i].value;
        }
    }
    return NULL;
}

static int hex_val(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static bool url_decode(const char *src, size_t src_len, char *dst, size_t dst_cap) {
    if (dst == NULL || dst_cap == 0u) {
        return false;
    }
    size_t out = 0u;
    for (size_t i = 0; i < src_len; i++) {
        char ch = src[i];
        if (ch == '+') {
            ch = ' ';
        } else if (ch == '%' && i + 2u < src_len) {
            int hi = hex_val(src[i + 1u]);
            int lo = hex_val(src[i + 2u]);
            if (hi >= 0 && lo >= 0) {
                ch = (char)((hi << 4) | lo);
                i += 2u;
            }
        }
        if (out + 1u >= dst_cap) {
            return false;
        }
        dst[out++] = ch;
    }
    dst[out] = '\0';
    return true;
}

bool prospecta_http_query_param(
    const char *query,
    const char *key,
    char *out_buf,
    size_t out_cap
) {
    if (query == NULL || key == NULL || out_buf == NULL || out_cap == 0u) {
        return false;
    }
    if (query[0] == '?') {
        query++;
    }
    size_t key_len = strlen(key);
    const char *p = query;
    while (*p != '\0') {
        const char *amp = strchr(p, '&');
        size_t seg_len = amp != NULL ? (size_t)(amp - p) : strlen(p);
        const char *eq = memchr(p, '=', seg_len);
        size_t klen = eq != NULL ? (size_t)(eq - p) : seg_len;

        char decoded_key[256];
        if (klen < sizeof(decoded_key) &&
            url_decode(p, klen, decoded_key, sizeof(decoded_key)) &&
            strlen(decoded_key) == key_len &&
            strcmp(decoded_key, key) == 0) {
            if (eq == NULL) {
                out_buf[0] = '\0';
                return true;
            }
            const char *val = eq + 1;
            size_t vlen = seg_len - klen - 1u;
            return url_decode(val, vlen, out_buf, out_cap);
        }

        if (amp == NULL) {
            break;
        }
        p = amp + 1;
    }
    return false;
}

void prospecta_http_res_set_json(
    prospecta_http_response_t *res,
    int status,
    const char *json_str
) {
    if (res == NULL) {
        return;
    }
    if (res->owns_body && res->body != NULL) {
        free(res->body);
    }
    const char *src = json_str != NULL ? json_str : "{}";
    size_t len = strlen(src);
    char *copy = malloc(len + 1u);
    if (copy == NULL) {
        res->status = 500;
        res->content_type = "application/json";
        res->body = NULL;
        res->body_len = 0u;
        res->owns_body = false;
        return;
    }
    memcpy(copy, src, len + 1u);
    res->status = status;
    res->content_type = "application/json";
    res->body = copy;
    res->body_len = len;
    res->owns_body = true;
}

void prospecta_http_res_set_json_owned(
    prospecta_http_response_t *res,
    int status,
    char *owned_json,
    size_t len
) {
    if (res == NULL) {
        free(owned_json);
        return;
    }
    if (res->owns_body && res->body != NULL) {
        free(res->body);
    }
    res->status = status;
    res->content_type = "application/json";
    res->body = owned_json;
    res->body_len = owned_json != NULL ? len : 0u;
    res->owns_body = owned_json != NULL;
}

void prospecta_http_res_set_error(
    prospecta_http_response_t *res,
    int status,
    const char *message
) {
    if (res == NULL) {
        return;
    }
    const char *msg = message != NULL ? message : "error";
    size_t msg_len = strlen(msg);
    /* Worst case: every char escaped as \u00XX (6 bytes) + {"error":""} + NUL */
    size_t cap = msg_len * 6u + 32u;
    char *buf = malloc(cap);
    if (buf == NULL) {
        prospecta_http_res_set_json(res, status, "{\"error\":\"internal error\"}");
        return;
    }
    size_t pos = 0u;
    memcpy(buf + pos, "{\"error\":\"", 10u);
    pos += 10u;
    for (size_t i = 0; i < msg_len; i++) {
        unsigned char c = (unsigned char)msg[i];
        switch (c) {
            case '"':
                memcpy(buf + pos, "\\\"", 2u);
                pos += 2u;
                break;
            case '\\':
                memcpy(buf + pos, "\\\\", 2u);
                pos += 2u;
                break;
            case '\b':
                memcpy(buf + pos, "\\b", 2u);
                pos += 2u;
                break;
            case '\f':
                memcpy(buf + pos, "\\f", 2u);
                pos += 2u;
                break;
            case '\n':
                memcpy(buf + pos, "\\n", 2u);
                pos += 2u;
                break;
            case '\r':
                memcpy(buf + pos, "\\r", 2u);
                pos += 2u;
                break;
            case '\t':
                memcpy(buf + pos, "\\t", 2u);
                pos += 2u;
                break;
            default:
                if (c < 0x20u) {
                    int n = snprintf(buf + pos, cap - pos, "\\u%04x", (unsigned int)c);
                    if (n > 0) {
                        pos += (size_t)n;
                    }
                } else {
                    buf[pos++] = (char)c;
                }
                break;
        }
    }
    memcpy(buf + pos, "\"}", 2u);
    pos += 2u;
    buf[pos] = '\0';
    prospecta_http_res_set_json_owned(res, status, buf, pos);
}

/* =========================================================================
 * Socket I/O and HTTP/1.1 Parsing / Serialization
 * ========================================================================= */

static const char *reason_phrase(int status) {
    switch (status) {
        case 200: return "OK";
        case 201: return "Created";
        case 204: return "No Content";
        case 400: return "Bad Request";
        case 401: return "Unauthorized";
        case 403: return "Forbidden";
        case 404: return "Not Found";
        case 405: return "Method Not Allowed";
        case 409: return "Conflict";
        case 411: return "Length Required";
        case 413: return "Payload Too Large";
        case 500: return "Internal Server Error";
        case 501: return "Not Implemented";
        case 503: return "Service Unavailable";
        default:  return "OK";
    }
}

static bool write_all(int fd, const char *buf, size_t len) {
    size_t sent = 0u;
    while (sent < len) {
        ssize_t n = send(fd, buf + sent, len - sent, MSG_NOSIGNAL);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return false;
        }
        if (n == 0) {
            return false;
        }
        sent += (size_t)n;
    }
    return true;
}

static void send_http_response(int fd, const prospecta_http_response_t *res, bool keep_alive) {
    const char *ctype = (res->content_type != NULL && res->content_type[0] != '\0')
                        ? res->content_type
                        : "application/json";
    const char *conn = keep_alive ? "keep-alive" : "close";
    char hdr[512];
    int hlen = snprintf(
        hdr,
        sizeof(hdr),
        "HTTP/1.1 %d %s\r\n"
        "Content-Type: %s\r\n"
        "Content-Length: %zu\r\n"
        "Connection: %s\r\n"
        "\r\n",
        res->status,
        reason_phrase(res->status),
        ctype,
        res->body_len,
        conn
    );
    if (hlen <= 0 || (size_t)hlen >= sizeof(hdr)) {
        return;
    }
    if (!write_all(fd, hdr, (size_t)hlen)) {
        return;
    }
    if (res->body != NULL && res->body_len > 0u) {
        (void)write_all(fd, res->body, res->body_len);
    }
}

static void free_response(prospecta_http_response_t *res) {
    if (res->owns_body && res->body != NULL) {
        free(res->body);
    }
    res->body = NULL;
    res->body_len = 0u;
    res->owns_body = false;
}

static bool parse_content_length(const char *val, size_t *out_len) {
    if (val == NULL || *val == '\0') {
        return false;
    }
    const char *p = val;
    while (*p == ' ' || *p == '\t') {
        p++;
    }
    if (*p == '\0' || !isdigit((unsigned char)*p)) {
        return false;
    }
    size_t acc = 0u;
    while (isdigit((unsigned char)*p)) {
        size_t d = (size_t)(*p - '0');
        if (acc > (SIZE_MAX - d) / 10u) {
            return false;
        }
        acc = acc * 10u + d;
        p++;
    }
    while (*p == ' ' || *p == '\t') {
        p++;
    }
    if (*p != '\0') {
        return false;
    }
    *out_len = acc;
    return true;
}

/* Returns:
 *   1 if a route matched (fills *out_route copy)
 *   0 if no route matched
 */
static int find_route(
    prospecta_http_server_t *srv,
    const char *method,
    const char *path,
    route_entry_t *out_route
) {
    int found = 0;
    pthread_mutex_lock(&srv->routes_mu);
    for (size_t i = 0; i < srv->num_routes; i++) {
        if (strcmp(srv->routes[i].method, method) == 0 &&
            strcmp(srv->routes[i].path, path) == 0) {
            *out_route = srv->routes[i];
            found = 1;
            break;
        }
    }
    pthread_mutex_unlock(&srv->routes_mu);
    return found;
}

static int find_header_end(const char *buf, size_t len, size_t *out_hdr_len) {
    for (size_t i = 0; i + 3u < len; i++) {
        if (buf[i] == '\r' && buf[i + 1u] == '\n' &&
            buf[i + 2u] == '\r' && buf[i + 3u] == '\n') {
            *out_hdr_len = i + 4u;
            return 1;
        }
    }
    return 0;
}

static bool set_socket_timeouts(int fd, int timeout_ms) {
    struct timeval tv;
    tv.tv_sec = timeout_ms / 1000;
    tv.tv_usec = (timeout_ms % 1000) * 1000;
    if (setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv)) != 0) {
        return false;
    }
    if (setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv)) != 0) {
        return false;
    }
    return true;
}

static void handle_client_connection(prospecta_http_server_t *srv, int client_fd) {
    (void)set_socket_timeouts(client_fd, srv->read_timeout_ms);

    size_t buf_cap = 8192u;
    size_t buf_len = 0u;
    char *buf = malloc(buf_cap);
    if (buf == NULL) {
        close(client_fd);
        return;
    }

    for (;;) {
        size_t hdr_end = 0u;
        int got_hdr = find_header_end(buf, buf_len, &hdr_end);
        while (!got_hdr) {
            if (buf_len >= srv->max_header_bytes) {
                prospecta_http_response_t err_res = {0};
                prospecta_http_res_set_error(&err_res, 400, "request headers too large");
                send_http_response(client_fd, &err_res, false);
                free_response(&err_res);
                goto done;
            }
            if (buf_len + 4096u > buf_cap) {
                size_t new_cap = buf_cap * 2u;
                if (new_cap > srv->max_header_bytes + 4096u) {
                    new_cap = srv->max_header_bytes + 4096u;
                }
                if (new_cap <= buf_cap) {
                    prospecta_http_response_t err_res = {0};
                    prospecta_http_res_set_error(&err_res, 400, "request headers too large");
                    send_http_response(client_fd, &err_res, false);
                    free_response(&err_res);
                    goto done;
                }
                char *nb = realloc(buf, new_cap);
                if (nb == NULL) {
                    goto done;
                }
                buf = nb;
                buf_cap = new_cap;
            }
            ssize_t n = recv(client_fd, buf + buf_len, buf_cap - buf_len, 0);
            if (n < 0) {
                if (errno == EINTR) {
                    continue;
                }
                goto done;
            }
            if (n == 0) {
                goto done;
            }
            buf_len += (size_t)n;
            got_hdr = find_header_end(buf, buf_len, &hdr_end);
        }

        /* Duplicate header block for in-place NUL-termination while keeping leftover bytes intact. */
        char *hdr_copy = malloc(hdr_end + 1u);
        if (hdr_copy == NULL) {
            goto done;
        }
        memcpy(hdr_copy, buf, hdr_end);
        hdr_copy[hdr_end] = '\0';

        /* Parse request line: METHOD SP TARGET SP HTTP/1.x CRLF */
        char *line_end = strstr(hdr_copy, "\r\n");
        if (line_end == NULL) {
            free(hdr_copy);
            goto done;
        }
        *line_end = '\0';

        char *sp1 = strchr(hdr_copy, ' ');
        char *sp2 = sp1 != NULL ? strchr(sp1 + 1, ' ') : NULL;
        if (sp1 == NULL || sp2 == NULL || sp1 == hdr_copy || sp2 == sp1 + 1) {
            free(hdr_copy);
            prospecta_http_response_t err_res = {0};
            prospecta_http_res_set_error(&err_res, 400, "malformed request line");
            send_http_response(client_fd, &err_res, false);
            free_response(&err_res);
            goto done;
        }
        *sp1 = '\0';
        *sp2 = '\0';
        const char *method = hdr_copy;
        const char *target = sp1 + 1;
        const char *version = sp2 + 1;

        bool is_http10 = (strcmp(version, "HTTP/1.0") == 0);
        bool is_http11 = (strcmp(version, "HTTP/1.1") == 0);
        if (!is_http10 && !is_http11) {
            free(hdr_copy);
            prospecta_http_response_t err_res = {0};
            prospecta_http_res_set_error(&err_res, 400, "unsupported HTTP version");
            send_http_response(client_fd, &err_res, false);
            free_response(&err_res);
            goto done;
        }

        /* Parse headers */
        prospecta_http_header_t headers[MAX_HEADERS];
        size_t num_headers = 0u;
        bool bad_header = false;
        char *cur = line_end + 2;
        while (*cur != '\0') {
            char *next = strstr(cur, "\r\n");
            if (next == NULL) {
                break;
            }
            *next = '\0';
            if (cur == next) {
                break;
            }
            char *colon = strchr(cur, ':');
            if (colon == NULL || colon == cur) {
                bad_header = true;
                break;
            }
            *colon = '\0';
            char *val = colon + 1;
            while (*val == ' ' || *val == '\t') {
                val++;
            }
            char *vend = next;
            while (vend > val && (vend[-1] == ' ' || vend[-1] == '\t')) {
                vend--;
            }
            *vend = '\0';
            if (num_headers < MAX_HEADERS) {
                headers[num_headers].name = cur;
                headers[num_headers].value = val;
                num_headers++;
            }
            cur = next + 2;
        }

        if (bad_header) {
            free(hdr_copy);
            prospecta_http_response_t err_res = {0};
            prospecta_http_res_set_error(&err_res, 400, "malformed header");
            send_http_response(client_fd, &err_res, false);
            free_response(&err_res);
            goto done;
        }

        /* Split target into path and query */
        char *target_copy = xstrdup(target);
        if (target_copy == NULL) {
            free(hdr_copy);
            goto done;
        }
        char *qmark = strchr(target_copy, '?');
        const char *path = target_copy;
        const char *query = "";
        if (qmark != NULL) {
            *qmark = '\0';
            query = qmark + 1;
        }

        /* Build partial request for header lookups */
        prospecta_http_request_t req = {
            .method = method,
            .target = target,
            .path = path,
            .query = query,
            .headers = headers,
            .num_headers = num_headers,
            .body = "",
            .body_len = 0u,
        };

        const char *conn_hdr = prospecta_http_req_header(&req, "Connection");
        bool keep_alive = is_http11 ? !header_has_token(conn_hdr, "close")
                                    : header_has_token(conn_hdr, "keep-alive");

        const char *te_hdr = prospecta_http_req_header(&req, "Transfer-Encoding");
        if (te_hdr != NULL && *te_hdr != '\0') {
            free(target_copy);
            free(hdr_copy);
            prospecta_http_response_t err_res = {0};
            prospecta_http_res_set_error(&err_res, 400, "Transfer-Encoding is not supported");
            send_http_response(client_fd, &err_res, false);
            free_response(&err_res);
            goto done;
        }

        size_t content_length = 0u;
        const char *cl_hdr = prospecta_http_req_header(&req, "Content-Length");
        if (cl_hdr != NULL) {
            if (!parse_content_length(cl_hdr, &content_length)) {
                free(target_copy);
                free(hdr_copy);
                prospecta_http_response_t err_res = {0};
                prospecta_http_res_set_error(&err_res, 400, "invalid Content-Length");
                send_http_response(client_fd, &err_res, false);
                free_response(&err_res);
                goto done;
            }
        }

        /* Shift leftover body bytes to the front of buf */
        size_t remaining = buf_len - hdr_end;
        if (remaining > 0u) {
            memmove(buf, buf + hdr_end, remaining);
        }
        buf_len = remaining;

        /* 1. Built-in unauthenticated GET /healthz */
        if (strcmp(method, "GET") == 0 && strcmp(path, "/healthz") == 0) {
            /* Drain any unexpected body if Content-Length == 0 (otherwise reject) */
            if (content_length > 0u) {
                free(target_copy);
                free(hdr_copy);
                prospecta_http_response_t err_res = {0};
                prospecta_http_res_set_error(&err_res, 400, "GET /healthz must not have a body");
                send_http_response(client_fd, &err_res, false);
                free_response(&err_res);
                goto done;
            }
            prospecta_http_response_t res = {0};
            prospecta_http_res_set_json(&res, 200, "{\"status\":\"ok\"}");
            send_http_response(client_fd, &res, keep_alive);
            free_response(&res);
            free(target_copy);
            free(hdr_copy);
            if (!keep_alive) {
                goto done;
            }
            continue;
        }

        /* 2. Bearer authentication check */
        const char *auth_hdr = prospecta_http_req_header(&req, "Authorization");
        if (!prospecta_http_check_bearer(auth_hdr, srv->bearer_token)) {
            free(target_copy);
            free(hdr_copy);
            prospecta_http_response_t err_res = {0};
            prospecta_http_res_set_error(&err_res, 401, "unauthorized");
            send_http_response(client_fd, &err_res, false);
            free_response(&err_res);
            goto done;
        }

        /* 3. Route lookup (needed before reading body so per-route max_body applies) */
        route_entry_t matched_route = {0};
        int has_route = find_route(srv, method, path, &matched_route);

        size_t effective_max_body = srv->max_body_bytes;
        bool unlimited_body = false;
        if (has_route) {
            if (matched_route.allow_unlimited_body) {
                unlimited_body = true;
            } else if (matched_route.max_body_override > 0u) {
                effective_max_body = matched_route.max_body_override;
            }
        }

        if (!unlimited_body && content_length > effective_max_body) {
            free(target_copy);
            free(hdr_copy);
            prospecta_http_response_t err_res = {0};
            prospecta_http_res_set_error(&err_res, 413, "body too large");
            send_http_response(client_fd, &err_res, false);
            free_response(&err_res);
            goto done;
        }

        /* 4. Read request body up to content_length */
        char *body_buf = NULL;
        if (content_length > 0u) {
            body_buf = malloc(content_length + 1u);
            if (body_buf == NULL) {
                free(target_copy);
                free(hdr_copy);
                prospecta_http_response_t err_res = {0};
                prospecta_http_res_set_error(&err_res, 500, "out of memory");
                send_http_response(client_fd, &err_res, false);
                free_response(&err_res);
                goto done;
            }
            size_t copied = buf_len < content_length ? buf_len : content_length;
            if (copied > 0u) {
                memcpy(body_buf, buf, copied);
                if (buf_len > copied) {
                    memmove(buf, buf + copied, buf_len - copied);
                }
                buf_len -= copied;
            }
            size_t got = copied;
            while (got < content_length) {
                ssize_t n = recv(client_fd, body_buf + got, content_length - got, 0);
                if (n < 0) {
                    if (errno == EINTR) {
                        continue;
                    }
                    free(body_buf);
                    free(target_copy);
                    free(hdr_copy);
                    goto done;
                }
                if (n == 0) {
                    free(body_buf);
                    free(target_copy);
                    free(hdr_copy);
                    goto done;
                }
                got += (size_t)n;
            }
            body_buf[content_length] = '\0';
            req.body = body_buf;
            req.body_len = content_length;
        }

        /* 5. Dispatch */
        prospecta_http_response_t res = {0};
        if (has_route) {
            matched_route.handler(&req, &res, matched_route.user_data);
        } else if (srv->default_handler != NULL) {
            srv->default_handler(&req, &res, srv->default_user_data);
        } else {
            prospecta_http_res_set_error(&res, 404, "not found");
        }
        if (res.status == 0) {
            prospecta_http_res_set_error(&res, 500, "internal error");
        }

        send_http_response(client_fd, &res, keep_alive);
        free_response(&res);
        free(body_buf);
        free(target_copy);
        free(hdr_copy);

        if (!keep_alive) {
            goto done;
        }
    }

done:
    free(buf);
    close(client_fd);
}

/* =========================================================================
 * Worker Pool & Accept Loop
 * ========================================================================= */

static void *worker_main(void *arg) {
    prospecta_http_server_t *srv = (prospecta_http_server_t *)arg;
    for (;;) {
        pthread_mutex_lock(&srv->mu);
        while (srv->q_count == 0u && !srv->stopping) {
            pthread_cond_wait(&srv->q_not_empty, &srv->mu);
        }
        if (srv->q_count == 0u && srv->stopping) {
            pthread_mutex_unlock(&srv->mu);
            break;
        }
        int client_fd = srv->conn_queue[srv->q_head];
        srv->q_head = (srv->q_head + 1u) % srv->queue_capacity;
        srv->q_count--;
        pthread_cond_signal(&srv->q_not_full);
        pthread_mutex_unlock(&srv->mu);

        handle_client_connection(srv, client_fd);
    }
    return NULL;
}

static void accept_loop(prospecta_http_server_t *srv) {
    struct pollfd pfds[2];
    pfds[0].fd = srv->listen_fd;
    pfds[0].events = POLLIN;
    pfds[1].fd = srv->wake_pipe[0];
    pfds[1].events = POLLIN;

    for (;;) {
        pthread_mutex_lock(&srv->mu);
        bool stopping = srv->stopping;
        pthread_mutex_unlock(&srv->mu);
        if (stopping) {
            break;
        }

        int rc = poll(pfds, 2, -1);
        if (rc < 0) {
            if (errno == EINTR) {
                continue;
            }
            break;
        }

        if (pfds[1].revents & POLLIN) {
            char drain[64];
            ssize_t ignored = read(srv->wake_pipe[0], drain, sizeof(drain));
            (void)ignored;
            break;
        }

        if (pfds[0].revents & POLLIN) {
            for (;;) {
                int client_fd = accept(srv->listen_fd, NULL, NULL);
                if (client_fd < 0) {
                    if (errno == EINTR) {
                        continue;
                    }
                    break;
                }
                pthread_mutex_lock(&srv->mu);
                while (srv->q_count == srv->queue_capacity && !srv->stopping) {
                    pthread_cond_wait(&srv->q_not_full, &srv->mu);
                }
                if (srv->stopping) {
                    pthread_mutex_unlock(&srv->mu);
                    close(client_fd);
                    goto exit_loop;
                }
                srv->conn_queue[srv->q_tail] = client_fd;
                srv->q_tail = (srv->q_tail + 1u) % srv->queue_capacity;
                srv->q_count++;
                pthread_cond_signal(&srv->q_not_empty);
                pthread_mutex_unlock(&srv->mu);
                break;
            }
        }
    }

exit_loop:
    return;
}

static void *accept_thread_main(void *arg) {
    accept_loop((prospecta_http_server_t *)arg);
    return NULL;
}

/* =========================================================================
 * Socket Bind & Server Lifecycle
 * ========================================================================= */

static int create_listen_socket(const char *host, uint16_t port, int backlog, uint16_t *out_port) {
    const char *bind_host = host;
    char stripped_v6[128];
    size_t hlen = strlen(host);
    if (hlen >= 2u && host[0] == '[' && host[hlen - 1u] == ']' && hlen - 2u < sizeof(stripped_v6)) {
        memcpy(stripped_v6, host + 1u, hlen - 2u);
        stripped_v6[hlen - 2u] = '\0';
        bind_host = stripped_v6;
    }

    char port_str[16];
    snprintf(port_str, sizeof(port_str), "%u", (unsigned int)port);

    struct addrinfo hints = {0};
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_flags = AI_PASSIVE;

    struct addrinfo *res = NULL;
    if (getaddrinfo(bind_host, port_str, &hints, &res) != 0 || res == NULL) {
        return -1;
    }

    int fd = -1;
    for (struct addrinfo *ai = res; ai != NULL; ai = ai->ai_next) {
        int s = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (s < 0) {
            continue;
        }
        int yes = 1;
        (void)setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

        if (bind(s, ai->ai_addr, ai->ai_addrlen) == 0 && listen(s, backlog) == 0) {
            struct sockaddr_storage ss;
            socklen_t slen = sizeof(ss);
            if (getsockname(s, (struct sockaddr *)&ss, &slen) == 0) {
                if (ss.ss_family == AF_INET) {
                    *out_port = ntohs(((struct sockaddr_in *)&ss)->sin_port);
                } else if (ss.ss_family == AF_INET6) {
                    *out_port = ntohs(((struct sockaddr_in6 *)&ss)->sin6_port);
                } else {
                    *out_port = port;
                }
            } else {
                *out_port = port;
            }
            fd = s;
            break;
        }
        close(s);
    }

    freeaddrinfo(res);
    return fd;
}

prospecta_http_server_t *prospecta_http_server_create(const prospecta_http_server_config_t *cfg) {
    const char *host = (cfg != NULL && cfg->host != NULL && cfg->host[0] != '\0')
                       ? cfg->host
                       : DEFAULT_HOST;
    uint16_t port = cfg != NULL ? cfg->port : 0u;
    const char *token = cfg != NULL ? cfg->bearer_token : NULL;

    /* Loopback guard: refuse non-loopback host without non-empty bearer token */
    if (!prospecta_http_is_loopback(host) && (token == NULL || token[0] == '\0')) {
        return NULL;
    }

    prospecta_http_server_t *srv = calloc(1u, sizeof(*srv));
    if (srv == NULL) {
        return NULL;
    }
    srv->listen_fd = -1;
    srv->wake_pipe[0] = -1;
    srv->wake_pipe[1] = -1;

    srv->host = xstrdup(host);
    srv->bearer_token = (token != NULL && token[0] != '\0') ? xstrdup(token) : NULL;
    if (srv->host == NULL || (token != NULL && token[0] != '\0' && srv->bearer_token == NULL)) {
        prospecta_http_server_destroy(srv);
        return NULL;
    }

    srv->num_workers = (cfg != NULL && cfg->num_workers > 0u)
                       ? cfg->num_workers
                       : DEFAULT_NUM_WORKERS;
    srv->queue_capacity = (cfg != NULL && cfg->queue_capacity > 0u)
                          ? cfg->queue_capacity
                          : DEFAULT_QUEUE_CAPACITY;
    int backlog = (cfg != NULL && cfg->listen_backlog > 0)
                  ? cfg->listen_backlog
                  : DEFAULT_LISTEN_BACKLOG;
    srv->max_body_bytes = (cfg != NULL && cfg->max_body_bytes > 0u)
                          ? cfg->max_body_bytes
                          : DEFAULT_MAX_BODY_BYTES;
    srv->max_header_bytes = (cfg != NULL && cfg->max_header_bytes > 0u)
                            ? cfg->max_header_bytes
                            : DEFAULT_MAX_HEADER_BYTES;
    srv->read_timeout_ms = (cfg != NULL && cfg->read_timeout_ms > 0)
                           ? cfg->read_timeout_ms
                           : DEFAULT_READ_TIMEOUT_MS;
    if (cfg != NULL) {
        srv->default_handler = cfg->default_handler;
        srv->default_user_data = cfg->default_user_data;
    }

    if (pthread_mutex_init(&srv->routes_mu, NULL) != 0 ||
        pthread_mutex_init(&srv->mu, NULL) != 0 ||
        pthread_cond_init(&srv->q_not_empty, NULL) != 0 ||
        pthread_cond_init(&srv->q_not_full, NULL) != 0) {
        prospecta_http_server_destroy(srv);
        return NULL;
    }

    srv->routes = calloc(INITIAL_ROUTES_CAP, sizeof(route_entry_t));
    srv->routes_cap = INITIAL_ROUTES_CAP;
    srv->conn_queue = calloc(srv->queue_capacity, sizeof(int));
    srv->workers = calloc(srv->num_workers, sizeof(pthread_t));
    if (srv->routes == NULL || srv->conn_queue == NULL || srv->workers == NULL) {
        prospecta_http_server_destroy(srv);
        return NULL;
    }

    if (pipe(srv->wake_pipe) != 0) {
        prospecta_http_server_destroy(srv);
        return NULL;
    }

    uint16_t bound_port = 0u;
    srv->listen_fd = create_listen_socket(srv->host, port, backlog, &bound_port);
    if (srv->listen_fd < 0) {
        prospecta_http_server_destroy(srv);
        return NULL;
    }
    srv->port = bound_port;

    return srv;
}

int prospecta_http_server_route_ex(
    prospecta_http_server_t *srv,
    const char *method,
    const char *path,
    prospecta_http_route_fn handler,
    void *user_data,
    size_t max_body_override,
    bool allow_unlimited_body
) {
    if (srv == NULL || method == NULL || path == NULL || handler == NULL) {
        return -1;
    }

    pthread_mutex_lock(&srv->routes_mu);
    for (size_t i = 0; i < srv->num_routes; i++) {
        if (strcmp(srv->routes[i].method, method) == 0 &&
            strcmp(srv->routes[i].path, path) == 0) {
            srv->routes[i].handler = handler;
            srv->routes[i].user_data = user_data;
            srv->routes[i].max_body_override = max_body_override;
            srv->routes[i].allow_unlimited_body = allow_unlimited_body;
            pthread_mutex_unlock(&srv->routes_mu);
            return 0;
        }
    }

    if (srv->num_routes == srv->routes_cap) {
        size_t new_cap = srv->routes_cap * 2u;
        route_entry_t *nr = realloc(srv->routes, new_cap * sizeof(route_entry_t));
        if (nr == NULL) {
            pthread_mutex_unlock(&srv->routes_mu);
            return -1;
        }
        srv->routes = nr;
        srv->routes_cap = new_cap;
    }

    char *mdup = xstrdup(method);
    char *pdup = xstrdup(path);
    if (mdup == NULL || pdup == NULL) {
        free(mdup);
        free(pdup);
        pthread_mutex_unlock(&srv->routes_mu);
        return -1;
    }

    srv->routes[srv->num_routes].method = mdup;
    srv->routes[srv->num_routes].path = pdup;
    srv->routes[srv->num_routes].handler = handler;
    srv->routes[srv->num_routes].user_data = user_data;
    srv->routes[srv->num_routes].max_body_override = max_body_override;
    srv->routes[srv->num_routes].allow_unlimited_body = allow_unlimited_body;
    srv->num_routes++;

    pthread_mutex_unlock(&srv->routes_mu);
    return 0;
}

int prospecta_http_server_route(
    prospecta_http_server_t *srv,
    const char *method,
    const char *path,
    prospecta_http_route_fn handler,
    void *user_data
) {
    return prospecta_http_server_route_ex(srv, method, path, handler, user_data, 0u, false);
}

uint16_t prospecta_http_server_port(const prospecta_http_server_t *srv) {
    return srv != NULL ? srv->port : 0u;
}

static int start_workers(prospecta_http_server_t *srv) {
    pthread_mutex_lock(&srv->mu);
    if (srv->workers_started) {
        pthread_mutex_unlock(&srv->mu);
        return 0;
    }
    srv->stopping = false;
    size_t started = 0u;
    for (size_t i = 0; i < srv->num_workers; i++) {
        if (pthread_create(&srv->workers[i], NULL, worker_main, srv) != 0) {
            srv->stopping = true;
            pthread_cond_broadcast(&srv->q_not_empty);
            pthread_mutex_unlock(&srv->mu);
            for (size_t j = 0; j < started; j++) {
                pthread_join(srv->workers[j], NULL);
            }
            return -1;
        }
        started++;
    }
    srv->workers_started = true;
    pthread_mutex_unlock(&srv->mu);
    return 0;
}

int prospecta_http_server_start(prospecta_http_server_t *srv) {
    if (srv == NULL) {
        return -1;
    }
    if (start_workers(srv) != 0) {
        return -1;
    }
    pthread_mutex_lock(&srv->mu);
    if (!srv->accept_thread_started) {
        if (pthread_create(&srv->accept_thread, NULL, accept_thread_main, srv) != 0) {
            pthread_mutex_unlock(&srv->mu);
            prospecta_http_server_stop(srv);
            return -1;
        }
        srv->accept_thread_started = true;
    }
    pthread_mutex_unlock(&srv->mu);
    return 0;
}

int prospecta_http_server_run(prospecta_http_server_t *srv) {
    if (srv == NULL) {
        return -1;
    }
    if (start_workers(srv) != 0) {
        return -1;
    }
    accept_loop(srv);
    prospecta_http_server_stop(srv);
    return 0;
}

void prospecta_http_server_stop(prospecta_http_server_t *srv) {
    if (srv == NULL) {
        return;
    }

    pthread_mutex_lock(&srv->mu);
    srv->stopping = true;
    pthread_cond_broadcast(&srv->q_not_empty);
    pthread_cond_broadcast(&srv->q_not_full);
    bool join_accept = srv->accept_thread_started;
    bool join_workers = srv->workers_started;
    srv->accept_thread_started = false;
    srv->workers_started = false;
    pthread_mutex_unlock(&srv->mu);

    if (srv->wake_pipe[1] >= 0) {
        char b = 1;
        ssize_t ignored = write(srv->wake_pipe[1], &b, 1u);
        (void)ignored;
    }

    if (join_accept) {
        pthread_join(srv->accept_thread, NULL);
    }
    if (join_workers) {
        for (size_t i = 0; i < srv->num_workers; i++) {
            pthread_join(srv->workers[i], NULL);
        }
    }

    /* Close any queued but unaccepted-by-worker connections */
    pthread_mutex_lock(&srv->mu);
    while (srv->q_count > 0u) {
        int fd = srv->conn_queue[srv->q_head];
        srv->q_head = (srv->q_head + 1u) % srv->queue_capacity;
        srv->q_count--;
        close(fd);
    }
    pthread_mutex_unlock(&srv->mu);
}

void prospecta_http_server_destroy(prospecta_http_server_t *srv) {
    if (srv == NULL) {
        return;
    }
    prospecta_http_server_stop(srv);

    if (srv->listen_fd >= 0) {
        close(srv->listen_fd);
    }
    if (srv->wake_pipe[0] >= 0) {
        close(srv->wake_pipe[0]);
    }
    if (srv->wake_pipe[1] >= 0) {
        close(srv->wake_pipe[1]);
    }

    for (size_t i = 0; i < srv->num_routes; i++) {
        free(srv->routes[i].method);
        free(srv->routes[i].path);
    }
    free(srv->routes);
    free(srv->conn_queue);
    free(srv->workers);
    free(srv->host);
    free(srv->bearer_token);

    pthread_mutex_destroy(&srv->routes_mu);
    pthread_mutex_destroy(&srv->mu);
    pthread_cond_destroy(&srv->q_not_empty);
    pthread_cond_destroy(&srv->q_not_full);
    free(srv);
}
