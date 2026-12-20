#define _POSIX_C_SOURCE 200809L
#include "json_min.h"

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

jmin_val_t *jmin_parse_cstr(const char *src, jmin_err_t *err) {
    if (src == nullptr) {
        return jmin_parse(nullptr, 0u, err);
    }
    return jmin_parse(src, strlen(src), err);
}

bool jmin_is_null(const jmin_val_t *v) { return jmin_type(v) == JMIN_NULL; }

bool jmin_as_i64(const jmin_val_t *v, int64_t *out) {
    if (jmin_as_strict_i64(v, out)) return true;
    double d;
    if (!jmin_as_f64(v, &d)) return false;
    if (isfinite(d) && trunc(d) == d && d >= (double)INT64_MIN && d < 9223372036854775808.0) {
        if (out != nullptr) {
            *out = (int64_t)d;
        }
        return true;
    }
    return false;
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
