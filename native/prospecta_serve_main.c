#define _POSIX_C_SOURCE 200809L

#include "embed_client.h"
#include "engine.h"
#include "ep_dream_feedback.h"
#include "ep_lookup.h"
#include "ep_parity.h"
#include "ep_retain_banks.h"
#include "http_server.h"
#include "pg_migrate.h"
#include "pg_pool.h"
#include "prospecta_core.h"

#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <signal.h>
#include <pthread.h>
#include <stdatomic.h>
#include <time.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#define DEFAULT_BANK_ID "prospecta"
#define DEFAULT_HOST "127.0.0.1"
#define DEFAULT_PORT 8080u
#define DEFAULT_POOL_MAX 10u
#define DEFAULT_POOL_IDLE_SEC 60u
#define DEFAULT_REQ_TIMEOUT_SEC 30u
#define DEFAULT_MIGRATIONS_DIR "prospecta/db/migrations"

/* One dedicated polling thread. The engine decides whether work is enabled,
 * claims a durable job and fences publication. No request-owned pointers. */
static atomic_bool worker_stop = false;
static void *index_worker(void *arg) {
    const struct timespec interval = {.tv_nsec = 250000000};
    while (!atomic_load(&worker_stop)) {
        char *body = NULL;
        int code = prospecta_engine_run(arg, "docs.tick", "", "{}", 2, &body);
        free(body);
        if (code == 204) break;
        nanosleep(&interval, NULL);
    }
    return NULL;
}

static volatile sig_atomic_t g_stop_requested = 0;
static prospecta_http_server_t *g_server = NULL;

static void on_signal(int sig) {
    (void)sig;
    g_stop_requested = 1;
    if (g_server != NULL) {
        prospecta_http_server_stop(g_server);
    }
}

static bool parse_u32_env(const char *name, uint32_t def_val, uint32_t min_val, uint32_t max_val, uint32_t *out) {
    const char *raw = getenv(name);
    if (raw == NULL || raw[0] == '\0') {
        *out = def_val;
        return true;
    }
    if (!isdigit((unsigned char)raw[0])) {
        return false;
    }
    errno = 0;
    char *end = NULL;
    unsigned long val = strtoul(raw, &end, 10);
    if (errno == ERANGE || end == NULL || *end != '\0' || val < min_val || val > max_val) {
        return false;
    }
    *out = (uint32_t)val;
    return true;
}

static const char *env_or_default(const char *name, const char *def_val) {
    const char *raw = getenv(name);
    if (raw == NULL || raw[0] == '\0') {
        return def_val;
    }
    return raw;
}

static bool dir_exists(const char *path) {
    if (path == NULL || path[0] == '\0') {
        return false;
    }
    struct stat st;
    return stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}

static const char *resolve_migrations_dir(void) {
    const char *env_dir = getenv("PROSPECTA_MIGRATIONS_DIR");
    if (env_dir != NULL && env_dir[0] != '\0') {
        return env_dir;
    }
    if (dir_exists(DEFAULT_MIGRATIONS_DIR)) {
        return DEFAULT_MIGRATIONS_DIR;
    }
    if (dir_exists("/usr/local/share/prospecta/migrations")) {
        return "/usr/local/share/prospecta/migrations";
    }
    return NULL;
}

static bool run_startup_migrations(const char *database_url, const char *schema, const char *migrations_dir) {
    prospecta_pg_migrate_config_t cfg = {
        .conninfo = database_url,
        .schema = schema,
        .migrations_dir = migrations_dir,
        .entries = NULL,
        .entry_count = 0u,
        .connect_timeout_ms = 10000u,
        .backfill_batch_size = 0u,
        .skip_post_commit = false,
    };
    prospecta_pg_migrate_result_t res = {0};
    prospecta_pg_migrate_status_t st = prospecta_pg_migrate_run(&cfg, &res);
    if (st != PROSPECTA_PG_MIGRATE_OK) {
        const char *detail = (res.error_message != NULL && res.error_message[0] != '\0')
            ? res.error_message
            : prospecta_pg_migrate_status_str(st);
        fprintf(stderr, "prospecta-serve: migrations failed (%s): %s\n",
                prospecta_pg_migrate_status_str(st), detail);
        prospecta_pg_migrate_result_free(&res);
        return false;
    }
    prospecta_pg_migrate_result_free(&res);
    return true;
}

typedef struct serve_state {
    prospecta_pg_pool_t *pool;
    prospecta_embed_client_t *embed_client;
    const char *default_bank_id;
    bool zdr_attested;
    prospecta_ep_retain_banks_ctx_t retain_banks_ctx;
    prospecta_ep_lookup_ctx_t lookup_ctx;
    prospecta_ep_dream_feedback_ctx_t dream_feedback_ctx;
    prospecta_ep_parity_ctx_t parity_ctx;
} serve_state_t;

static void print_usage(FILE *out) {
    fprintf(
        out,
        "Usage: prospecta-serve [options]\n"
        "Options:\n"
        "  --help, -h       Show this help message and exit\n"
        "  --version, -V    Print version and ABI info and exit\n"
        "  --check-core     Initialize Lean 4.36 core and print ping status\n"
        "\n"
        "Environment:\n"
        "  DATABASE_URL               Required Postgres connection URI\n"
        "  PROSPECTA_SCHEMA           Optional shared-database Postgres schema\n"
        "  PROSPECTA_BANK             Default bank id (default: prospecta)\n"
        "  PROSPECTA_MIGRATIONS_DIR   Optional path to NNNN_*.sql migrations\n"
        "  PROSPECTA_SKIP_MIGRATE     Set to 1 to skip startup migrations\n"
        "  PROSPECTA_SERVICE_HOST     Bind address (default: 127.0.0.1)\n"
        "  PROSPECTA_SERVICE_PORT     Bind port (default: 8080)\n"
        "  PROSPECTA_SERVICE_TOKEN    Bearer token (required for non-loopback bind)\n"
        "  PROSPECTA_DB_POOL_MAX      Max DB connections (default: 10)\n"
        "  PROSPECTA_DB_POOL_IDLE_SECONDS  Idle eviction threshold (default: 60)\n"
        "  PROSPECTA_REQUEST_TIMEOUT  Pool acquire timeout in seconds (default: 30)\n"
        "  PROSPECTA_EMBED_BASE_URL   Optional OpenAI-compatible embeddings base URL\n"
        "  PROSPECTA_SOURCE_SCHEMA    Optional host record schema (read only)\n"
        "  PROSPECTA_SOURCE_VIEWS     Comma-separated host views (default records)\n"
        "  PROSPECTA_INDEX_CONCURRENCY  Source workers (default 8)\n"
        "  PROSPECTA_EMBED_MODEL      Embedding model name (when embedder configured)\n"
        "  PROSPECTA_RERANK_URL       Optional full cross-encoder endpoint; PROSPECTA_RERANKER_MODEL\n"
        "  PROSPECTA_DECISION_URL     Optional System One endpoint; PROSPECTA_DECISION_MODEL\n"
        "  PROSPECTA_QUERY_WRITER_URL Optional chat completions endpoint; PROSPECTA_QUERY_WRITER_MODEL\n"
        "  PROSPECTA_SYNTH_URL        Optional chat completions endpoint; requires PROSPECTA_SYNTH_MODEL\n"
        "  PROSPECTA_QUERYABLE_MEMORY  Opt in to archive probing (default off)\n"
        "  PROSPECTA_ARCHIVE_ACL      Bank-specific grant ceilings (default shared only)\n"
        "  PROSPECTA_PROBE_URL        MCQ chat endpoint; requires PROSPECTA_PROBE_MODEL\n"
        "  PROSPECTA_WITNESS_URL      Witness chat endpoint; requires PROSPECTA_WITNESS_MODEL\n"
        "  PROSPECTA_{RERANK,DECISION,QUERY_WRITER,SYNTH,PROBE,WITNESS}_API_KEY  Separate provider credentials\n"
        "  PROSPECTA_EMBEDDING_DIM    Optional default embedding dimension override\n"
        "  OPENROUTER_API_KEY         Optional Bearer key for embeddings client\n"
        "  PROSPECTA_ZDR_ATTESTED     Set to 1 to attest zero-data-retention\n"
    );
}

int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            print_usage(stdout);
            return 0;
        }
        if (strcmp(argv[i], "--version") == 0 || strcmp(argv[i], "-V") == 0) {
            int32_t ping = prospecta_core_ping();
            printf(
                "prospecta-serve %s (abi=%u, lean_ping=%d)\n",
                prospecta_core_version(),
                prospecta_core_abi_version(),
                ping
            );
            return ping == 42 ? 0 : 1;
        }
        if (strcmp(argv[i], "--check-core") == 0) {
            int32_t ping = prospecta_core_ping();
            if (ping != 42) {
                fprintf(stderr, "prospecta-serve: Lean core ping failed (%d)\n", ping);
                return 1;
            }
            printf("ok abi=%u version=%s ping=%d\n",
                   prospecta_core_abi_version(),
                   prospecta_core_version(),
                   ping);
            return 0;
        }
        fprintf(stderr, "prospecta-serve: unknown argument: %s\n", argv[i]);
        return 2;
    }

    const char *database_url = getenv("DATABASE_URL");
    if (database_url == NULL || database_url[0] == '\0') {
        fprintf(stderr, "DATABASE_URL is required\n");
        return 2;
    }

    const char *host = env_or_default("PROSPECTA_SERVICE_HOST", DEFAULT_HOST);
    const char *token = getenv("PROSPECTA_SERVICE_TOKEN");
    if (token != NULL && token[0] == '\0') {
        token = NULL;
    }
    if (!prospecta_http_is_loopback(host) && token == NULL) {
        fprintf(stderr, "refusing to listen on a non-loopback address without PROSPECTA_SERVICE_TOKEN\n");
        return 2;
    }

    uint32_t port_u32 = DEFAULT_PORT;
    if (!parse_u32_env("PROSPECTA_SERVICE_PORT", DEFAULT_PORT, 0u, 65535u, &port_u32)) {
        fprintf(stderr, "invalid PROSPECTA_SERVICE_PORT\n");
        return 2;
    }

    uint32_t pool_max = DEFAULT_POOL_MAX;
    uint32_t pool_idle_sec = DEFAULT_POOL_IDLE_SEC;
    uint32_t req_timeout_sec = DEFAULT_REQ_TIMEOUT_SEC;
    if (!parse_u32_env("PROSPECTA_DB_POOL_MAX", DEFAULT_POOL_MAX, 1u, 1024u, &pool_max) ||
        !parse_u32_env("PROSPECTA_DB_POOL_IDLE_SECONDS", DEFAULT_POOL_IDLE_SEC, 1u, 86400u, &pool_idle_sec) ||
        !parse_u32_env("PROSPECTA_REQUEST_TIMEOUT", DEFAULT_REQ_TIMEOUT_SEC, 1u, 3600u, &req_timeout_sec)) {
        fprintf(stderr, "invalid pool/timeout environment configuration\n");
        return 2;
    }

    uint32_t embedding_dim = 0u;
    if (!parse_u32_env("PROSPECTA_EMBEDDING_DIM", 0u, 0u, 65536u, &embedding_dim)) {
        fprintf(stderr, "invalid PROSPECTA_EMBEDDING_DIM\n");
        return 2;
    }

    if (prospecta_core_init() != 0) {
        fprintf(stderr, "failed to initialize Lean 4.36 core\n");
        return 1;
    }

    const char *default_bank = env_or_default("PROSPECTA_BANK", DEFAULT_BANK_ID);
    if (prospecta_source_is_valid_bank_id(default_bank) != 1) {
        fprintf(stderr, "invalid PROSPECTA_BANK: %s\n", default_bank);
        return 2;
    }

    const char *schema = getenv("PROSPECTA_SCHEMA");
    if (schema != NULL && schema[0] == '\0') {
        schema = NULL;
    }
    if (schema != NULL && !prospecta_pg_pool_validate_schema_name(schema)) {
        fprintf(stderr, "invalid PROSPECTA_SCHEMA: %s\n", schema);
        return 2;
    }

    const char *skip_migrate = getenv("PROSPECTA_SKIP_MIGRATE");
    if (skip_migrate == NULL || strcmp(skip_migrate, "1") != 0) {
        const char *migrations_dir = resolve_migrations_dir();
        if (migrations_dir != NULL) {
            if (!run_startup_migrations(database_url, schema, migrations_dir)) {
                return 1;
            }
        }
    }

    prospecta_pg_pool_config_t pool_cfg = {
        .conninfo = database_url,
        .schema = schema,
        .max_size = pool_max,
        .idle_timeout_ms = pool_idle_sec * 1000u,
        .acquire_timeout_ms = req_timeout_sec * 1000u,
        .connect_timeout_ms = 10000u,
        .statement_timeout_ms = 0u,
    };
    prospecta_pg_pool_t *pool = NULL;
    prospecta_pg_pool_status_t pst = prospecta_pg_pool_create(&pool_cfg, &pool);
    if (pst != PROSPECTA_PG_POOL_OK || pool == NULL) {
        fprintf(stderr, "failed to create postgres pool: %s\n", prospecta_pg_pool_status_str(pst));
        return 1;
    }

    prospecta_embed_client_t *embed_client = NULL;
    engine_host_t engine = {.pool = pool};
    char *source_check = NULL;
    int source_status = prospecta_engine_run(&engine, "source.check", default_bank, "{}", 2, &source_check);
    if (source_status != 200) {
        fprintf(stderr, "prospecta-serve: source contract check failed: %s\n",
                source_check ? source_check : "engine unavailable");
        free(source_check);
        prospecta_pg_pool_destroy(pool);
        return 1;
    }
    free(source_check);

    const char *embed_url = getenv("PROSPECTA_EMBED_BASE_URL");
    const char *embed_model = getenv("PROSPECTA_EMBED_MODEL");
    const char *openrouter_key = getenv("OPENROUTER_API_KEY");
    const char *openai_key = getenv("OPENAI_API_KEY");
    const char *api_key = NULL;
    if (embed_url == NULL || embed_url[0] == '\0') {
        if (openrouter_key != NULL && openrouter_key[0] != '\0') {
            embed_url = "https://openrouter.ai/api/v1";
            api_key = openrouter_key;
        } else if (openai_key != NULL && openai_key[0] != '\0') {
            embed_url = "https://api.openai.com/v1";
            api_key = openai_key;
        }
    } else {
        api_key = (openrouter_key != NULL && openrouter_key[0] != '\0')
            ? openrouter_key
            : ((openai_key != NULL && openai_key[0] != '\0') ? openai_key : NULL);
    }
    if (embed_url != NULL && embed_url[0] != '\0' && embed_model != NULL && embed_model[0] != '\0') {
        prospecta_embed_config_t ecfg = {
            .base_url = embed_url,
            .api_key = api_key,
            .model = embed_model,
            .batch_size = 64u,
            .timeout_ms = 30000u,
            .connect_timeout_ms = 10000u,
        };
        embed_client = prospecta_embed_client_create(&ecfg);
        if (embed_client == NULL) {
            fprintf(stderr, "failed to initialize embed client\n");
            prospecta_pg_pool_destroy(pool);
            return 1;
        }
        fprintf(stderr, "prospecta-serve embedder enabled: %s (%s)\n", embed_url, embed_model);
    } else {
        fprintf(stderr, "prospecta-serve embedder disabled (set PROSPECTA_EMBED_MODEL and API key / PROSPECTA_EMBED_BASE_URL)\n");
    }

    const char *zdr = getenv("PROSPECTA_ZDR_ATTESTED");
    serve_state_t state = {
        .pool = pool,
        .embed_client = embed_client,
        .default_bank_id = default_bank,
        .zdr_attested = (zdr != NULL && strcmp(zdr, "1") == 0),
        .retain_banks_ctx = {
            .pool = pool,
            .embed_client = embed_client,
            .default_bank_id = default_bank,
            .default_embedding_dim = embedding_dim,
        },
        .lookup_ctx = {
            .pool = pool,
            .embed_client = embed_client,
            .default_bank_id = default_bank,
            .zdr_attested = (zdr != NULL && strcmp(zdr, "1") == 0),
        },
        .dream_feedback_ctx = {
            .pool = pool,
            .default_bank_id = default_bank,
            .embed_client = embed_client,
        },
    };
    state.parity_ctx.pool = pool;
    state.parity_ctx.default_bank_id = default_bank;
    state.parity_ctx.lookup_ctx = &state.lookup_ctx;

    prospecta_http_server_config_t srv_cfg = {
        .host = host,
        .port = (uint16_t)port_u32,
        .bearer_token = token,
        .num_workers = 0u,
        .queue_capacity = 0u,
        .listen_backlog = 0,
        .max_body_bytes = 0u,
        .max_header_bytes = 0u,
        .read_timeout_ms = (int)(req_timeout_sec * 1000u),
        .default_handler = NULL,
        .default_user_data = NULL,
    };
    prospecta_http_server_t *srv = prospecta_http_server_create(&srv_cfg);
    if (srv == NULL) {
        fprintf(stderr, "failed to create HTTP server on %s:%u\n", host, port_u32);
        prospecta_embed_client_destroy(embed_client);
        prospecta_pg_pool_destroy(pool);
        return 1;
    }

    if (prospecta_ep_dream_feedback_register(srv, &state.dream_feedback_ctx) != 0 ||
        prospecta_ep_retain_banks_register(srv, &state.retain_banks_ctx) != 0 ||
        prospecta_ep_lookup_register(srv, &state.lookup_ctx) != 0 ||
        prospecta_ep_parity_register(srv, &state.parity_ctx) != 0) {
        fprintf(stderr, "failed to register HTTP routes\n");
        prospecta_http_server_destroy(srv);
        prospecta_embed_client_destroy(embed_client);
        prospecta_pg_pool_destroy(pool);
        return 1;
    }

    g_server = srv;
    struct sigaction sa = {0};
    sa.sa_handler = on_signal;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);

    fprintf(stderr, "prospecta-serve listening on %s:%u\n", host, (unsigned int)prospecta_http_server_port(srv));
    pthread_t worker;
    engine.embed = embed_client;
    bool background = getenv("PROSPECTA_DOCS_REINDEX_MODE") != NULL;
    if (background && pthread_create(&worker, NULL, index_worker, &engine) != 0) {
        fprintf(stderr, "cannot start document worker\n");
        g_server = NULL;
        prospecta_http_server_destroy(srv);
        prospecta_embed_client_destroy(embed_client);
        prospecta_pg_pool_destroy(pool);
        return 1;
    }
    int run_rc = prospecta_http_server_run(srv);
    if (background) {
        atomic_store(&worker_stop, true);
        pthread_join(worker, NULL);
    }

    g_server = NULL;
    prospecta_http_server_destroy(srv);
    prospecta_embed_client_destroy(embed_client);
    prospecta_pg_pool_destroy(pool);

    if (g_stop_requested) {
        return 0;
    }
    return run_rc == 0 ? 0 : 1;
}
