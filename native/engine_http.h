#ifndef PROSPECTA_ENGINE_HTTP_H
#define PROSPECTA_ENGINE_HTTP_H
#include "engine.h"
#include "http_server.h"
#include <stdlib.h>
#include <string.h>

/* Shared transport binding. SQL and state transitions are never HTTP fields. */
static inline void engine_http_ex(const engine_host_t *host, const char *command, const char *bank,
                               const void *bytes, size_t length, prospecta_http_response_t *res, bool attested) {
    char *reply = NULL;
    bool structured;
    int code = prospecta_engine_run_ex(host, command, bank, bytes, length, &reply, attested, &structured);
    if ((structured || code == 200) && reply) prospecta_http_res_set_json_owned(res, code, reply, strlen(reply));
    else {
        prospecta_http_res_set_error(res, code, reply ? reply : "engine unavailable");
        free(reply);
    }
}
static inline void engine_http(const engine_host_t *host, const char *command, const char *bank,
                               const void *bytes, size_t length, prospecta_http_response_t *res) {
    engine_http_ex(host, command, bank, bytes, length, res, false);
}

/* Preserve the distinction between absent and present-but-empty fields. */
static inline void engine_http_query(const engine_host_t *host, const char *command, const char *bank,
                                     const char *query, const char *const *keys,
                                     prospecta_http_response_t *res) {
    if (!query) query = "";
    if (strstr(query, "%00")) {
        prospecta_http_res_set_error(res, 400, "invalid query parameter");
        return;
    }
    size_t size = strlen(query) + 1;
    char *field = malloc(size);
    if (!field) {
        prospecta_http_res_set_error(res, 500, "out of memory");
        return;
    }
    jmin_sb_t request;
    jmin_sb_init(&request);
    jmin_sb_append_char(&request, '{');
    for (size_t i = 0; keys[i]; ++i) {
        if (i) jmin_sb_append_char(&request, ',');
        jmin_sb_append_json_str(&request, keys[i]);
        jmin_sb_append_char(&request, ':');
        bool found = prospecta_http_query_param(query, keys[i], field, size);
        jmin_sb_append_json_str_or_null(&request, found ? field : NULL);
    }
    jmin_sb_append_char(&request, '}');
    free(field);
    if (request.oom) prospecta_http_res_set_error(res, 500, "out of memory");
    else engine_http(host, command, bank, request.data, request.len, res);
    jmin_sb_free(&request);
}
#endif
