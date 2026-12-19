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

#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define DEFAULT_BANK_ID "prospecta"
#define DEFAULT_SERVICE_URL "http://127.0.0.1:8080"

typedef struct cli_globals {
    const char *database_url;
    const char *schema;
    const char *bank_id;
    const char *service_url;
    const char *service_token;
} cli_globals_t;

static void print_usage(FILE *out) {
    fprintf(
        out,
        "Usage: prospecta-cli [global-options] <command> [options]\n"
        "\n"
        "Global options:\n"
        "  --help, -h             Show this help message and exit\n"
        "  --version, -V          Print version and ABI info and exit\n"
        "  --check-core           Initialize Lean 4.36 core and print ping status\n"
        "  --database-url URL     Postgres connection URL (default: $DATABASE_URL)\n"
        "  --schema NAME          Shared-database Postgres schema (default: $PROSPECTA_SCHEMA)\n"
        "  --bank ID              Bank id (default: $PROSPECTA_BANK or 'prospecta')\n"
        "  --service-url URL      prospecta-serve base URL (default: $PROSPECTA_SERVICE_URL or http://127.0.0.1:8080)\n"
        "  --token TOKEN          Service Bearer token (default: $PROSPECTA_SERVICE_TOKEN)\n"
        "\n"
        "Commands:\n"
        "  health                 Check database + embedder; non-zero if down\n"
        "  sync-docs              Sync a local tree to versioned documents\n"
        "  import hindsight       Import from a read-only PostgreSQL snapshot\n"
        "  eval QUESTIONS.md      Measure retrieval on a local question panel\n"
        "  sweep                  Refresh local Markdown once or on a schedule\n"
        "  index                  Index local Markdown snapshots\n"
        "  init                   Migrate and initialize a bank; --compose starts local Postgres\n"
        "  backup FILE            Create a new private whole-database SQL dump\n"
        "  restore FILE           Replay a trusted SQL dump into an empty database\n"
        "  migrate-bank           Re-embed notes into a distinct target bank\n"
        "  migrate                Apply pending database migrations locally\n"
        "  create-bank            Create a bank with given embedding dimensionality\n"
        "  set-profile            Update a bank's profile and/or profile_config\n"
        "  retain                 Write a note (chunks, no model call)\n"
        "  search                 Search: Stage 1 (hybrid_chunk) + Stage 2\n"
        "  dream                  Offline dreaming/consolidation pass (dry-run by default)\n"
        "  feedback               Record a document feedback signal\n"
        "  stats                  Show counters / accounting / banks across substrate\n"
        "  config                 Print loaded configuration (redacted)\n"
    );
}

static const char *nonempty_or_null(const char *s) {
    return (s != nullptr && s[0] != '\0') ? s : nullptr;
}

static bool init_core_or_die(void) {
    if (prospecta_core_init() != 0) {
        fprintf(stderr, "error: failed to initialize Lean 4.36 core\n");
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
    if (c == nullptr) {
        fprintf(stderr, "error: failed to initialize HTTP client for %s\n", g->service_url);
    }
    return c;
}

static bool parse_global_opt(
    int argc,
    char **argv,
    int *idx,
    cli_globals_t *g,
    bool *handled_exit,
    int *exit_code
) {
    const char *arg = argv[*idx];
    if (strcmp(arg, "--help") == 0 || strcmp(arg, "-h") == 0) {
        print_usage(stdout);
        *handled_exit = true;
        *exit_code = 0;
        return true;
    }
    if (strcmp(arg, "--version") == 0 || strcmp(arg, "-V") == 0) {
        int32_t ping = prospecta_core_ping();
        printf(
            "prospecta-cli %s (abi=%u, lean_ping=%d)\n",
            prospecta_core_version(),
            prospecta_core_abi_version(),
            ping
        );
        *handled_exit = true;
        *exit_code = (ping == 42) ? 0 : 1;
        return true;
    }
    if (strcmp(arg, "--check-core") == 0) {
        int32_t ping = prospecta_core_ping();
        if (ping != 42) {
            fprintf(stderr, "prospecta-cli: Lean core ping failed (%d)\n", ping);
            *handled_exit = true;
            *exit_code = 1;
            return true;
        }
        printf("ok abi=%u version=%s ping=%d\n",
               prospecta_core_abi_version(),
               prospecta_core_version(),
               ping);
        *handled_exit = true;
        *exit_code = 0;
        return true;
    }

    const char *val = nullptr;
    if (strcmp(arg, "--database-url") == 0) {
        if (*idx + 1 >= argc) {
            fprintf(stderr, "error: --database-url requires a value\n");
            *handled_exit = true;
            *exit_code = 2;
            return true;
        }
        g->database_url = argv[++(*idx)];
        return true;
    }
    if (strncmp(arg, "--database-url=", 15) == 0) {
        g->database_url = arg + 15;
        return true;
    }
    if (strcmp(arg, "--schema") == 0) {
        if (*idx + 1 >= argc) {
            fprintf(stderr, "error: --schema requires a value\n");
            *handled_exit = true;
            *exit_code = 2;
            return true;
        }
        g->schema = argv[++(*idx)];
        return true;
    }
    if (strncmp(arg, "--schema=", 9) == 0) {
        g->schema = arg + 9;
        return true;
    }
    if (strcmp(arg, "--bank") == 0) {
        if (*idx + 1 >= argc) {
            fprintf(stderr, "error: --bank requires a value\n");
            *handled_exit = true;
            *exit_code = 2;
            return true;
        }
        g->bank_id = argv[++(*idx)];
        return true;
    }
    if (strncmp(arg, "--bank=", 7) == 0) {
        g->bank_id = arg + 7;
        return true;
    }
    if (strcmp(arg, "--service-url") == 0) {
        if (*idx + 1 >= argc) {
            fprintf(stderr, "error: --service-url requires a value\n");
            *handled_exit = true;
            *exit_code = 2;
            return true;
        }
        g->service_url = argv[++(*idx)];
        return true;
    }
    if (strncmp(arg, "--service-url=", 14) == 0) {
        g->service_url = arg + 14;
        return true;
    }
    if (strcmp(arg, "--token") == 0) {
        if (*idx + 1 >= argc) {
            fprintf(stderr, "error: --token requires a value\n");
            *handled_exit = true;
            *exit_code = 2;
            return true;
        }
        g->service_token = argv[++(*idx)];
        return true;
    }
    if (strncmp(arg, "--token=", 8) == 0) {
        g->service_token = arg + 8;
        return true;
    }
    (void)val;
    return false;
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

static int local_cli(const cli_globals_t *g, int argc, char **argv) {
    if (!init_core_or_die()) return 2;
    lean_object *init = initialize_ProspectaSpec_ProspectaCli(1);
    bool ok = lean_io_result_is_ok(init);
    lean_dec(init);
    if (!ok) return 2;
    local_client_t c = {.globals = g};
    lean_object *args = lean_mk_empty_array_with_capacity(lean_box(argc));
    for (int i = 0; i < argc; ++i) args = lean_array_push(args, lean_mk_string(argv[i]));
    /* Pass secrets only as presence bits except for the local config renderer. */
    const char *settings[] = {
        g->database_url ? (!strcmp(argv[0], "config") ? g->database_url : "set") : "",
        g->schema ? g->schema : "", g->service_url, g->service_token ? "set" : ""};
    lean_object *env = lean_mk_empty_array_with_capacity(lean_box(4));
    for (int i = 0; i < 4; ++i) env = lean_array_push(env, lean_mk_string(settings[i]));
    if (!strcmp(argv[0], "backup") || !strcmp(argv[0], "restore"))
        env = prospecta_cli_pg_env(env, g->database_url);
    lean_object *res = prospecta_cli_run((size_t)&c, lean_mk_string(g->bank_id), args, env);
    int code = lean_io_result_is_ok(res) ? (int)lean_unbox_uint32(lean_io_result_get_value(res)) : 2;
    lean_dec(res);
    if (c.input) PQfinish(c.input);
    prospecta_embed_client_destroy(c.engine.embed);
    if (c.engine.pool) prospecta_pg_pool_destroy(c.engine.pool);
    return code;
}

int main(int argc, char **argv) {
    cli_globals_t globals = {
        .database_url = nonempty_or_null(getenv("DATABASE_URL")),
        .schema = nonempty_or_null(getenv("PROSPECTA_SCHEMA")),
        .bank_id = nonempty_or_null(getenv("PROSPECTA_BANK")),
        .service_url = prospecta_cli_env_or_default("PROSPECTA_SERVICE_URL", DEFAULT_SERVICE_URL),
        .service_token = nonempty_or_null(getenv("PROSPECTA_SERVICE_TOKEN")),
    };

    int cmd_idx = 1;
    while (cmd_idx < argc && argv[cmd_idx][0] == '-') {
        if (strcmp(argv[cmd_idx], "--") == 0) {
            cmd_idx++;
            break;
        }
        bool handled_exit = false;
        int exit_code = 0;
        if (parse_global_opt(argc, argv, &cmd_idx, &globals, &handled_exit, &exit_code)) {
            if (handled_exit) {
                return exit_code;
            }
            cmd_idx++;
            continue;
        }
        fprintf(stderr, "prospecta-cli: unknown option: %s\n", argv[cmd_idx]);
        return 2;
    }

    if (cmd_idx >= argc) {
        print_usage(stderr);
        return 2;
    }

    const char *cmd = argv[cmd_idx];
    if (!globals.bank_id) globals.bank_id = !strcmp(cmd, "init") ? "default" : DEFAULT_BANK_ID;

    if (!strcmp(cmd, "migrate-bank") || !strcmp(cmd, "import") || !strcmp(cmd, "eval") || !strcmp(cmd, "init") || !strcmp(cmd, "migrate") || !strcmp(cmd, "backup") || !strcmp(cmd, "restore") ||
        !strcmp(cmd, "health") || !strcmp(cmd, "config") || !strcmp(cmd, "retain") ||
        !strcmp(cmd, "search") || !strcmp(cmd, "dream") || !strcmp(cmd, "sweep") || !strcmp(cmd, "sync-docs") || !strcmp(cmd, "index") || !strcmp(cmd, "create-bank") ||
        !strcmp(cmd, "set-profile") || !strcmp(cmd, "stats") || !strcmp(cmd, "feedback")) {
        return local_cli(&globals, argc - cmd_idx, argv + cmd_idx);
    }
    fprintf(stderr, "prospecta-cli: unknown command: %s\n", cmd);
    return 2;
}
