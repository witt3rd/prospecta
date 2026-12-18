#define _POSIX_C_SOURCE 200809L
#include "pg_migrate.h"
#include "engine_sql.h"
#include <inttypes.h>
#include <stdio.h>
#include <string.h>

/* Compatibility ABI: caller supplies one dedicated autocommit session.
 * No provider, pool or HTTP dependencies in the migration executable. */
static prospecta_pg_migrate_status_t session(PGconn *conn, const char *op, const char *payload) {
    if (!conn || PQtransactionStatus(conn) != PQTRANS_IDLE) return PROSPECTA_PG_MIGRATE_ERR_INVALID_ARG;
    program_t *p = engine_start(op, "", payload, strlen(payload), 0, false);
    prospecta_pg_migrate_status_t result = PROSPECTA_PG_MIGRATE_ERR_SQL;
    while (p) {
        jmin_val_t *effect = engine_inspect(p);
        const char *kind = jmin_obj_get_str(effect, "op", "");
        if (!strcmp(kind, "sql")) {
            p = sql_step(p, conn, jmin_obj_get_str(effect, "text", NULL), jmin_obj_get(effect, "params"));
        } else if (!strcmp(kind, "sleep")) {
            p = sleep_step(p, effect);
        } else {
            if (!strcmp(kind, "reply")) {
                int64_t status = jmin_obj_get_i64(effect, "status", 500);
                if (status == 200) result = PROSPECTA_PG_MIGRATE_OK;
                if (status == 503) result = PROSPECTA_PG_MIGRATE_ERR_LOCK;
            }
            jmin_free(effect);
            break;
        }
        jmin_free(effect);
    }
    engine_drop(p);
    return result;
}

static prospecta_pg_migrate_status_t batch(PGconn *conn, const char *op, uint32_t size) {
    char payload[32];
    snprintf(payload, sizeof(payload), "{\"batch\":%" PRIu32 "}", size);
    return session(conn, op, payload);
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_finish_0004(PGconn *conn, uint32_t size) {
    return batch(conn, "build.chunks", size);
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_finish_0005(PGconn *conn, uint32_t size) {
    return batch(conn, "build.filters", size);
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_ensure_exact_tsv_index(PGconn *conn, bool rebuild) {
    return session(conn, "build.exact", rebuild ? "{\"rebuild\":true}" : "{}");
}

prospecta_pg_migrate_status_t prospecta_pg_migrate_ensure_bank_lexical_indexes(PGconn *conn) {
    return session(conn, "build.lexical", "{}");
}
