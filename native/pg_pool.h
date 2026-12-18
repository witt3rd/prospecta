#ifndef PROSPECTA_PG_POOL_H
#define PROSPECTA_PG_POOL_H

#include <libpq-fe.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum prospecta_pg_pool_status {
    PROSPECTA_PG_POOL_OK = 0,
    PROSPECTA_PG_POOL_ERR_INVALID_ARG = 1,
    PROSPECTA_PG_POOL_ERR_OOM = 2,
    PROSPECTA_PG_POOL_ERR_CLOSED = 3,
    PROSPECTA_PG_POOL_ERR_TIMEOUT = 4,
    PROSPECTA_PG_POOL_ERR_CONNECT = 5,
    PROSPECTA_PG_POOL_ERR_SCHEMA = 6
} prospecta_pg_pool_status_t;

typedef struct prospecta_pg_pool_config {
    const char *conninfo;          /* required non-empty libpq connection string or URI */
    const char *schema;            /* optional; if non-NULL and non-empty, scopes search_path */
    uint32_t max_size;             /* 0 -> default (10) */
    uint32_t idle_timeout_ms;      /* 0 -> default (60000); idle eviction threshold in ms */
    uint32_t acquire_timeout_ms;   /* 0 -> default (30000); wait timeout when pool is full */
    uint32_t connect_timeout_ms;   /* 0 -> default (10000); libpq connect timeout in ms */
    uint32_t statement_timeout_ms; /* 0 -> unset; otherwise adds -c statement_timeout=<ms> */
} prospecta_pg_pool_config_t;

typedef struct prospecta_pg_pool prospecta_pg_pool_t;

typedef struct prospecta_pg_pool_stats {
    uint32_t max_size;
    uint32_t open_connections;
    uint32_t in_use;
    uint32_t idle;
    bool closed;
} prospecta_pg_pool_stats_t;

/**
 * Validate a Postgres schema identifier for shared-database search_path scoping.
 * Must match ^[a-z_][a-z0-9_]{0,62}$ and must not be "public", "information_schema",
 * or start with "pg_".
 */
bool prospecta_pg_pool_validate_schema_name(const char *schema);

/**
 * Create a bounded, thread-safe libpq connection pool.
 * On success returns PROSPECTA_PG_POOL_OK and sets *out_pool.
 * On failure sets *out_pool = NULL and returns an error status.
 */
prospecta_pg_pool_status_t prospecta_pg_pool_create(
    const prospecta_pg_pool_config_t *config,
    prospecta_pg_pool_t **out_pool
);

/**
 * Close the pool: mark closed, wake any blocked acquirers with PROSPECTA_PG_POOL_ERR_CLOSED,
 * close all idle connections, and stop the background idle-eviction thread.
 * Borrowed connections are closed when returned via release/discard.
 * Passing NULL is a no-op.
 */
void prospecta_pg_pool_close(prospecta_pg_pool_t *pool);

/**
 * Close (if not already closed) and free the pool. Passing NULL is a no-op.
 * Callers must have returned all borrowed connections before destroying the pool.
 */
void prospecta_pg_pool_destroy(prospecta_pg_pool_t *pool);

/**
 * Borrow a connection from the pool, waiting up to acquire_timeout_ms if all
 * max_size connections are in use.
 * Returns PROSPECTA_PG_POOL_OK and sets *out_conn on success.
 */
prospecta_pg_pool_status_t prospecta_pg_pool_acquire_for(
    prospecta_pg_pool_t *pool, PGconn **out_conn, uint32_t budget_ms);
prospecta_pg_pool_status_t prospecta_pg_pool_acquire(
    prospecta_pg_pool_t *pool,
    PGconn **out_conn
);

/**
 * Return a borrowed connection to the pool.
 * If the connection is in an open/failed transaction, ROLLBACK is issued first.
 * Unhealthy connections or connections returned to a closed pool are finished instead.
 */
void prospecta_pg_pool_release(prospecta_pg_pool_t *pool, PGconn *conn);

/**
 * Close and discard a borrowed connection instead of returning it to the idle list,
 * freeing its slot in the pool.
 */
void prospecta_pg_pool_discard(prospecta_pg_pool_t *pool, PGconn *conn);

/**
 * Evict idle connections that have been idle for at least idle_timeout_ms
 * (or are no longer CONNECTION_OK). Returns the number of connections closed.
 */
size_t prospecta_pg_pool_reap_idle(prospecta_pg_pool_t *pool);

/**
 * Snapshot pool counters in a thread-safe manner.
 */
prospecta_pg_pool_status_t prospecta_pg_pool_stats(
    prospecta_pg_pool_t *pool,
    prospecta_pg_pool_stats_t *out_stats
);

/**
 * Return the effective libpq conninfo string (including search_path options if configured),
 * owned by `pool`, or NULL if `pool` is NULL.
 */
const char *prospecta_pg_pool_conninfo(const prospecta_pg_pool_t *pool);

/**
 * Return the configured schema name owned by `pool`, or NULL if none / `pool` is NULL.
 */
const char *prospecta_pg_pool_schema(const prospecta_pg_pool_t *pool);

/**
 * Return a static human-readable name for a status code.
 */
const char *prospecta_pg_pool_status_str(prospecta_pg_pool_status_t status);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_PG_POOL_H */
