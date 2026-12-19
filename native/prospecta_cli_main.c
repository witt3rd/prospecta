#define _POSIX_C_SOURCE 200809L

#include "cli_http.h"
#include "engine.h"
#include "pg_pool.h"
#include <lean/lean.h>
#include "cli_exports.h"
#include "cli_migrate.h"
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
        "  index                  Index local Markdown snapshots\n"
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

static bool require_next_arg(int argc, char **argv, int *idx, const char *flag, const char **out) {
    size_t flen = strlen(flag);
    const char *arg = argv[*idx];
    if (strcmp(arg, flag) == 0) {
        if (*idx + 1 >= argc) {
            fprintf(stderr, "error: %s requires a value\n", flag);
            return false;
        }
        *out = argv[++(*idx)];
        return true;
    }
    if (strncmp(arg, flag, flen) == 0 && arg[flen] == '=') {
        *out = arg + flen + 1u;
        return true;
    }
    return false;
}

static bool is_flag(const char *arg, const char *flag) {
    size_t flen = strlen(flag);
    return strcmp(arg, flag) == 0 || (strncmp(arg, flag, flen) == 0 && arg[flen] == '=');
}

/* =========================================================================
 * Subcommand: migrate
 * ========================================================================= */

static int cmd_migrate(const cli_globals_t *g, int argc, char **argv) {
    const char *migrations_dir = nullptr;
    bool skip_post_commit = false;
    bool json_out = false;

    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            printf("Usage: prospecta-cli migrate [--migrations-dir DIR] [--skip-post-commit] [--json]\n");
            return 0;
        }
        if (is_flag(argv[i], "--migrations-dir")) {
            if (!require_next_arg(argc, argv, &i, "--migrations-dir", &migrations_dir)) {
                return 2;
            }
        } else if (strcmp(argv[i], "--skip-post-commit") == 0) {
            skip_post_commit = true;
        } else if (strcmp(argv[i], "--json") == 0) {
            json_out = true;
        } else {
            fprintf(stderr, "error: migrate: unknown argument: %s\n", argv[i]);
            return 2;
        }
    }

    prospecta_cli_migrate_opts_t opts = {
        .database_url = g->database_url,
        .schema = g->schema,
        .migrations_dir = migrations_dir,
        .connect_timeout_ms = 0u,
        .backfill_batch_size = 0u,
        .skip_post_commit = skip_post_commit,
        .json_output = json_out,
    };
    return prospecta_cli_cmd_migrate(&opts);
}

/* =========================================================================
 * Entrypoint
 * ========================================================================= */

/* Lean chooses a command or a service path, never both. No transport fallback. */
typedef struct { engine_host_t engine; const cli_globals_t *globals; } local_client_t;

static lean_object *receipt(int code, const char *body) {
    lean_object *pair = lean_alloc_ctor(0, 2, 0);
    lean_ctor_set(pair, 0, lean_box(code));
    lean_ctor_set(pair, 1, lean_mk_string(body ? body : ""));
    return lean_io_result_mk_ok(pair);
}

lean_object *prospecta_cli_invoke(size_t handle, lean_object *op, lean_object *body) {
    local_client_t *c = (local_client_t *)handle;
    const char *target = lean_string_cstr(op), *payload = lean_string_cstr(body);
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
    int code = prospecta_engine_run(&c->engine, target, c->globals->bank_id,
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
    lean_object *res = prospecta_cli_run((size_t)&c, lean_mk_string(g->bank_id), args, env);
    int code = lean_io_result_is_ok(res) ? (int)lean_unbox_uint32(lean_io_result_get_value(res)) : 2;
    lean_dec(res);
    prospecta_embed_client_destroy(c.engine.embed);
    if (c.engine.pool) prospecta_pg_pool_destroy(c.engine.pool);
    return code;
}

int main(int argc, char **argv) {
    cli_globals_t globals = {
        .database_url = nonempty_or_null(getenv("DATABASE_URL")),
        .schema = nonempty_or_null(getenv("PROSPECTA_SCHEMA")),
        .bank_id = prospecta_cli_env_or_default("PROSPECTA_BANK", DEFAULT_BANK_ID),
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
    int sub_argc = argc - (cmd_idx + 1);
    char **sub_argv = argv + (cmd_idx + 1);

    if (!strcmp(cmd, "health") || !strcmp(cmd, "config") || !strcmp(cmd, "retain") ||
        !strcmp(cmd, "search") || !strcmp(cmd, "dream") || !strcmp(cmd, "sync-docs") || !strcmp(cmd, "index") || !strcmp(cmd, "create-bank") ||
        !strcmp(cmd, "set-profile") || !strcmp(cmd, "stats") || !strcmp(cmd, "feedback")) {
        return local_cli(&globals, argc - cmd_idx, argv + cmd_idx);
    }
    if (strcmp(cmd, "migrate") == 0) {
        return cmd_migrate(&globals, sub_argc, sub_argv);
    }
    fprintf(stderr, "prospecta-cli: unknown command: %s\n", cmd);
    return 2;
}
