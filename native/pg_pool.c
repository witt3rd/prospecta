#define _POSIX_C_SOURCE 200809L
#include "pg_pool.h"

#include <errno.h>
#include <inttypes.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define PROSPECTA_PG_POOL_DEFAULT_MAX_SIZE 10u
#define PROSPECTA_PG_POOL_DEFAULT_IDLE_TIMEOUT_MS 60000u
#define PROSPECTA_PG_POOL_DEFAULT_ACQUIRE_TIMEOUT_MS 30000u
#define PROSPECTA_PG_POOL_DEFAULT_CONNECT_TIMEOUT_MS 10000u

typedef struct idle_slot {
    PGconn *conn;
    uint64_t returned_ms;
} idle_slot_t;

struct prospecta_pg_pool {
    char *conninfo;
    char *schema;
    uint32_t max_size;
    uint32_t idle_timeout_ms;
    uint32_t acquire_timeout_ms;
    uint32_t connect_timeout_ms;
    uint32_t statement_timeout_ms;

    pthread_mutex_t mu;
    pthread_cond_t cond;
    bool mu_init;
    bool cond_init;

    idle_slot_t *idle;
    size_t idle_count;

    uint32_t open_connections;
    uint32_t in_use;
    bool closed;

    bool reaper_started;
    pthread_t reaper_thread;
};

#include "pg_session.h"

static struct timespec monotonic_deadline_after_ms(uint32_t delta_ms) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    uint64_t add_sec = (uint64_t)delta_ms / 1000ull;
    uint64_t add_nsec = ((uint64_t)delta_ms % 1000ull) * 1000000ull;
    ts.tv_sec += (time_t)add_sec;
    ts.tv_nsec += (long)add_nsec;
    if (ts.tv_nsec >= 1000000000L) {
        ts.tv_sec += 1;
        ts.tv_nsec -= 1000000000L;
    }
    return ts;
}

static char *dup_cstr(const char *s) {
    if (s == NULL) {
        return NULL;
    }
    size_t len = strlen(s);
    char *out = malloc(len + 1u);
    if (out != NULL) {
        memcpy(out, s, len + 1u);
    }
    return out;
}

bool prospecta_pg_pool_validate_schema_name(const char *schema) {
    return validate_schema_name(schema);
}

static size_t reap_idle_locked(prospecta_pg_pool_t *pool, PGconn **stale_conns) {
    uint64_t now = monotonic_ms();
    size_t stale_count = 0u;
    size_t keep_count = 0u;

    for (size_t i = 0u; i < pool->idle_count; i++) {
        idle_slot_t slot = pool->idle[i];
        bool bad = (slot.conn == NULL || PQstatus(slot.conn) != CONNECTION_OK);
        bool expired = (now >= slot.returned_ms && (now - slot.returned_ms) >= (uint64_t)pool->idle_timeout_ms);
        if (bad || expired) {
            stale_conns[stale_count++] = slot.conn;
        } else {
            pool->idle[keep_count++] = slot;
        }
    }
    pool->idle_count = keep_count;
    pool->open_connections -= (uint32_t)stale_count;
    if (stale_count > 0u) {
        pthread_cond_broadcast(&pool->cond);
    }
    return stale_count;
}

static void *reaper_main(void *arg) {
    prospecta_pg_pool_t *pool = (prospecta_pg_pool_t *)arg;
    uint32_t interval_ms = pool->idle_timeout_ms / 2u;
    if (interval_ms < 25u) {
        interval_ms = 25u;
    } else if (interval_ms > 5000u) {
        interval_ms = 5000u;
    }

    for (;;) {
        pthread_mutex_lock(&pool->mu);
        if (pool->closed) {
            pthread_mutex_unlock(&pool->mu);
            return NULL;
        }
        struct timespec dl = monotonic_deadline_after_ms(interval_ms);
        (void)pthread_cond_timedwait(&pool->cond, &pool->mu, &dl);
        if (pool->closed) {
            pthread_mutex_unlock(&pool->mu);
            return NULL;
        }
        PGconn **stale = malloc((size_t)pool->max_size * sizeof(PGconn *));
        size_t stale_count = 0u;
        if (stale != NULL) {
            stale_count = reap_idle_locked(pool, stale);
        }
        pthread_mutex_unlock(&pool->mu);

        if (stale != NULL) {
            for (size_t i = 0u; i < stale_count; i++) {
                if (stale[i] != NULL) {
                    PQfinish(stale[i]);
                }
            }
            free(stale);
        }
    }
}

static void start_reaper_locked(prospecta_pg_pool_t *pool) {
    if (pool->reaper_started || pool->closed || pool->idle_timeout_ms == 0u) {
        return;
    }
    if (pthread_create(&pool->reaper_thread, NULL, reaper_main, pool) == 0) {
        pool->reaper_started = true;
    }
}

prospecta_pg_pool_status_t prospecta_pg_pool_create(
    const prospecta_pg_pool_config_t *config,
    prospecta_pg_pool_t **out_pool
) {
    if (out_pool == NULL) {
        return PROSPECTA_PG_POOL_ERR_INVALID_ARG;
    }
    *out_pool = NULL;

    if (config == NULL || config->conninfo == NULL || config->conninfo[0] == '\0') {
        return PROSPECTA_PG_POOL_ERR_INVALID_ARG;
    }

    const char *schema = NULL;
    if (config->schema != NULL && config->schema[0] != '\0') {
        if (!prospecta_pg_pool_validate_schema_name(config->schema)) {
            return PROSPECTA_PG_POOL_ERR_SCHEMA;
        }
        schema = config->schema;
    }

    prospecta_pg_pool_t *pool = calloc(1u, sizeof(*pool));
    if (pool == NULL) {
        return PROSPECTA_PG_POOL_ERR_OOM;
    }

    pool->max_size = config->max_size > 0u ? config->max_size : PROSPECTA_PG_POOL_DEFAULT_MAX_SIZE;
    pool->idle_timeout_ms = config->idle_timeout_ms > 0u
        ? config->idle_timeout_ms
        : PROSPECTA_PG_POOL_DEFAULT_IDLE_TIMEOUT_MS;
    pool->acquire_timeout_ms = config->acquire_timeout_ms > 0u
        ? config->acquire_timeout_ms
        : PROSPECTA_PG_POOL_DEFAULT_ACQUIRE_TIMEOUT_MS;
    pool->connect_timeout_ms = config->connect_timeout_ms > 0u
        ? config->connect_timeout_ms
        : PROSPECTA_PG_POOL_DEFAULT_CONNECT_TIMEOUT_MS;
    pool->statement_timeout_ms = config->statement_timeout_ms;

    if (schema != NULL) {
        pool->schema = dup_cstr(schema);
        if (pool->schema == NULL) {
            prospecta_pg_pool_destroy(pool);
            return PROSPECTA_PG_POOL_ERR_OOM;
        }
    }

    pool->conninfo = dup_cstr(config->conninfo);
    if (!pool->conninfo) {
        prospecta_pg_pool_destroy(pool);
        return PROSPECTA_PG_POOL_ERR_OOM;
    }

    pool->idle = calloc((size_t)pool->max_size, sizeof(idle_slot_t));
    if (pool->idle == NULL) {
        prospecta_pg_pool_destroy(pool);
        return PROSPECTA_PG_POOL_ERR_OOM;
    }

    pthread_condattr_t cattr;
    if (pthread_condattr_init(&cattr) != 0) {
        prospecta_pg_pool_destroy(pool);
        return PROSPECTA_PG_POOL_ERR_OOM;
    }
    if (pthread_condattr_setclock(&cattr, CLOCK_MONOTONIC) != 0) {
        pthread_condattr_destroy(&cattr);
        prospecta_pg_pool_destroy(pool);
        return PROSPECTA_PG_POOL_ERR_OOM;
    }
    int crc = pthread_cond_init(&pool->cond, &cattr);
    pthread_condattr_destroy(&cattr);
    if (crc != 0) {
        prospecta_pg_pool_destroy(pool);
        return PROSPECTA_PG_POOL_ERR_OOM;
    }
    pool->cond_init = true;

    if (pthread_mutex_init(&pool->mu, NULL) != 0) {
        prospecta_pg_pool_destroy(pool);
        return PROSPECTA_PG_POOL_ERR_OOM;
    }
    pool->mu_init = true;

    *out_pool = pool;
    return PROSPECTA_PG_POOL_OK;
}

void prospecta_pg_pool_close(prospecta_pg_pool_t *pool) {
    if (pool == NULL || !pool->mu_init) {
        return;
    }

    pthread_mutex_lock(&pool->mu);
    pool->closed = true;
    size_t count = pool->idle_count;
    PGconn **to_close = NULL;
    if (count > 0u) {
        to_close = malloc(count * sizeof(PGconn *));
        if (to_close != NULL) {
            for (size_t i = 0u; i < count; i++) {
                to_close[i] = pool->idle[i].conn;
            }
            pool->idle_count = 0u;
            pool->open_connections -= (uint32_t)count;
        }
    }
    bool join_reaper = pool->reaper_started;
    pthread_t reaper = pool->reaper_thread;
    pool->reaper_started = false;
    pthread_cond_broadcast(&pool->cond);
    pthread_mutex_unlock(&pool->mu);

    if (join_reaper) {
        pthread_join(reaper, NULL);
    }
    if (to_close != NULL) {
        for (size_t i = 0u; i < count; i++) {
            if (to_close[i] != NULL) {
                PQfinish(to_close[i]);
            }
        }
        free(to_close);
    }
}

void prospecta_pg_pool_destroy(prospecta_pg_pool_t *pool) {
    if (pool == NULL) {
        return;
    }
    prospecta_pg_pool_close(pool);
    if (pool->cond_init) {
        pthread_cond_destroy(&pool->cond);
    }
    if (pool->mu_init) {
        pthread_mutex_destroy(&pool->mu);
    }
    free(pool->idle);
    free(pool->conninfo);
    free(pool->schema);
    free(pool);
}

prospecta_pg_pool_status_t prospecta_pg_pool_acquire(
    prospecta_pg_pool_t *pool,
    PGconn **out_conn
) {
    return prospecta_pg_pool_acquire_for(pool, out_conn, UINT32_MAX);
}

prospecta_pg_pool_status_t prospecta_pg_pool_acquire_for(
    prospecta_pg_pool_t *pool, PGconn **out_conn, uint32_t budget_ms) {
    if (pool == NULL || out_conn == NULL) {
        return PROSPECTA_PG_POOL_ERR_INVALID_ARG;
    }
    *out_conn = NULL;

    uint64_t end = monotonic_ms() + budget_ms;
    uint32_t wait = pool->acquire_timeout_ms < budget_ms ? pool->acquire_timeout_ms : budget_ms;
    struct timespec deadline = monotonic_deadline_after_ms(wait);
    bool need_connect = false;
    PGconn *conn = NULL;

    pthread_mutex_lock(&pool->mu);
    for (;;) {
        if (pool->closed) {
            pthread_mutex_unlock(&pool->mu);
            return PROSPECTA_PG_POOL_ERR_CLOSED;
        }

        while (pool->idle_count > 0u) {
            idle_slot_t slot = pool->idle[--pool->idle_count];
            if (slot.conn == NULL || PQstatus(slot.conn) != CONNECTION_OK) {
                pool->open_connections--;
                PGconn *bad = slot.conn;
                pthread_mutex_unlock(&pool->mu);
                if (bad != NULL) {
                    PQfinish(bad);
                }
                pthread_mutex_lock(&pool->mu);
                continue;
            }
            pool->in_use++;
            conn = slot.conn;
            pthread_mutex_unlock(&pool->mu);
            *out_conn = conn;
            return PROSPECTA_PG_POOL_OK;
        }

        if (pool->open_connections < pool->max_size) {
            pool->open_connections++;
            pool->in_use++;
            need_connect = true;
            break;
        }

        int rc = pthread_cond_timedwait(&pool->cond, &pool->mu, &deadline);
        if (rc == ETIMEDOUT) {
            pthread_mutex_unlock(&pool->mu);
            return PROSPECTA_PG_POOL_ERR_TIMEOUT;
        }
    }
    pthread_mutex_unlock(&pool->mu);

    if (need_connect) {
        uint64_t now = monotonic_ms();
        uint64_t left = end > now ? end - now : 0;
        if (left) conn = connect_with_timeout(pool->conninfo, pool->schema, pool->statement_timeout_ms,
            left < pool->connect_timeout_ms ? (uint32_t)left : pool->connect_timeout_ms, NULL);
        if (conn == NULL) {
            pthread_mutex_lock(&pool->mu);
            pool->open_connections--;
            pool->in_use--;
            pthread_cond_signal(&pool->cond);
            pthread_mutex_unlock(&pool->mu);
            return PROSPECTA_PG_POOL_ERR_CONNECT;
        }

        pthread_mutex_lock(&pool->mu);
        bool closed_while_connecting = pool->closed;
        if (closed_while_connecting) {
            pool->open_connections--;
            pool->in_use--;
            pthread_cond_broadcast(&pool->cond);
        }
        pthread_mutex_unlock(&pool->mu);

        if (closed_while_connecting) {
            PQfinish(conn);
            return PROSPECTA_PG_POOL_ERR_CLOSED;
        }
    }

    *out_conn = conn;
    return PROSPECTA_PG_POOL_OK;
}

void prospecta_pg_pool_release(prospecta_pg_pool_t *pool, PGconn *conn) {
    if (pool == NULL || conn == NULL) {
        return;
    }

    bool keep = false;
    if (PQstatus(conn) == CONNECTION_OK) {
        PGTransactionStatusType tx = PQtransactionStatus(conn);
        if (tx == PQTRANS_INTRANS || tx == PQTRANS_INERROR) {
            PGresult *rb = PQexec(conn, "ROLLBACK");
            if (rb != NULL) {
                PQclear(rb);
            }
            tx = PQtransactionStatus(conn);
        }
        keep = (PQstatus(conn) == CONNECTION_OK && tx == PQTRANS_IDLE);
    }

    pthread_mutex_lock(&pool->mu);
    if (pool->in_use > 0u) {
        pool->in_use--;
    }
    if (keep && !pool->closed && pool->idle_count < (size_t)pool->max_size) {
        pool->idle[pool->idle_count++] = (idle_slot_t){
            .conn = conn,
            .returned_ms = monotonic_ms(),
        };
        start_reaper_locked(pool);
        pthread_cond_signal(&pool->cond);
        pthread_mutex_unlock(&pool->mu);
        return;
    }
    if (pool->open_connections > 0u) {
        pool->open_connections--;
    }
    pthread_cond_signal(&pool->cond);
    pthread_mutex_unlock(&pool->mu);

    PQfinish(conn);
}

void prospecta_pg_pool_discard(prospecta_pg_pool_t *pool, PGconn *conn) {
    if (pool == NULL || conn == NULL) {
        return;
    }

    pthread_mutex_lock(&pool->mu);
    if (pool->in_use > 0u) {
        pool->in_use--;
    }
    if (pool->open_connections > 0u) {
        pool->open_connections--;
    }
    pthread_cond_signal(&pool->cond);
    pthread_mutex_unlock(&pool->mu);

    PQfinish(conn);
}

size_t prospecta_pg_pool_reap_idle(prospecta_pg_pool_t *pool) {
    if (pool == NULL) {
        return 0u;
    }
    PGconn **stale = malloc((size_t)pool->max_size * sizeof(PGconn *));
    if (stale == NULL) {
        return 0u;
    }

    pthread_mutex_lock(&pool->mu);
    size_t stale_count = reap_idle_locked(pool, stale);
    pthread_mutex_unlock(&pool->mu);

    for (size_t i = 0u; i < stale_count; i++) {
        if (stale[i] != NULL) {
            PQfinish(stale[i]);
        }
    }
    free(stale);
    return stale_count;
}

prospecta_pg_pool_status_t prospecta_pg_pool_stats(
    prospecta_pg_pool_t *pool,
    prospecta_pg_pool_stats_t *out_stats
) {
    if (pool == NULL || out_stats == NULL) {
        return PROSPECTA_PG_POOL_ERR_INVALID_ARG;
    }
    pthread_mutex_lock(&pool->mu);
    out_stats->max_size = pool->max_size;
    out_stats->open_connections = pool->open_connections;
    out_stats->in_use = pool->in_use;
    out_stats->idle = (uint32_t)pool->idle_count;
    out_stats->closed = pool->closed;
    pthread_mutex_unlock(&pool->mu);
    return PROSPECTA_PG_POOL_OK;
}

const char *prospecta_pg_pool_schema(const prospecta_pg_pool_t *pool) {
    return pool != NULL ? pool->schema : NULL;
}

const char *prospecta_pg_pool_status_str(prospecta_pg_pool_status_t status) {
    switch (status) {
    case PROSPECTA_PG_POOL_OK: return "ok";
    case PROSPECTA_PG_POOL_ERR_INVALID_ARG: return "invalid_arg";
    case PROSPECTA_PG_POOL_ERR_OOM: return "oom";
    case PROSPECTA_PG_POOL_ERR_CLOSED: return "closed";
    case PROSPECTA_PG_POOL_ERR_TIMEOUT: return "timeout";
    case PROSPECTA_PG_POOL_ERR_CONNECT: return "connect";
    case PROSPECTA_PG_POOL_ERR_SCHEMA: return "schema";
    default: return "unknown";
    }
}
