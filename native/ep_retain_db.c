#define _POSIX_C_SOURCE 200809L

#include "ep_retain_db.h"
#include "json_min.h"
#include "prospecta_core.h"

#include <ctype.h>
#include <inttypes.h>
#include <math.h>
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

char *prospecta_retain_vec_literal(const float *vec, size_t dim) {
    if (vec == NULL || dim == 0u) {
        return NULL;
    }
    jmin_sb_t sb;
    jmin_sb_init_cap(&sb, dim * 12u + 4u);
    if (!jmin_sb_append_char(&sb, '[')) {
        jmin_sb_free(&sb);
        return NULL;
    }
    for (size_t i = 0u; i < dim; i++) {
        if (i > 0u && !jmin_sb_append_char(&sb, ',')) {
            jmin_sb_free(&sb);
            return NULL;
        }
        float v = vec[i];
        if (!isfinite((double)v)) {
            jmin_sb_free(&sb);
            return NULL;
        }
        if (v == 0.0f) {
            if (!jmin_sb_append_char(&sb, '0')) {
                jmin_sb_free(&sb);
                return NULL;
            }
        } else {
            if (!jmin_sb_append_fmt(&sb, "%.9g", (double)v)) {
                jmin_sb_free(&sb);
                return NULL;
            }
        }
    }
    if (!jmin_sb_append_char(&sb, ']')) {
        jmin_sb_free(&sb);
        return NULL;
    }
    return jmin_sb_take(&sb);
}

char *prospecta_retain_pg_text_array_from_json(const char *tags_json) {
    if (tags_json == NULL || tags_json[0] == '\0') {
        return dup_str("{}");
    }
    jmin_val_t *dom = jmin_parse_cstr(tags_json, NULL);
    if (dom == NULL || jmin_type(dom) != JMIN_ARR) {
        jmin_free(dom);
        return NULL;
    }
    jmin_sb_t sb;
    jmin_sb_init(&sb);
    jmin_sb_append_char(&sb, '{');
    size_t n = jmin_arr_len(dom);
    for (size_t i = 0u; i < n; i++) {
        const jmin_val_t *elem = jmin_arr_get(dom, i);
        size_t slen = 0u;
        const char *s = jmin_as_str(elem, &slen);
        if (s == NULL) {
            jmin_sb_free(&sb);
            jmin_free(dom);
            return NULL;
        }
        if (i > 0u) {
            jmin_sb_append_char(&sb, ',');
        }
        jmin_sb_append_char(&sb, '"');
        for (size_t j = 0u; j < slen; j++) {
            char c = s[j];
            if (c == '"' || c == '\\') {
                jmin_sb_append_char(&sb, '\\');
            }
            jmin_sb_append_char(&sb, c);
        }
        jmin_sb_append_char(&sb, '"');
    }
    jmin_sb_append_char(&sb, '}');
    jmin_free(dom);
    return jmin_sb_take(&sb);
}

/* =========================================================================
 * Pipeline execution
 * ========================================================================= */

static bool acquire_advisory_lock(
    PGconn *conn,
    const char *bank_id,
    const char *content_hash,
    char **out_err
) {
    jmin_sb_t key_sb;
    jmin_sb_init(&key_sb);
    jmin_sb_append(&key_sb, "retain:");
    jmin_sb_append(&key_sb, bank_id);
    jmin_sb_append_char(&key_sb, ':');
    jmin_sb_append(&key_sb, content_hash);
    if (key_sb.oom) {
        jmin_sb_free(&key_sb);
        *out_err = dup_str("out of memory building advisory lock key");
        return false;
    }
    char *lock_key = jmin_sb_take(&key_sb);
    const char *params[1] = {lock_key};
    PGresult *res = PQexecParams(
        conn,
        "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
        1, NULL, params, NULL, NULL, 0
    );
    free(lock_key);
    if (!exec_pg_ok(res, PGRES_TUPLES_OK)) {
        *out_err = dup_fmt("advisory lock failed: ", res ? PQresultErrorMessage(res) : PQerrorMessage(conn));
        if (res != NULL) PQclear(res);
        return false;
    }
    PQclear(res);
    return true;
}

prospecta_retain_db_status_t prospecta_retain_db_execute(
    PGconn *conn,
    prospecta_embed_client_t *embed_client,
    const prospecta_retain_db_input_t *input,
    prospecta_retain_db_result_t *out_result
) {
    if (out_result == NULL) {
        return PROSPECTA_RETAIN_DB_ERR_INVALID_ARG;
    }
    memset(out_result, 0, sizeof(*out_result));

    if (conn == NULL || input == NULL ||
        input->bank_id == NULL || input->bank_id[0] == '\0' ||
        input->source == NULL || input->source[0] == '\0' ||
        input->content == NULL || is_blank(input->content) ||
        input->content_hash == NULL || input->content_hash[0] == '\0' ||
        input->today == NULL || input->today[0] == '\0') {
        set_result_error(
            out_result,
            PROSPECTA_RETAIN_DB_ERR_INVALID_ARG,
            "conn, bank_id, source, content, content_hash, and today are required"
        );
        return out_result->status;
    }

    const char *doc_meta = (input->doc_metadata_json != NULL && input->doc_metadata_json[0] != '\0')
        ? input->doc_metadata_json
        : "{}";
    char *owned_tags_arr = NULL;
    const char *tags_arr = input->tags_pg_array;
    if (tags_arr == NULL || tags_arr[0] == '\0') {
        owned_tags_arr = prospecta_retain_pg_text_array_from_json(input->tags_json);
        if (owned_tags_arr == NULL) {
            set_result_error(out_result, PROSPECTA_RETAIN_DB_ERR_INVALID_ARG, "invalid tags_json array");
            return out_result->status;
        }
        tags_arr = owned_tags_arr;
    }

    /* 1. Advisory lock on (bank_id, content_hash) */
    char *lock_err = NULL;
    if (!acquire_advisory_lock(conn, input->bank_id, input->content_hash, &lock_err)) {
        free(owned_tags_arr);
        set_result_error(out_result, PROSPECTA_RETAIN_DB_ERR_PG, lock_err ? lock_err : "advisory lock failed");
        free(lock_err);
        return out_result->status;
    }

    /* 2. Check existing document by (bank_id, content_hash) */
    const char *chk_params[2] = {input->bank_id, input->content_hash};
    PGresult *chk = PQexecParams(
        conn,
        "SELECT id::text, source FROM documents WHERE bank_id = $1 AND content_hash = $2 AND NOT versioned",
        2, NULL, chk_params, NULL, NULL, 0
    );
    if (!exec_pg_ok(chk, PGRES_TUPLES_OK)) {
        char *msg = dup_fmt("failed to query documents: ", chk ? PQresultErrorMessage(chk) : PQerrorMessage(conn));
        if (chk != NULL) PQclear(chk);
        free(owned_tags_arr);
        set_result_error(out_result, PROSPECTA_RETAIN_DB_ERR_PG, msg ? msg : "failed to query documents");
        free(msg);
        return out_result->status;
    }

    if (PQntuples(chk) > 0) {
        const char *existing_id = PQgetvalue(chk, 0, 0);
        const char *existing_src = PQgetisnull(chk, 0, 1) ? "" : PQgetvalue(chk, 0, 1);
        if (strcmp(existing_src, input->source) != 0) {
            out_result->conflict_source = dup_str(existing_src);
            PQclear(chk);
            free(owned_tags_arr);
            set_result_error(
                out_result,
                PROSPECTA_RETAIN_DB_ERR_CONFLICT,
                "same content is already stored under a different source"
            );
            return out_result->status;
        }

        snprintf(out_result->document_id, sizeof(out_result->document_id), "%s", existing_id);
        PQclear(chk);
        out_result->replaced = true;

        /* Refresh existing document row */
        const char *upd_params[8] = {
            out_result->document_id,
            input->content,
            tags_arr,
            doc_meta,
            input->created_on,
            input->today,
            input->person,
            input->source_kind,
        };
        PGresult *upd = PQexecParams(
            conn,
            "UPDATE documents "
            "SET original_text = $2, tags = $3::text[], document_metadata = $4::jsonb, "
            "    created_on = COALESCE($5::date, created_on, $6::date), "
            "    person = $7, source_kind = $8, updated_at = now() "
            "WHERE id = $1::uuid",
            8, NULL, upd_params, NULL, NULL, 0
        );
        if (!exec_pg_ok(upd, PGRES_COMMAND_OK)) {
            char *msg = dup_fmt("failed to update document: ", upd ? PQresultErrorMessage(upd) : PQerrorMessage(conn));
            if (upd != NULL) PQclear(upd);
            free(owned_tags_arr);
            set_result_error(out_result, PROSPECTA_RETAIN_DB_ERR_PG, msg ? msg : "failed to update document");
            free(msg);
            return out_result->status;
        }
        PQclear(upd);

        /* Delete existing memory_items for this document before regenerating */
        const char *del_items_params[1] = {out_result->document_id};
        PGresult *del_items = PQexecParams(
            conn,
            "DELETE FROM memory_items WHERE document_id = $1::uuid",
            1, NULL, del_items_params, NULL, NULL, 0
        );
        if (!exec_pg_ok(del_items, PGRES_COMMAND_OK)) {
            char *msg = dup_fmt("failed to delete memory_items: ", del_items ? PQresultErrorMessage(del_items) : PQerrorMessage(conn));
            if (del_items != NULL) PQclear(del_items);
            free(owned_tags_arr);
            set_result_error(out_result, PROSPECTA_RETAIN_DB_ERR_PG, msg ? msg : "failed to delete memory_items");
            free(msg);
            return out_result->status;
        }
        PQclear(del_items);
    } else {
        PQclear(chk);

        /* Insert new document */
        const char *ins_params[10] = {
            input->bank_id,
            input->source,
            input->content,
            input->content_hash,
            tags_arr,
            doc_meta,
            input->created_on,
            input->today,
            input->person,
            input->source_kind,
        };
        PGresult *ins = PQexecParams(
            conn,
            "INSERT INTO documents "
            "  (bank_id, source, original_text, content_hash, tags, document_metadata, "
            "   created_on, person, source_kind) "
            "VALUES ($1, $2, $3, $4, $5::text[], $6::jsonb, "
            "        COALESCE($7::date, $8::date), $9, $10) "
            "RETURNING id::text",
            10, NULL, ins_params, NULL, NULL, 0
        );
        if (!exec_pg_ok(ins, PGRES_TUPLES_OK) || PQntuples(ins) == 0) {
            char *msg = dup_fmt("failed to insert document: ", ins ? PQresultErrorMessage(ins) : PQerrorMessage(conn));
            if (ins != NULL) PQclear(ins);
            free(owned_tags_arr);
            set_result_error(out_result, PROSPECTA_RETAIN_DB_ERR_PG, msg ? msg : "failed to insert document");
            free(msg);
            return out_result->status;
        }
        snprintf(out_result->document_id, sizeof(out_result->document_id), "%s", PQgetvalue(ins, 0, 0));
        PQclear(ins);
    }

    /* 3. Replace-on-source-match: delete any prior documents at (bank_id, source) with id <> document_id */
    const char *del_prior_params[3] = {input->bank_id, input->source, out_result->document_id};
    PGresult *del_prior = PQexecParams(
        conn,
        "DELETE FROM documents WHERE bank_id = $1 AND source = $2 AND id <> $3::uuid AND NOT versioned",
        3, NULL, del_prior_params, NULL, NULL, 0
    );
    if (!exec_pg_ok(del_prior, PGRES_COMMAND_OK)) {
        char *msg = dup_fmt("failed to delete prior documents: ", del_prior ? PQresultErrorMessage(del_prior) : PQerrorMessage(conn));
        if (del_prior != NULL) PQclear(del_prior);
        free(owned_tags_arr);
        set_result_error(out_result, PROSPECTA_RETAIN_DB_ERR_PG, msg ? msg : "failed to delete prior documents");
        free(msg);
        return out_result->status;
    }
    const char *del_tuples = PQcmdTuples(del_prior);
    if (del_tuples != NULL && del_tuples[0] != '\0' && strcmp(del_tuples, "0") != 0) {
        out_result->replaced = true;
    }
    PQclear(del_prior);

    prospecta_retain_db_status_t status = prospecta_insert_document_chunks(
        conn, embed_client, input, tags_arr, out_result);
    free(owned_tags_arr);
    return status;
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
        char *vec_lit = prospecta_retain_vec_literal(eres.vectors + i * eres.dims, eres.dims);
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
