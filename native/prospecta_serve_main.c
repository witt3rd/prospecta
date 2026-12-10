#define _POSIX_C_SOURCE 200809L

#include "embed_client.h"
#include "ep_dream_feedback.h"
#include "http_server.h"
#include "json_min.h"
#include "pg_migrate.h"
#include "pg_pool.h"
#include "prospecta_core.h"

#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define DEFAULT_BANK_ID "prospecta"
#define DEFAULT_HOST "127.0.0.1"
#define DEFAULT_PORT 8080u
#define DEFAULT_POOL_MAX 10u
#define DEFAULT_POOL_IDLE_SEC 60u
#define DEFAULT_REQ_TIMEOUT_SEC 30u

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

typedef struct serve_state {
    prospecta_pg_pool_t *pool;
    prospecta_embed_client_t *embed_client;
    const char *default_bank_id;
    bool zdr_attested;
    prospecta_ep_dream_feedback_ctx_t dream_feedback_ctx;
} serve_state_t;

static void handle_banks_list(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    (void)req;
    serve_state_t *st = (serve_state_t *)user_data;
    if (st == NULL || st->pool == NULL) {
        prospecta_http_res_set_error(res, 503, "database pool not configured");
        return;
    }
    PGconn *conn = NULL;
    if (prospecta_pg_pool_acquire(st->pool, &conn) != PROSPECTA_PG_POOL_OK || conn == NULL) {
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
        prospecta_pg_pool_release(st->pool, conn);
        prospecta_http_res_set_error(res, 500, "failed to list banks");
        return;
    }
    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append(&sb, "{\"banks\":[");
    int nrows = PQntuples(pg);
    for (int i = 0; i < nrows; i++) {
        if (i > 0) jmin_sb_append_char(&sb, ',');
        jmin_sb_append(&sb, "{\"bank_id\":");
        jmin_sb_append_json_str(&sb, PQgetvalue(pg, i, 0));
        jmin_sb_append(&sb, ",\"embedding_dim\":");
        jmin_sb_append_json_i64(&sb, strtoll(PQgetvalue(pg, i, 1), NULL, 10));
        jmin_sb_append(&sb, ",\"embedding_model_id\":");
        jmin_sb_append_json_str_or_null(&sb, PQgetisnull(pg, i, 2) ? NULL : PQgetvalue(pg, i, 2));
        jmin_sb_append(&sb, ",\"mission\":");
        jmin_sb_append_json_str_or_null(&sb, PQgetisnull(pg, i, 3) ? NULL : PQgetvalue(pg, i, 3));
        jmin_sb_append(&sb, ",\"retain_mission\":");
        jmin_sb_append_json_str_or_null(&sb, PQgetisnull(pg, i, 4) ? NULL : PQgetvalue(pg, i, 4));
        jmin_sb_append(&sb, ",\"profile\":");
        jmin_sb_append_json_str(&sb, PQgetvalue(pg, i, 7));
        jmin_sb_append(&sb, ",\"profile_config\":");
        jmin_sb_append(&sb, PQgetvalue(pg, i, 8));
        jmin_sb_append(&sb, ",\"created_at\":");
        jmin_sb_append_json_str_or_null(&sb, PQgetisnull(pg, i, 5) ? NULL : PQgetvalue(pg, i, 5));
        jmin_sb_append(&sb, ",\"updated_at\":");
        jmin_sb_append_json_str_or_null(&sb, PQgetisnull(pg, i, 6) ? NULL : PQgetvalue(pg, i, 6));
        jmin_sb_append_char(&sb, '}');
    }
    jmin_sb_append(&sb, "]}");
    PQclear(pg);
    prospecta_pg_pool_release(st->pool, conn);

    if (sb.oom) {
        jmin_sb_free(&sb);
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    size_t len = sb.len;
    char *json = jmin_sb_take(&sb);
    prospecta_http_res_set_json_owned(res, 200, json, len);
}

static void handle_not_implemented(
    const prospecta_http_request_t *req,
    prospecta_http_response_t *res,
    void *user_data
) {
    (void)req;
    (void)user_data;
    prospecta_http_res_set_error(res, 501, "endpoint not yet linked in bare-metal prospecta-serve");
}

static void print_usage(FILE *out) {
    fprintf(
        out,
        "Usage: prospecta-serve [options]\n"
        "Options:\n"
        "  --help, -h       Show this help message and exit\n"
        "  --version, -V    Print version and ABI info and exit\n"
        "  --check-core     Initialize Lean 4.35 core and print ping status\n"
        "\n"
        "Environment:\n"
        "  DATABASE_URL               Required Postgres connection URI\n"
        "  PROSPECTA_SCHEMA           Optional shared-database Postgres schema\n"
        "  PROSPECTA_BANK             Default bank id (default: prospecta)\n"
        "  PROSPECTA_SERVICE_HOST     Bind address (default: 127.0.0.1)\n"
        "  PROSPECTA_SERVICE_PORT     Bind port (default: 8080)\n"
        "  PROSPECTA_SERVICE_TOKEN    Bearer token (required for non-loopback bind)\n"
        "  PROSPECTA_DB_POOL_MAX      Max DB connections (default: 10)\n"
        "  PROSPECTA_DB_POOL_IDLE_SECONDS  Idle eviction threshold (default: 60)\n"
        "  PROSPECTA_REQUEST_TIMEOUT  Pool acquire timeout in seconds (default: 30)\n"
        "  PROSPECTA_EMBED_BASE_URL   Optional OpenAI-compatible embeddings base URL\n"
        "  PROSPECTA_EMBED_MODEL      Embedding model name (when embedder configured)\n"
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

    if (prospecta_core_init() != 0) {
        fprintf(stderr, "failed to initialize Lean 4.35 core\n");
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
    const char *embed_url = getenv("PROSPECTA_EMBED_BASE_URL");
    const char *embed_model = getenv("PROSPECTA_EMBED_MODEL");
    if (embed_url != NULL && embed_url[0] != '\0' && embed_model != NULL && embed_model[0] != '\0') {
        const char *api_key = getenv("OPENROUTER_API_KEY");
        prospecta_embed_config_t ecfg = {
            .base_url = embed_url,
            .api_key = (api_key != NULL && api_key[0] != '\0') ? api_key : NULL,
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
    }

    const char *zdr = getenv("PROSPECTA_ZDR_ATTESTED");
    serve_state_t state = {
        .pool = pool,
        .embed_client = embed_client,
        .default_bank_id = default_bank,
        .zdr_attested = (zdr != NULL && strcmp(zdr, "1") == 0),
        .dream_feedback_ctx = {
            .pool = pool,
            .default_bank_id = default_bank,
            .promote_fn = NULL,
            .promote_user_data = NULL,
        },
    };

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
        prospecta_http_server_route(srv, "GET", "/banks", handle_banks_list, &state) != 0 ||
        prospecta_http_server_route_ex(srv, "POST", "/retain", handle_not_implemented, &state, 0u, true) != 0 ||
        prospecta_http_server_route(srv, "POST", "/lookup", handle_not_implemented, &state) != 0 ||
        prospecta_http_server_route_ex(srv, "POST", "/lung-memory/1", handle_not_implemented, &state, 0u, true) != 0) {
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
    int run_rc = prospecta_http_server_run(srv);

    g_server = NULL;
    prospecta_http_server_destroy(srv);
    prospecta_embed_client_destroy(embed_client);
    prospecta_pg_pool_destroy(pool);

    if (g_stop_requested) {
        return 0;
    }
    return run_rc == 0 ? 0 : 1;
}
