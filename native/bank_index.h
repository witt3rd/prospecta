#ifndef PROSPECTA_BANK_INDEX_H
#define PROSPECTA_BANK_INDEX_H

#include "prospecta_core.h"
#include <libpq-fe.h>
#include <string.h>

/* Long names need the database's existing MD5 suffix. Pass it back to Lean;
 * neither identifier construction nor truncation is implemented here. */
static inline char *bank_index_render(PGconn *conn, const char *bank, const char *stem, uint64_t dim) {
    char *rendered = prospecta_bank_index(bank, stem, "", dim);
    if (!rendered || *rendered) return rendered;
    prospecta_core_free(rendered);
    PGresult *r = PQexecParams(conn, "SELECT left(pg_catalog.md5($1::text), 8)",
                               1, NULL, &bank, NULL, NULL, 0);
    rendered = NULL;
    if (r && PQresultStatus(r) == PGRES_TUPLES_OK && PQntuples(r) == 1)
        rendered = prospecta_bank_index(bank, stem, PQgetvalue(r, 0, 0), dim);
    PQclear(r);
    if (rendered && !*rendered) { prospecta_core_free(rendered); return NULL; }
    return rendered;
}

static inline bool bank_index_name(PGconn *conn, const char *bank, const char *stem, char out[64]) {
    char *name = bank_index_render(conn, bank, stem, 0);
    if (!name) return false;
    size_t n = strlen(name);
    if (n < 64) memcpy(out, name, n + 1);
    prospecta_core_free(name);
    return n < 64;
}
#endif
