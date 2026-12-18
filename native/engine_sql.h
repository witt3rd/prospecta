#pragma once
#include "engine.h"
#include <libpq-fe.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <time.h>

static inline program_t *sleep_step(program_t *p, const jmin_val_t *effect) {
    int64_t ms = jmin_obj_get_i64(effect, "ms", 0);
    struct timespec t = {.tv_sec = ms / 1000, .tv_nsec = (ms % 1000) * 1000000};
    while (nanosleep(&t, &t) && errno == EINTR) {}
    return engine_advance(p, true, "", NULL, 0, 0, 0);
}

/* Synchronous effect interpreter. No routes, table names or application
 * decisions live here. Parameters and cells are borrowed until advance. */
static program_t *sql_step(program_t *p, PGconn *conn, const char *sql, const jmin_val_t *args, char **error) {
    size_t n = jmin_arr_len(args);
    PGresult *r = NULL;
    const char **cells = NULL;
    if (sql && jmin_type(args) == JMIN_ARR && n <= INT_MAX) {
        if (!n) r = PQexec(conn, sql);
        else {
            const char **params = calloc(n, sizeof(*params));
            if (params) {
                bool valid = true;
                for (size_t i = 0; i < n; ++i) {
                    const jmin_val_t *v = jmin_arr_get(args, i);
                    params[i] = jmin_as_str(v, NULL);
                    if (!params[i] && !jmin_is_null(v)) valid = false;
                }
                if (valid) r = PQexecParams(conn, sql, (int)n, NULL, params, NULL, NULL, 0);
                free(params);
            }
        }
    }
    bool ok = r && (PQresultStatus(r) == PGRES_TUPLES_OK || PQresultStatus(r) == PGRES_COMMAND_OK);
    size_t rows = ok ? (size_t)PQntuples(r) : 0;
    size_t width = ok ? (size_t)PQnfields(r) : 0;
    if (rows && width) {
        cells = calloc(rows, width * sizeof(*cells));
        if (!cells) ok = false;
        for (size_t i = 0; ok && i < rows; ++i)
            for (size_t j = 0; j < width; ++j)
                if (!PQgetisnull(r, (int)i, (int)j)) cells[i * width + j] = PQgetvalue(r, (int)i, (int)j);
    }
    if (!ok && error && !*error) *error = strdup(PQerrorMessage(conn));
    program_t *next = engine_advance(p, ok, ok ? PQcmdStatus(r) : "", cells, ok ? rows : 0, width, 0);
    free(cells);
    PQclear(r);
    return next;
}
