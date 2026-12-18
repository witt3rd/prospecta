#define _POSIX_C_SOURCE 200809L

#include "ep_retain_db.h"
#include "json_min.h"
#include "prospecta_core.h"

#include <ctype.h>
#include <inttypes.h>
#include "pg_vector.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* =========================================================================
 * Internal helpers
 * ========================================================================= */

static char *dup_str(const char *s) {
    if (s == NULL) {
        return NULL;
    }
    size_t n = strlen(s);
    char *p = malloc(n + 1u);
    if (p != NULL) {
        memcpy(p, s, n + 1u);
    }
    return p;
}

static char *dup_fmt(const char *prefix, const char *detail) {
    if (detail == NULL || detail[0] == '\0') {
        return dup_str(prefix);
    }
    size_t p_len = strlen(prefix);
    size_t d_len = strlen(detail);
    char *out = malloc(p_len + d_len + 1u);
    if (out != NULL) {
        memcpy(out, prefix, p_len);
        memcpy(out + p_len, detail, d_len + 1u);
    }
    return out;
}

static bool is_blank(const char *s) {
    if (s == NULL) {
        return true;
    }
    for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; p++) {
        if (!isspace(*p)) {
            return false;
        }
    }
    return true;
}

static void set_result_error(
    prospecta_retain_db_result_t *res,
    prospecta_retain_db_status_t st,
    const char *msg
) {
    res->status = st;
    free(res->error_message);
    res->error_message = dup_str(msg);
}

static bool exec_pg_ok(PGresult *pg, ExecStatusType expected) {
    if (pg == NULL) {
        return false;
    }
    return PQresultStatus(pg) == expected;
}

/* =========================================================================
 * Public helpers: chunking, vector formatting, PG text[] formatting
 * ========================================================================= */

void prospecta_retain_chunks_free(prospecta_retain_chunk_t *chunks, size_t count) {
    if (chunks == NULL) {
        return;
    }
    for (size_t i = 0u; i < count; i++) {
        free(chunks[i].content);
    }
    free(chunks);
}

prospecta_retain_db_status_t prospecta_retain_chunk_body(
    const char *body,
    uint64_t body_offset,
    uint32_t max_chars,
    int32_t overlap,
    prospecta_retain_chunk_t **out_chunks,
    size_t *out_count,
    char **out_err
) {
    if (out_err != NULL) {
        *out_err = NULL;
    }
    if (out_chunks == NULL || out_count == NULL) {
        if (out_err != NULL) {
            *out_err = dup_str("out_chunks and out_count must not be NULL");
        }
        return PROSPECTA_RETAIN_DB_ERR_INVALID_ARG;
    }
    *out_chunks = NULL;
    *out_count = 0u;

    if (body == NULL) {
        if (out_err != NULL) {
            *out_err = dup_str("body must not be NULL");
        }
        return PROSPECTA_RETAIN_DB_ERR_INVALID_ARG;
    }
    if (is_blank(body)) {
        return PROSPECTA_RETAIN_DB_OK;
    }

    if (prospecta_core_init() != 0) {
        if (out_err != NULL) {
            *out_err = dup_str("libprospecta_core initialization failed");
        }
        return PROSPECTA_RETAIN_DB_ERR_CORE;
    }

    uint32_t eff_max = max_chars > 0u ? max_chars : PROSPECTA_RETAIN_CHUNK_MAX_CHARS;
    int32_t eff_overlap = overlap >= 0 ? overlap : PROSPECTA_RETAIN_CHUNK_OVERLAP;

    char *lean_json = prospecta_chunk_paragraphs(body, eff_max, eff_overlap);
    if (lean_json == NULL) {
        if (out_err != NULL) {
            *out_err = dup_str("prospecta_chunk_paragraphs returned NULL");
        }
        return PROSPECTA_RETAIN_DB_ERR_CORE;
    }

    jmin_err_t jerr;
    jmin_val_t *dom = jmin_parse_cstr(lean_json, &jerr);
    prospecta_core_free(lean_json);

    if (dom == NULL || jmin_type(dom) != JMIN_OBJ) {
        jmin_free(dom);
        if (out_err != NULL) {
            *out_err = dup_str("invalid JSON from prospecta_chunk_paragraphs");
        }
        return PROSPECTA_RETAIN_DB_ERR_CORE;
    }

    if (!jmin_obj_get_bool(dom, "ok", false)) {
        const char *msg = jmin_obj_get_str(dom, "error", "chunk_paragraphs failed");
        if (out_err != NULL) {
            *out_err = dup_str(msg);
        }
        jmin_free(dom);
        return PROSPECTA_RETAIN_DB_ERR_CORE;
    }

    const jmin_val_t *arr = jmin_obj_get(dom, "chunks");
    if (arr == NULL || jmin_type(arr) != JMIN_ARR) {
        jmin_free(dom);
        if (out_err != NULL) {
            *out_err = dup_str("missing chunks array in prospecta_chunk_paragraphs response");
        }
        return PROSPECTA_RETAIN_DB_ERR_CORE;
    }

    size_t n = jmin_arr_len(arr);
    if (n == 0u) {
        jmin_free(dom);
        return PROSPECTA_RETAIN_DB_OK;
    }

    prospecta_retain_chunk_t *chunks = calloc(n, sizeof(*chunks));
    if (chunks == NULL) {
        jmin_free(dom);
        if (out_err != NULL) {
            *out_err = dup_str("out of memory allocating chunks");
        }
        return PROSPECTA_RETAIN_DB_ERR_OOM;
    }

    for (size_t i = 0u; i < n; i++) {
        const jmin_val_t *item = jmin_arr_get(arr, i);
        if (item == NULL || jmin_type(item) != JMIN_OBJ) {
            prospecta_retain_chunks_free(chunks, i);
            jmin_free(dom);
            if (out_err != NULL) {
                *out_err = dup_str("malformed chunk object");
            }
            return PROSPECTA_RETAIN_DB_ERR_CORE;
        }
        int64_t ord = 0;
        int64_t cstart = 0;
        int64_t cend = 0;
        size_t text_len = 0u;
        const char *text = jmin_as_str(jmin_obj_get(item, "content"), &text_len);
        if (text == NULL ||
            !jmin_as_i64(jmin_obj_get(item, "ordinal"), &ord) ||
            !jmin_as_i64(jmin_obj_get(item, "char_start"), &cstart) ||
            !jmin_as_i64(jmin_obj_get(item, "char_end"), &cend)) {
            prospecta_retain_chunks_free(chunks, i);
            jmin_free(dom);
            if (out_err != NULL) {
                *out_err = dup_str("missing required chunk fields");
            }
            return PROSPECTA_RETAIN_DB_ERR_CORE;
        }
        if (body_offset > (uint64_t)INT64_MAX ||
            cstart > INT64_MAX - (int64_t)body_offset ||
            cend > INT64_MAX - (int64_t)body_offset) {
            prospecta_retain_chunks_free(chunks, i);
            jmin_free(dom);
            if (out_err != NULL) {
                *out_err = dup_str("chunk char offset overflow");
            }
            return PROSPECTA_RETAIN_DB_ERR_INVALID_ARG;
        }

        chunks[i].ordinal = ord;
        chunks[i].char_start = cstart + (int64_t)body_offset;
        chunks[i].char_end = cend + (int64_t)body_offset;
        chunks[i].content = malloc(text_len + 1u);
        if (chunks[i].content == NULL) {
            prospecta_retain_chunks_free(chunks, i);
            jmin_free(dom);
            if (out_err != NULL) {
                *out_err = dup_str("out of memory copying chunk text");
            }
            return PROSPECTA_RETAIN_DB_ERR_OOM;
        }
        memcpy(chunks[i].content, text, text_len);
        chunks[i].content[text_len] = '\0';
    }

    jmin_free(dom);
    *out_chunks = chunks;
    *out_count = n;
    return PROSPECTA_RETAIN_DB_OK;
}

/* =========================================================================
 * Pipeline execution
 * ========================================================================= */

/* Versioned document writes consume the same ordered effects. The statement and slot
 * numbers come only from compiled Lean; values are always bound by libpq. */
prospecta_retain_db_status_t prospecta_execute_write_steps(
    PGconn *conn, prospecta_embed_client_t *client, const jmin_val_t *steps,
    const prospecta_retain_db_input_t *in, const char *const *revision,
    prospecta_retain_db_result_t *out
) {
    if (jmin_type(steps) != JMIN_ARR) goto failed;
    const char *values[] = {in->bank_id, in->source, in->content, in->content_hash,
        in->tags_pg_array, in->doc_metadata_json, out->document_id,
        NULL, NULL, NULL, NULL, NULL, NULL, in->created_on, in->today, in->person, in->source_kind};
    if (revision) memcpy(values + 7, revision, 6 * sizeof(*revision));
    for (size_t i = 0; i < jmin_arr_len(steps); i++) {
        const jmin_val_t *step = jmin_arr_get(steps, i);
        const char *op = jmin_obj_get_str(step, "op", "");
        if (!strcmp(op, "embed")) {
            if (!out->document_id[0]) goto failed;
            if (prospecta_insert_document_chunks(conn, client, in, in->tags_pg_array, out) != PROSPECTA_RETAIN_DB_OK)
                return out->status;
            continue;
        }
        const char *sql = jmin_obj_get_str(step, "sql", NULL);
        const jmin_val_t *args = jmin_obj_get(step, "args");
        const size_t slots = sizeof(values) / sizeof(values[0]);
        const char *params[sizeof(values) / sizeof(values[0])];
        size_t n = jmin_arr_len(args);
        if (!sql || !n || n > slots) goto failed;
        for (size_t j = 0; j < n; j++) {
            int64_t k;
            if (!jmin_as_strict_i64(jmin_arr_get(args, j), &k) || k < 0 || (size_t)k >= slots) goto failed;
            params[j] = values[k];
        }
        PGresult *row = PQexecParams(conn, sql, (int)n, NULL, params, NULL, NULL, 0);
        bool ok;
        if (!strcmp(op, "id")) {
            ok = !out->document_id[0] && row && PQresultStatus(row) == PGRES_TUPLES_OK &&
                 PQntuples(row) == 1 && PQgetlength(row, 0, 0) == 36;
            if (ok) memcpy(out->document_id, PQgetvalue(row, 0, 0), 37);
        } else {
            ok = row && PQresultStatus(row) == PGRES_COMMAND_OK &&
                 (!strcmp(op, "many") || (!strcmp(op, "one") && !strcmp(PQcmdTuples(row), "1")));
        }
        PQclear(row);
        if (!ok) goto failed;
    }
    if (out->document_id[0]) return PROSPECTA_RETAIN_DB_OK;
failed:
    set_result_error(out, PROSPECTA_RETAIN_DB_ERR_PG, "write effect failed");
    return out->status;
}

prospecta_retain_db_status_t prospecta_insert_document_chunks(
    PGconn *conn, prospecta_embed_client_t *embed_client,
    const prospecta_retain_db_input_t *input, const char *tags_arr,
    prospecta_retain_db_result_t *out_result
) {
    const char *item_meta = (input->item_metadata_json != NULL && input->item_metadata_json[0] != '\0')
        ? input->item_metadata_json
        : "{}";
    const char *update_mode = (input->update_mode != NULL && input->update_mode[0] != '\0')
        ? input->update_mode
        : "append";

    /* 4. Chunk body via Lean DocsChunker */
    const char *body = input->body != NULL ? input->body : input->content;
    uint64_t body_off = input->body != NULL ? input->body_offset : 0u;
    prospecta_retain_chunk_t *chunks = NULL;
    size_t chunk_count = 0u;
    char *chunk_err = NULL;

    prospecta_retain_db_status_t cst = prospecta_retain_chunk_body(
        body,
        body_off,
        input->chunk_max_chars,
        input->chunk_overlap,
        &chunks,
        &chunk_count,
        &chunk_err
    );
    if (cst != PROSPECTA_RETAIN_DB_OK) {
        set_result_error(out_result, cst, chunk_err ? chunk_err : "chunking failed");
        free(chunk_err);
        return out_result->status;
    }
    free(chunk_err);

    if (chunk_count == 0u) {
        out_result->status = PROSPECTA_RETAIN_DB_OK;
        return PROSPECTA_RETAIN_DB_OK;
    }

    /* 5. Batch-embed chunks */
    if (embed_client == NULL) {
        prospecta_retain_chunks_free(chunks, chunk_count);
        set_result_error(out_result, PROSPECTA_RETAIN_DB_ERR_EMBED, "embed_client is required to embed chunks");
        return out_result->status;
    }

    const char **texts = calloc(chunk_count, sizeof(*texts));
    if (texts == NULL) {
        prospecta_retain_chunks_free(chunks, chunk_count);
        set_result_error(out_result, PROSPECTA_RETAIN_DB_ERR_OOM, "out of memory allocating text array");
        return out_result->status;
    }
    for (size_t i = 0u; i < chunk_count; i++) {
        texts[i] = chunks[i].content;
    }

    prospecta_embed_result_t eres;
    prospecta_embed_status_t est = prospecta_embed_texts_at_width(embed_client, texts, chunk_count, input->expected_dim, &eres);
    free(texts);

    if (est != PROSPECTA_EMBED_OK) {
        char *msg = dup_fmt("embedding failed: ", eres.error_message ? eres.error_message : prospecta_embed_status_str(est));
        prospecta_embed_result_free(&eres);
        prospecta_retain_chunks_free(chunks, chunk_count);
        set_result_error(out_result, PROSPECTA_RETAIN_DB_ERR_EMBED, msg ? msg : "embedding failed");
        free(msg);
        return out_result->status;
    }

    if (eres.count != chunk_count || eres.dims == 0u || eres.vectors == NULL) {
        prospecta_embed_result_free(&eres);
        prospecta_retain_chunks_free(chunks, chunk_count);
        set_result_error(out_result, PROSPECTA_RETAIN_DB_ERR_EMBED, "embedder returned mismatched vector count or zero dims");
        return out_result->status;
    }
    if (input->expected_dim > 0u && eres.dims != (size_t)input->expected_dim) {
        char errbuf[128];
        snprintf(
            errbuf, sizeof(errbuf),
            "embedding dimension mismatch: expected %" PRIu32 ", got %zu",
            input->expected_dim, eres.dims
        );
        prospecta_embed_result_free(&eres);
        prospecta_retain_chunks_free(chunks, chunk_count);
        set_result_error(out_result, PROSPECTA_RETAIN_DB_ERR_EMBED, errbuf);
        return out_result->status;
    }

    out_result->embedding_dim = (uint32_t)eres.dims;

    /* 6. Insert memory_items rows (kind='chunk') */
    for (size_t i = 0u; i < chunk_count; i++) {
        char *vec_lit = pg_vector_literal(eres.vectors + i * eres.dims, eres.dims);
        if (vec_lit == NULL) {
            prospecta_embed_result_free(&eres);
            prospecta_retain_chunks_free(chunks, chunk_count);
            set_result_error(out_result, PROSPECTA_RETAIN_DB_ERR_OOM, "failed to format embedding vector");
            return out_result->status;
        }

        char ord_buf[32];
        char start_buf[32];
        char end_buf[32];
        snprintf(ord_buf, sizeof(ord_buf), "%" PRId64, chunks[i].ordinal);
        snprintf(start_buf, sizeof(start_buf), "%" PRId64, chunks[i].char_start);
        snprintf(end_buf, sizeof(end_buf), "%" PRId64, chunks[i].char_end);

        const char *item_params[11] = {
            input->bank_id,
            out_result->document_id,
            chunks[i].content,
            chunks[i].content,
            vec_lit,
            item_meta,
            tags_arr,
            update_mode,
            ord_buf,
            start_buf,
            end_buf,
        };
        PGresult *ins_item = PQexecParams(
            conn,
            "INSERT INTO memory_items "
            "  (bank_id, document_id, content, original_chunk, embedding, "
            "   metadata, tags, update_mode, llm_generated, "
            "   kind, ordinal, char_start, char_end) "
            "VALUES "
            "  ($1, $2::uuid, $3, $4, $5::vector, "
            "   $6::jsonb, $7::text[], $8, FALSE, "
            "   'chunk', $9::int, $10::int, $11::int)",
            11, NULL, item_params, NULL, NULL, 0
        );
        free(vec_lit);

        if (!exec_pg_ok(ins_item, PGRES_COMMAND_OK)) {
            char *msg = dup_fmt("failed to insert memory_item: ", ins_item ? PQresultErrorMessage(ins_item) : PQerrorMessage(conn));
            if (ins_item != NULL) PQclear(ins_item);
            prospecta_embed_result_free(&eres);
            prospecta_retain_chunks_free(chunks, chunk_count);
            set_result_error(out_result, PROSPECTA_RETAIN_DB_ERR_PG, msg ? msg : "failed to insert memory_item");
            free(msg);
            return out_result->status;
        }
        PQclear(ins_item);
        out_result->items_inserted++;
    }

    prospecta_embed_result_free(&eres);
    prospecta_retain_chunks_free(chunks, chunk_count);
    out_result->status = PROSPECTA_RETAIN_DB_OK;
    return PROSPECTA_RETAIN_DB_OK;
}

void prospecta_retain_db_result_free(prospecta_retain_db_result_t *result) {
    if (result == NULL) {
        return;
    }
    free(result->conflict_source);
    free(result->error_message);
    memset(result, 0, sizeof(*result));
}

const char *prospecta_retain_db_status_str(prospecta_retain_db_status_t status) {
    switch (status) {
    case PROSPECTA_RETAIN_DB_OK: return "ok";
    case PROSPECTA_RETAIN_DB_ERR_INVALID_ARG: return "invalid_arg";
    case PROSPECTA_RETAIN_DB_ERR_OOM: return "oom";
    case PROSPECTA_RETAIN_DB_ERR_CONFLICT: return "conflict";
    case PROSPECTA_RETAIN_DB_ERR_CORE: return "core";
    case PROSPECTA_RETAIN_DB_ERR_EMBED: return "embed";
    case PROSPECTA_RETAIN_DB_ERR_PG: return "pg";
    default: return "unknown";
    }
}
