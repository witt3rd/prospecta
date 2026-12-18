/* Test-only consumer of the same engine object as prospecta-serve. No HTTP,
 * Python API, SQL statements, bank rules or application-specific bindings. */
#include "engine.h"
#include <libpq-fe.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    const char *url = getenv("ENGINE_FIXTURE_DB");
    if (argc != 4) return 2;
    PGconn *db = url ? PQconnectdb(url) : NULL;
    if (url && (!db || PQstatus(db) != CONNECTION_OK)) return 3;
    engine_host_t host = {.borrowed = db};
    char *body = NULL;
    int status = prospecta_engine_run(&host, argv[1], argv[2], argv[3], strlen(argv[3]), &body);
    if (!body || (db && PQtransactionStatus(db) != PQTRANS_IDLE)) return 4;
    printf("%d\n%s\n", status, body);
    free(body);
    if (db) PQfinish(db);
    return 0;
}
