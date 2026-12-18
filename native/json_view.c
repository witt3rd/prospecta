/* ABI only: the opaque jmin_val_t is the Lean NativeJson.View itself. The root
 * owns all child references. Borrowed pointers expire on jmin_free(root). */
#include "json_min.h"
#include "prospecta_core.h"
#include <lean/lean.h>
#include <errno.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

extern lean_object *prospecta_lean_json_parse(lean_object *);
extern lean_object *prospecta_lean_retain_request(lean_object *, lean_object *);
extern lean_object *prospecta_lean_doc_request(lean_object *, lean_object *, lean_object *);
extern uint8_t prospecta_lean_json_kind(lean_object *);
extern size_t prospecta_lean_json_slot(lean_object *, lean_object *);
extern lean_object *prospecta_lean_json_print(lean_object *);
extern lean_object *prospecta_lean_json_pretty(lean_object *);
extern lean_object *prospecta_lean_json_escape(lean_object *);

static lean_object *bytes(const char *s, size_t n) {
    lean_object *a = lean_alloc_sarray(1, n, n);
    if (n) memcpy(lean_sarray_cptr(a), s, n);
    return a;
}
static char *copy_bytes(lean_object *a) {
    size_t n = lean_sarray_size(a);
    char *out = n ? malloc(n + 1) : NULL;
    if (out) { memcpy(out, lean_sarray_cptr(a), n); out[n] = 0; }
    lean_dec(a);
    return out;
}
static lean_object *retain(const jmin_val_t *v) {
    lean_inc((lean_object *)v);
    return (lean_object *)v;
}
extern lean_object *prospecta_lean_lookup_request(lean_object *, lean_object *);
jmin_val_t *prospecta_lookup_request(const jmin_val_t *body, const char *bank) {
    return (jmin_val_t *)prospecta_lean_lookup_request(retain(body), lean_mk_string(bank));
}
extern lean_object *prospecta_lean_dream_request(lean_object *, lean_object *, lean_object *);
jmin_val_t *prospecta_dream_request(const jmin_val_t *body, const char *bank, const char *today) {
    return (jmin_val_t *)prospecta_lean_dream_request(retain(body), lean_mk_string(bank), lean_mk_string(today));
}
extern lean_object *prospecta_lean_feedback_request(lean_object *, lean_object *);
jmin_val_t *prospecta_feedback_request(const jmin_val_t *body, const char *bank) {
    return (jmin_val_t *)prospecta_lean_feedback_request(retain(body), lean_mk_string(bank));
}
jmin_val_t *prospecta_retain_request(const jmin_val_t *body, const char *bank) {
    return (jmin_val_t *)prospecta_lean_retain_request(retain(body), lean_mk_string(bank));
}
jmin_val_t *prospecta_doc_request(const jmin_val_t *body, const char *path, const char *bank) {
    return (jmin_val_t *)prospecta_lean_doc_request(retain(body), lean_mk_string(path), lean_mk_string(bank));
}
static lean_object *entries(const jmin_val_t *v) { return lean_ctor_get((lean_object *)v, 2); }
static lean_object *pair(const jmin_val_t *v, size_t i) { return lean_array_uget_borrowed(entries(v), i); }
static const char *text(lean_object *s, size_t *len) {
    if (len) *len = lean_string_size(s) - 1;
    return lean_string_cstr(s);
}
static const char *scalar(const jmin_val_t *v, size_t *len) {
    return text(lean_ctor_get((lean_object *)v, 1), len);
}

jmin_type_t jmin_type(const jmin_val_t *v) {
    static const jmin_type_t types[] = {JMIN_NULL,JMIN_BOOL,JMIN_BOOL,JMIN_NUM,JMIN_STR,JMIN_ARR,JMIN_OBJ};
    return v ? types[prospecta_lean_json_kind(retain(v))] : JMIN_NULL;
}
bool jmin_as_bool(const jmin_val_t *v, bool *out) {
    if (jmin_type(v) != JMIN_BOOL) return false;
    if (out) *out = prospecta_lean_json_kind(retain(v)) == 2;
    return true;
}
const char *jmin_as_str(const jmin_val_t *v, size_t *len) {
    return jmin_type(v) == JMIN_STR ? scalar(v, len) : NULL;
}
bool jmin_as_strict_i64(const jmin_val_t *v, int64_t *out) {
    if (jmin_type(v) != JMIN_NUM) return false;
    char *end;
    errno = 0;
    long long n = strtoll(scalar(v, NULL), &end, 10);
    if (*end || errno) return false;
    if (out) *out = n;
    return true;
}
bool jmin_as_f64(const jmin_val_t *v, double *out) {
    if (jmin_type(v) != JMIN_NUM) return false;
    char *end;
    double n = strtod(scalar(v, NULL), &end);
    if (*end || !isfinite(n)) return false;
    if (out) *out = n;
    return true;
}
size_t jmin_arr_len(const jmin_val_t *v) { return jmin_type(v)==JMIN_ARR ? lean_array_size(entries(v)) : 0; }
size_t jmin_obj_len(const jmin_val_t *v) { return jmin_type(v)==JMIN_OBJ ? lean_array_size(entries(v)) : 0; }
static const jmin_val_t *child(const jmin_val_t *v, size_t i) {
    return (const jmin_val_t *)lean_ctor_get(pair(v,i), 1);
}
const jmin_val_t *jmin_arr_get(const jmin_val_t *v, size_t i) { return i < jmin_arr_len(v) ? child(v,i) : NULL; }
const jmin_val_t *jmin_obj_val_at(const jmin_val_t *v, size_t i) { return i < jmin_obj_len(v) ? child(v,i) : NULL; }
const char *jmin_obj_key_at(const jmin_val_t *v, size_t i, size_t *len) {
    return i < jmin_obj_len(v) ? text(lean_ctor_get(pair(v,i), 0), len) : NULL;
}
const jmin_val_t *jmin_obj_get(const jmin_val_t *v, const char *key) {
    if (!key || jmin_type(v) != JMIN_OBJ) return NULL;
    size_t slot = prospecta_lean_json_slot(retain(v), lean_mk_string(key));
    return slot ? child(v,slot-1) : NULL;
}

/* VBM preserves arbitrary numeric lexemes. The legacy ABI requires finite doubles. */
static bool representable(const jmin_val_t *v) {
    if (jmin_type(v)==JMIN_NUM) return jmin_as_f64(v, NULL);
    for (size_t i=0; i<lean_array_size(entries(v)); ++i)
        if (!representable(child(v,i))) return false;
    return true;
}
jmin_val_t *jmin_parse(const char *src, size_t n, jmin_err_t *err) {
    if (err) *err = (jmin_err_t){0};
    if (src && prospecta_core_init()==0) {
        lean_object *opt = prospecta_lean_json_parse(bytes(src,n));
        if (!lean_is_scalar(opt)) {
            lean_object *root = lean_ctor_get(opt,0);
            lean_inc(root);
            lean_dec(opt);
            if (representable((jmin_val_t *)root)) return (jmin_val_t *)root;
            lean_dec(root);
        }
    }
    if (err) strcpy(err->msg, "invalid JSON or unsupported native value");
    return NULL;
}
void jmin_free(jmin_val_t *v) { if (v) lean_dec((lean_object *)v); }
char *jmin_serialize(const jmin_val_t *v) {
    return v ? copy_bytes(prospecta_lean_json_print(retain(v))) : NULL;
}
char *jmin_pretty(const jmin_val_t *v) {
    return v ? copy_bytes(prospecta_lean_json_pretty(retain(v))) : NULL;
}
char *jmin_escape_json_str(const char *s, size_t n) {
    if (prospecta_core_init()!=0) return NULL;
    return copy_bytes(prospecta_lean_json_escape(bytes(s,s ? n : 0)));
}
