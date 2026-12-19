#ifndef PROSPECTA_ENGINE_H
#define PROSPECTA_ENGINE_H

#include "embed_client.h"
#include <stdbool.h>
#include "json_min.h"

/* One command ABI. An instruction is owned until jmin_free; advance consumes
 * the previous program. No client can supply SQL or deserialize a continuation. */
typedef struct prospecta_program program_t;
program_t *engine_start(const char *op, const char *bank, const void *bytes, size_t length,
                        uint32_t dimension, bool can_embed);
jmin_val_t *engine_inspect(program_t *program);
program_t *engine_advance(program_t *program, bool success, const char *tag,
                          const char *const *cells, size_t count, size_t width, uint32_t dim);
program_t *engine_child(program_t *p, size_t i);
void engine_drop(program_t *program);

typedef struct {
    struct prospecta_pg_pool *pool;
    struct pg_conn *borrowed;
    prospecta_embed_client_t *embed;
    uint32_t dimension;
} engine_host_t;

/* Optional second, dedicated input session. Caller must close it on return.
 * Never inherited by HTTP routes or parallel jobs. */
int prospecta_engine_run_input(const engine_host_t *host, struct pg_conn *input,
                               const char *op, const char *bank, const void *bytes,
                               size_t length, char **body);

/* Trusted service attestation is supplied by the host, never command data.
 * A structured failure has a JSON body even when the status is not 200. */
int prospecta_engine_run_ex(const engine_host_t *host, const char *op, const char *bank,
                            const void *bytes, size_t length, char **body, bool attested, bool *structured);

/* Non-HTTP entry point. The caller owns *body (JSON on success or structured failure, otherwise text on
 * failure), and retains ownership of a supplied connection and its transaction. */
int prospecta_engine_run(const engine_host_t *host, const char *op, const char *bank,
                         const void *bytes, size_t length, char **body);
#endif
