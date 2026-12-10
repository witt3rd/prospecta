#define _POSIX_C_SOURCE 200809L
#include "json_min.h"

#include <ctype.h>
#include <errno.h>
#include <inttypes.h>
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* =========================================================================
 * Dynamic String Builder (jmin_sb_t)
 * ========================================================================= */

void jmin_sb_init(jmin_sb_t *sb) {
    if (sb == nullptr) {
        return;
    }
    sb->data = nullptr;
    sb->len = 0u;
    sb->cap = 0u;
    sb->oom = false;
}

void jmin_sb_init_cap(jmin_sb_t *sb, size_t initial_cap) {
    jmin_sb_init(sb);
    if (sb == nullptr || initial_cap == 0u) {
        return;
    }
    size_t alloc_cap = initial_cap < 64u ? 64u : initial_cap;
    sb->data = malloc(alloc_cap);
    if (sb->data == nullptr) {
        sb->oom = true;
        return;
    }
    sb->cap = alloc_cap;
    sb->data[0] = '\0';
}

void jmin_sb_free(jmin_sb_t *sb) {
    if (sb == nullptr) {
        return;
    }
    free(sb->data);
    sb->data = nullptr;
    sb->len = 0u;
    sb->cap = 0u;
    sb->oom = false;
}

void jmin_sb_reset(jmin_sb_t *sb) {
    if (sb == nullptr) {
        return;
    }
    sb->len = 0u;
    sb->oom = false;
    if (sb->data != nullptr && sb->cap > 0u) {
        sb->data[0] = '\0';
    }
}

char *jmin_sb_take(jmin_sb_t *sb) {
    if (sb == nullptr) {
        return nullptr;
    }
    if (sb->oom) {
        jmin_sb_free(sb);
        return nullptr;
    }
    char *out = sb->data;
    if (out == nullptr) {
        out = malloc(1u);
        if (out != nullptr) {
            out[0] = '\0';
        }
    }
    sb->data = nullptr;
    sb->len = 0u;
    sb->cap = 0u;
    sb->oom = false;
    return out;
}

bool jmin_sb_reserve(jmin_sb_t *sb, size_t extra) {
    if (sb == nullptr || sb->oom) {
        return false;
    }
    if (extra > SIZE_MAX - sb->len - 1u) {
        sb->oom = true;
        return false;
    }
    size_t needed = sb->len + extra + 1u;
    if (needed <= sb->cap) {
        return true;
    }
    size_t new_cap = sb->cap == 0u ? 128u : sb->cap;
    while (new_cap < needed) {
        if (new_cap > SIZE_MAX / 2u) {
            new_cap = needed;
            break;
        }
        new_cap *= 2u;
    }
    char *new_data = realloc(sb->data, new_cap);
    if (new_data == nullptr) {
        sb->oom = true;
        return false;
    }
    sb->data = new_data;
    sb->cap = new_cap;
    return true;
}

bool jmin_sb_append_n(jmin_sb_t *sb, const char *s, size_t n) {
    if (sb == nullptr || sb->oom) {
        return false;
    }
    if (n == 0u) {
        return jmin_sb_reserve(sb, 0u);
    }
    if (s == nullptr) {
        return false;
    }
    if (!jmin_sb_reserve(sb, n)) {
        return false;
    }
    memcpy(sb->data + sb->len, s, n);
    sb->len += n;
    sb->data[sb->len] = '\0';
    return true;
}

bool jmin_sb_append(jmin_sb_t *sb, const char *s) {
    if (s == nullptr) {
        return true;
    }
    return jmin_sb_append_n(sb, s, strlen(s));
}

bool jmin_sb_append_char(jmin_sb_t *sb, char c) {
    return jmin_sb_append_n(sb, &c, 1u);
}

bool jmin_sb_append_fmt(jmin_sb_t *sb, const char *fmt, ...) {
    if (sb == nullptr || sb->oom || fmt == nullptr) {
        return false;
    }
    va_list ap;
    va_start(ap, fmt);
    va_list ap_copy;
    va_copy(ap_copy, ap);
    int n = vsnprintf(nullptr, 0u, fmt, ap);
    va_end(ap);
    if (n < 0) {
        va_end(ap_copy);
        return false;
    }
    size_t un = (size_t)n;
    if (!jmin_sb_reserve(sb, un)) {
        va_end(ap_copy);
        return false;
    }
    (void)vsnprintf(sb->data + sb->len, un + 1u, fmt, ap_copy);
    va_end(ap_copy);
    sb->len += un;
    return true;
}

/* =========================================================================
 * JSON-Escaped Serialization Helpers
 * ========================================================================= */

bool jmin_sb_append_json_str_n(jmin_sb_t *sb, const char *s, size_t n) {
    if (sb == nullptr || sb->oom) {
        return false;
    }
    if (!jmin_sb_append_char(sb, '"')) {
        return false;
    }
    if (s != nullptr && n > 0u) {
        size_t chunk_start = 0u;
        for (size_t i = 0u; i < n; i++) {
            unsigned char c = (unsigned char)s[i];
            const char *esc = nullptr;
            size_t esc_len = 0u;
            char hex_buf[7];

            switch (c) {
                case '"':  esc = "\\\""; esc_len = 2u; break;
                case '\\': esc = "\\\\"; esc_len = 2u; break;
                case '\b': esc = "\\b";  esc_len = 2u; break;
                case '\f': esc = "\\f";  esc_len = 2u; break;
                case '\n': esc = "\\n";  esc_len = 2u; break;
                case '\r': esc = "\\r";  esc_len = 2u; break;
                case '\t': esc = "\\t";  esc_len = 2u; break;
                default:
                    if (c < 0x20u) {
                        snprintf(hex_buf, sizeof(hex_buf), "\\u%04x", (unsigned int)c);
                        esc = hex_buf;
                        esc_len = 6u;
                    }
                    break;
            }

            if (esc != nullptr) {
                if (i > chunk_start) {
                    if (!jmin_sb_append_n(sb, s + chunk_start, i - chunk_start)) {
                        return false;
                    }
                }
                if (!jmin_sb_append_n(sb, esc, esc_len)) {
                    return false;
                }
                chunk_start = i + 1u;
            }
        }
        if (n > chunk_start) {
            if (!jmin_sb_append_n(sb, s + chunk_start, n - chunk_start)) {
                return false;
            }
        }
    }
    return jmin_sb_append_char(sb, '"');
}

bool jmin_sb_append_json_str(jmin_sb_t *sb, const char *s) {
    if (s == nullptr) {
        return jmin_sb_append_json_str_n(sb, "", 0u);
    }
    return jmin_sb_append_json_str_n(sb, s, strlen(s));
}

bool jmin_sb_append_json_str_or_null(jmin_sb_t *sb, const char *s) {
    if (s == nullptr) {
        return jmin_sb_append_n(sb, "null", 4u);
    }
    return jmin_sb_append_json_str_n(sb, s, strlen(s));
}

bool jmin_sb_append_json_i64(jmin_sb_t *sb, int64_t val) {
    return jmin_sb_append_fmt(sb, "%" PRId64, val);
}

bool jmin_sb_append_json_u64(jmin_sb_t *sb, uint64_t val) {
    return jmin_sb_append_fmt(sb, "%" PRIu64, val);
}

bool jmin_sb_append_json_f64(jmin_sb_t *sb, double val) {
    if (!isfinite(val)) {
        return jmin_sb_append_n(sb, "null", 4u);
    }
    if (val == 0.0) {
        /* Normalize -0.0 to 0 */
        return jmin_sb_append_char(sb, '0');
    }
    return jmin_sb_append_fmt(sb, "%.17g", val);
}

bool jmin_sb_append_json_bool(jmin_sb_t *sb, bool val) {
    return val ? jmin_sb_append_n(sb, "true", 4u) : jmin_sb_append_n(sb, "false", 5u);
}

char *jmin_escape_json_str(const char *s, size_t len) {
    jmin_sb_t sb;
    jmin_sb_init_cap(&sb, len + 8u);
    if (!jmin_sb_append_json_str_n(&sb, s == nullptr ? "" : s, s == nullptr ? 0u : len)) {
        jmin_sb_free(&sb);
        return nullptr;
    }
    return jmin_sb_take(&sb);
}

/* =========================================================================
 * Minimal RFC 8259 JSON Parser & DOM
 * ========================================================================= */

typedef struct {
    const char *src;
    size_t len;
    size_t pos;
    int depth;
    jmin_err_t *err;
} jmin_parser_t;

static void set_err(jmin_parser_t *p, const char *msg) {
    if (p->err != nullptr && p->err->msg[0] == '\0') {
        p->err->offset = p->pos;
        snprintf(p->err->msg, sizeof(p->err->msg), "%s", msg);
    }
}

static void skip_ws(jmin_parser_t *p) {
    while (p->pos < p->len) {
        char c = p->src[p->pos];
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
            p->pos++;
        } else {
            break;
        }
    }
}

static jmin_val_t *alloc_val(jmin_type_t type) {
    jmin_val_t *v = calloc(1u, sizeof(jmin_val_t));
    if (v != nullptr) {
        v->type = type;
    }
    return v;
}

static int hex_val(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return 10 + (c - 'a');
    if (c >= 'A' && c <= 'F') return 10 + (c - 'A');
    return -1;
}

static bool parse_hex4(jmin_parser_t *p, uint32_t *out) {
    if (p->pos + 4u > p->len) {
        set_err(p, "truncated \\u escape");
        return false;
    }
    uint32_t val = 0u;
    for (size_t i = 0u; i < 4u; i++) {
        int h = hex_val(p->src[p->pos + i]);
        if (h < 0) {
            set_err(p, "invalid hex digit in \\u escape");
            return false;
        }
        val = (val << 4u) | (uint32_t)h;
    }
    p->pos += 4u;
    *out = val;
    return true;
}

static bool append_utf8(jmin_sb_t *sb, uint32_t cp) {
    char buf[4];
    size_t n = 0u;
    if (cp <= 0x7Fu) {
        buf[0] = (char)cp;
        n = 1u;
    } else if (cp <= 0x7FFu) {
        buf[0] = (char)(0xC0u | (cp >> 6u));
        buf[1] = (char)(0x80u | (cp & 0x3Fu));
        n = 2u;
    } else if (cp <= 0xFFFFu) {
        buf[0] = (char)(0xE0u | (cp >> 12u));
        buf[1] = (char)(0x80u | ((cp >> 6u) & 0x3Fu));
        buf[2] = (char)(0x80u | (cp & 0x3Fu));
        n = 3u;
    } else if (cp <= 0x10FFFFu) {
        buf[0] = (char)(0xF0u | (cp >> 18u));
        buf[1] = (char)(0x80u | ((cp >> 12u) & 0x3Fu));
        buf[2] = (char)(0x80u | ((cp >> 6u) & 0x3Fu));
        buf[3] = (char)(0x80u | (cp & 0x3Fu));
        n = 4u;
    } else {
        return false;
    }
    return jmin_sb_append_n(sb, buf, n);
}

static bool parse_raw_string(jmin_parser_t *p, char **out_str, size_t *out_len) {
    if (p->pos >= p->len || p->src[p->pos] != '"') {
        set_err(p, "expected '\"'");
        return false;
    }
    p->pos++; /* consume opening '"' */

    jmin_sb_t sb;
    jmin_sb_init(&sb);

    while (p->pos < p->len) {
        unsigned char c = (unsigned char)p->src[p->pos];
        if (c == '"') {
            p->pos++;
            *out_len = sb.len;
            *out_str = jmin_sb_take(&sb);
            if (*out_str == nullptr) {
                set_err(p, "out of memory");
                return false;
            }
            return true;
        }
        if (c < 0x20u) {
            jmin_sb_free(&sb);
            set_err(p, "unescaped control character in string");
            return false;
        }
        if (c == '\\') {
            p->pos++;
            if (p->pos >= p->len) {
                jmin_sb_free(&sb);
                set_err(p, "unterminated escape sequence");
                return false;
            }
            char esc = p->src[p->pos++];
            switch (esc) {
                case '"':  if (!jmin_sb_append_char(&sb, '"'))  goto oom; break;
                case '\\': if (!jmin_sb_append_char(&sb, '\\')) goto oom; break;
                case '/':  if (!jmin_sb_append_char(&sb, '/'))  goto oom; break;
                case 'b':  if (!jmin_sb_append_char(&sb, '\b')) goto oom; break;
                case 'f':  if (!jmin_sb_append_char(&sb, '\f')) goto oom; break;
                case 'n':  if (!jmin_sb_append_char(&sb, '\n')) goto oom; break;
                case 'r':  if (!jmin_sb_append_char(&sb, '\r')) goto oom; break;
                case 't':  if (!jmin_sb_append_char(&sb, '\t')) goto oom; break;
                case 'u': {
                    uint32_t cp = 0u;
                    if (!parse_hex4(p, &cp)) {
                        jmin_sb_free(&sb);
                        return false;
                    }
                    if (cp >= 0xD800u && cp <= 0xDBFFu) {
                        if (p->pos + 2u <= p->len && p->src[p->pos] == '\\' && p->src[p->pos + 1u] == 'u') {
                            p->pos += 2u;
                            uint32_t low = 0u;
                            if (!parse_hex4(p, &low)) {
                                jmin_sb_free(&sb);
                                return false;
                            }
                            if (low < 0xDC00u || low > 0xDFFFu) {
                                jmin_sb_free(&sb);
                                set_err(p, "invalid low surrogate");
                                return false;
                            }
                            cp = 0x10000u + (((cp - 0xD800u) << 10u) | (low - 0xDC00u));
                        } else {
                            jmin_sb_free(&sb);
                            set_err(p, "unpaired high surrogate");
                            return false;
                        }
                    } else if (cp >= 0xDC00u && cp <= 0xDFFFu) {
                        jmin_sb_free(&sb);
                        set_err(p, "unpaired low surrogate");
                        return false;
                    }
                    if (!append_utf8(&sb, cp)) {
                        goto oom;
                    }
                    break;
                }
                default:
                    jmin_sb_free(&sb);
                    set_err(p, "invalid escape character");
                    return false;
            }
        } else {
            size_t run_start = p->pos;
            while (p->pos < p->len) {
                unsigned char rc = (unsigned char)p->src[p->pos];
                if (rc == '"' || rc == '\\' || rc < 0x20u) {
                    break;
                }
                p->pos++;
            }
            if (!jmin_sb_append_n(&sb, p->src + run_start, p->pos - run_start)) {
                goto oom;
            }
        }
    }

    jmin_sb_free(&sb);
    set_err(p, "unterminated string");
    return false;

oom:
    jmin_sb_free(&sb);
    set_err(p, "out of memory");
    return false;
}

static jmin_val_t *parse_value(jmin_parser_t *p);

static jmin_val_t *parse_number(jmin_parser_t *p) {
    size_t start = p->pos;
    if (p->pos < p->len && p->src[p->pos] == '-') {
        p->pos++;
    }
    if (p->pos >= p->len || !isdigit((unsigned char)p->src[p->pos])) {
        set_err(p, "invalid number");
        return nullptr;
    }
    if (p->src[p->pos] == '0') {
        p->pos++;
        if (p->pos < p->len && isdigit((unsigned char)p->src[p->pos])) {
            set_err(p, "leading zero in number");
            return nullptr;
        }
    } else {
        while (p->pos < p->len && isdigit((unsigned char)p->src[p->pos])) {
            p->pos++;
        }
    }

    bool is_float = false;
    if (p->pos < p->len && p->src[p->pos] == '.') {
        is_float = true;
        p->pos++;
        if (p->pos >= p->len || !isdigit((unsigned char)p->src[p->pos])) {
            set_err(p, "invalid fraction in number");
            return nullptr;
        }
        while (p->pos < p->len && isdigit((unsigned char)p->src[p->pos])) {
            p->pos++;
        }
    }
    if (p->pos < p->len && (p->src[p->pos] == 'e' || p->src[p->pos] == 'E')) {
        is_float = true;
        p->pos++;
        if (p->pos < p->len && (p->src[p->pos] == '+' || p->src[p->pos] == '-')) {
            p->pos++;
        }
        if (p->pos >= p->len || !isdigit((unsigned char)p->src[p->pos])) {
            set_err(p, "invalid exponent in number");
            return nullptr;
        }
        while (p->pos < p->len && isdigit((unsigned char)p->src[p->pos])) {
            p->pos++;
        }
    }

    size_t num_len = p->pos - start;
    char stack_buf[128];
    char *buf = stack_buf;
    if (num_len >= sizeof(stack_buf)) {
        buf = malloc(num_len + 1u);
        if (buf == nullptr) {
            set_err(p, "out of memory");
            return nullptr;
        }
    }
    memcpy(buf, p->src + start, num_len);
    buf[num_len] = '\0';

    jmin_val_t *v = alloc_val(JMIN_NUM);
    if (v == nullptr) {
        if (buf != stack_buf) free(buf);
        set_err(p, "out of memory");
        return nullptr;
    }

    if (!is_float) {
        errno = 0;
        char *endp = nullptr;
        long long iv = strtoll(buf, &endp, 10);
        if (errno == 0 && endp == buf + num_len && iv >= INT64_MIN && iv <= INT64_MAX) {
            v->u.num.is_int = true;
            v->u.num.i64 = (int64_t)iv;
            v->u.num.f64 = (double)iv;
            if (buf != stack_buf) free(buf);
            return v;
        }
    }

    errno = 0;
    char *endp = nullptr;
    double dv = strtod(buf, &endp);
    if (buf != stack_buf) {
        free(buf);
    }
    if (endp == nullptr || !isfinite(dv)) {
        free(v);
        set_err(p, "number out of range");
        return nullptr;
    }
    v->u.num.is_int = false;
    v->u.num.f64 = dv;
    v->u.num.i64 = 0;
    return v;
}

static jmin_val_t *parse_array(jmin_parser_t *p) {
    if (p->depth >= JMIN_MAX_DEPTH) {
        set_err(p, "maximum nesting depth exceeded");
        return nullptr;
    }
    p->pos++; /* consume '[' */
    p->depth++;

    jmin_val_t *arr = alloc_val(JMIN_ARR);
    if (arr == nullptr) {
        p->depth--;
        set_err(p, "out of memory");
        return nullptr;
    }

    skip_ws(p);
    if (p->pos < p->len && p->src[p->pos] == ']') {
        p->pos++;
        p->depth--;
        return arr;
    }

    for (;;) {
        skip_ws(p);
        jmin_val_t *elem = parse_value(p);
        if (elem == nullptr) {
            jmin_free(arr);
            p->depth--;
            return nullptr;
        }
        if (arr->u.arr.len == arr->u.arr.cap) {
            size_t new_cap = arr->u.arr.cap == 0u ? 8u : arr->u.arr.cap * 2u;
            jmin_val_t **new_items = realloc(arr->u.arr.items, new_cap * sizeof(jmin_val_t *));
            if (new_items == nullptr) {
                jmin_free(elem);
                jmin_free(arr);
                p->depth--;
                set_err(p, "out of memory");
                return nullptr;
            }
            arr->u.arr.items = new_items;
            arr->u.arr.cap = new_cap;
        }
        arr->u.arr.items[arr->u.arr.len++] = elem;

        skip_ws(p);
        if (p->pos >= p->len) {
            jmin_free(arr);
            p->depth--;
            set_err(p, "unterminated array");
            return nullptr;
        }
        if (p->src[p->pos] == ']') {
            p->pos++;
            p->depth--;
            return arr;
        }
        if (p->src[p->pos] != ',') {
            jmin_free(arr);
            p->depth--;
            set_err(p, "expected ',' or ']' in array");
            return nullptr;
        }
        p->pos++;
    }
}

static jmin_val_t *parse_object(jmin_parser_t *p) {
    if (p->depth >= JMIN_MAX_DEPTH) {
        set_err(p, "maximum nesting depth exceeded");
        return nullptr;
    }
    p->pos++; /* consume '{' */
    p->depth++;

    jmin_val_t *obj = alloc_val(JMIN_OBJ);
    if (obj == nullptr) {
        p->depth--;
        set_err(p, "out of memory");
        return nullptr;
    }

    skip_ws(p);
    if (p->pos < p->len && p->src[p->pos] == '}') {
        p->pos++;
        p->depth--;
        return obj;
    }

    for (;;) {
        skip_ws(p);
        char *key = nullptr;
        size_t key_len = 0u;
        if (!parse_raw_string(p, &key, &key_len)) {
            jmin_free(obj);
            p->depth--;
            return nullptr;
        }

        skip_ws(p);
        if (p->pos >= p->len || p->src[p->pos] != ':') {
            free(key);
            jmin_free(obj);
            p->depth--;
            set_err(p, "expected ':' after object key");
            return nullptr;
        }
        p->pos++; /* consume ':' */

        skip_ws(p);
        jmin_val_t *val = parse_value(p);
        if (val == nullptr) {
            free(key);
            jmin_free(obj);
            p->depth--;
            return nullptr;
        }

        if (obj->u.obj.len == obj->u.obj.cap) {
            size_t new_cap = obj->u.obj.cap == 0u ? 8u : obj->u.obj.cap * 2u;
            jmin_kv_t *new_entries = realloc(obj->u.obj.entries, new_cap * sizeof(jmin_kv_t));
            if (new_entries == nullptr) {
                free(key);
                jmin_free(val);
                jmin_free(obj);
                p->depth--;
                set_err(p, "out of memory");
                return nullptr;
            }
            obj->u.obj.entries = new_entries;
            obj->u.obj.cap = new_cap;
        }
        obj->u.obj.entries[obj->u.obj.len++] = (jmin_kv_t){
            .key = key,
            .key_len = key_len,
            .val = val,
        };

        skip_ws(p);
        if (p->pos >= p->len) {
            jmin_free(obj);
            p->depth--;
            set_err(p, "unterminated object");
            return nullptr;
        }
        if (p->src[p->pos] == '}') {
            p->pos++;
            p->depth--;
            return obj;
        }
        if (p->src[p->pos] != ',') {
            jmin_free(obj);
            p->depth--;
            set_err(p, "expected ',' or '}' in object");
            return nullptr;
        }
        p->pos++;
    }
}

static jmin_val_t *parse_value(jmin_parser_t *p) {
    skip_ws(p);
    if (p->pos >= p->len) {
        set_err(p, "unexpected end of input");
        return nullptr;
    }

    char c = p->src[p->pos];
    if (c == '"') {
        char *s = nullptr;
        size_t slen = 0u;
        if (!parse_raw_string(p, &s, &slen)) {
            return nullptr;
        }
        jmin_val_t *v = alloc_val(JMIN_STR);
        if (v == nullptr) {
            free(s);
            set_err(p, "out of memory");
            return nullptr;
        }
        v->u.str.ptr = s;
        v->u.str.len = slen;
        return v;
    }
    if (c == '{') {
        return parse_object(p);
    }
    if (c == '[') {
        return parse_array(p);
    }
    if (c == 't') {
        if (p->pos + 4u <= p->len && memcmp(p->src + p->pos, "true", 4u) == 0) {
            p->pos += 4u;
            jmin_val_t *v = alloc_val(JMIN_BOOL);
            if (v == nullptr) {
                set_err(p, "out of memory");
                return nullptr;
            }
            v->u.b = true;
            return v;
        }
        set_err(p, "invalid literal");
        return nullptr;
    }
    if (c == 'f') {
        if (p->pos + 5u <= p->len && memcmp(p->src + p->pos, "false", 5u) == 0) {
            p->pos += 5u;
            jmin_val_t *v = alloc_val(JMIN_BOOL);
            if (v == nullptr) {
                set_err(p, "out of memory");
                return nullptr;
            }
            v->u.b = false;
            return v;
        }
        set_err(p, "invalid literal");
        return nullptr;
    }
    if (c == 'n') {
        if (p->pos + 4u <= p->len && memcmp(p->src + p->pos, "null", 4u) == 0) {
            p->pos += 4u;
            jmin_val_t *v = alloc_val(JMIN_NULL);
            if (v == nullptr) {
                set_err(p, "out of memory");
                return nullptr;
            }
            return v;
        }
        set_err(p, "invalid literal");
        return nullptr;
    }
    if (c == '-' || isdigit((unsigned char)c)) {
        return parse_number(p);
    }

    set_err(p, "unexpected character");
    return nullptr;
}

jmin_val_t *jmin_parse(const char *src, size_t len, jmin_err_t *err) {
    if (err != nullptr) {
        err->offset = 0u;
        err->msg[0] = '\0';
    }
    if (src == nullptr) {
        if (err != nullptr) {
            snprintf(err->msg, sizeof(err->msg), "null input");
        }
        return nullptr;
    }

    jmin_parser_t p = {
        .src = src,
        .len = len,
        .pos = 0u,
        .depth = 0,
        .err = err,
    };

    jmin_val_t *root = parse_value(&p);
    if (root == nullptr) {
        return nullptr;
    }
    skip_ws(&p);
    if (p.pos != p.len) {
        jmin_free(root);
        set_err(&p, "trailing characters after JSON value");
        return nullptr;
    }
    return root;
}

jmin_val_t *jmin_parse_cstr(const char *src, jmin_err_t *err) {
    if (src == nullptr) {
        return jmin_parse(nullptr, 0u, err);
    }
    return jmin_parse(src, strlen(src), err);
}

void jmin_free(jmin_val_t *val) {
    if (val == nullptr) {
        return;
    }
    switch (val->type) {
        case JMIN_STR:
            free(val->u.str.ptr);
            break;
        case JMIN_ARR:
            for (size_t i = 0u; i < val->u.arr.len; i++) {
                jmin_free(val->u.arr.items[i]);
            }
            free(val->u.arr.items);
            break;
        case JMIN_OBJ:
            for (size_t i = 0u; i < val->u.obj.len; i++) {
                free(val->u.obj.entries[i].key);
                jmin_free(val->u.obj.entries[i].val);
            }
            free(val->u.obj.entries);
            break;
        case JMIN_NULL:
        case JMIN_BOOL:
        case JMIN_NUM:
            break;
    }
    free(val);
}

/* =========================================================================
 * Accessors
 * ========================================================================= */

jmin_type_t jmin_type(const jmin_val_t *v) {
    return v == nullptr ? JMIN_NULL : v->type;
}

bool jmin_is_null(const jmin_val_t *v) {
    return v == nullptr || v->type == JMIN_NULL;
}

bool jmin_as_bool(const jmin_val_t *v, bool *out) {
    if (v == nullptr || v->type != JMIN_BOOL) {
        return false;
    }
    if (out != nullptr) {
        *out = v->u.b;
    }
    return true;
}

bool jmin_as_i64(const jmin_val_t *v, int64_t *out) {
    if (v == nullptr || v->type != JMIN_NUM) {
        return false;
    }
    if (v->u.num.is_int) {
        if (out != nullptr) {
            *out = v->u.num.i64;
        }
        return true;
    }
    double d = v->u.num.f64;
    if (isfinite(d) && trunc(d) == d && d >= (double)INT64_MIN && d < 9223372036854775808.0) {
        if (out != nullptr) {
            *out = (int64_t)d;
        }
        return true;
    }
    return false;
}

bool jmin_as_f64(const jmin_val_t *v, double *out) {
    if (v == nullptr || v->type != JMIN_NUM) {
        return false;
    }
    if (out != nullptr) {
        *out = v->u.num.f64;
    }
    return true;
}

const char *jmin_as_str(const jmin_val_t *v, size_t *out_len) {
    if (v == nullptr || v->type != JMIN_STR) {
        return nullptr;
    }
    if (out_len != nullptr) {
        *out_len = v->u.str.len;
    }
    return v->u.str.ptr;
}

size_t jmin_arr_len(const jmin_val_t *v) {
    if (v == nullptr || v->type != JMIN_ARR) {
        return 0u;
    }
    return v->u.arr.len;
}

const jmin_val_t *jmin_arr_get(const jmin_val_t *v, size_t idx) {
    if (v == nullptr || v->type != JMIN_ARR || idx >= v->u.arr.len) {
        return nullptr;
    }
    return v->u.arr.items[idx];
}

size_t jmin_obj_len(const jmin_val_t *v) {
    if (v == nullptr || v->type != JMIN_OBJ) {
        return 0u;
    }
    return v->u.obj.len;
}

const jmin_val_t *jmin_obj_get(const jmin_val_t *v, const char *key) {
    if (v == nullptr || v->type != JMIN_OBJ || key == nullptr) {
        return nullptr;
    }
    size_t klen = strlen(key);
    /* Last-write-wins for duplicate keys, matching Python json.loads */
    for (size_t i = v->u.obj.len; i > 0u; i--) {
        const jmin_kv_t *kv = &v->u.obj.entries[i - 1u];
        if (kv->key_len == klen && memcmp(kv->key, key, klen) == 0) {
            return kv->val;
        }
    }
    return nullptr;
}

const char *jmin_obj_key_at(const jmin_val_t *v, size_t idx, size_t *out_len) {
    if (v == nullptr || v->type != JMIN_OBJ || idx >= v->u.obj.len) {
        return nullptr;
    }
    if (out_len != nullptr) {
        *out_len = v->u.obj.entries[idx].key_len;
    }
    return v->u.obj.entries[idx].key;
}

const jmin_val_t *jmin_obj_val_at(const jmin_val_t *v, size_t idx) {
    if (v == nullptr || v->type != JMIN_OBJ || idx >= v->u.obj.len) {
        return nullptr;
    }
    return v->u.obj.entries[idx].val;
}

const char *jmin_obj_get_str(const jmin_val_t *obj, const char *key, const char *def) {
    const jmin_val_t *v = jmin_obj_get(obj, key);
    const char *s = jmin_as_str(v, nullptr);
    return s != nullptr ? s : def;
}

bool jmin_obj_get_bool(const jmin_val_t *obj, const char *key, bool def) {
    const jmin_val_t *v = jmin_obj_get(obj, key);
    bool b = def;
    return jmin_as_bool(v, &b) ? b : def;
}

int64_t jmin_obj_get_i64(const jmin_val_t *obj, const char *key, int64_t def) {
    const jmin_val_t *v = jmin_obj_get(obj, key);
    int64_t iv = def;
    return jmin_as_i64(v, &iv) ? iv : def;
}

double jmin_obj_get_f64(const jmin_val_t *obj, const char *key, double def) {
    const jmin_val_t *v = jmin_obj_get(obj, key);
    double dv = def;
    return jmin_as_f64(v, &dv) ? dv : def;
}

/* =========================================================================
 * DOM Serialization
 * ========================================================================= */

bool jmin_serialize_sb(const jmin_val_t *v, jmin_sb_t *sb) {
    if (sb == nullptr || sb->oom) {
        return false;
    }
    if (v == nullptr) {
        return jmin_sb_append_n(sb, "null", 4u);
    }
    switch (v->type) {
        case JMIN_NULL:
            return jmin_sb_append_n(sb, "null", 4u);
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
            if (!jmin_sb_append_char(sb, '[')) return false;
            for (size_t i = 0u; i < v->u.arr.len; i++) {
                if (i > 0u && !jmin_sb_append_char(sb, ',')) return false;
                if (!jmin_serialize_sb(v->u.arr.items[i], sb)) return false;
            }
            return jmin_sb_append_char(sb, ']');
        case JMIN_OBJ:
            if (!jmin_sb_append_char(sb, '{')) return false;
            for (size_t i = 0u; i < v->u.obj.len; i++) {
                if (i > 0u && !jmin_sb_append_char(sb, ',')) return false;
                const jmin_kv_t *kv = &v->u.obj.entries[i];
                if (!jmin_sb_append_json_str_n(sb, kv->key, kv->key_len)) return false;
                if (!jmin_sb_append_char(sb, ':')) return false;
                if (!jmin_serialize_sb(kv->val, sb)) return false;
            }
            return jmin_sb_append_char(sb, '}');
    }
    return false;
}

char *jmin_serialize(const jmin_val_t *v) {
    jmin_sb_t sb;
    jmin_sb_init(&sb);
    if (!jmin_serialize_sb(v, &sb)) {
        jmin_sb_free(&sb);
        return nullptr;
    }
    return jmin_sb_take(&sb);
}
