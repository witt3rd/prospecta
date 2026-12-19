#include "cli_migrate.h"
#include <libpq-fe.h>

/* Let libpq decode URI and keyword DSNs. Never copy passwords into argv or
 * print parse diagnostics containing the original string. Fail closed if an
 * explicit parameter cannot be represented in the child environment. */
lean_object *prospecta_cli_pg_env(lean_object *settings, const char *conninfo) {
    if (!conninfo) return settings;
    PQconninfoOption *params = PQconninfoParse(conninfo, NULL);
    if (!params) return settings;
    for (PQconninfoOption *p = params; p->keyword; ++p) {
        if (p->val && (!p->envvar || !*p->envvar)) {
            PQconninfoFree(params);
            return settings;
        }
    }
    for (PQconninfoOption *p = params; p->keyword; ++p) {
        if (!p->val) continue;
        settings = lean_array_push(settings, lean_mk_string(p->envvar));
        settings = lean_array_push(settings, lean_mk_string(p->val));
    }
    PQconninfoFree(params);
    return settings;
}
