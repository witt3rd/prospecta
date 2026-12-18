#ifndef PROSPECTA_JSON_MIN_H
#define PROSPECTA_JSON_MIN_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define JMIN_MAX_DEPTH 128

/* =========================================================================
 * Dynamic String Builder (jmin_sb_t)
 * ========================================================================= */

typedef struct {
    char *data;
    size_t len;
    size_t cap;
    bool oom;
} jmin_sb_t;

void jmin_sb_init(jmin_sb_t *sb);
void jmin_sb_init_cap(jmin_sb_t *sb, size_t initial_cap);
void jmin_sb_free(jmin_sb_t *sb);
void jmin_sb_reset(jmin_sb_t *sb);

/**
 * Transfer ownership of the NUL-terminated buffer to the caller (must free()).
 * Resets `sb`. Returns NULL on OOM (and frees any internal buffer).
 * If `sb` is empty and not OOM, returns a newly allocated `""`.
 */
char *jmin_sb_take(jmin_sb_t *sb);

bool jmin_sb_reserve(jmin_sb_t *sb, size_t extra);
bool jmin_sb_append_n(jmin_sb_t *sb, const char *s, size_t n);
bool jmin_sb_append(jmin_sb_t *sb, const char *s);
bool jmin_sb_append_char(jmin_sb_t *sb, char c);

#if defined(__GNUC__) || defined(__clang__)
__attribute__((format(printf, 2, 3)))
#endif
bool jmin_sb_append_fmt(jmin_sb_t *sb, const char *fmt, ...);

/* JSON-escaped serialization helpers */
bool jmin_sb_append_json_str_n(jmin_sb_t *sb, const char *s, size_t n);
bool jmin_sb_append_json_str(jmin_sb_t *sb, const char *s);
bool jmin_sb_append_json_str_or_null(jmin_sb_t *sb, const char *s);
bool jmin_sb_append_json_i64(jmin_sb_t *sb, int64_t val);
bool jmin_sb_append_json_u64(jmin_sb_t *sb, uint64_t val);
bool jmin_sb_append_json_f64(jmin_sb_t *sb, double val);
bool jmin_sb_append_json_bool(jmin_sb_t *sb, bool val);

/**
 * Return a newly allocated JSON-quoted & escaped string (caller must free()).
 * Returns NULL on OOM. If `s == NULL`, treats it as `""`.
 */
char *jmin_escape_json_str(const char *s, size_t len);

/* =========================================================================
 * Opaque VBM JSON view (jmin_val_t)
 * ========================================================================= */

typedef enum {
    JMIN_NULL = 0,
    JMIN_BOOL,
    JMIN_NUM,
    JMIN_STR,
    JMIN_ARR,
    JMIN_OBJ,
} jmin_type_t;

typedef struct jmin_val jmin_val_t;

/* Lean-validated projection, owned by the caller (release with jmin_free). */
jmin_val_t *prospecta_lookup_request(const jmin_val_t *body, const char *bank);
jmin_val_t *prospecta_dream_request(const jmin_val_t *body, const char *bank, const char *today);
jmin_val_t *prospecta_feedback_request(const jmin_val_t *body, const char *bank);
jmin_val_t *prospecta_retain_request(const jmin_val_t *body, const char *bank);
jmin_val_t *prospecta_doc_request(const jmin_val_t *body, const char *path, const char *bank);

typedef struct {
    size_t offset;
    char msg[128];
} jmin_err_t;

/**
 * Parse a JSON document of `len` bytes.
 * Returns a heap-allocated `jmin_val_t *` (free with `jmin_free()`),
 * or NULL on syntax error / OOM (populating `err` if non-NULL).
 */
jmin_val_t *jmin_parse(const char *src, size_t len, jmin_err_t *err);

/**
 * Parse a NUL-terminated JSON string.
 */
jmin_val_t *jmin_parse_cstr(const char *src, jmin_err_t *err);

/**
 * Free a `jmin_val_t` tree. Passing NULL is a no-op.
 */
void jmin_free(jmin_val_t *val);

/* Accessors (all NULL-safe) */
jmin_type_t jmin_type(const jmin_val_t *v);
bool jmin_is_null(const jmin_val_t *v);
bool jmin_as_bool(const jmin_val_t *v, bool *out);
bool jmin_as_strict_i64(const jmin_val_t *v, int64_t *out);
bool jmin_as_i64(const jmin_val_t *v, int64_t *out);
bool jmin_as_f64(const jmin_val_t *v, double *out);
const char *jmin_as_str(const jmin_val_t *v, size_t *out_len);

size_t jmin_arr_len(const jmin_val_t *v);
const jmin_val_t *jmin_arr_get(const jmin_val_t *v, size_t idx);

size_t jmin_obj_len(const jmin_val_t *v);
const jmin_val_t *jmin_obj_get(const jmin_val_t *v, const char *key);
const char *jmin_obj_key_at(const jmin_val_t *v, size_t idx, size_t *out_len);
const jmin_val_t *jmin_obj_val_at(const jmin_val_t *v, size_t idx);

/* Typed object-field helpers with fallback defaults */
const char *jmin_obj_get_str(const jmin_val_t *obj, const char *key, const char *def);
bool jmin_obj_get_bool(const jmin_val_t *obj, const char *key, bool def);
int64_t jmin_obj_get_i64(const jmin_val_t *obj, const char *key, int64_t def);
double jmin_obj_get_f64(const jmin_val_t *obj, const char *key, double def);

/* DOM serialization */
bool jmin_serialize_sb(const jmin_val_t *v, jmin_sb_t *sb);
char *jmin_serialize(const jmin_val_t *v);
char *jmin_pretty(const jmin_val_t *v);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_JSON_MIN_H */
