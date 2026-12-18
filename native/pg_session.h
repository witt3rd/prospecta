#pragma once
#include "engine.h"
#include <libpq-fe.h>
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

/* Shared by the pool and dedicated migration sessions. No application SQL. */
static inline bool validate_schema_name(const char *schema) {
    if (!schema || !*schema) return false;
    program_t *p = engine_start("schema.validate", schema, "{}", 2, 0, false);
    if (!p) return false;
    jmin_val_t *v = engine_inspect(p);
    bool valid = jmin_obj_get_i64(v, "status", 500) == 200;
    jmin_free(v);
    engine_drop(p);
    return valid;
}

static inline uint64_t monotonic_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ull + (uint64_t)(ts.tv_nsec / 1000000ull);
}

static inline PGconn *connect_with_timeout(const char *conninfo, const char *schema,
        uint32_t statement_ms, uint32_t timeout_ms, char **error) {
    /* libpq expands the URI/keyword string first. Override only when scoped.
     * Schema is validated before use (63 ASCII bytes), timeout is uint32. */
    char options[160] = "";
    if (schema) snprintf(options, sizeof(options), "-c search_path=\"%s\",public -c prospecta.shared=on", schema);
    size_t n = strlen(options);
    if (statement_ms) snprintf(options + n, sizeof(options) - n, "%s-c statement_timeout=%" PRIu32,
                               n ? " " : "", statement_ms);
    const char *keys[] = {"dbname", "options", NULL};
    const char *values[] = {conninfo, *options ? options : NULL, NULL};
    uint64_t deadline = monotonic_ms() + timeout_ms;
    PGconn *conn = PQconnectStartParams(keys, values, 1);
    const char *msg = NULL;
    PostgresPollingStatusType state = PGRES_POLLING_WRITING;
    while (conn && PQstatus(conn) != CONNECTION_BAD && state != PGRES_POLLING_FAILED) {
        if (state == PGRES_POLLING_OK || PQstatus(conn) == CONNECTION_OK) return conn;
        uint64_t now = monotonic_ms();
        if (now >= deadline) { msg = "Postgres connection timed out"; break; }
        int fd = PQsocket(conn);
        if (fd < 0) { msg = "Postgres connection socket unavailable"; break; }
        if (state == PGRES_POLLING_READING || state == PGRES_POLLING_WRITING) {
            struct pollfd pfd = {.fd = fd, .events = state == PGRES_POLLING_READING ? POLLIN : POLLOUT};
            uint64_t left = deadline - now;
            int rc = poll(&pfd, 1, left > INT_MAX ? INT_MAX : (int)left);
            if (!rc || (rc < 0 && errno == EINTR)) continue;
            if (rc < 0) { msg = "poll() failed while connecting to Postgres"; break; }
        }
        state = PQconnectPoll(conn);
    }
    if (!msg && conn) msg = PQerrorMessage(conn);
    if (error) *error = strdup(msg && *msg ? msg : "Postgres connection failed");
    PQfinish(conn);
    return NULL;
}
