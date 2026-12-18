#define _POSIX_C_SOURCE 200809L

#include "ep_dream_feedback.h"
#include "ep_retain_crypto.h"
#include "json_min.h"
#include "prospecta_core.h"

#include <ctype.h>
#include <errno.h>
#include <libpq-fe.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* =========================================================================
 * Internal helpers: memory, UUID, dates, signals, SHA-256
 * ========================================================================= */

static char *dup_str(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s);
    char *p = malloc(n + 1);
    if (!p) return NULL;
    memcpy(p, s, n + 1);
    return p;
}

static const char *ctx_default_bank(const prospecta_ep_dream_feedback_ctx_t *ctx) {
    if (ctx && ctx->default_bank_id && ctx->default_bank_id[0] != '\0') {
        return ctx->default_bank_id;
    }
    return "default";
}

/* =========================================================================
 * Postgres helpers: bank check, feedback recording, accounting summary
 * ========================================================================= */

static bool pg_check_bank_exists(PGconn *conn, const char *bank_id, char **out_profile, char **out_profile_cfg) {
    const char *params[1] = { bank_id };
    PGresult *res = PQexecParams(
        conn,
        "SELECT profile, profile_config::text FROM banks WHERE bank_id = $1",
        1, NULL, params, NULL, NULL, 0
    );
    if (!res || PQresultStatus(res) != PGRES_TUPLES_OK || PQntuples(res) == 0) {
        if (res) PQclear(res);
        return false;
    }
    if (out_profile) {
        const char *p = PQgetisnull(res, 0, 0) ? "task_domain" : PQgetvalue(res, 0, 0);
        *out_profile = dup_str(p);
    }
    if (out_profile_cfg) {
        const char *c = PQgetisnull(res, 0, 1) ? "{}" : PQgetvalue(res, 0, 1);
        *out_profile_cfg = dup_str(c);
    }
    PQclear(res);
    return true;
}

/* libpq boundary. The compiled plan supplies SQL and delta; Postgres performs
 * both inserts in a single statement, also usable inside a dream transaction. */
static char *accounting_json(PGresult *result, bool summary) {
    int width = summary ? 18 : 10;
    if (PQnfields(result) != width || PQntuples(result) < 1) return NULL;
    size_t count = (size_t)PQntuples(result);
    const char **cells = calloc(count, (size_t)width * sizeof(*cells));
    if (!cells) return NULL;
    for (size_t i = 0; i < count; ++i)
        for (int j = 0; j < width; ++j)
            if (!PQgetisnull(result, (int)i, j)) cells[i * width + j] = PQgetvalue(result, (int)i, j);
    char *json = prospecta_feedback_reply(cells, count, summary);
    free(cells);
    if (json && !*json) { prospecta_core_free(json); return NULL; }
    return json;
}

static bool pg_record_recall_feedback(PGconn *conn, const char *bank_id, const char *doc_uuid,
    const char *signal, const char *ctx_json, char **out, int *http, char **error) {
    char *sql = prospecta_feedback_sql(false);
    char *delta = prospecta_feedback_delta(signal);
    const char *params[] = {bank_id, doc_uuid, signal, ctx_json, delta};
    PGresult *row = sql && delta && ctx_json && strcmp(delta, "null") != 0
        ? PQexecParams(conn, sql, 5, NULL, params, NULL, NULL, 0) : NULL;
    prospecta_core_free(sql);
    prospecta_core_free(delta);
    bool ok = row && PQresultStatus(row) == PGRES_TUPLES_OK;
    if (ok && !PQntuples(row)) {
        *http = 404;
        *error = dup_str("no such document");
        ok = false;
    } else if (!ok || (out && !(*out = accounting_json(row, false)))) {
        *http = 500;
        *error = dup_str("feedback failed");
        ok = false;
    }
    PQclear(row);
    return ok;
}

void prospecta_ep_handle_feedback(const prospecta_http_request_t *req, prospecta_http_response_t *res,
                                   void *user_data) {
    prospecta_ep_dream_feedback_ctx_t *ctx = user_data;
    if (!req || !res) return;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }
    jmin_val_t *raw = jmin_parse(req->body, req->body_len, NULL);
    if (jmin_type(raw) != JMIN_OBJ) {
        jmin_free(raw);
        prospecta_http_res_set_error(res, 400, "request body must be a JSON object");
        return;
    }
    const char *fallback = ctx_default_bank(ctx);
    jmin_val_t *body = prospecta_feedback_request(raw, fallback);
    jmin_free(raw);
    const char *err = jmin_as_str(body, NULL);
    if (err) {
        prospecta_http_res_set_error(res, 400, err);
        jmin_free(body);
        return;
    }
    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }
    const char *bank = jmin_obj_get_str(body, "bank", NULL);
    if (strcmp(bank, fallback) && !pg_check_bank_exists(conn, bank, NULL, NULL)) {
        prospecta_http_res_set_error(res, 404, "no such bank");
    } else {
        char *context = jmin_serialize(jmin_obj_get(body, "context"));
        char *reply = NULL, *error = NULL;
        int code = 500;
        if (pg_record_recall_feedback(conn, bank, jmin_obj_get_str(body, "document_id", NULL),
            jmin_obj_get_str(body, "signal", NULL), context, &reply, &code, &error))
            prospecta_http_res_set_json_owned(res, 200, reply, strlen(reply));
        else prospecta_http_res_set_error(res, code, error ? error : "feedback failed");
        free(context);
        free(error);
    }
    prospecta_pg_pool_release(ctx->pool, conn);
    jmin_free(body);
}

/* =========================================================================
 * GET /accounting?bank=&limit=
 * ========================================================================= */

static bool parse_strict_int(const char *s, int64_t *out) {
    if (!s || s[0] == '\0') return false;
    const char *p = s;
    if (*p == '+' || *p == '-') p++;
    if (!isdigit((unsigned char)*p)) return false;
    while (*p) {
        if (!isdigit((unsigned char)*p)) return false;
        p++;
    }
    errno = 0;
    char *end = NULL;
    long long v = strtoll(s, &end, 10);
    if (errno == ERANGE || !end || *end != '\0') return false;
    *out = (int64_t)v;
    return true;
}

void prospecta_ep_handle_accounting(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    prospecta_ep_dream_feedback_ctx_t *ctx = (prospecta_ep_dream_feedback_ctx_t *)user_data;
    if (!req || !res) return;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }

    int64_t limit = 50;
    char limit_buf[64];
    if (prospecta_http_query_param(req->query, "limit", limit_buf, sizeof(limit_buf))) {
        if (limit_buf[0] != '\0') {
            if (!parse_strict_int(limit_buf, &limit) || limit < 1 || limit > 500) {
                prospecta_http_res_set_error(res, 400, "limit must be an integer 1..500");
                return;
            }
        }
    }

    char bank_buf[128];
    bool has_bank = false;
    if (prospecta_http_query_param(req->query, "bank", bank_buf, sizeof(bank_buf))) {
        if (bank_buf[0] != '\0') {
            if (!prospecta_source_is_valid_bank_id(bank_buf)) {
                prospecta_http_res_set_error(res, 400, "invalid bank_id");
                return;
            }
            has_bank = true;
        }
    }

    PGconn *conn = NULL;
    prospecta_pg_pool_status_t pst = prospecta_pg_pool_acquire(ctx->pool, &conn);
    if (pst != PROSPECTA_PG_POOL_OK || !conn) {
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }

    const char *def_bank = ctx_default_bank(ctx);
    if (has_bank && strcmp(bank_buf, def_bank) != 0) {
        if (!pg_check_bank_exists(conn, bank_buf, NULL, NULL)) {
            prospecta_pg_pool_release(ctx->pool, conn);
            char errbuf[192];
            snprintf(errbuf, sizeof(errbuf), "no such bank: %.128s", bank_buf);
            prospecta_http_res_set_error(res, 404, errbuf);
            return;
        }
    }

    const char *params[] = { has_bank ? bank_buf : NULL, limit_buf };
    snprintf(limit_buf, sizeof(limit_buf), "%lld", (long long)limit);
    char *sql = prospecta_feedback_sql(true);
    PGresult *rows = sql ? PQexecParams(conn, sql, 2, NULL, params, NULL, NULL, 0) : NULL;
    prospecta_core_free(sql);
    prospecta_pg_pool_release(ctx->pool, conn);
    char *reply = rows && PQresultStatus(rows) == PGRES_TUPLES_OK ? accounting_json(rows, true) : NULL;
    PQclear(rows);
    if (reply) prospecta_http_res_set_json_owned(res, 200, reply, strlen(reply));
    else prospecta_http_res_set_error(res, 500, "failed to query accounting summary");
}

/* The transaction owns the PGresult until the last promotion: payload columns
 * remain borrowed, while the planner consumes nullable cells by value. */
static const char *dream_cell(PGresult *rows, int i, int j) {
    return PQgetisnull(rows, i, j) ? NULL : PQgetvalue(rows, i, j);
}

static jmin_val_t *dream_plan(const char *request, PGresult *rows) {
    if (!rows || PQresultStatus(rows) != PGRES_TUPLES_OK || PQnfields(rows) != 14) return NULL;
    size_t count = (size_t)PQntuples(rows);
    const char **cells = count ? calloc(count, 14 * sizeof(*cells)) : NULL;
    if (count && !cells) return NULL;
    for (size_t i = 0; i < count; ++i)
        for (int j = 0; j < 14; ++j) cells[i * 14 + j] = dream_cell(rows, (int)i, j);
    char *raw = prospecta_dream_rows(request, cells, count);
    free(cells);
    jmin_val_t *plan = raw ? jmin_parse_cstr(raw, NULL) : NULL;
    prospecta_core_free(raw);
    return plan;
}

/* Only compiled plans reach this interpreter. A promotion receipt is consumed
 * by the immediately following feedback step and also bound into the report. */
static char *execute_dream(prospecta_ep_dream_feedback_ctx_t *ctx, PGconn *conn,
    const char *bank, PGresult *rows, const jmin_val_t *plan,
    int *http, char **error) {
    const jmin_val_t *steps = jmin_obj_get(plan, "steps");
    const char *report = jmin_obj_get_str(plan, "report", NULL);
    if (!report || jmin_type(steps) != JMIN_ARR) return NULL;
    char *pending = NULL, *reply = NULL;
    const char *origin = NULL;
    jmin_sb_t receipts;
    jmin_sb_init(&receipts);
    jmin_sb_append_char(&receipts, '[');
    for (size_t i = 0; i < jmin_arr_len(steps); ++i) {
        const jmin_val_t *step = jmin_arr_get(steps, i);
        const char *op = jmin_obj_get_str(step, "op", "");
        const char *id = jmin_obj_get_str(step, "document_id", NULL);
        if (!id || (pending && (strcmp(op, "feedback") || strcmp(id, origin)))) goto done;
        if (!strcmp(op, "annotate")) {
            const char *sql = jmin_obj_get_str(step, "sql", NULL);
            const char *args[] = {jmin_obj_get_str(step, "metadata", NULL), bank, id};
            if (!sql || !args[0]) goto done;
            PGresult *row = PQexecParams(conn, sql, 3, NULL, args, NULL, NULL, 0);
            bool ok = row && PQresultStatus(row) == PGRES_COMMAND_OK && !strcmp(PQcmdTuples(row), "1");
            PQclear(row);
            if (!ok) goto done;
        } else if (!strcmp(op, "promote")) {
            const char *target = jmin_obj_get_str(step, "target", NULL);
            int idx = 0;
            while (idx < PQntuples(rows) && strcmp(PQgetvalue(rows, idx, 0), id)) ++idx;
            if (!target || idx == PQntuples(rows)) goto done;
            const char *source = dream_cell(rows, idx, 1);
            const char *content = dream_cell(rows, idx, 2);
            char digest[65];
            if (!content || !prospecta_ep_retain_sha256_hex(content, strlen(content), digest)) goto done;
            const char *params[] = {target, source ? source : id, digest, bank, id, content,
                dream_cell(rows, idx, 9), dream_cell(rows, idx, 10), dream_cell(rows, idx, 11)};
            char *locks = prospecta_retain_locks();
            PGresult *lock = locks ? PQexecParams(conn, locks, 3, NULL, params, NULL, NULL, 0) : NULL;
            prospecta_core_free(locks);
            bool locked = lock && PQresultStatus(lock) == PGRES_TUPLES_OK;
            PQclear(lock);
            if (!locked) goto done;
            char *sql = prospecta_dream_promotion_sql();
            PGresult *claim = sql ? PQexecParams(conn, sql, 9, NULL, params, NULL, NULL, 0) : NULL;
            prospecta_core_free(sql);
            origin = id;
            if (ctx->promote_fn && claim && PQresultStatus(claim) == PGRES_TUPLES_OK &&
                PQntuples(claim) == 1 && PQnfields(claim) == 3)
                pending = ctx->promote_fn(ctx->promote_user_data, target, bank, id, params[1],
                    content, dream_cell(claim, 0, 1), dream_cell(claim, 0, 0), error, conn);
            PQclear(claim);
            if (!pending || !*pending) {
                *http = 503;
                if (!*error) *error = dup_str("promotion returned no document");
                goto done;
            }
            if (receipts.len > 1) jmin_sb_append_char(&receipts, ',');
            jmin_sb_append_json_str(&receipts, pending);
        } else if (!strcmp(op, "feedback")) {
            const char *payload = jmin_obj_get_str(step, "context", NULL);
            const char *signal = jmin_obj_get_str(step, "signal", NULL);
            if (!payload || !signal) goto done;
            char *bound = pending ? prospecta_dream_context(payload, pending) : NULL;
            if (pending) payload = bound;
            bool ok = payload && *payload && pg_record_recall_feedback(conn, bank, id, signal,
                payload, NULL, http, error);
            prospecta_core_free(bound);
            free(pending);
            pending = NULL;
            if (!ok) goto done;
        } else goto done;
    }
    jmin_sb_append_char(&receipts, ']');
    if (!pending && !receipts.oom) reply = prospecta_dream_finish(report, receipts.data);
    if (reply && !*reply) { prospecta_core_free(reply); reply = NULL; }
done:
    free(pending);
    jmin_sb_free(&receipts);
    return reply;
}

/* =========================================================================
 * POST /dream handler
 * ========================================================================= */

void prospecta_ep_handle_dream(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    prospecta_ep_dream_feedback_ctx_t *ctx = (prospecta_ep_dream_feedback_ctx_t *)user_data;
    if (!req || !res) return;
    if (!ctx || !ctx->pool) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }

    time_t now = time(NULL);
    struct tm utc;
    char today[11];
    if (!gmtime_r(&now, &utc) || !strftime(today, sizeof(today), "%Y-%m-%d", &utc)) {
        prospecta_http_res_set_error(res, 500, "clock unavailable");
        return;
    }
    jmin_val_t *raw = req->body_len ? jmin_parse(req->body, req->body_len, NULL) : jmin_parse_cstr("{}", NULL);
    if (!raw) {
        prospecta_http_res_set_error(res, 400, "request body must be a JSON object");
        return;
    }
    jmin_val_t *body = prospecta_dream_request(raw, ctx_default_bank(ctx), today);
    jmin_free(raw);
    const char *invalid = jmin_as_str(body, NULL);
    if (invalid || !body) {
        prospecta_http_res_set_error(res, 400, invalid ? invalid : "invalid dream request");
        jmin_free(body);
        return;
    }
    const char *bank_id = jmin_obj_get_str(body, "bank_id", NULL);
    bool dry_run = jmin_obj_get_bool(body, "dry_run", true);
    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || !conn) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }
    PGresult *begin = PQexec(conn, "BEGIN");
    bool started = begin && PQresultStatus(begin) == PGRES_COMMAND_OK;
    PQclear(begin);
    if (!started) {
        prospecta_pg_pool_discard(ctx->pool, conn);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to begin transaction");
        return;
    }

    int http = 500;
    char *profile = NULL, *stored = NULL, *bound = NULL, *target_profile = NULL;
    char *reply = NULL, *error = NULL;
    char message[192] = "dream failed";
    jmin_val_t *policy = NULL, *plan = NULL;
    PGresult *rows = NULL;
    if (!pg_check_bank_exists(conn, bank_id, &profile, &stored)) {
        http = 404;
        snprintf(message, sizeof(message), "no such bank: %.128s", bank_id);
        goto finish;
    }
    char *request = jmin_serialize(body);
    bound = prospecta_dream_bind(request, profile, stored);
    free(request);
    if (!bound || !(policy = jmin_parse_cstr(bound, NULL))) goto finish;
    const char *problem = jmin_obj_get_str(policy, "error", NULL);
    if (problem) {
        snprintf(message, sizeof(message), "%s", problem);
        goto finish;
    }
    const char *target = jmin_obj_get_str(policy, "target_bank_id", NULL);
    if (target) {
        if (!pg_check_bank_exists(conn, target, &target_profile, NULL)) {
            http = 404;
            snprintf(message, sizeof(message), "no such target bank: %.128s", target);
            goto finish;
        }
        if (!prospecta_dream_target_allowed(target_profile)) {
            http = 400;
            snprintf(message, sizeof(message), "target bank cannot be staging: %.128s", target);
            goto finish;
        }
    }
    char limit[32];
    snprintf(limit, sizeof(limit), "%lld", (long long)jmin_obj_get_i64(body, "limit", 0));
    const char *params[] = {bank_id, limit};
    char *sql = prospecta_dream_snapshot_sql();
    rows = sql ? PQexecParams(conn, sql, 2, NULL, params, NULL, NULL, 0) : NULL;
    prospecta_core_free(sql);
    plan = dream_plan(bound, rows);
    if (!plan || strcmp(jmin_obj_get_str(plan, "status", ""), "ok")) {
        snprintf(message, sizeof(message), "failed to load notes for dreaming");
        goto finish;
    }
    reply = execute_dream(ctx, conn, bank_id, rows, plan, &http, &error);
finish:
    PQclear(rows);
    jmin_free(plan);
    jmin_free(policy);
    prospecta_core_free(bound);
    free(target_profile);
    free(profile);
    free(stored);
    jmin_free(body);

    bool commit = reply && !dry_run;
    PGresult *end = PQexec(conn, commit ? "COMMIT" : "ROLLBACK");
    if (!end || PQresultStatus(end) != PGRES_COMMAND_OK || (commit && strcmp(PQcmdStatus(end), "COMMIT"))) {
        prospecta_pg_pool_discard(ctx->pool, conn);
        prospecta_core_free(reply);
        prospecta_http_res_set_error(res, 500, "failed to finish dream transaction");
    } else {
        prospecta_pg_pool_release(ctx->pool, conn);
        if (reply) prospecta_http_res_set_json_owned(res, 200, reply, strlen(reply));
        else prospecta_http_res_set_error(res, http, error ? error : message);
    }
    PQclear(end);
    free(error);
}

/* =========================================================================
 * Route registration
 * ========================================================================= */

int prospecta_ep_dream_feedback_register(
    prospecta_http_server_t *srv,
    prospecta_ep_dream_feedback_ctx_t *ctx
) {
    if (!srv || !ctx) return -1;
    if (prospecta_http_server_route(srv, "POST", "/feedback", prospecta_ep_handle_feedback, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "GET", "/accounting", prospecta_ep_handle_accounting, ctx) != 0) {
        return -1;
    }
    if (prospecta_http_server_route(srv, "POST", "/dream", prospecta_ep_handle_dream, ctx) != 0) {
        return -1;
    }
    return 0;
}
