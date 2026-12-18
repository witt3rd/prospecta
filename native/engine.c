#define _POSIX_C_SOURCE 200809L
#include "engine.h"
#include "ep_retain_crypto.h"
#include "pg_vector.h"
#include "pg_pool.h"
#include <limits.h>
#include <stdio.h>
#include <time.h>
#include <stdlib.h>
#include <string.h>

/* Synchronous effect interpreter. No routes, table names or application
 * decisions live here. Parameters and cells are borrowed until advance. */
static program_t *sql_step(program_t *p, PGconn *conn, const char *sql, const jmin_val_t *args) {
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
    program_t *next = engine_advance(p, ok, ok ? PQcmdStatus(r) : "", cells, ok ? rows : 0, width, 0);
    free(cells);
    PQclear(r);
    return next;
}

/* The provider client already validates batch ordering and vector shape.
 * Return one pgvector literal per row; the Lean continuation chooses whether
 * a missing batch means rollback (write) or lexical fallback (lookup). */
static program_t *embed_step(program_t *p, prospecta_embed_client_t *client, const jmin_val_t *effect) {
    const jmin_val_t *texts = jmin_obj_get(effect, "texts");
    size_t n = jmin_arr_len(texts);
    uint32_t width = (uint32_t)jmin_obj_get_i64(effect, "width", 0);
    const char **inputs = calloc(n, sizeof(*inputs));
    const char **cells = calloc(n, sizeof(*cells));
    bool ok = client && n && inputs && cells;
    for (size_t i = 0; ok && i < n; ++i) {
        inputs[i] = jmin_as_str(jmin_arr_get(texts, i), NULL);
        ok = inputs[i] != NULL;
    }
    prospecta_embed_result_t batch = {0};
    ok = ok && prospecta_embed_texts_at_width(client, inputs, n, width, &batch) == PROSPECTA_EMBED_OK
            && batch.count == n && batch.vectors && batch.dims && batch.dims <= UINT32_MAX;
    free(inputs);
    for (size_t i = 0; ok && i < n; ++i) {
        cells[i] = pg_vector_literal(batch.vectors + i * batch.dims, batch.dims);
        ok = cells[i] != NULL;
    }
    program_t *next = engine_advance(p, ok, "", cells, ok ? n : 0, 1, ok ? (uint32_t)batch.dims : 0);
    prospecta_embed_result_free(&batch);
    if (cells) for (size_t i = 0; i < n; ++i) free((void *)cells[i]);
    free(cells);
    return next;
}

static uint64_t monotonic_ms(void) {
    struct timespec t;
    return clock_gettime(CLOCK_MONOTONIC, &t) ? 0 : (uint64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

/* No URLs or keys in the command ABI. Neither credentials nor endpoints
 * are inherited from the embedding service. */
static program_t *provider_step(program_t *p, const jmin_val_t *effect, bool send) {
    const char *service = jmin_obj_get_str(effect, "service", "");
    const char *url = NULL, *key = NULL, *model = NULL;
    if (!strcmp(service, "rerank")) {
        url = getenv("PROSPECTA_RERANK_URL");
        key = getenv("PROSPECTA_RERANK_API_KEY");
        model = getenv("PROSPECTA_RERANKER_MODEL");
    } else if (!strcmp(service, "decision")) {
        url = getenv("PROSPECTA_DECISION_URL");
        key = getenv("PROSPECTA_DECISION_API_KEY");
        model = getenv("PROSPECTA_DECISION_MODEL");
    } else if (!strcmp(service, "synth")) {
        url = getenv("PROSPECTA_SYNTH_URL");
        key = getenv("PROSPECTA_SYNTH_API_KEY");
        model = getenv("PROSPECTA_SYNTH_MODEL");
    }
    if (!send) return engine_advance(p, url && *url, model ? model : "", NULL, 0, 0, 0);
    uint64_t start = monotonic_ms();
    long status = 0;
    size_t size = 0;
    char *raw = prospecta_provider_post(url, key, jmin_obj_get_str(effect, "text", NULL),
                                        jmin_obj_get_i64(effect, "timeout", 0), &status, &size);
    char elapsed[32];
    snprintf(elapsed, sizeof(elapsed), "%llu", (unsigned long long)(monotonic_ms() - start));
    const char *cells[] = {elapsed};
    jmin_val_t *valid = raw ? jmin_parse(raw, size, NULL) : NULL;
    program_t *next = engine_advance(p, valid != NULL, valid ? raw : "", cells, 1, 1, (uint32_t)status);
    jmin_free(valid);
    free(raw);
    return next;
}

int prospecta_engine_run(const engine_host_t *host, const char *op, const char *bank,
                         const void *bytes, size_t length, char **body) {
    return prospecta_engine_run_ex(host, op, bank, bytes, length, body, false, NULL);
}

int prospecta_engine_run_ex(const engine_host_t *host, const char *op, const char *bank,
                            const void *bytes, size_t length, char **body, bool attested, bool *structured) {
    if (structured) *structured = false;
    *body = NULL;
    int code = 500;
    PGconn *conn = host->borrowed;
    program_t *p = engine_start(op, bank, bytes, length, host->dimension, host->embed != NULL);
    while (p) {
        jmin_val_t *effect = engine_inspect(p);
        const char *kind = jmin_obj_get_str(effect, "op", "");
        const char *text = jmin_obj_get_str(effect, "text", NULL);
        bool stop = false;
        if (!strcmp(kind, "reply")) {
            if (structured) *structured = jmin_obj_get_bool(effect, "json", false);
            const char *result = jmin_obj_get_str(effect, "body", NULL);
            if (result && (*body = strdup(result))) code = (int)jmin_obj_get_i64(effect, "status", 500);
            stop = true;
        } else if (!strcmp(kind, "sql")) {
            if (!conn && (!host->pool || prospecta_pg_pool_acquire(host->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn)) {
                code = 503;
                *body = strdup("database busy, try again");
                stop = true;
            } else p = sql_step(p, conn, text, jmin_obj_get(effect, "params"));
        } else if (!strcmp(kind, "connect")) {
            bool ready = conn || (host->pool && prospecta_pg_pool_acquire(host->pool, &conn) == PROSPECTA_PG_POOL_OK && conn);
            p = engine_advance(p, ready, "", NULL, 0, 0, 0);
        } else if (!strcmp(kind, "model") || !strcmp(kind, "post")) {
            if (conn && !host->borrowed && PQtransactionStatus(conn) == PQTRANS_IDLE) {
                prospecta_pg_pool_release(host->pool, conn);
                conn = NULL;
            }
            p = provider_step(p, effect, !strcmp(kind, "post"));
        } else if (!strcmp(kind, "settings")) {
            const char *mode = getenv("PROSPECTA_DOCS_REINDEX_MODE");
            p = engine_advance(p, attested, mode ? mode : "", NULL, 0, 0, 0);
        } else if (!strcmp(kind, "utc")) {
            char stamp[40] = {0};
            time_t now = time(NULL);
            struct tm utc;
            bool ok = now != (time_t)-1 && gmtime_r(&now, &utc) &&
                      strftime(stamp, sizeof(stamp), "%Y-%m-%dT%H:%M:%S+00:00", &utc);
            p = engine_advance(p, ok, ok ? stamp : "", NULL, 0, 0, 0);
        } else if (!strcmp(kind, "today")) {
            char date[11] = {0};
            prospecta_ep_retain_today_iso(date);
            p = engine_advance(p, date[0] != 0, date, NULL, 0, 0, 0);
        } else if (!strcmp(kind, "embed")) {
            p = embed_step(p, host->embed, effect);
        } else if (!strcmp(kind, "dimension")) {
            prospecta_embed_result_t r = {0};
            bool ok = host->embed && text && prospecta_embed_texts(host->embed, &text, 1, &r) == PROSPECTA_EMBED_OK
                      && r.dims <= UINT32_MAX;
            p = engine_advance(p, ok, "", NULL, 0, 0, ok ? (uint32_t)r.dims : 0);
            prospecta_embed_result_free(&r);
        } else stop = true;
        jmin_free(effect);
        if (stop) break;
    }
    engine_drop(p);
    if (conn && !host->borrowed) {
        if (PQtransactionStatus(conn) == PQTRANS_IDLE) prospecta_pg_pool_release(host->pool, conn);
        else prospecta_pg_pool_discard(host->pool, conn);
    }
    return code;
}
