#define _POSIX_C_SOURCE 200809L

#include "cli_http.h"
#include "engine.h"
#include "pg_pool.h"
#include "pg_session.h"
#include <lean/lean.h>
#include "cli_exports.h"
#include "cli_migrate.h"
#include "pg_migrate.h"
#include "json_min.h"
#include "prospecta_core.h"

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct cli_globals {
    const char *database_url;
    const char *schema;
    const char *bank_id;
    const char *service_url;
    const char *service_token;
} cli_globals_t;

static bool init_core_or_die(void) {
    if (prospecta_core_init() != 0) {
        return false;
    }
    return true;
}

static prospecta_cli_http_client_t *make_http_client(const cli_globals_t *g) {
    prospecta_cli_http_config_t cfg = {
        .base_url = g->service_url,
        .bearer_token = g->service_token,
        .timeout_ms = 30000u,
        .connect_timeout_ms = 10000u,
    };
    prospecta_cli_http_client_t *c = prospecta_cli_http_client_create(&cfg);
    return c;
}

/* Lean chooses a command or a service path, never both. No transport fallback. */
typedef struct { engine_host_t engine; const cli_globals_t *globals; PGconn *input; } local_client_t;

static lean_object *receipt(int code, const char *body) {
    lean_object *pair = lean_alloc_ctor(0, 2, 0);
    lean_ctor_set(pair, 0, lean_box(code));
    lean_ctor_set(pair, 1, lean_mk_string(body ? body : ""));
    return lean_io_result_mk_ok(pair);
}

lean_object *prospecta_cli_invoke(size_t handle, lean_object *op, lean_object *body) {
    local_client_t *c = (local_client_t *)handle;
    const char *target = lean_string_cstr(op), *payload = lean_string_cstr(body);
    if (!strcmp(target, "input.open")) {
        if (c->input) return receipt(409, "input already configured");
        c->input = connect_with_timeout(payload, NULL, 0, 10000u, NULL);
        return receipt(c->input ? 200 : 503, "");
    }
    if (!strcmp(target, "schema.migrate") || !strcmp(target, "schema.migrate-only")) {
        prospecta_pg_migrate_config_t cfg = {.conninfo = c->globals->database_url,
            .schema = c->globals->schema, .migrations_dir = payload,
            .skip_post_commit = !strcmp(target, "schema.migrate-only")};
        prospecta_pg_migrate_result_t report;
        char *json = NULL;
        prospecta_pg_migrate_status_t st = prospecta_pg_migrate_report(&cfg, &report, &json);
        lean_object *result = receipt(st == PROSPECTA_PG_MIGRATE_OK ? 200 : 500,
                                      json ? json : prospecta_pg_migrate_status_str(st));
        free(json);
        prospecta_pg_migrate_result_free(&report);
        return result;
    }
    if (*target == '/') {
        prospecta_cli_http_client_t *client = make_http_client(c->globals);
        if (!client) return receipt(0, "HTTP unavailable");
        prospecta_cli_http_response_t res;
        if (*payload) prospecta_cli_http_post_json(client, target, payload, &res);
        else prospecta_cli_http_get(client, target, &res);
        lean_object *result = receipt((int)res.http_status, res.status == PROSPECTA_CLI_HTTP_OK
                                      ? res.body : prospecta_cli_http_error_detail(&res));
        prospecta_cli_http_response_free(&res);
        prospecta_cli_http_client_destroy(client);
        return result;
    }
    if (!c->engine.pool) {
        prospecta_pg_pool_config_t pg = {.conninfo = c->globals->database_url, .schema = c->globals->schema, .max_size = 1};
        if (prospecta_pg_pool_create(&pg, &c->engine.pool) != PROSPECTA_PG_POOL_OK)
            return receipt(0, "invalid database configuration");
        if (!prospecta_embed_from_env(&c->engine.embed)) return receipt(0, "invalid embedding configuration");
    }
    char *reply = NULL;
    int code = prospecta_engine_run_input(&c->engine, c->input, target, c->globals->bank_id,
        payload, lean_string_size(body) - 1, &reply);
    lean_object *result = receipt(code, reply);
    free(reply);
    return result;
}

    if (!init_core_or_die()) return 2;
    lean_object *init = initialize_ProspectaSpec_ProspectaCli(1);
    bool ok = lean_io_result_is_ok(init);
    lean_dec(init);
    if (!ok) return 2;
    local_client_t c = {.globals = g};
    lean_object *args = lean_mk_empty_array_with_capacity(lean_box(argc));
    for (int i = 0; i < argc; ++i) args = lean_array_push(args, lean_mk_string(argv[i]));
    lean_object *res = prospecta_cli_run((size_t)&c, lean_mk_string(g->bank_id), args, env);
    int code = lean_io_result_is_ok(res) ? (int)lean_unbox_uint32(lean_io_result_get_value(res)) : 2;
    lean_dec(res);
    if (c.input) PQfinish(c.input);
    prospecta_embed_client_destroy(c.engine.embed);
    if (c.engine.pool) prospecta_pg_pool_destroy(c.engine.pool);
    return code;
}

int main(int argc, char **argv) {
}
