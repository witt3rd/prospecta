#define _POSIX_C_SOURCE 200809L

#include "ep_retain_crypto.h"
#include "prospecta_core.h"

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* =========================================================================
 * Internal helpers
 * ========================================================================= */

static char *dup_str_n(const char *s, size_t n) {
    char *out = malloc(n + 1u);
    if (!out) return NULL;
    if (n > 0u && s != NULL) memcpy(out, s, n);
    out[n] = '\0';
    return out;
}

static char *dup_cstr(const char *s) {
    if (!s) return dup_str_n("", 0u);
    return dup_str_n(s, strlen(s));
}

static bool is_ws(unsigned char c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == '\v';
}

static void trim_span(const char *s, size_t len, size_t *out_start, size_t *out_len) {
    size_t start = 0u;
    size_t end = len;
    while (start < end && is_ws((unsigned char)s[start])) start++;
    while (end > start && is_ws((unsigned char)s[end - 1u])) end--;
    *out_start = start;
    *out_len = end - start;
}

static bool has_non_ws(const char *s, size_t len) {
    for (size_t i = 0u; i < len; i++) {
        if (!is_ws((unsigned char)s[i])) return true;
    }
    return false;
}

/* =========================================================================
 * SHA-256 (FIPS 180-4)
 * ========================================================================= */

static inline uint32_t rotr32(uint32_t x, uint32_t n) {
    return (x >> n) | (x << (32u - n));
}

void prospecta_ep_retain_sha256_bytes(const uint8_t *data, size_t len, uint8_t out[32]) {
    if (!out) return;
    static const uint32_t K[64] = {
        0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u,
        0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
        0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u,
        0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
        0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu,
        0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
        0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u,
        0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
        0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u,
        0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
        0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u,
        0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
        0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u,
        0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
        0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u,
        0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u
    };
    uint32_t h[8] = {
        0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
        0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u
    };

    size_t pad_len = ((len + 9u + 63u) / 64u) * 64u;
    uint8_t *buf = calloc(1u, pad_len);
    if (!buf) {
        memset(out, 0, 32u);
        return;
    }
    if (len > 0u && data != NULL) memcpy(buf, data, len);
    buf[len] = 0x80u;
    uint64_t bit_len = (uint64_t)len * 8u;
    for (size_t i = 0u; i < 8u; i++) {
        buf[pad_len - 1u - i] = (uint8_t)((bit_len >> (i * 8u)) & 0xffu);
    }

    for (size_t off = 0u; off < pad_len; off += 64u) {
        uint32_t w[64];
        for (size_t i = 0u; i < 16u; i++) {
            const uint8_t *p = buf + off + i * 4u;
            w[i] = ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
                   ((uint32_t)p[2] << 8) | (uint32_t)p[3];
        }
        for (size_t i = 16u; i < 64u; i++) {
            uint32_t s0 = rotr32(w[i - 15u], 7u) ^ rotr32(w[i - 15u], 18u) ^ (w[i - 15u] >> 3u);
            uint32_t s1 = rotr32(w[i - 2u], 17u) ^ rotr32(w[i - 2u], 19u) ^ (w[i - 2u] >> 10u);
            w[i] = w[i - 16u] + s0 + w[i - 7u] + s1;
        }
        uint32_t a = h[0], b = h[1], c = h[2], d = h[3];
        uint32_t e = h[4], f = h[5], g = h[6], hh = h[7];
        for (size_t i = 0u; i < 64u; i++) {
            uint32_t S1 = rotr32(e, 6u) ^ rotr32(e, 11u) ^ rotr32(e, 25u);
            uint32_t ch = (e & f) ^ ((~e) & g);
            uint32_t temp1 = hh + S1 + ch + K[i] + w[i];
            uint32_t S0 = rotr32(a, 2u) ^ rotr32(a, 13u) ^ rotr32(a, 22u);
            uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
            uint32_t temp2 = S0 + maj;
            hh = g; g = f; f = e; e = d + temp1;
            d = c; c = b; b = a; a = temp1 + temp2;
        }
        h[0] += a; h[1] += b; h[2] += c; h[3] += d;
        h[4] += e; h[5] += f; h[6] += g; h[7] += hh;
    }
    free(buf);
    for (size_t i = 0u; i < 8u; i++) {
        out[i * 4u + 0u] = (uint8_t)((h[i] >> 24) & 0xffu);
        out[i * 4u + 1u] = (uint8_t)((h[i] >> 16) & 0xffu);
        out[i * 4u + 2u] = (uint8_t)((h[i] >> 8) & 0xffu);
        out[i * 4u + 3u] = (uint8_t)(h[i] & 0xffu);
    }
}

void prospecta_ep_retain_sha256_hex(const char *text, size_t len, char out_hex[65]) {
    if (!out_hex) return;
    uint8_t digest[32];
    prospecta_ep_retain_sha256_bytes((const uint8_t *)(text ? text : ""), len, digest);
    static const char hex[] = "0123456789abcdef";
    for (size_t i = 0u; i < 32u; i++) {
        out_hex[i * 2u + 0u] = hex[(digest[i] >> 4) & 0xfu];
        out_hex[i * 2u + 1u] = hex[digest[i] & 0xfu];
    }
    out_hex[64] = '\0';
}

/* =========================================================================
 * Lightweight YAML frontmatter parser (matching prospecta._parser.parse_frontmatter)
 * ========================================================================= */

static bool find_closing_delimiter(
    const char *s,
    size_t len,
    size_t *out_yaml_end,
    size_t *out_body_start
) {
    /* Search s[3..len) for "\n---" followed by [ \t\r\f\v]* "\n" or [ \t\r\f\v]* EOF. */
    for (size_t i = 3u; i + 4u <= len; i++) {
        if (s[i] == '\n' && s[i + 1u] == '-' && s[i + 2u] == '-' && s[i + 3u] == '-') {
            size_t j = i + 4u;
            while (j < len && (s[j] == ' ' || s[j] == '\t' || s[j] == '\r' || s[j] == '\f' || s[j] == '\v')) {
                j++;
            }
            if (j < len && s[j] == '\n') {
                *out_yaml_end = i;
                *out_body_start = j + 1u;
                return true;
            }
            if (j == len) {
                *out_yaml_end = i;
                *out_body_start = len;
                return true;
            }
        }
    }
    return false;
}

static bool append_yaml_scalar_json(jmin_sb_t *sb, const char *val, size_t len) {
    size_t start = 0u, vlen = 0u;
    trim_span(val, len, &start, &vlen);
    const char *v = val + start;

    if (vlen == 0u ||
        (vlen == 4u && strncmp(v, "null", 4u) == 0) ||
        (vlen == 1u && v[0] == '~')) {
        return jmin_sb_append(sb, "null");
    }
    if ((vlen == 4u && (strncmp(v, "true", 4u) == 0 || strncmp(v, "True", 4u) == 0)) ||
        (vlen == 3u && strncmp(v, "yes", 3u) == 0)) {
        return jmin_sb_append(sb, "true");
    }
    if ((vlen == 5u && (strncmp(v, "false", 5u) == 0 || strncmp(v, "False", 5u) == 0)) ||
        (vlen == 2u && strncmp(v, "no", 2u) == 0)) {
        return jmin_sb_append(sb, "false");
    }
    /* Single or double quoted string */
    if (vlen >= 2u && ((v[0] == '"' && v[vlen - 1u] == '"') ||
                       (v[0] == '\'' && v[vlen - 1u] == '\''))) {
        return jmin_sb_append_json_str_n(sb, v + 1u, vlen - 2u);
    }
    /* Inline YAML list [a, b, ...] */
    if (vlen >= 2u && v[0] == '[' && v[vlen - 1u] == ']') {
        jmin_sb_append_char(sb, '[');
        size_t pos = 1u;
        size_t end = vlen - 1u;
        bool first = true;
        while (pos < end) {
            size_t comma = pos;
            char quote = '\0';
            while (comma < end) {
                char c = v[comma];
                if (quote != '\0') {
                    if (c == quote && (comma == pos || v[comma - 1u] != '\\')) quote = '\0';
                } else {
                    if (c == '"' || c == '\'') quote = c;
                    else if (c == ',') break;
                }
                comma++;
            }
            size_t is = 0u, il = 0u;
            trim_span(v + pos, comma - pos, &is, &il);
            if (il > 0u) {
                if (!first) jmin_sb_append_char(sb, ',');
                first = false;
                append_yaml_scalar_json(sb, v + pos + is, il);
            }
            pos = comma + 1u;
        }
        return jmin_sb_append_char(sb, ']');
    }
    /* Integer check */
    bool is_int = true;
    size_t idx = (v[0] == '-' || v[0] == '+') ? 1u : 0u;
    if (idx >= vlen) is_int = false;
    for (size_t k = idx; k < vlen && is_int; k++) {
        if (!isdigit((unsigned char)v[k])) is_int = false;
    }
    if (is_int) {
        return jmin_sb_append_n(sb, v, vlen);
    }
    return jmin_sb_append_json_str_n(sb, v, vlen);
}

static char *parse_yaml_mapping_to_json(const char *yaml, size_t yaml_len) {
    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append_char(&sb, '{');
    bool first_key = true;

    size_t pos = 0u;
    while (pos < yaml_len) {
        size_t line_end = pos;
        while (line_end < yaml_len && yaml[line_end] != '\n') line_end++;
        size_t raw_len = line_end - pos;
        if (raw_len > 0u && yaml[pos + raw_len - 1u] == '\r') raw_len--;

        const char *line = yaml + pos;
        pos = (line_end < yaml_len) ? line_end + 1u : yaml_len;

        size_t ls = 0u, ll = 0u;
        trim_span(line, raw_len, &ls, &ll);
        if (ll == 0u || line[ls] == '#') continue;
        /* Top-level keys are unindented */
        if (ls > 0u) continue;

        /* Find first ':' */
        const char *colon = memchr(line, ':', raw_len);
        if (!colon) {
            /* Non-mapping top-level scalar -> empty object */
            jmin_sb_free(&sb);
            return dup_cstr("{}");
        }
        size_t key_len = (size_t)(colon - line);
        size_t ks = 0u, kl = 0u;
        trim_span(line, key_len, &ks, &kl);
        if (kl == 0u) {
            jmin_sb_free(&sb);
            return dup_cstr("{}");
        }
        const char *key = line + ks;
        if (kl >= 2u && ((key[0] == '"' && key[kl - 1u] == '"') ||
                         (key[0] == '\'' && key[kl - 1u] == '\''))) {
            key++;
            kl -= 2u;
        }

        const char *rest = colon + 1;
        size_t rest_len = raw_len - (size_t)(rest - line);
        size_t rs = 0u, rl = 0u;
        trim_span(rest, rest_len, &rs, &rl);

        if (!first_key) jmin_sb_append_char(&sb, ',');
        first_key = false;
        jmin_sb_append_json_str_n(&sb, key, kl);
        jmin_sb_append_char(&sb, ':');

        if (rl > 0u) {
            /* Strip trailing inline comment if unquoted */
            if (rest[rs] != '"' && rest[rs] != '\'') {
                for (size_t k = 0u; k < rl; k++) {
                    if (rest[rs + k] == '#' && k > 0u && is_ws((unsigned char)rest[rs + k - 1u])) {
                        size_t nrs = 0u, nrl = 0u;
                        trim_span(rest + rs, k, &nrs, &nrl);
                        rs += nrs;
                        rl = nrl;
                        break;
                    }
                }
            }
            append_yaml_scalar_json(&sb, rest + rs, rl);
        } else {
            /* Check for indented "- item" list on subsequent lines */
            bool has_list = false;
            size_t scan = pos;
            jmin_sb_t arr_sb;
            jmin_sb_init(&arr_sb);
            jmin_sb_append_char(&arr_sb, '[');
            bool first_item = true;
            while (scan < yaml_len) {
                size_t le = scan;
                while (le < yaml_len && yaml[le] != '\n') le++;
                size_t rlen = le - scan;
                if (rlen > 0u && yaml[scan + rlen - 1u] == '\r') rlen--;
                const char *sub = yaml + scan;
                size_t ss = 0u, sl = 0u;
                trim_span(sub, rlen, &ss, &sl);
                if (sl == 0u || sub[ss] == '#') {
                    scan = (le < yaml_len) ? le + 1u : yaml_len;
                    continue;
                }
                if (ss == 0u) break;
                if (sub[ss] == '-' && (sl == 1u || is_ws((unsigned char)sub[ss + 1u]))) {
                    has_list = true;
                    if (!first_item) jmin_sb_append_char(&arr_sb, ',');
                    first_item = false;
                    append_yaml_scalar_json(&arr_sb, sub + ss + 1u, sl - 1u);
                    scan = (le < yaml_len) ? le + 1u : yaml_len;
                    pos = scan;
                } else {
                    break;
                }
            }
            jmin_sb_append_char(&arr_sb, ']');
            if (has_list && !arr_sb.oom) {
                jmin_sb_append_n(&sb, arr_sb.data, arr_sb.len);
            } else {
                jmin_sb_append(&sb, "null");
            }
            jmin_sb_free(&arr_sb);
        }
    }

    jmin_sb_append_char(&sb, '}');
    char *out = jmin_sb_take(&sb);
    if (!out) return NULL;
    /* Validate JSON; on any malformed YAML fall back to "{}" */
    jmin_val_t *chk = jmin_parse_cstr(out, NULL);
    if (!chk || jmin_type(chk) != JMIN_OBJ) {
        jmin_free(chk);
        free(out);
        return dup_cstr("{}");
    }
    jmin_free(chk);
    return out;
}

int prospecta_ep_retain_parse_frontmatter(
    const char *content,
    char **out_frontmatter_json,
    char **out_parsed_body
) {
    if (!content) return -1;
    size_t len = strlen(content);
    size_t ts = 0u, tl = 0u;
    trim_span(content, len, &ts, &tl);
    const char *trimmed = content + ts;

    char *fm_json = NULL;
    char *body = NULL;

    if (tl < 3u || strncmp(trimmed, "---", 3u) != 0) {
        fm_json = dup_cstr("{}");
        body = dup_str_n(trimmed, tl);
    } else {
        size_t yaml_end = 0u, body_start = 0u;
        if (!find_closing_delimiter(trimmed, tl, &yaml_end, &body_start)) {
            fm_json = dup_cstr("{}");
            body = dup_str_n(trimmed, tl);
        } else {
            const char *yaml_start = trimmed + 3u;
            size_t yaml_len = yaml_end - 3u;
            fm_json = parse_yaml_mapping_to_json(yaml_start, yaml_len);
            while (body_start < tl && trimmed[body_start] == '\n') body_start++;
            body = dup_str_n(trimmed + body_start, tl - body_start);
        }
    }

    if (!fm_json || !body) {
        free(fm_json);
        free(body);
        return -1;
    }

    if (out_frontmatter_json) *out_frontmatter_json = fm_json;
    else free(fm_json);

    if (out_parsed_body) *out_parsed_body = body;
    else free(body);

    return 0;
}

/* =========================================================================
 * body_and_offset (Lean FFI + C fallback)
 * ========================================================================= */

int prospecta_ep_retain_body_and_offset(
    const char *content,
    char **out_body,
    size_t *out_offset
) {
    if (!content || !out_body) return -1;
    *out_body = NULL;
    if (out_offset) *out_offset = 0u;

    char *parsed_body = NULL;
    if (prospecta_ep_retain_parse_frontmatter(content, NULL, &parsed_body) != 0) {
        return -1;
    }

    if (prospecta_core_init() == 0) {
        char *resp = prospecta_body_and_offset(content, parsed_body);
        if (resp) {
            jmin_val_t *dom = jmin_parse_cstr(resp, NULL);
            prospecta_core_free(resp);
            if (dom) {
                bool ok = jmin_obj_get_bool(dom, "ok", false);
                const char *b = jmin_obj_get_str(dom, "body", NULL);
                int64_t off = jmin_obj_get_i64(dom, "offset", 0);
                if (ok && b != NULL) {
                    char *dup_b = dup_cstr(b);
                    jmin_free(dom);
                    free(parsed_body);
                    if (!dup_b) return -1;
                    *out_body = dup_b;
                    if (out_offset) *out_offset = off > 0 ? (size_t)off : 0u;
                    return 0;
                }
                jmin_free(dom);
            }
        }
    }

    /* Fallback matching ProspectaSpec.FiltersIgnore.bodyAndOffset */
    size_t pb_len = strlen(parsed_body);
    if (!has_non_ws(parsed_body, pb_len)) {
        free(parsed_body);
        char *dup_c = dup_cstr(content);
        if (!dup_c) return -1;
        *out_body = dup_c;
        if (out_offset) *out_offset = 0u;
        return 0;
    }
    const char *found = strstr(content, parsed_body);
    size_t off = found ? (size_t)(found - content) : 0u;
    *out_body = parsed_body;
    if (out_offset) *out_offset = off;
    return 0;
}

/* =========================================================================
 * C fallback helpers for filter_fields & doc_metadata
 * ========================================================================= */

static bool parse_iso_date_prefix(const char *s, size_t len, char out_iso[11]) {
    size_t start = 0u, tlen = 0u;
    trim_span(s, len, &start, &tlen);
    if (tlen < 10u) return false;
    const char *p = s + start;
    if (p[4] != '-' || p[7] != '-') return false;
    for (size_t i = 0u; i < 10u; i++) {
        if (i == 4u || i == 7u) continue;
        if (!isdigit((unsigned char)p[i])) return false;
    }
    int y = (p[0] - '0') * 1000 + (p[1] - '0') * 100 + (p[2] - '0') * 10 + (p[3] - '0');
    int m = (p[5] - '0') * 10 + (p[6] - '0');
    int d = (p[8] - '0') * 10 + (p[9] - '0');
    if (m < 1 || m > 12 || d < 1 || d > 31) return false;
    static const int mdays[12] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    int maxd = mdays[m - 1];
    if (m == 2 && ((y % 4 == 0 && y % 100 != 0) || (y % 400 == 0))) maxd = 29;
    if (d > maxd) return false;
    memcpy(out_iso, p, 10u);
    out_iso[10] = '\0';
    return true;
}

static char *extract_trimmed_text_from_val(const jmin_val_t *v) {
    if (!v) return NULL;
    if (jmin_type(v) == JMIN_ARR) {
        if (jmin_arr_len(v) == 0u) return NULL;
        v = jmin_arr_get(v, 0u);
    }
    jmin_type_t t = jmin_type(v);
    if (t == JMIN_STR) {
        size_t slen = 0u;
        const char *s = jmin_as_str(v, &slen);
        size_t st = 0u, tl = 0u;
        trim_span(s, slen, &st, &tl);
        return tl > 0u ? dup_str_n(s + st, tl) : NULL;
    }
    int64_t integer;
    if (jmin_as_strict_i64(v, &integer)) {
        char buf[32];
        int n = snprintf(buf, sizeof(buf), "%lld", (long long)integer);
        return n > 0 ? dup_str_n(buf, (size_t)n) : NULL;
    }
    return NULL;
}

static void extract_fields_from_dom(
    const jmin_val_t *obj,
    prospecta_ep_retain_filter_fields_t *fields
) {
    if (!obj || jmin_type(obj) != JMIN_OBJ) return;
    static const char *const date_keys[] = {"created_on", "created", "date"};
    static const char *const kind_keys[] = {"source_kind", "type"};

    if (!fields->created_on) {
        for (size_t i = 0u; i < 3u; i++) {
            const jmin_val_t *v = jmin_obj_get(obj, date_keys[i]);
            if (v && jmin_type(v) == JMIN_STR) {
                size_t slen = 0u;
                const char *s = jmin_as_str(v, &slen);
                char iso[11];
                if (parse_iso_date_prefix(s, slen, iso)) {
                    fields->created_on = dup_cstr(iso);
                    break;
                }
            }
        }
    }
    if (!fields->person) {
        const jmin_val_t *v = jmin_obj_get(obj, "person");
        fields->person = extract_trimmed_text_from_val(v);
    }
    if (!fields->source_kind) {
        for (size_t i = 0u; i < 2u; i++) {
            const jmin_val_t *v = jmin_obj_get(obj, kind_keys[i]);
            char *txt = extract_trimmed_text_from_val(v);
            if (txt) {
                fields->source_kind = txt;
                break;
            }
        }
    }
}

/* =========================================================================
 * doc_metadata & filter_fields (Lean FFI + C fallback)
 * ========================================================================= */

static jmin_val_t *parse_metadata_obj_or_empty(const char *metadata_json) {
    const char *src = (metadata_json && metadata_json[0] != '\0') ? metadata_json : "{}";
    jmin_val_t *dom = jmin_parse_cstr(src, NULL);
    if (!dom || jmin_type(dom) != JMIN_OBJ) {
        jmin_free(dom);
        return NULL;
    }
    return dom;
}

int prospecta_ep_retain_doc_metadata(
    const char *metadata_json,
    const char *original_text,
    char **out_metadata_json
) {
    if (!out_metadata_json) return -1;
    *out_metadata_json = NULL;

    jmin_val_t *meta_dom = parse_metadata_obj_or_empty(metadata_json);
    if (!meta_dom) return -1;

    char *fm_json = NULL;
    if (prospecta_ep_retain_parse_frontmatter(original_text ? original_text : "", &fm_json, NULL) != 0) {
        jmin_free(meta_dom);
        return -1;
    }

    if (prospecta_core_init() == 0) {
        jmin_sb_t req_sb;
        jmin_sb_init(&req_sb);
        jmin_sb_append(&req_sb, "{\"metadata\":");
        if (jmin_obj_len(meta_dom) > 0u) jmin_serialize_sb(meta_dom, &req_sb);
        else jmin_sb_append(&req_sb, "null");
        jmin_sb_append(&req_sb, ",\"frontmatter\":");
        if (strcmp(fm_json, "{}") != 0) jmin_sb_append(&req_sb, fm_json);
        else jmin_sb_append(&req_sb, "null");
        jmin_sb_append_char(&req_sb, '}');
        char *req_json = jmin_sb_take(&req_sb);
        if (req_json) {
            char *resp = prospecta_doc_metadata(req_json);
            free(req_json);
            if (resp) {
                jmin_val_t *rdom = jmin_parse_cstr(resp, NULL);
                prospecta_core_free(resp);
                if (rdom) {
                    if (jmin_obj_get_bool(rdom, "ok", false)) {
                        const jmin_val_t *m = jmin_obj_get(rdom, "metadata");
                        if (m && jmin_type(m) == JMIN_OBJ) {
                            char *ser = jmin_serialize(m);
                            jmin_free(rdom);
                            free(fm_json);
                            jmin_free(meta_dom);
                            if (!ser) return -1;
                            *out_metadata_json = ser;
                            return 0;
                        }
                    }
                    jmin_free(rdom);
                }
            }
        }
    }

    /* C fallback matching ProspectaSpec.FiltersIgnore.docMetadata */
    jmin_val_t *fm_dom = jmin_parse_cstr(fm_json, NULL);
    prospecta_ep_retain_filter_fields_t ff = {0};
    extract_fields_from_dom(meta_dom, &ff);
    extract_fields_from_dom(fm_dom, &ff);
    jmin_free(fm_dom);
    free(fm_json);

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append_char(&sb, '{');
    bool first = true;
    size_t n = jmin_obj_len(meta_dom);
    for (size_t i = 0u; i < n; i++) {
        size_t klen = 0u;
        const char *k = jmin_obj_key_at(meta_dom, i, &klen);
        const jmin_val_t *v = jmin_obj_val_at(meta_dom, i);
        if (!first) jmin_sb_append_char(&sb, ',');
        first = false;
        jmin_sb_append_json_str_n(&sb, k, klen);
        jmin_sb_append_char(&sb, ':');
        jmin_serialize_sb(v, &sb);
    }
    if (ff.created_on) {
        if (!jmin_obj_get(meta_dom, "created")) {
            if (!first) jmin_sb_append_char(&sb, ',');
            first = false;
            jmin_sb_append(&sb, "\"created\":");
            jmin_sb_append_json_str(&sb, ff.created_on);
        }
        if (!jmin_obj_get(meta_dom, "created_on")) {
            if (!first) jmin_sb_append_char(&sb, ',');
            first = false;
            jmin_sb_append(&sb, "\"created_on\":");
            jmin_sb_append_json_str(&sb, ff.created_on);
        }
    }
    if (ff.person && !jmin_obj_get(meta_dom, "person")) {
        if (!first) jmin_sb_append_char(&sb, ',');
        jmin_sb_append(&sb, "\"person\":");
        jmin_sb_append_json_str(&sb, ff.person);
    }
    jmin_sb_append_char(&sb, '}');
    prospecta_ep_retain_filter_fields_free(&ff);
    jmin_free(meta_dom);

    *out_metadata_json = jmin_sb_take(&sb);
    return *out_metadata_json ? 0 : -1;
}

int prospecta_ep_retain_filter_fields(
    const char *metadata_json,
    const char *original_text,
    prospecta_ep_retain_filter_fields_t *out_fields
) {
    if (!out_fields) return -1;
    memset(out_fields, 0, sizeof(*out_fields));

    jmin_val_t *meta_dom = parse_metadata_obj_or_empty(metadata_json);
    if (!meta_dom) return -1;

    char *fm_json = NULL;
    if (prospecta_ep_retain_parse_frontmatter(original_text ? original_text : "", &fm_json, NULL) != 0) {
        jmin_free(meta_dom);
        return -1;
    }

    if (prospecta_core_init() == 0) {
        jmin_sb_t req_sb;
        jmin_sb_init(&req_sb);
        jmin_sb_append(&req_sb, "{\"sources\":[");
        if (jmin_obj_len(meta_dom) > 0u) jmin_serialize_sb(meta_dom, &req_sb);
        else jmin_sb_append(&req_sb, "null");
        jmin_sb_append_char(&req_sb, ',');
        if (strcmp(fm_json, "{}") != 0) jmin_sb_append(&req_sb, fm_json);
        else jmin_sb_append(&req_sb, "null");
        jmin_sb_append(&req_sb, "]}");
        char *req_json = jmin_sb_take(&req_sb);
        if (req_json) {
            char *resp = prospecta_filter_fields(req_json);
            free(req_json);
            if (resp) {
                jmin_val_t *rdom = jmin_parse_cstr(resp, NULL);
                prospecta_core_free(resp);
                if (rdom) {
                    if (jmin_obj_get_bool(rdom, "ok", false)) {
                        const char *co = jmin_obj_get_str(rdom, "created_on", NULL);
                        const char *pe = jmin_obj_get_str(rdom, "person", NULL);
                        const char *sk = jmin_obj_get_str(rdom, "source_kind", NULL);
                        out_fields->created_on = co ? dup_cstr(co) : NULL;
                        out_fields->person = pe ? dup_cstr(pe) : NULL;
                        out_fields->source_kind = sk ? dup_cstr(sk) : NULL;
                        bool oom = (co && !out_fields->created_on) ||
                                   (pe && !out_fields->person) ||
                                   (sk && !out_fields->source_kind);
                        jmin_free(rdom);
                        free(fm_json);
                        jmin_free(meta_dom);
                        if (oom) {
                            prospecta_ep_retain_filter_fields_free(out_fields);
                            return -1;
                        }
                        return 0;
                    }
                    jmin_free(rdom);
                }
            }
        }
    }

    jmin_val_t *fm_dom = jmin_parse_cstr(fm_json, NULL);
    extract_fields_from_dom(meta_dom, out_fields);
    extract_fields_from_dom(fm_dom, out_fields);
    jmin_free(fm_dom);
    free(fm_json);
    jmin_free(meta_dom);
    return 0;
}

void prospecta_ep_retain_filter_fields_free(prospecta_ep_retain_filter_fields_t *fields) {
    if (!fields) return;
    free(fields->created_on);
    free(fields->person);
    free(fields->source_kind);
    memset(fields, 0, sizeof(*fields));
}

void prospecta_ep_retain_today_iso(char out_iso[11]) {
    if (!out_iso) return;
    time_t now = time(NULL);
    struct tm tm_buf;
    const char *tz = getenv("PROSPECTA_TIMEZONE");
    if (tz && tz[0] != '\0') {
        const char *old_tz = getenv("TZ");
        char *saved_tz = old_tz ? dup_cstr(old_tz) : NULL;
        setenv("TZ", tz, 1);
        tzset();
        if (localtime_r(&now, &tm_buf) == NULL) gmtime_r(&now, &tm_buf);
        if (saved_tz) {
            setenv("TZ", saved_tz, 1);
            free(saved_tz);
        } else {
            unsetenv("TZ");
        }
        tzset();
    } else {
        gmtime_r(&now, &tm_buf);
    }
    unsigned yr = (unsigned)(tm_buf.tm_year + 1900) % 10000u;
    unsigned mo = (unsigned)(tm_buf.tm_mon + 1) % 100u;
    unsigned dy = (unsigned)tm_buf.tm_mday % 100u;
    snprintf(out_iso, 11u, "%04u-%02u-%02u", yr, mo, dy);
}
