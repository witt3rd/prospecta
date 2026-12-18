#ifndef PROSPECTA_ENGINE_HTTP_H
#define PROSPECTA_ENGINE_HTTP_H
#include "engine.h"
#include "http_server.h"
#include <stdlib.h>
#include <string.h>

/* Shared transport binding. SQL and state transitions are never HTTP fields. */
static inline void engine_http(const engine_host_t *host, const char *command, const char *bank,
                               const void *bytes, size_t length, prospecta_http_response_t *res) {
    char *reply = NULL;
    int code = prospecta_engine_run(host, command, bank, bytes, length, &reply);
    if (code == 200 && reply) prospecta_http_res_set_json_owned(res, code, reply, strlen(reply));
    else {
        prospecta_http_res_set_error(res, code, reply ? reply : "engine unavailable");
        free(reply);
    }
}
#endif
