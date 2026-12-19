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

static bool validate_bank_id_or_err(const char *bank_id) {
    if (bank_id == nullptr || bank_id[0] == '\0') {
        fprintf(stderr, "error: bank id must be non-empty\n");
        return false;
    }
    if (!init_core_or_die()) {
        return false;
    }
    if (prospecta_source_is_valid_bank_id(bank_id) != 1) {
        fprintf(stderr, "error: invalid bank id: %s\n", bank_id);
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

static bool append_kv_str(jmin_sb_t *sb, bool *first, const char *key, const char *val) {
    if (!*first && !jmin_sb_append_char(sb, ',')) return false;
    *first = false;
    return jmin_sb_append_json_str(sb, key) &&
           jmin_sb_append_char(sb, ':') &&
           jmin_sb_append_json_str(sb, val);
}

static bool append_kv_i64(jmin_sb_t *sb, bool *first, const char *key, int64_t val) {
    if (!*first && !jmin_sb_append_char(sb, ',')) return false;
    *first = false;
    return jmin_sb_append_json_str(sb, key) &&
           jmin_sb_append_char(sb, ':') &&
           jmin_sb_append_json_i64(sb, val);
}

static bool append_kv_f64(jmin_sb_t *sb, bool *first, const char *key, double val) {
    if (!*first && !jmin_sb_append_char(sb, ',')) return false;
    *first = false;
    return jmin_sb_append_json_str(sb, key) &&
           jmin_sb_append_char(sb, ':') &&
           jmin_sb_append_json_f64(sb, val);
}

static bool append_kv_bool(jmin_sb_t *sb, bool *first, const char *key, bool val) {
    if (!*first && !jmin_sb_append_char(sb, ',')) return false;
    *first = false;
    return jmin_sb_append_json_str(sb, key) &&
           jmin_sb_append_char(sb, ':') &&
           jmin_sb_append_json_bool(sb, val);
}

static bool append_kv_raw(jmin_sb_t *sb, bool *first, const char *key, const char *raw_json) {
    if (!*first && !jmin_sb_append_char(sb, ',')) return false;
    *first = false;
    return jmin_sb_append_json_str(sb, key) &&
           jmin_sb_append_char(sb, ':') &&
           jmin_sb_append(sb, raw_json);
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
 * Subcommand: health
 * ========================================================================= */

static int cmd_health(const cli_globals_t *g, int argc, char **argv) {
    bool json_out = false;
    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            printf("Usage: prospecta-cli health [--json]\n");
            return 0;
        }
        if (strcmp(argv[i], "--json") == 0) {
            json_out = true;
        } else {
            fprintf(stderr, "error: health: unknown argument: %s\n", argv[i]);
            return 2;
        }
    }

    prospecta_cli_health_opts_t opts = {
        .database_url = g->database_url,
        .schema = g->schema,
        .bank_id = g->bank_id,
        .embed_base_url = nullptr,
        .embed_api_key = nullptr,
        .embed_model = nullptr,
        .connect_timeout_ms = 0u,
        .embed_timeout_ms = 0u,
        .json_output = json_out,
    };
    return prospecta_cli_cmd_health(&opts);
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
 * Subcommand: create-bank
 * ========================================================================= */

static int cmd_create_bank(const cli_globals_t *g, int argc, char **argv) {
    const char *bank_id = nullptr;
    const char *dim_str = nullptr;
    const char *model_id = nullptr;
    const char *mission = nullptr;
    const char *retain_mission = nullptr;
    const char *profile = "task_domain";
    const char *profile_config_raw = nullptr;
    bool json_out = false;

    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            printf(
                "Usage: prospecta-cli create-bank --id ID --embedding-dim N [options]\n"
                "Options:\n"
                "  --id ID                      Bank id (required)\n"
                "  --embedding-dim N            Vector dimension 1..4096 (required)\n"
                "  --embedding-model-id ID      Optional embedding model id\n"
                "  --mission TEXT               Optional bank mission\n"
                "  --retain-mission TEXT        Optional retain mission\n"
                "  --profile NAME               task_domain | lived_experience | staging\n"
                "  --profile-config JSON        Optional JSON object\n"
                "  --json                       Emit JSON response\n"
            );
            return 0;
        }
        if (is_flag(argv[i], "--id")) {
            if (!require_next_arg(argc, argv, &i, "--id", &bank_id)) return 2;
        } else if (is_flag(argv[i], "--embedding-dim")) {
            if (!require_next_arg(argc, argv, &i, "--embedding-dim", &dim_str)) return 2;
        } else if (is_flag(argv[i], "--embedding-model-id")) {
            if (!require_next_arg(argc, argv, &i, "--embedding-model-id", &model_id)) return 2;
        } else if (is_flag(argv[i], "--mission")) {
            if (!require_next_arg(argc, argv, &i, "--mission", &mission)) return 2;
        } else if (is_flag(argv[i], "--retain-mission")) {
            if (!require_next_arg(argc, argv, &i, "--retain-mission", &retain_mission)) return 2;
        } else if (is_flag(argv[i], "--profile")) {
            if (!require_next_arg(argc, argv, &i, "--profile", &profile)) return 2;
        } else if (is_flag(argv[i], "--profile-config")) {
            if (!require_next_arg(argc, argv, &i, "--profile-config", &profile_config_raw)) return 2;
        } else if (strcmp(argv[i], "--json") == 0) {
            json_out = true;
        } else {
            fprintf(stderr, "error: create-bank: unknown argument: %s\n", argv[i]);
            return 2;
        }
    }

    if (bank_id == nullptr || dim_str == nullptr) {
        fprintf(stderr, "error: create-bank requires --id and --embedding-dim\n");
        return 2;
    }
    if (!validate_bank_id_or_err(bank_id)) {
        return 4;
    }

    int64_t embedding_dim = 0;
    if (!prospecta_cli_parse_i64(dim_str, 1, 4096, &embedding_dim)) {
        fprintf(stderr, "error: --embedding-dim must be an integer in 1..4096\n");
        return 4;
    }

    if (prospecta_validate_bank_profile(profile) != 1) {
        fprintf(stderr, "error: invalid --profile %s (expected task_domain, lived_experience, or staging)\n", profile);
        return 4;
    }

    jmin_val_t *cfg_dom = nullptr;
    if (profile_config_raw != nullptr) {
        cfg_dom = jmin_parse_cstr(profile_config_raw, nullptr);
        if (cfg_dom == nullptr || jmin_type(cfg_dom) != JMIN_OBJ) {
            jmin_free(cfg_dom);
            fprintf(stderr, "error: --profile-config must be a valid JSON object\n");
            return 4;
        }
        jmin_free(cfg_dom);
    }

    jmin_sb_t body;
    jmin_sb_init(&body);
    jmin_sb_append_char(&body, '{');
    bool first = true;
    append_kv_str(&body, &first, "bank_id", bank_id);
    append_kv_i64(&body, &first, "embedding_dim", embedding_dim);
    append_kv_str(&body, &first, "profile", profile);
    if (model_id != nullptr) append_kv_str(&body, &first, "embedding_model_id", model_id);
    if (mission != nullptr) append_kv_str(&body, &first, "mission", mission);
    if (retain_mission != nullptr) append_kv_str(&body, &first, "retain_mission", retain_mission);
    if (profile_config_raw != nullptr) append_kv_raw(&body, &first, "profile_config", profile_config_raw);
    jmin_sb_append_char(&body, '}');

    char *payload = jmin_sb_take(&body);
    if (payload == nullptr) {
        fprintf(stderr, "error: out of memory building create-bank request\n");
        return 2;
    }

    prospecta_cli_http_client_t *client = make_http_client(g);
    if (client == nullptr) {
        free(payload);
        return 2;
    }

    prospecta_cli_http_response_t res;
    prospecta_cli_http_post_json(client, "/banks", payload, &res);
    free(payload);
    prospecta_cli_http_client_destroy(client);

    if (res.status != PROSPECTA_CLI_HTTP_OK) {
        fprintf(stderr, "error: create-bank failed: %s\n", prospecta_cli_http_error_detail(&res));
        int rc = prospecta_cli_http_exit_code(&res);
        prospecta_cli_http_response_free(&res);
        return rc;
    }

    if (json_out && res.json != nullptr) {
        prospecta_cli_print_json_pretty(stdout, res.json);
    } else {
        printf("Bank '%s' ready (embedding_dim=%" PRId64 ", profile=%s)\n", bank_id, embedding_dim, profile);
    }
    prospecta_cli_http_response_free(&res);
    return 0;
}

/* =========================================================================
 * Subcommand: set-profile
 * ========================================================================= */

static int cmd_set_profile(const cli_globals_t *g, int argc, char **argv) {
    const char *profile = nullptr;
    const char *profile_config_raw = nullptr;

    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            printf(
                "Usage: prospecta-cli set-profile [--profile NAME] [--profile-config JSON]\n"
                "At least one of --profile or --profile-config is required.\n"
            );
            return 0;
        }
        if (is_flag(argv[i], "--profile")) {
            if (!require_next_arg(argc, argv, &i, "--profile", &profile)) return 2;
        } else if (is_flag(argv[i], "--profile-config")) {
            if (!require_next_arg(argc, argv, &i, "--profile-config", &profile_config_raw)) return 2;
        } else {
            fprintf(stderr, "error: set-profile: unknown argument: %s\n", argv[i]);
            return 2;
        }
    }

    if (profile == nullptr && profile_config_raw == nullptr) {
        fprintf(stderr, "error: at least one of --profile or --profile-config is required\n");
        return 4;
    }
    if (!validate_bank_id_or_err(g->bank_id)) {
        return 4;
    }
    if (profile != nullptr && prospecta_validate_bank_profile(profile) != 1) {
        fprintf(stderr, "error: invalid --profile %s (expected task_domain, lived_experience, or staging)\n", profile);
        return 4;
    }
    if (profile_config_raw != nullptr) {
        jmin_val_t *cfg_dom = jmin_parse_cstr(profile_config_raw, nullptr);
        if (cfg_dom == nullptr || jmin_type(cfg_dom) != JMIN_OBJ) {
            jmin_free(cfg_dom);
            fprintf(stderr, "error: --profile-config must be a valid JSON object\n");
            return 4;
        }
        jmin_free(cfg_dom);
    }

    jmin_sb_t body;
    jmin_sb_init(&body);
    jmin_sb_append_char(&body, '{');
    bool first = true;
    append_kv_str(&body, &first, "bank_id", g->bank_id);
    if (profile != nullptr) append_kv_str(&body, &first, "profile", profile);
    if (profile_config_raw != nullptr) append_kv_raw(&body, &first, "profile_config", profile_config_raw);
    jmin_sb_append_char(&body, '}');

    char *payload = jmin_sb_take(&body);
    if (payload == nullptr) {
        fprintf(stderr, "error: out of memory building set-profile request\n");
        return 2;
    }

    prospecta_cli_http_client_t *client = make_http_client(g);
    if (client == nullptr) {
        free(payload);
        return 2;
    }

    prospecta_cli_http_response_t res;
    prospecta_cli_http_post_json(client, "/banks/profile", payload, &res);
    free(payload);
    prospecta_cli_http_client_destroy(client);

    if (res.status != PROSPECTA_CLI_HTTP_OK) {
        fprintf(stderr, "error: set-profile failed: %s\n", prospecta_cli_http_error_detail(&res));
        int rc = prospecta_cli_http_exit_code(&res);
        prospecta_cli_http_response_free(&res);
        return rc;
    }

    if (res.json != nullptr) {
        prospecta_cli_print_json_pretty(stdout, res.json);
    } else if (res.body != nullptr) {
        printf("%s\n", res.body);
    }
    prospecta_cli_http_response_free(&res);
    return 0;
}

/* =========================================================================
 * Subcommand: retain
 * ========================================================================= */

static int cmd_retain(const cli_globals_t *g, int argc, char **argv) {
    const char *content_arg = nullptr;
    const char *source = nullptr;
    const char *tags_csv = nullptr;
    bool create_bank = false;
    bool json_out = false;

    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            printf(
                "Usage: prospecta-cli retain CONTENT_OR_AT_FILE [--source SRC] [--tags A,B] [--create] [--json]\n"
            );
            return 0;
        }
        if (is_flag(argv[i], "--source")) {
            if (!require_next_arg(argc, argv, &i, "--source", &source)) return 2;
        } else if (is_flag(argv[i], "--tags")) {
            if (!require_next_arg(argc, argv, &i, "--tags", &tags_csv)) return 2;
        } else if (strcmp(argv[i], "--create") == 0) {
            create_bank = true;
        } else if (strcmp(argv[i], "--json") == 0) {
            json_out = true;
        } else if (argv[i][0] == '-' && argv[i][1] != '\0') {
            fprintf(stderr, "error: retain: unknown option: %s\n", argv[i]);
            return 2;
        } else if (content_arg == nullptr) {
            content_arg = argv[i];
        } else {
            fprintf(stderr, "error: retain: unexpected positional argument: %s\n", argv[i]);
            return 2;
        }
    }

    if (content_arg == nullptr) {
        fprintf(stderr, "error: retain requires CONTENT (or @path/to/file)\n");
        return 2;
    }
    if (!validate_bank_id_or_err(g->bank_id)) {
        return 4;
    }

    size_t content_len = 0u;
    char *content = prospecta_cli_resolve_content_arg(content_arg, &content_len);
    if (content == nullptr) {
        fprintf(stderr, "error: failed to read retain content '%s'\n", content_arg);
        return 1;
    }

    const char *effective_source = source;
    if (effective_source == nullptr) {
        effective_source = (content_arg[0] == '@') ? (content_arg + 1) : "cli:retain";
    }

    jmin_sb_t body;
    jmin_sb_init(&body);
    jmin_sb_append_char(&body, '{');
    bool first = true;
    append_kv_str(&body, &first, "bank", g->bank_id);
    if (!first) jmin_sb_append_char(&body, ',');
    first = false;
    jmin_sb_append_json_str(&body, "content");
    jmin_sb_append_char(&body, ':');
    jmin_sb_append_json_str_n(&body, content, content_len);
    append_kv_str(&body, &first, "source", effective_source);
    if (create_bank) {
        append_kv_bool(&body, &first, "create", true);
    }
    if (tags_csv != nullptr && tags_csv[0] != '\0') {
        jmin_sb_append_char(&body, ',');
        jmin_sb_append_json_str(&body, "tags");
        jmin_sb_append_char(&body, ':');
        prospecta_cli_append_tags_json(&body, tags_csv);
    }
    jmin_sb_append_char(&body, '}');

    free(content);
    char *payload = jmin_sb_take(&body);
    if (payload == nullptr) {
        fprintf(stderr, "error: out of memory building retain request\n");
        return 2;
    }

    prospecta_cli_http_client_t *client = make_http_client(g);
    if (client == nullptr) {
        free(payload);
        return 2;
    }

    prospecta_cli_http_response_t res;
    prospecta_cli_http_post_json(client, "/retain", payload, &res);
    free(payload);
    prospecta_cli_http_client_destroy(client);

    if (res.status != PROSPECTA_CLI_HTTP_OK) {
        fprintf(stderr, "error: retain failed: %s\n", prospecta_cli_http_error_detail(&res));
        int rc = prospecta_cli_http_exit_code(&res);
        prospecta_cli_http_response_free(&res);
        return rc;
    }

    if (json_out && res.json != nullptr) {
        prospecta_cli_print_json_pretty(stdout, res.json);
    } else if (res.json != nullptr) {
        const char *doc_id = jmin_obj_get_str(res.json, "document_id", nullptr);
        if (doc_id != nullptr) {
            printf("%s\n", doc_id);
        } else {
            prospecta_cli_print_json_pretty(stdout, res.json);
        }
    }
    prospecta_cli_http_response_free(&res);
    return 0;
}

/* =========================================================================
 * Subcommand: search
 * ========================================================================= */

static int cmd_search(const cli_globals_t *g, int argc, char **argv) {
    const char *query = nullptr;
    int64_t limit = 10;
    bool has_limit = false;
    const char *depth = nullptr;
    bool include_superseded = false;
    bool json_out = false;

    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            printf(
                "Usage: prospecta-cli search QUERY [--limit N] [--depth standard|deep] [--include-superseded] [--json]\n"
            );
            return 0;
        }
        if (is_flag(argv[i], "--limit")) {
            const char *lim_s = nullptr;
            if (!require_next_arg(argc, argv, &i, "--limit", &lim_s)) return 2;
            if (!prospecta_cli_parse_i64(lim_s, 1, 100, &limit)) {
                fprintf(stderr, "error: --limit must be an integer 1..100\n");
                return 4;
            }
            has_limit = true;
        } else if (is_flag(argv[i], "--depth")) {
            if (!require_next_arg(argc, argv, &i, "--depth", &depth)) return 2;
            if (strcmp(depth, "standard") != 0 && strcmp(depth, "deep") != 0) {
                fprintf(stderr, "error: --depth must be 'standard' or 'deep'\n");
                return 4;
            }
        } else if (strcmp(argv[i], "--include-superseded") == 0) {
            include_superseded = true;
        } else if (strcmp(argv[i], "--json") == 0) {
            json_out = true;
        } else if (argv[i][0] == '-' && argv[i][1] != '\0') {
            fprintf(stderr, "error: search: unknown option: %s\n", argv[i]);
            return 2;
        } else if (query == nullptr) {
            query = argv[i];
        } else {
            fprintf(stderr, "error: search: unexpected positional argument: %s\n", argv[i]);
            return 2;
        }
    }

    if (query == nullptr || query[0] == '\0') {
        fprintf(stderr, "error: search requires a non-empty QUERY\n");
        return 2;
    }
    if (!validate_bank_id_or_err(g->bank_id)) {
        return 4;
    }

    jmin_sb_t body;
    jmin_sb_init(&body);
    jmin_sb_append_char(&body, '{');
    bool first = true;
    append_kv_str(&body, &first, "bank", g->bank_id);
    if (!first) jmin_sb_append_char(&body, ',');
    jmin_sb_append_json_str(&body, "questions");
    jmin_sb_append(&body, ":[");
    jmin_sb_append_json_str(&body, query);
    jmin_sb_append_char(&body, ']');
    if (has_limit) {
        append_kv_i64(&body, &first, "limit", limit);
    }
    if (depth != nullptr) {
        append_kv_str(&body, &first, "depth", depth);
    }
    if (include_superseded) {
        append_kv_bool(&body, &first, "include_superseded", true);
    }
    jmin_sb_append_char(&body, '}');

    char *payload = jmin_sb_take(&body);
    if (payload == nullptr) {
        fprintf(stderr, "error: out of memory building search request\n");
        return 2;
    }

    prospecta_cli_http_client_t *client = make_http_client(g);
    if (client == nullptr) {
        free(payload);
        return 2;
    }

    prospecta_cli_http_response_t res;
    prospecta_cli_http_post_json(client, "/lookup", payload, &res);
    free(payload);
    prospecta_cli_http_client_destroy(client);

    if (res.status != PROSPECTA_CLI_HTTP_OK) {
        fprintf(stderr, "error: search failed: %s\n", prospecta_cli_http_error_detail(&res));
        int rc = prospecta_cli_http_exit_code(&res);
        prospecta_cli_http_response_free(&res);
        return rc;
    }

    if (res.json != nullptr) {
        if (json_out) {
            prospecta_cli_print_json_pretty(stdout, res.json);
        } else {
            prospecta_cli_print_search_results(stdout, res.json);
        }
    }
    prospecta_cli_http_response_free(&res);
    return 0;
}

/* =========================================================================
 * Subcommand: dream
 * ========================================================================= */

static int cmd_dream(const cli_globals_t *g, int argc, char **argv) {
    bool dry_run = true;
    const char *target_bank = nullptr;
    double cosine_threshold = 0.90;
    double jaccard_threshold = 0.85;
    int64_t promote_used_min = 1;
    int64_t limit = 500;
    bool include_superseded = false;
    bool include_harmful = true;
    const char *as_of_date = nullptr;
    bool json_out = false;

    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            printf(
                "Usage: prospecta-cli dream [options]\n"
                "Options:\n"
                "  --apply                      Apply eligible proposals (default: dry-run)\n"
                "  --target-bank ID             Target bank for promote_from_staging\n"
                "  --cosine-threshold F         Cosine threshold 0..1 (default: 0.90)\n"
                "  --jaccard-threshold F        Jaccard threshold 0..1 (default: 0.85)\n"
                "  --promote-used-min N         Min used count for staging promotion (default: 1)\n"
                "  --limit N                    Max notes to scan 1..5000 (default: 500)\n"
                "  --include-superseded         Include superseded notes\n"
                "  --no-include-harmful         Exclude harmful notes\n"
                "  --as-of-date YYYY-MM-DD      Reference date for windowed/retention passes\n"
                "  --json                       Emit full DreamReport as JSON\n"
            );
            return 0;
        }
        if (strcmp(argv[i], "--apply") == 0) {
            dry_run = false;
        } else if (is_flag(argv[i], "--target-bank")) {
            if (!require_next_arg(argc, argv, &i, "--target-bank", &target_bank)) return 2;
        } else if (is_flag(argv[i], "--cosine-threshold")) {
            const char *s = nullptr;
            if (!require_next_arg(argc, argv, &i, "--cosine-threshold", &s)) return 2;
            if (!prospecta_cli_parse_f64(s, 0.0, 1.0, &cosine_threshold)) {
                fprintf(stderr, "error: --cosine-threshold must be in [0.0, 1.0]\n");
                return 4;
            }
        } else if (is_flag(argv[i], "--jaccard-threshold")) {
            const char *s = nullptr;
            if (!require_next_arg(argc, argv, &i, "--jaccard-threshold", &s)) return 2;
            if (!prospecta_cli_parse_f64(s, 0.0, 1.0, &jaccard_threshold)) {
                fprintf(stderr, "error: --jaccard-threshold must be in [0.0, 1.0]\n");
                return 4;
            }
        } else if (is_flag(argv[i], "--promote-used-min")) {
            const char *s = nullptr;
            if (!require_next_arg(argc, argv, &i, "--promote-used-min", &s)) return 2;
            if (!prospecta_cli_parse_i64(s, 0, 1000000, &promote_used_min)) {
                fprintf(stderr, "error: --promote-used-min must be >= 0\n");
                return 4;
            }
        } else if (is_flag(argv[i], "--limit")) {
            const char *s = nullptr;
            if (!require_next_arg(argc, argv, &i, "--limit", &s)) return 2;
            if (!prospecta_cli_parse_i64(s, 1, 5000, &limit)) {
                fprintf(stderr, "error: --limit must be an integer 1..5000\n");
                return 4;
            }
        } else if (strcmp(argv[i], "--include-superseded") == 0) {
            include_superseded = true;
        } else if (strcmp(argv[i], "--no-include-harmful") == 0) {
            include_harmful = false;
        } else if (strcmp(argv[i], "--include-harmful") == 0) {
            include_harmful = true;
        } else if (is_flag(argv[i], "--as-of-date")) {
            if (!require_next_arg(argc, argv, &i, "--as-of-date", &as_of_date)) return 2;
        } else if (strcmp(argv[i], "--json") == 0) {
            json_out = true;
        } else {
            fprintf(stderr, "error: dream: unknown argument: %s\n", argv[i]);
            return 2;
        }
    }

    if (!validate_bank_id_or_err(g->bank_id)) {
        return 4;
    }
    if (target_bank != nullptr && !validate_bank_id_or_err(target_bank)) {
        return 4;
    }

    jmin_sb_t body;
    jmin_sb_init(&body);
    jmin_sb_append_char(&body, '{');
    bool first = true;
    append_kv_str(&body, &first, "bank", g->bank_id);
    if (target_bank != nullptr) append_kv_str(&body, &first, "target_bank", target_bank);
    append_kv_bool(&body, &first, "dry_run", dry_run);
    append_kv_f64(&body, &first, "cosine_threshold", cosine_threshold);
    append_kv_f64(&body, &first, "jaccard_threshold", jaccard_threshold);
    append_kv_i64(&body, &first, "promote_used_min", promote_used_min);
    append_kv_i64(&body, &first, "limit", limit);
    append_kv_bool(&body, &first, "include_superseded", include_superseded);
    append_kv_bool(&body, &first, "include_harmful", include_harmful);
    if (as_of_date != nullptr) append_kv_str(&body, &first, "as_of_date", as_of_date);
    jmin_sb_append_char(&body, '}');

    char *payload = jmin_sb_take(&body);
    if (payload == nullptr) {
        fprintf(stderr, "error: out of memory building dream request\n");
        return 2;
    }

    prospecta_cli_http_client_t *client = make_http_client(g);
    if (client == nullptr) {
        free(payload);
        return 2;
    }

    prospecta_cli_http_response_t res;
    prospecta_cli_http_post_json(client, "/dream", payload, &res);
    free(payload);
    prospecta_cli_http_client_destroy(client);

    if (res.status != PROSPECTA_CLI_HTTP_OK) {
        fprintf(stderr, "error: dream failed: %s\n", prospecta_cli_http_error_detail(&res));
        int rc = prospecta_cli_http_exit_code(&res);
        prospecta_cli_http_response_free(&res);
        return rc;
    }

    if (res.json != nullptr) {
        if (json_out) {
            prospecta_cli_print_json_pretty(stdout, res.json);
        } else {
            prospecta_cli_print_dream_report(stdout, res.json);
        }
    }
    prospecta_cli_http_response_free(&res);
    return 0;
}

/* =========================================================================
 * Subcommand: stats
 * ========================================================================= */

static int cmd_stats(const cli_globals_t *g, int argc, char **argv) {
    bool bank_only = false;
    bool accounting = false;
    bool json_out = false;

    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            printf("Usage: prospecta-cli stats [--bank-only] [--accounting] [--json]\n");
            return 0;
        }
        if (strcmp(argv[i], "--bank-only") == 0) {
            bank_only = true;
        } else if (strcmp(argv[i], "--accounting") == 0) {
            accounting = true;
        } else if (strcmp(argv[i], "--json") == 0) {
            json_out = true;
        } else {
            fprintf(stderr, "error: stats: unknown argument: %s\n", argv[i]);
            return 2;
        }
    }

    if ((bank_only || accounting) && !validate_bank_id_or_err(g->bank_id)) {
        return 4;
    }

    char *encoded_bank = prospecta_cli_url_encode(g->bank_id);
    if (encoded_bank == nullptr) {
        fprintf(stderr, "error: out of memory encoding bank id\n");
        return 2;
    }

    jmin_sb_t path;
    jmin_sb_init(&path);
    if (accounting) {
        jmin_sb_append(&path, "/accounting?bank=");
        jmin_sb_append(&path, encoded_bank);
    } else if (bank_only) {
        jmin_sb_append(&path, "/banks/profile?bank=");
        jmin_sb_append(&path, encoded_bank);
    } else {
        jmin_sb_append(&path, "/banks");
    }
    free(encoded_bank);

    char *req_path = jmin_sb_take(&path);
    if (req_path == nullptr) {
        fprintf(stderr, "error: out of memory building stats path\n");
        return 2;
    }

    prospecta_cli_http_client_t *client = make_http_client(g);
    if (client == nullptr) {
        free(req_path);
        return 2;
    }

    prospecta_cli_http_response_t res;
    prospecta_cli_http_get(client, req_path, &res);
    free(req_path);
    prospecta_cli_http_client_destroy(client);

    if (res.status != PROSPECTA_CLI_HTTP_OK) {
        fprintf(stderr, "error: stats failed: %s\n", prospecta_cli_http_error_detail(&res));
        int rc = prospecta_cli_http_exit_code(&res);
        prospecta_cli_http_response_free(&res);
        return rc;
    }

    if (res.json != nullptr) {
        if (json_out || bank_only) {
            prospecta_cli_print_json_pretty(stdout, res.json);
        } else if (accounting) {
            prospecta_cli_print_accounting(stdout, res.json);
        } else {
            prospecta_cli_print_banks(stdout, res.json);
        }
    }
    prospecta_cli_http_response_free(&res);
    return 0;
}

/* =========================================================================
 * Subcommand: config
 * ========================================================================= */

static int cmd_config(const cli_globals_t *g, int argc, char **argv) {
    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            printf("Usage: prospecta-cli config\n");
            return 0;
        }
        fprintf(stderr, "error: config: unknown argument: %s\n", argv[i]);
        return 2;
    }

    char *redacted_db = prospecta_cli_redact_url(g->database_url);
    printf("database_url:  %s\n", redacted_db != nullptr ? redacted_db : "(unset)");
    printf("schema:        %s\n", g->schema != nullptr ? g->schema : "(default)");
    printf("bank:          %s\n", g->bank_id);
    printf("service_url:   %s\n", g->service_url);
    printf("service_token: %s\n", g->service_token != nullptr ? "****" : "(unset)");
    free(redacted_db);
    return 0;
}

/* =========================================================================
 * Entrypoint
 * ========================================================================= */

/* Only the local CLI links this callback. The opaque handle is borrowed for
 * one synchronous invocation. File paths never enter the HTTP transport. */
typedef struct { engine_host_t engine; const char *bank; } local_client_t;

lean_object *prospecta_cli_invoke(size_t handle, lean_object *op, lean_object *body) {
    local_client_t *c = (local_client_t *)handle;
    char *reply = NULL;
    int status = prospecta_engine_run(&c->engine, lean_string_cstr(op), c->bank,
        lean_string_cstr(body), lean_string_size(body) - 1, &reply);
    lean_object *result = lean_mk_string(status == 200 && reply ? reply : "");
    free(reply);
    return lean_io_result_mk_ok(result);
}

static int local_cli(const cli_globals_t *g, int argc, char **argv) {
    if (!init_core_or_die()) return 2;
    lean_object *init = initialize_ProspectaSpec_ProspectaCli(1);
    bool ok = lean_io_result_is_ok(init);
    lean_dec(init);
    if (!ok) return 2;
    local_client_t c = {.bank = g->bank_id};
    prospecta_pg_pool_config_t pg = {.conninfo = g->database_url, .schema = g->schema, .max_size = 1};
    if (g->database_url && prospecta_pg_pool_create(&pg, &c.engine.pool) != PROSPECTA_PG_POOL_OK) {
        fprintf(stderr, "invalid database configuration\n");
        return 2;
    }
    if (!prospecta_embed_from_env(&c.engine.embed)) {
        if (c.engine.pool) prospecta_pg_pool_destroy(c.engine.pool);
        return 2;
    }
    lean_object *args = lean_mk_empty_array_with_capacity(lean_box(argc));
    for (int i = 0; i < argc; ++i) args = lean_array_push(args, lean_mk_string(argv[i]));
    lean_object *res = prospecta_cli_files((size_t)&c, lean_mk_string(c.bank), args, c.engine.pool != NULL);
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

    if (!strcmp(cmd, "sync-docs") || !strcmp(cmd, "index")) {
        return local_cli(&globals, argc - cmd_idx, argv + cmd_idx);
    }
    if (strcmp(cmd, "health") == 0) {
        return cmd_health(&globals, sub_argc, sub_argv);
    }
    if (strcmp(cmd, "migrate") == 0) {
        return cmd_migrate(&globals, sub_argc, sub_argv);
    }
    if (strcmp(cmd, "create-bank") == 0) {
        return cmd_create_bank(&globals, sub_argc, sub_argv);
    }
    if (strcmp(cmd, "set-profile") == 0) {
        return cmd_set_profile(&globals, sub_argc, sub_argv);
    }
    if (strcmp(cmd, "retain") == 0) {
        return cmd_retain(&globals, sub_argc, sub_argv);
    }
    if (strcmp(cmd, "search") == 0) {
        return cmd_search(&globals, sub_argc, sub_argv);
    }
    if (strcmp(cmd, "dream") == 0) {
        return cmd_dream(&globals, sub_argc, sub_argv);
    }
    if (strcmp(cmd, "stats") == 0) {
        return cmd_stats(&globals, sub_argc, sub_argv);
    }
    if (strcmp(cmd, "config") == 0) {
        return cmd_config(&globals, sub_argc, sub_argv);
    }

    fprintf(stderr, "prospecta-cli: unknown command: %s\n", cmd);
    return 2;
}
