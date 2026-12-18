/* Test-only consumer of the same engine object as prospecta-serve. No HTTP,
 * Python API, SQL statements, bank rules or application-specific bindings. */
#include "engine.h"
#include "pg_migrate.h"
#include <libpq-fe.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    const char *url = getenv("ENGINE_FIXTURE_DB");
    if (argc != 4) return 2;
    const char *directory = getenv("ENGINE_FIXTURE_MIGRATIONS");
    if (directory) {
        prospecta_pg_migrate_config_t cfg = {.conninfo = url, .schema = argv[2], .migrations_dir = directory};
        prospecta_pg_migrate_result_t report;
        int code = prospecta_pg_migrate_run(&cfg, &report);
        printf("%d %zu %zu %d\n", code, report.applied_count, report.skipped_count, report.highest_version);
        prospecta_pg_migrate_result_free(&report);
        return 0;
    }
    PGconn *db = url ? PQconnectdb(url) : NULL;
    if (url && (!db || PQstatus(db) != CONNECTION_OK)) return 3;
    const char *provider = getenv("ENGINE_FIXTURE_EMBED_URL");
    prospecta_embed_config_t config = {.base_url = provider, .model = "fixture"};
    engine_host_t host = {.borrowed = db, .embed = provider ? prospecta_embed_client_create(&config) : NULL};
    if (provider && !host.embed) return 5;
    char *body = NULL;
    int status = prospecta_engine_run(&host, argv[1], argv[2], argv[3], strlen(argv[3]), &body);
    if (!body || (db && PQtransactionStatus(db) != PQTRANS_IDLE)) return 4;
    printf("%d\n%s\n", status, body);
    free(body);
    if (host.embed) prospecta_embed_client_destroy(host.embed);
    if (db) PQfinish(db);
    return 0;
}
