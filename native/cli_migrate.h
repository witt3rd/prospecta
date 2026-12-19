#ifndef PROSPECTA_CLI_MIGRATE_H
#define PROSPECTA_CLI_MIGRATE_H
#include <lean/lean.h>

/* Append libpq environment pairs to the local CLI settings (consumes settings). */
lean_object *prospecta_cli_pg_env(lean_object *settings, const char *conninfo);
#endif
