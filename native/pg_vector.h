#ifndef PROSPECTA_PG_VECTOR_H
#define PROSPECTA_PG_VECTOR_H
#include "json_min.h"
#include <math.h>
#include <stdlib.h>

static inline char *pg_vector_literal(const float *vec, size_t dim) {
    if (vec == NULL || dim == 0u) {
        return NULL;
    }
    jmin_sb_t sb;
    jmin_sb_init_cap(&sb, dim * 12u + 4u);
    if (!jmin_sb_append_char(&sb, '[')) {
        jmin_sb_free(&sb);
        return NULL;
    }
    for (size_t i = 0u; i < dim; i++) {
        if (i > 0u && !jmin_sb_append_char(&sb, ',')) {
            jmin_sb_free(&sb);
            return NULL;
        }
        float v = vec[i];
        if (!isfinite((double)v)) {
            jmin_sb_free(&sb);
            return NULL;
        }
        if (v == 0.0f) {
            if (!jmin_sb_append_char(&sb, '0')) {
                jmin_sb_free(&sb);
                return NULL;
            }
        } else {
            if (!jmin_sb_append_fmt(&sb, "%.9g", (double)v)) {
                jmin_sb_free(&sb);
                return NULL;
            }
        }
    }
    if (!jmin_sb_append_char(&sb, ']')) {
        jmin_sb_free(&sb);
        return NULL;
    }
    return jmin_sb_take(&sb);
}
#endif
