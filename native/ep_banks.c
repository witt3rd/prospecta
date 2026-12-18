#define _POSIX_C_SOURCE 200809L

#include "ep_retain_banks.h"
#include "json_min.h"
#include "bank_index.h"
#include "prospecta_core.h"

#include <ctype.h>
#include <inttypes.h>
#include <libpq-fe.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* =========================================================================
 * Internal helpers: defaults, validation, JSON/SQL
 * ========================================================================= */

static const char *ctx_default_bank(const prospecta_ep_retain_banks_ctx_t *ctx) {
    if (ctx != NULL && ctx->default_bank_id != NULL && ctx->default_bank_id[0] != '\0') {
        return ctx->default_bank_id;
    }
    return "default";
}

static bool check_bank_profile(const char *profile) {
    if (profile == NULL || profile[0] == '\0') {
        return false;
    }
    if (prospecta_core_init() == 0) {
        return prospecta_validate_bank_profile(profile) == 1;
    }
    return strcmp(profile, "task_domain") == 0 ||
           strcmp(profile, "lived_experience") == 0 ||
           strcmp(profile, "staging") == 0;
}

/* =========================================================================
 * Bank row serialization & ProfilePolicy FFI wrappers
 * ========================================================================= */

#define SELECT_BANK_SQL                                                       \
    "SELECT bank_id, embedding_dim, embedding_model_id, mission, "            \
    "retain_mission, "                                                        \
    "to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"'), " \
    "to_char(updated_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"'), " \
    "COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') " \
    "FROM banks WHERE bank_id = $1"

static void append_bank_row_json(jmin_sb_t *sb, PGresult *pg, int row) {
    const char *cfg = PQgetisnull(pg, row, 8) ? "{}" : PQgetvalue(pg, row, 8);
    if (cfg[0] == '\0') {
        cfg = "{}";
    }
    jmin_sb_append(sb, "{\"bank_id\":");
    jmin_sb_append_json_str(sb, PQgetvalue(pg, row, 0));
    jmin_sb_append(sb, ",\"embedding_dim\":");
    jmin_sb_append_json_i64(sb, strtoll(PQgetvalue(pg, row, 1), NULL, 10));
    jmin_sb_append(sb, ",\"embedding_model_id\":");
    jmin_sb_append_json_str_or_null(sb, PQgetisnull(pg, row, 2) ? NULL : PQgetvalue(pg, row, 2));
    jmin_sb_append(sb, ",\"mission\":");
    jmin_sb_append_json_str_or_null(sb, PQgetisnull(pg, row, 3) ? NULL : PQgetvalue(pg, row, 3));
    jmin_sb_append(sb, ",\"retain_mission\":");
    jmin_sb_append_json_str_or_null(sb, PQgetisnull(pg, row, 4) ? NULL : PQgetvalue(pg, row, 4));
    jmin_sb_append(sb, ",\"profile\":");
    jmin_sb_append_json_str(sb, PQgetvalue(pg, row, 7));
    jmin_sb_append(sb, ",\"profile_config\":");
    jmin_sb_append(sb, cfg);
    jmin_sb_append(sb, ",\"created_at\":");
    jmin_sb_append_json_str_or_null(sb, PQgetisnull(pg, row, 5) ? NULL : PQgetvalue(pg, row, 5));
    jmin_sb_append(sb, ",\"updated_at\":");
    jmin_sb_append_json_str_or_null(sb, PQgetisnull(pg, row, 6) ? NULL : PQgetvalue(pg, row, 6));
    jmin_sb_append_char(sb, '}');
}

static void send_bank_by_id(
    PGconn *conn,
    prospecta_pg_pool_t *pool,
    const char *bank_id,
    prospecta_http_response_t *res
) {
    const char *params[1] = {bank_id};
    PGresult *pg = PQexecParams(conn, SELECT_BANK_SQL, 1, NULL, params, NULL, NULL, 0);
    if (pg == NULL || PQresultStatus(pg) != PGRES_TUPLES_OK) {
        if (pg != NULL) PQclear(pg);
        prospecta_pg_pool_release(pool, conn);
        prospecta_http_res_set_error(res, 500, "failed to read bank");
        return;
    }
    if (PQntuples(pg) == 0) {
        PQclear(pg);
        prospecta_pg_pool_release(pool, conn);
        char errbuf[160];
        snprintf(errbuf, sizeof(errbuf), "no such bank: %.128s", bank_id);
        prospecta_http_res_set_error(res, 404, errbuf);
        return;
    }
    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"bank\":");
    append_bank_row_json(&sb, pg, 0);
    jmin_sb_append_char(&sb, '}');
    PQclear(pg);
    prospecta_pg_pool_release(pool, conn);

    if (sb.oom) {
        jmin_sb_free(&sb);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

/* Validate `cfg_json` against `profile` via Lean ProfilePolicy.
 * On success, returns a newly allocated normalized JSON string (caller frees via free()).
 * On failure, returns NULL and writes a message to `errbuf`.
 */
static char *validate_profile_cfg_via_core(
    const char *cfg_json,
    const char *profile,
    char *errbuf,
    size_t errcap
) {
    if (prospecta_core_init() != 0) {
        snprintf(errbuf, errcap, "core runtime initialization failed");
        return NULL;
    }
    jmin_sb_t prof_sb;
    jmin_sb_init(&prof_sb);
    jmin_sb_append_json_str_or_null(&prof_sb, profile);
    if (prof_sb.oom) {
        jmin_sb_free(&prof_sb);
        snprintf(errbuf, errcap, "out of memory");
        return NULL;
    }
    char *lean_out = prospecta_validate_profile_config(cfg_json, prof_sb.data);
    jmin_sb_free(&prof_sb);
    if (lean_out == NULL) {
        snprintf(errbuf, errcap, "profile_config validation failed");
        return NULL;
    }
    jmin_val_t *dom = jmin_parse_cstr(lean_out, NULL);
    prospecta_core_free(lean_out);
    if (dom == NULL || jmin_type(dom) != JMIN_OBJ) {
        jmin_free(dom);
        snprintf(errbuf, errcap, "invalid profile_config response");
        return NULL;
    }
    bool ok = jmin_obj_get_bool(dom, "ok", false);
    if (!ok) {
        const char *msg = jmin_obj_get_str(dom, "error", "invalid profile_config");
        snprintf(errbuf, errcap, "%s", msg);
        jmin_free(dom);
        return NULL;
    }
    const jmin_val_t *cfg_val = jmin_obj_get(dom, "config");
    char *normalized = cfg_val != NULL ? jmin_serialize(cfg_val) : NULL;
    jmin_free(dom);
    if (normalized == NULL) {
        snprintf(errbuf, errcap, "out of memory");
        return NULL;
    }
    return normalized;
}

static bool exec_cmd_ok(PGconn *conn, const char *sql) {
    PGresult *r = PQexec(conn, sql);
    if (r == NULL) {
        return false;
    }
    ExecStatusType st = PQresultStatus(r);
    PQclear(r);
    return st == PGRES_COMMAND_OK || st == PGRES_TUPLES_OK;
}

bool prospecta_create_bank_indexes(PGconn *conn, const char *bank, int64_t dim) {
    if (dim <= 0) return false;
    const char *stems[] = {"embedding", "body_tsv", "exact_tsv"};
    for (size_t i = 0; i < sizeof(stems) / sizeof(stems[0]); ++i) {
        char *sql = bank_index_render(conn, bank, stems[i], (uint64_t)dim);
        bool ok = sql && exec_cmd_ok(conn, sql);
        prospecta_core_free(sql);
        if (!ok) return false;
    }
    return true;
}

/* =========================================================================
 * GET /banks
 * ========================================================================= */

void prospecta_ep_handle_banks_list(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    (void)req;
    const prospecta_ep_retain_banks_ctx_t *ctx = (const prospecta_ep_retain_banks_ctx_t *)user_data;
    if (ctx == NULL || ctx->pool == NULL) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || conn == NULL) {
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }

    PGresult *pg = PQexec(
        conn,
        "SELECT bank_id, embedding_dim, embedding_model_id, mission, retain_mission, "
        "to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"'), "
        "to_char(updated_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"+00:00\"'), "
        "COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') "
        "FROM banks ORDER BY bank_id"
    );
    if (pg == NULL || PQresultStatus(pg) != PGRES_TUPLES_OK) {
        if (pg != NULL) PQclear(pg);
        prospecta_pg_pool_release(ctx->pool, conn);
        prospecta_http_res_set_error(res, 500, "failed to list banks");
        return;
    }

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"banks\":[");
    int nrows = PQntuples(pg);
    for (int i = 0; i < nrows; i++) {
        if (i > 0) jmin_sb_append_char(&sb, ',');
        append_bank_row_json(&sb, pg, i);
    }
    jmin_sb_append(&sb, "]}");
    PQclear(pg);
    prospecta_pg_pool_release(ctx->pool, conn);

    if (sb.oom) {
        jmin_sb_free(&sb);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

/* =========================================================================
 * POST /banks
 * ========================================================================= */

void prospecta_ep_handle_banks_create(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    const prospecta_ep_retain_banks_ctx_t *ctx = (const prospecta_ep_retain_banks_ctx_t *)user_data;
    if (ctx == NULL || ctx->pool == NULL) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }

    jmin_err_t jerr;
    jmin_val_t *body = jmin_parse(req->body ? req->body : "", req->body_len, &jerr);
    if (body == NULL || jmin_type(body) != JMIN_OBJ) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "request body must be a JSON object");
        return;
    }

    const jmin_val_t *v_bank = jmin_obj_get(body, "bank_id");
    const char *bank_id = jmin_as_str(v_bank, NULL);
    if (bank_id == NULL || bank_id[0] == '\0') {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "bank_id is required");
        return;
    }
    if (!prospecta_source_is_valid_bank_id(bank_id)) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "Invalid bank_id");
        return;
    }

    const char *profile = "task_domain";
    const jmin_val_t *v_prof = jmin_obj_get(body, "profile");
    if (v_prof != NULL) {
        profile = jmin_as_str(v_prof, NULL);
        if (profile == NULL) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "profile must be a string");
            return;
        }
        if (!check_bank_profile(profile)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "Invalid bank profile");
            return;
        }
    }

    char *validated_cfg = NULL;
    const jmin_val_t *v_cfg = jmin_obj_get(body, "profile_config");
    if (v_cfg != NULL && !jmin_is_null(v_cfg)) {
        if (jmin_type(v_cfg) != JMIN_OBJ) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "profile_config must be a JSON object");
            return;
        }
        char *raw_cfg = jmin_serialize(v_cfg);
        if (raw_cfg == NULL) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 500, "out of memory");
            return;
        }
        char errbuf[256];
        validated_cfg = validate_profile_cfg_via_core(raw_cfg, profile, errbuf, sizeof(errbuf));
        free(raw_cfg);
        if (validated_cfg == NULL) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, errbuf);
            return;
        }
    }

    const char *opt_fields[3] = {"embedding_model_id", "mission", "retain_mission"};
    const char *opt_vals[3] = {NULL, NULL, NULL};
    for (size_t i = 0; i < 3u; i++) {
        const jmin_val_t *vf = jmin_obj_get(body, opt_fields[i]);
        if (vf != NULL && !jmin_is_null(vf)) {
            opt_vals[i] = jmin_as_str(vf, NULL);
            if (opt_vals[i] == NULL) {
                char errbuf[96];
                snprintf(errbuf, sizeof(errbuf), "%s must be a string", opt_fields[i]);
                free(validated_cfg);
                jmin_free(body);
                prospecta_http_res_set_error(res, 400, errbuf);
                return;
            }
        }
    }

    int64_t dim = 0;
    const jmin_val_t *v_dim = jmin_obj_get(body, "embedding_dim");
    if (v_dim == NULL || jmin_is_null(v_dim)) {
        if (ctx->default_embedding_dim > 0u) {
            dim = (int64_t)ctx->default_embedding_dim;
        } else if (ctx->embed_client != NULL) {
            const char *probe = "dimension probe";
            prospecta_embed_result_t eres;
            prospecta_embed_status_t est = prospecta_embed_texts(ctx->embed_client, &probe, 1u, &eres);
            if (est != PROSPECTA_EMBED_OK || eres.dims == 0u || eres.dims > (size_t)INT32_MAX) {
                prospecta_embed_result_free(&eres);
                free(validated_cfg);
                jmin_free(body);
                prospecta_http_res_set_error(res, 503, "no embedder available to determine embedding_dim");
                return;
            }
            dim = (int64_t)eres.dims;
            prospecta_embed_result_free(&eres);
        } else {
            free(validated_cfg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 503, "no embedder available to determine embedding_dim");
            return;
        }
    } else {
        if (!jmin_as_strict_i64(v_dim, &dim) || dim <= 0 || dim > INT32_MAX) {
            free(validated_cfg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "embedding_dim must be a positive integer");
            return;
        }
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || conn == NULL) {
        free(validated_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }

    const char *chk_params[1] = {bank_id};
    PGresult *chk = PQexecParams(
        conn, "SELECT embedding_dim FROM banks WHERE bank_id = $1",
        1, NULL, chk_params, NULL, NULL, 0
    );
    if (chk == NULL || PQresultStatus(chk) != PGRES_TUPLES_OK) {
        if (chk != NULL) PQclear(chk);
        prospecta_pg_pool_release(ctx->pool, conn);
        free(validated_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to check bank");
        return;
    }

    if (PQntuples(chk) > 0) {
        int64_t existing_dim = strtoll(PQgetvalue(chk, 0, 0), NULL, 10);
        PQclear(chk);
        if (existing_dim != dim) {
            char errbuf[256];
            snprintf(
                errbuf, sizeof(errbuf),
                "Bank '%s' exists with embedding_dim=%" PRId64 ", refusing to recreate with embedding_dim=%" PRId64,
                bank_id, existing_dim, dim
            );
            prospecta_pg_pool_release(ctx->pool, conn);
            free(validated_cfg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 409, errbuf);
            return;
        }
        send_bank_by_id(conn, ctx->pool, bank_id, res);
        free(validated_cfg);
        jmin_free(body);
        return;
    }
    PQclear(chk);

    char dim_buf[32];
    snprintf(dim_buf, sizeof(dim_buf), "%" PRId64, dim);
    static const char *const def_channel_cfg =
        "[{\"name\":\"hybrid_chunk\",\"enabled\":true,\"weight\":1,\"params\":{}}]";
    static const char *const def_recall_cfg =
        "{\"rerank\":{\"enabled\":true,\"stage\":\"cross_encoder\"}}";

    const char *ins_params[9] = {
        bank_id,
        dim_buf,
        opt_vals[0],
        opt_vals[1],
        opt_vals[2],
        def_channel_cfg,
        def_recall_cfg,
        profile,
        validated_cfg != NULL ? validated_cfg : "{}"
    };
    PGresult *ins = PQexecParams(
        conn,
        "INSERT INTO banks (bank_id, embedding_dim, embedding_model_id, mission, retain_mission, "
        "channel_config, recall_config, profile, profile_config) "
        "VALUES ($1, $2::int, $3, $4, $5, $6::jsonb, $7::jsonb, $8, $9::jsonb) "
        "ON CONFLICT (bank_id) DO NOTHING RETURNING bank_id, embedding_dim",
        9, NULL, ins_params, NULL, NULL, 0
    );
    if (ins == NULL || PQresultStatus(ins) != PGRES_TUPLES_OK) {
        if (ins != NULL) PQclear(ins);
        prospecta_pg_pool_release(ctx->pool, conn);
        free(validated_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to create bank");
        return;
    }
    bool inserted = PQntuples(ins) > 0;
    PQclear(ins);

    if (!inserted) {
        PGresult *rechk = PQexecParams(
            conn, "SELECT embedding_dim FROM banks WHERE bank_id = $1",
            1, NULL, chk_params, NULL, NULL, 0
        );
        if (rechk == NULL || PQresultStatus(rechk) != PGRES_TUPLES_OK || PQntuples(rechk) == 0) {
            if (rechk != NULL) PQclear(rechk);
            prospecta_pg_pool_release(ctx->pool, conn);
            free(validated_cfg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 500, "failed to verify bank");
            return;
        }
        int64_t existing_dim = strtoll(PQgetvalue(rechk, 0, 0), NULL, 10);
        PQclear(rechk);
        if (existing_dim != dim) {
            char errbuf[256];
            snprintf(
                errbuf, sizeof(errbuf),
                "Bank '%s' exists with embedding_dim=%" PRId64 ", refusing to recreate with embedding_dim=%" PRId64,
                bank_id, existing_dim, dim
            );
            prospecta_pg_pool_release(ctx->pool, conn);
            free(validated_cfg);
            jmin_free(body);
            prospecta_http_res_set_error(res, 409, errbuf);
            return;
        }
    } else if (!prospecta_create_bank_indexes(conn, bank_id, dim)) {
        prospecta_pg_pool_release(ctx->pool, conn);
        free(validated_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to create bank indexes");
        return;
    }

    send_bank_by_id(conn, ctx->pool, bank_id, res);
    free(validated_cfg);
    jmin_free(body);
}

/* =========================================================================
 * GET /banks/profile?bank=
 * ========================================================================= */

void prospecta_ep_handle_bank_profile_get(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    const prospecta_ep_retain_banks_ctx_t *ctx = (const prospecta_ep_retain_banks_ctx_t *)user_data;
    if (ctx == NULL || ctx->pool == NULL) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }

    char bank_buf[512];
    const char *target_bank = ctx_default_bank(ctx);
    if (req->query != NULL && prospecta_http_query_param(req->query, "bank", bank_buf, sizeof(bank_buf))) {
        if (bank_buf[0] == '\0') {
            prospecta_http_res_set_error(res, 400, "bank must be a non-empty string");
            return;
        }
        if (!prospecta_source_is_valid_bank_id(bank_buf)) {
            prospecta_http_res_set_error(res, 400, "Invalid bank_id");
            return;
        }
        target_bank = bank_buf;
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || conn == NULL) {
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }

    const char *params[1] = {target_bank};
    PGresult *pg = PQexecParams(
        conn,
        "SELECT bank_id, COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') "
        "FROM banks WHERE bank_id = $1",
        1, NULL, params, NULL, NULL, 0
    );
    if (pg == NULL || PQresultStatus(pg) != PGRES_TUPLES_OK) {
        if (pg != NULL) PQclear(pg);
        prospecta_pg_pool_release(ctx->pool, conn);
        prospecta_http_res_set_error(res, 500, "failed to read bank profile");
        return;
    }
    if (PQntuples(pg) == 0) {
        PQclear(pg);
        prospecta_pg_pool_release(ctx->pool, conn);
        char errbuf[160];
        snprintf(errbuf, sizeof(errbuf), "no such bank: %.128s", target_bank);
        prospecta_http_res_set_error(res, 404, errbuf);
        return;
    }

    const char *found_id = PQgetvalue(pg, 0, 0);
    const char *profile = PQgetvalue(pg, 0, 1);
    const char *stored_cfg = PQgetisnull(pg, 0, 2) ? "{}" : PQgetvalue(pg, 0, 2);
    if (stored_cfg[0] == '\0') {
        stored_cfg = "{}";
    }

    char *eff_raw = prospecta_effective_profile_config(profile, stored_cfg);
    jmin_val_t *eff_dom = eff_raw != NULL ? jmin_parse_cstr(eff_raw, NULL) : NULL;
    prospecta_core_free(eff_raw);

    const jmin_val_t *eff_obj = eff_dom != NULL ? jmin_obj_get(eff_dom, "effective") : NULL;
    char *eff_json = eff_obj != NULL ? jmin_serialize(eff_obj) : NULL;
    jmin_free(eff_dom);

    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"bank_id\":");
    jmin_sb_append_json_str(&sb, found_id);
    jmin_sb_append(&sb, ",\"profile\":");
    jmin_sb_append_json_str(&sb, profile);
    jmin_sb_append(&sb, ",\"profile_config\":");
    jmin_sb_append(&sb, stored_cfg);
    jmin_sb_append(&sb, ",\"effective_profile_config\":");
    jmin_sb_append(&sb, eff_json != NULL ? eff_json : "{}");
    jmin_sb_append_char(&sb, '}');

    free(eff_json);
    PQclear(pg);
    prospecta_pg_pool_release(ctx->pool, conn);

    if (sb.oom) {
        jmin_sb_free(&sb);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

/* =========================================================================
 * POST /banks/profile
 * ========================================================================= */

static bool json_vals_equal(const jmin_val_t *a, const jmin_val_t *b) {
    if (a == NULL && b == NULL) return true;
    if (a == NULL || b == NULL) return false;
    if (jmin_type(a) != jmin_type(b)) return false;
    if (jmin_is_null(a)) return true;
    if (jmin_type(a) == JMIN_STR) {
        size_t la = 0, lb = 0;
        const char *sa = jmin_as_str(a, &la);
        const char *sb = jmin_as_str(b, &lb);
        return la == lb && memcmp(sa, sb, la) == 0;
    }
    char *ja = jmin_serialize(a);
    char *jb = jmin_serialize(b);
    bool eq = (ja != NULL && jb != NULL && strcmp(ja, jb) == 0);
    free(ja);
    free(jb);
    return eq;
}

void prospecta_ep_handle_bank_profile_set(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    const prospecta_ep_retain_banks_ctx_t *ctx = (const prospecta_ep_retain_banks_ctx_t *)user_data;
    if (ctx == NULL || ctx->pool == NULL) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }

    jmin_err_t jerr;
    jmin_val_t *body = jmin_parse(req->body ? req->body : "", req->body_len, &jerr);
    if (body == NULL || jmin_type(body) != JMIN_OBJ) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "request body must be a JSON object");
        return;
    }

    const jmin_val_t *v_bid = jmin_obj_get(body, "bank_id");
    const jmin_val_t *v_bank = jmin_obj_get(body, "bank");
    if (v_bid != NULL && v_bank != NULL && !json_vals_equal(v_bid, v_bank)) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "bank and bank_id cannot differ");
        return;
    }

    const jmin_val_t *raw_bank = v_bid != NULL ? v_bid : v_bank;
    const char *bank_id = ctx_default_bank(ctx);
    if (raw_bank != NULL && !jmin_is_null(raw_bank)) {
        const char *s = jmin_as_str(raw_bank, NULL);
        if (s == NULL || s[0] == '\0') {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "bank must be a non-empty string");
            return;
        }
        if (!prospecta_source_is_valid_bank_id(s)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "Invalid bank_id");
            return;
        }
        bank_id = s;
    }

    const jmin_val_t *v_prof = jmin_obj_get(body, "profile");
    const jmin_val_t *v_cfg = jmin_obj_get(body, "profile_config");
    bool has_profile = (v_prof != NULL && !jmin_is_null(v_prof));
    bool has_config = (v_cfg != NULL && !jmin_is_null(v_cfg));
    if (!has_profile && !has_config) {
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, "profile or profile_config is required");
        return;
    }

    const char *new_profile = NULL;
    if (has_profile) {
        new_profile = jmin_as_str(v_prof, NULL);
        if (new_profile == NULL) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "profile must be a string");
            return;
        }
        if (!check_bank_profile(new_profile)) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "Invalid bank profile");
            return;
        }
    }

    char *raw_cfg = NULL;
    if (has_config) {
        if (jmin_type(v_cfg) != JMIN_OBJ) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 400, "profile_config must be a JSON object");
            return;
        }
        raw_cfg = jmin_serialize(v_cfg);
        if (raw_cfg == NULL) {
            jmin_free(body);
            prospecta_http_res_set_error(res, 500, "out of memory");
            return;
        }
    }

    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(ctx->pool, &conn) != PROSPECTA_PG_POOL_OK || conn == NULL) {
        free(raw_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 503, "database busy, try again");
        return;
    }

    if (!exec_cmd_ok(conn, "BEGIN")) {
        prospecta_pg_pool_discard(ctx->pool, conn);
        free(raw_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to begin transaction");
        return;
    }

    const char *sel_params[1] = {bank_id};
    PGresult *sel = PQexecParams(
        conn,
        "SELECT COALESCE(profile, 'task_domain'), COALESCE(profile_config::text, '{}') "
        "FROM banks WHERE bank_id = $1",
        1, NULL, sel_params, NULL, NULL, 0
    );
    if (sel == NULL || PQresultStatus(sel) != PGRES_TUPLES_OK) {
        if (sel != NULL) PQclear(sel);
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_release(ctx->pool, conn);
        free(raw_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to read bank");
        return;
    }
    if (PQntuples(sel) == 0) {
        PQclear(sel);
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_release(ctx->pool, conn);
        char errbuf[160];
        snprintf(errbuf, sizeof(errbuf), "no such bank: %.128s", bank_id);
        free(raw_cfg);
        jmin_free(body);
        prospecta_http_res_set_error(res, 404, errbuf);
        return;
    }

    const char *eff_profile = has_profile ? new_profile : PQgetvalue(sel, 0, 0);
    const char *existing_cfg = PQgetisnull(sel, 0, 1) ? "{}" : PQgetvalue(sel, 0, 1);
    const char *cfg_to_validate = has_config ? raw_cfg : (existing_cfg[0] != '\0' ? existing_cfg : "{}");

    char errbuf[256];
    char *validated_cfg = validate_profile_cfg_via_core(cfg_to_validate, eff_profile, errbuf, sizeof(errbuf));
    PQclear(sel);
    free(raw_cfg);
    if (validated_cfg == NULL) {
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_release(ctx->pool, conn);
        jmin_free(body);
        prospecta_http_res_set_error(res, 400, errbuf);
        return;
    }

    PGresult *upd = NULL;
    if (has_profile) {
        const char *upd_params[3] = {new_profile, validated_cfg, bank_id};
        upd = PQexecParams(
            conn,
            "UPDATE banks SET profile = $1, profile_config = $2::jsonb, updated_at = now() "
            "WHERE bank_id = $3",
            3, NULL, upd_params, NULL, NULL, 0
        );
    } else {
        const char *upd_params[2] = {validated_cfg, bank_id};
        upd = PQexecParams(
            conn,
            "UPDATE banks SET profile_config = $1::jsonb, updated_at = now() "
            "WHERE bank_id = $2",
            2, NULL, upd_params, NULL, NULL, 0
        );
    }
    free(validated_cfg);

    if (upd == NULL || PQresultStatus(upd) != PGRES_COMMAND_OK) {
        if (upd != NULL) PQclear(upd);
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_release(ctx->pool, conn);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to update bank profile");
        return;
    }
    const char *tuples = PQcmdTuples(upd);
    bool updated_any = (tuples != NULL && tuples[0] != '\0' && strcmp(tuples, "0") != 0);
    PQclear(upd);

    if (!updated_any) {
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_release(ctx->pool, conn);
        snprintf(errbuf, sizeof(errbuf), "no such bank: %.128s", bank_id);
        jmin_free(body);
        prospecta_http_res_set_error(res, 404, errbuf);
        return;
    }

    if (!exec_cmd_ok(conn, "COMMIT")) {
        exec_cmd_ok(conn, "ROLLBACK");
        prospecta_pg_pool_release(ctx->pool, conn);
        jmin_free(body);
        prospecta_http_res_set_error(res, 500, "failed to commit bank profile update");
        return;
    }

    send_bank_by_id(conn, ctx->pool, bank_id, res);
    jmin_free(body);
}
