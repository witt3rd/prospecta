#define _POSIX_C_SOURCE 200809L
#include "prospecta_core.h"

#include <lean/lean.h>
#include "engine.h"
#include "http_server.h"
#include "engine_exports.h"
#include <math.h>
#include "embed_client.h"
#include "ep_retain_crypto.h"

#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* Runtime initialization symbols from libleanshared / libInit_shared */
extern void lean_initialize_runtime_module(void);
extern void lean_io_mark_end_initialization(void);
extern void lean_init_task_manager(void);

static pthread_mutex_t g_init_mu = PTHREAD_MUTEX_INITIALIZER;
static int32_t g_initialized = 0;
static int32_t g_init_status = 0;

typedef lean_object *(*lean_mod_init_fn)(uint8_t);

int32_t prospecta_core_init(void) {
    pthread_mutex_lock(&g_init_mu);
    if (g_initialized) {
        int32_t rc = g_init_status;
        pthread_mutex_unlock(&g_init_mu);
        return rc;
    }

    lean_initialize_runtime_module();
    lean_init_task_manager();

    static const lean_mod_init_fn initializers[] = {
        initialize_ProspectaSpec_ProspectaSpec_FFI_Engine,
    };

    const size_t n_mods = sizeof(initializers) / sizeof(initializers[0]);
    for (size_t i = 0; i < n_mods; i++) {
        lean_object *res = initializers[i](1);
        if (lean_io_result_is_error(res)) {
            lean_dec_ref(res);
            g_init_status = -1;
            g_initialized = 0;
            pthread_mutex_unlock(&g_init_mu);
            return -1;
        }
        lean_dec_ref(res);
    }

    lean_io_mark_end_initialization();
    g_init_status = 0;
    g_initialized = 1;
    pthread_mutex_unlock(&g_init_mu);
    return 0;
}

int32_t prospecta_core_is_initialized(void) {
    pthread_mutex_lock(&g_init_mu);
    int32_t val = g_initialized;
    pthread_mutex_unlock(&g_init_mu);
    return val;
}

uint32_t prospecta_core_abi_version(void) {
    if (prospecta_core_init() != 0) {
        return 0u;
    }
    return prospecta_lean_abi_version(lean_box(0));
}

const char *prospecta_core_version(void) {
    return "1.0.0-lean4.35";
}

void prospecta_core_free(void *ptr) {
    free(ptr);
}

int32_t prospecta_core_ping(void) {
    if (prospecta_core_init() != 0) {
        return -1;
    }
    uint32_t v = prospecta_lean_ping(0u);
    return (int32_t)v;
}

static char *dup_and_dec_lean_str(lean_object *out_str) {
    if (out_str == NULL) {
        return NULL;
    }
    const char *cstr = lean_string_cstr(out_str);
    size_t len = strlen(cstr);
    char *copy = malloc(len + 1u);
    if (copy != NULL) {
        memcpy(copy, cstr, len + 1u);
    }
    lean_dec_ref(out_str);
    return copy;
}

static lean_object *string_array(const char *const *texts, size_t count) {
    lean_object *a = lean_mk_empty_array_with_capacity(lean_box(count));
    for (size_t i = 0; i < count; ++i) a = lean_array_push(a, lean_mk_string(texts[i]));
    return a;
}

char *prospecta_doc_write_plan(const char *const fields[7], uint64_t actual,
                              uint64_t expected, uint8_t cas, uint8_t explicit_fields) {
    if (prospecta_core_init() != 0) return NULL;
    return dup_and_dec_lean_str(prospecta_lean_doc_write_plan(string_array(fields, 7),
        actual, expected, cas, explicit_fields));
}

char *prospecta_doc_write_reply(const char *const fields[8], uint64_t rev, uint64_t bytes) {
    return dup_and_dec_lean_str(prospecta_lean_doc_write_reply(string_array(fields, 8), rev, bytes));
}

static bool digest_into(const void *bytes, size_t n, void *out, size_t width,
                        lean_object *(*fn)(lean_object *)) {
    if (!out || (!bytes && n) || prospecta_core_init() != 0) return false;
    lean_object *input = lean_alloc_sarray(1, n, n);
    if (n) memcpy(lean_sarray_cptr(input), bytes, n);
    lean_object *result = fn(input);
    bool ok = lean_sarray_size(result) == width;
    if (ok) memcpy(out, lean_sarray_cptr(result), width);
    lean_dec(result);
    return ok;
}

bool prospecta_ep_retain_sha256_bytes(const uint8_t *data, size_t len, uint8_t out[32]) {
    return digest_into(data, len, out, 32, prospecta_lean_digest_bytes);
}

bool prospecta_ep_retain_sha256_hex(const char *text, size_t len, char out[65]) {
    if (!digest_into(text, len, out, 64, prospecta_lean_digest_hex)) return false;
    out[64] = 0;
    return true;
}

void prospecta_proposal_id(const char *kind, const char *bank, const char *const *ids,
                           size_t count, char out[17]) {
    lean_object *id = prospecta_lean_proposal_id(lean_mk_string(kind), lean_mk_string(bank),
        string_array(ids, count));
    memcpy(out, lean_string_cstr(id), 17);
    lean_dec(id);
}

char *prospecta_embed_request(const char *url, const char *model, const char *const *texts,
                              size_t count, uint32_t width) {
    if (prospecta_core_init() != 0) return NULL;
    return dup_and_dec_lean_str(prospecta_lean_embed_request(lean_mk_string(url),
        lean_mk_string(model), string_array(texts, count), width));
}

int prospecta_embed_response(const char *bytes, size_t len, const char *model, const char *const *texts,
                            size_t count, size_t *width, float **out) {
    if (!count || *width > UINT32_MAX || prospecta_core_init() != 0) return PROSPECTA_EMBED_ERR_INVALID_ARG;
    lean_object *raw = lean_alloc_sarray(1, len, len);
    memcpy(lean_sarray_cptr(raw), bytes, len);
    lean_object *result = prospecta_lean_embed_response(raw, lean_mk_string(model),
        string_array(texts, count), (uint32_t)*width);
    lean_object *value = lean_ctor_get(result, 0);
    int status;
    if (lean_obj_tag(result) == 0) {
        status = (int)lean_unbox(value);
    } else {
        size_t n = lean_array_size(value);
        status = PROSPECTA_EMBED_ERR_SHAPE;
        if (!n || n % count || (*width && n / count != *width)) goto done;
        float *coords = calloc(n, sizeof(float));
        status = PROSPECTA_EMBED_ERR_OOM;
        if (!coords) goto done;
        for (size_t i = 0; i < n; ++i) {
            const char *p = lean_string_cstr(lean_array_uget_borrowed(value, i));
            char *end;
            coords[i] = strtof(p, &end);
            if (end == p || *end || !isfinite(coords[i])) {
                free(coords);
                status = PROSPECTA_EMBED_ERR_SHAPE;
                goto done;
            }
        }
        *out = coords;
        *width = n / count;
        status = PROSPECTA_EMBED_OK;
    }
done:
    lean_dec(result);
    return status;
}

static char *call_lean_str1(lean_object *(*fn)(lean_object *), const char *arg1) {
    if (arg1 == NULL || prospecta_core_init() != 0) {
        return NULL;
    }
    lean_object *s1 = lean_mk_string(arg1);
    return dup_and_dec_lean_str(fn(s1));
}

static char *call_lean_str2(lean_object *(*fn)(lean_object *, lean_object *), const char *arg1, const char *arg2) {
    if (arg1 == NULL || arg2 == NULL || prospecta_core_init() != 0) {
        return NULL;
    }
    lean_object *s1 = lean_mk_string(arg1);
    lean_object *s2 = lean_mk_string(arg2);
    return dup_and_dec_lean_str(fn(s1, s2));
}

/* =========================================================================
 * Scorecut
 * ========================================================================= */

uint64_t prospecta_scorecut_estimate_tokens_len(uint64_t char_len) {
    if (prospecta_core_init() != 0) {
        return 0u;
    }
    return prospecta_lean_scorecut_estimate_tokens_len(char_len);
}

int32_t prospecta_scorecut_resolve_depth(int32_t depth, int32_t cfg_depth) {
    if (prospecta_core_init() != 0) {
        return -1;
    }
    uint32_t res = prospecta_lean_scorecut_resolve_depth((uint32_t)depth, (uint32_t)cfg_depth);
    return (int32_t)res;
}

char *prospecta_scorecut_pool_min_rel_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_scorecut_pool_min_rel_json, req_json);
}

char *prospecta_scorecut_rel_cut_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_scorecut_rel_cut_json, req_json);
}

char *prospecta_scorecut_split_batches_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_scorecut_split_batches_json, req_json);
}

/* =========================================================================
 * Cited
 * ========================================================================= */

char *prospecta_cited_match_kind(uint8_t exact, uint8_t lexical, uint8_t semantic, uint8_t date) {
    if (prospecta_core_init() != 0) {
        return NULL;
    }
    return dup_and_dec_lean_str(prospecta_lean_cited_match_kind(exact, lexical, semantic, date));
}

char *prospecta_cited_supporting_snippet(const char *chunk, const char *claim) {
    return call_lean_str2(prospecta_lean_cited_supporting_snippet, chunk, claim);
}

char *prospecta_cited_build_citations(const char *req_json) {
    return call_lean_str1(prospecta_lean_cited_build_citations, req_json);
}

char *prospecta_cited_render_answer(const char *req_json) {
    return call_lean_str1(prospecta_lean_cited_render_answer, req_json);
}

/* =========================================================================
 * DocsChunker
 * ========================================================================= */

char *prospecta_doc_compute_reverse_delta(const char *new_text, const char *old_text) {
    return call_lean_str2(prospecta_lean_doc_compute_reverse_delta, new_text, old_text);
}

char *prospecta_doc_apply_reverse_delta(const char *current_text, const char *delta_json) {
    return call_lean_str2(prospecta_lean_doc_apply_reverse_delta, current_text, delta_json);
}

char *prospecta_retain_plan(const char *const fields[9]) {
    if (prospecta_core_init() != 0) return NULL;
    return dup_and_dec_lean_str(prospecta_lean_retain_plan(string_array(fields, 9)));
}

char *prospecta_retain_reply(const char *id, const char *status) {
    return call_lean_str2(prospecta_lean_retain_reply, id, status);
}

char *prospecta_doc_put(const char *req_json) {
    return call_lean_str1(prospecta_lean_doc_put, req_json);
}

char *prospecta_doc_read_reply(const char *const head[13], const char *const *rows, size_t count,
                              uint64_t rev, uint64_t offset, uint64_t limit) {
    if (prospecta_core_init() != 0) return NULL;
    lean_object *history = lean_mk_empty_array_with_capacity(lean_box(count));
    for (size_t i = 0; i < count; ++i)
        history = lean_array_push(history, string_array(rows + 6 * i, 6));
    return dup_and_dec_lean_str(prospecta_lean_doc_read_reply(string_array(head, 13), history, rev, offset, limit));
}

static lean_object *nullable_rows(const char *const *cells, size_t count, size_t width) {
    lean_object *rows = lean_mk_empty_array_with_capacity(lean_box(count));
    for (size_t i = 0; i < count; i++) {
        lean_object *row = lean_mk_empty_array_with_capacity(lean_box(width));
        for (size_t j = 0; j < width; j++, cells++) {
            lean_object *cell = lean_box(0);
            if (*cells) {
                cell = lean_alloc_ctor(1, 1, 0);
                lean_ctor_set(cell, 0, lean_mk_string(*cells));
            }
            row = lean_array_push(row, cell);
        }
        rows = lean_array_push(rows, row);
    }
    return rows;
}

uint8_t prospecta_profile_recall_allowed(const char *profile, const char *config) {
    if (!profile || !config || prospecta_core_init() != 0) return 0;
    return prospecta_lean_profile_recall_allowed(lean_mk_string(profile), lean_mk_string(config));
}

char *prospecta_lookup_sql(const char *query, uint8_t window, uint32_t width) {
    if (!query || prospecta_core_init() != 0) return NULL;
    return dup_and_dec_lean_str(prospecta_lean_lookup_sql(lean_mk_string(query), window, width));
}

int32_t prospecta_dream_accept_target(const char *status) {
    if (!status || prospecta_core_init() != 0) return 0;
    return prospecta_lean_dream_accept_target(lean_mk_string(status));
}

char *prospecta_dream_promotion_sql(void) {
    return call_lean_str1(prospecta_lean_dream_promotion_sql, "libpq");
}

char *prospecta_retain_locks(void) {
    return call_lean_str1(prospecta_lean_retain_locks, "libpq");
}

char *prospecta_dream_snapshot_sql(void) {
    return call_lean_str1(prospecta_lean_dream_snapshot_sql, "libpq");
}

char *prospecta_feedback_sql(uint8_t summary) {
    if (prospecta_core_init() != 0) return NULL;
    return dup_and_dec_lean_str(prospecta_lean_feedback_sql(summary));
}

char *prospecta_feedback_delta(const char *signal) {
    return call_lean_str1(prospecta_lean_feedback_delta, signal);
}

char *prospecta_feedback_reply(const char *const *cells, size_t count, uint8_t summary) {
    if (!cells || !count || prospecta_core_init() != 0) return NULL;
    lean_object *rows = nullable_rows(cells, count, summary ? 18 : 10);
    if (summary) return dup_and_dec_lean_str(prospecta_lean_accounting_reply(rows));
    lean_object *first = lean_array_uget(rows, 0);
    lean_dec(rows);
    return dup_and_dec_lean_str(prospecta_lean_feedback_reply(first));
}

char *prospecta_lookup_reply(const char *const *cells, size_t count, const char *const fields[4],
                            uint32_t limit, uint8_t explain) {
    if (prospecta_core_init() != 0) return NULL;
    return dup_and_dec_lean_str(prospecta_lean_lookup_reply(nullable_rows(cells, count, 13),
        string_array(fields, 4), limit, explain));
}

char *prospecta_doc_page_reply(const char *const *cells, size_t count, const char *retention,
                              uint8_t history, uint64_t offset) {
    if (prospecta_core_init() != 0) return NULL;
    return dup_and_dec_lean_str(prospecta_lean_doc_page_reply(nullable_rows(cells, count, 10),
        lean_mk_string(retention), history, offset));
}

char *prospecta_doc_get(const char *req_json) {
    return call_lean_str1(prospecta_lean_doc_get, req_json);
}

char *prospecta_doc_slice_lines(const char *req_json) {
    return call_lean_str1(prospecta_lean_doc_slice_lines, req_json);
}

char *prospecta_chunk_paragraphs(const char *text, uint32_t max_chars, int32_t overlap) {
    if (text == NULL || prospecta_core_init() != 0) {
        return NULL;
    }
    lean_object *s = lean_mk_string(text);
    return dup_and_dec_lean_str(prospecta_lean_chunk_paragraphs(s, max_chars, (uint32_t)overlap));
}

char *prospecta_validate_channel_config(const char *config_json) {
    return call_lean_str1(prospecta_lean_validate_channel_config, config_json);
}

char *prospecta_effective_channel_config(const char *stored_json) {
    return call_lean_str1(prospecta_lean_effective_channel_config, stored_json);
}

/* =========================================================================
 * Dream
 * ========================================================================= */

char *prospecta_dream_bind(const char *request, const char *profile, const char *config) {
    if (!request || !profile || !config || prospecta_core_init() != 0) return NULL;
    return dup_and_dec_lean_str(prospecta_lean_dream_bind(lean_mk_string(request),
        lean_mk_string(profile), lean_mk_string(config)));
}
int32_t prospecta_dream_target_allowed(const char *profile) {
    if (!profile || prospecta_core_init() != 0) return 0;
    return prospecta_lean_dream_target_allowed(lean_mk_string(profile));
}
char *prospecta_dream_rows(const char *request, const char *const *cells, size_t count) {
    if (!request || (!cells && count) || prospecta_core_init() != 0) return NULL;
    return dup_and_dec_lean_str(prospecta_lean_dream_rows(lean_mk_string(request), nullable_rows(cells, count, 14)));
}

char *prospecta_dream_run(const char *request) {
    return call_lean_str1(prospecta_lean_dream_run, request);
}

char *prospecta_dream_context(const char *payload, const char *receipt) {
    return call_lean_str2(prospecta_lean_dream_context, payload, receipt);
}

char *prospecta_dream_finish(const char *report, const char *receipts) {
    return call_lean_str2(prospecta_lean_dream_finish, report, receipts);
}

char *prospecta_dream_plan_note_proposals_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_dream_plan_note_proposals_json, req_json);
}

char *prospecta_dream_apply_proposals_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_dream_apply_proposals_json, req_json);
}

char *prospecta_dream_cluster_near_duplicates_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_dream_cluster_near_duplicates_json, req_json);
}

uint32_t prospecta_dream_review_harmful_min(void) {
    if (prospecta_core_init() != 0) {
        return 0u;
    }
    return prospecta_lean_dream_review_harmful_min(lean_box(0));
}

uint32_t prospecta_dream_review_recalled_without_use_min(void) {
    if (prospecta_core_init() != 0) {
        return 0u;
    }
    return prospecta_lean_dream_review_recalled_without_use_min(lean_box(0));
}

uint32_t prospecta_dream_default_promote_used_min(void) {
    if (prospecta_core_init() != 0) {
        return 0u;
    }
    return prospecta_lean_dream_default_promote_used_min(lean_box(0));
}

/* =========================================================================
 * Expand
 * ========================================================================= */

char *prospecta_expand_clean_window(const char *req_json) {
    return call_lean_str1(prospecta_lean_expand_clean_window, req_json);
}

char *prospecta_expand_norm_term(const char *term) {
    return call_lean_str1(prospecta_lean_expand_norm_term, term);
}

char *prospecta_expand_guard_terms(const char *req_json) {
    return call_lean_str1(prospecta_lean_expand_guard_terms, req_json);
}

char *prospecta_expand_normalize_decision(const char *req_json) {
    return call_lean_str1(prospecta_lean_expand_normalize_decision, req_json);
}

char *prospecta_expand_deduplicate_by_meaning(const char *req_json) {
    return call_lean_str1(prospecta_lean_expand_deduplicate_by_meaning, req_json);
}

char *prospecta_expand_merge_records(const char *req_json) {
    return call_lean_str1(prospecta_lean_expand_merge_records, req_json);
}

/* =========================================================================
 * FiltersIgnore
 * ========================================================================= */

char *prospecta_coerce_date(const char *req_json) {
    return call_lean_str1(prospecta_lean_coerce_date, req_json);
}

char *prospecta_filter_fields(const char *req_json) {
    return call_lean_str1(prospecta_lean_filter_fields, req_json);
}

char *prospecta_retain_projection(const char *content, const char *metadata) {
    return call_lean_str2(prospecta_lean_retain_projection, content, metadata);
}

char *prospecta_doc_metadata(const char *req_json) {
    return call_lean_str1(prospecta_lean_doc_metadata, req_json);
}

char *prospecta_body_and_offset(const char *content, const char *parsed_body) {
    return call_lean_str2(prospecta_lean_body_and_offset, content, parsed_body);
}

char *prospecta_parse_ignore_patterns(const char *content) {
    return call_lean_str1(prospecta_lean_parse_ignore_patterns, content);
}

char *prospecta_should_ignore(const char *req_json) {
    return call_lean_str1(prospecta_lean_should_ignore, req_json);
}

uint8_t prospecta_index_action(const char *mode, uint8_t changed) {
    if (prospecta_core_init() != 0) return INDEX_REJECT;
    return prospecta_lean_index_action(lean_mk_string(mode ? mode : ""), changed);
}

char *prospecta_resolve_reindex_mode(const char *req_json) {
    return call_lean_str1(prospecta_lean_resolve_reindex_mode, req_json);
}

/* =========================================================================
 * Fusion
 * ========================================================================= */

char *prospecta_fusion_fuse_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_fusion_fuse_json, req_json);
}

uint32_t prospecta_fusion_default_rrf_k(void) {
    if (prospecta_core_init() != 0) {
        return 0u;
    }
    return prospecta_lean_fusion_default_rrf_k(lean_box(0));
}

/* =========================================================================
 * ProfilePolicy
 * ========================================================================= */

int32_t prospecta_validate_bank_profile(const char *profile_str) {
    if (profile_str == NULL || prospecta_core_init() != 0) {
        return 0;
    }
    lean_object *s = lean_mk_string(profile_str);
    return (int32_t)prospecta_lean_validate_bank_profile(s);
}

char *prospecta_default_profile_config(const char *profile_str) {
    return call_lean_str1(prospecta_lean_default_profile_config, profile_str);
}

char *prospecta_validate_profile_config(const char *config_json, const char *profile_json) {
    return call_lean_str2(prospecta_lean_validate_profile_config, config_json, profile_json);
}

char *prospecta_effective_profile_config(const char *profile_str, const char *stored_json) {
    return call_lean_str2(prospecta_lean_effective_profile_config, profile_str, stored_json);
}

uint32_t prospecta_retire_block_code(const char *profile_str, const char *stored_json) {
    if (profile_str == NULL || stored_json == NULL || prospecta_core_init() != 0) {
        return 255u;
    }
    lean_object *s1 = lean_mk_string(profile_str);
    lean_object *s2 = lean_mk_string(stored_json);
    return prospecta_lean_retire_block_code(s1, s2);
}

/* =========================================================================
 * SourceContract
 * ========================================================================= */

uint32_t prospecta_source_clamp_concurrency(int64_t n) {
    if (prospecta_core_init() != 0) {
        return 0u;
    }
    return prospecta_lean_source_clamp_concurrency((uint64_t)n);
}

int32_t prospecta_source_is_valid_ident(const char *s) {
    if (s == NULL || prospecta_core_init() != 0) {
        return 0;
    }
    lean_object *ls = lean_mk_string(s);
    return (int32_t)prospecta_lean_source_is_valid_ident(ls);
}

char *prospecta_bank_index(const char *bank, const char *stem, const char *suffix, uint64_t dim) {
    if (!bank || !stem || !suffix || prospecta_core_init() != 0) return NULL;
    return dup_and_dec_lean_str(prospecta_lean_bank_index(lean_mk_string(bank), lean_mk_string(stem),
                                                         lean_mk_string(suffix), dim));
}

int32_t prospecta_source_is_valid_bank_id(const char *s) {
    if (s == NULL || prospecta_core_init() != 0) {
        return 0;
    }
    lean_object *ls = lean_mk_string(s);
    return (int32_t)prospecta_lean_source_is_valid_bank_id(ls);
}

char *prospecta_source_validate_config(const char *req_json) {
    return call_lean_str1(prospecta_lean_source_validate_config, req_json);
}

char *prospecta_source_config_from_env(const char *req_json) {
    return call_lean_str1(prospecta_lean_source_config_from_env, req_json);
}

char *prospecta_source_document_record_id(const char *project, const char *title) {
    return call_lean_str2(prospecta_lean_source_document_record_id, project, title);
}

char *prospecta_source_ref_metadata(const char *req_json) {
    return call_lean_str1(prospecta_lean_source_ref_metadata, req_json);
}

char *prospecta_source_tally_coverage(const char *req_json) {
    return call_lean_str1(prospecta_lean_source_tally_coverage, req_json);
}

/* =========================================================================
 * Stages
 * ========================================================================= */

char *prospecta_stages_validate_recall_config(const char *req_json) {
    return call_lean_str1(prospecta_lean_stages_validate_recall_config, req_json);
}

char *prospecta_stages_deduplicate_near_copies(const char *req_json) {
    return call_lean_str1(prospecta_lean_stages_deduplicate_near_copies, req_json);
}

/* =========================================================================
 * Extensions (AclPolicy, Provenance, GraphView, OverlayDream)
 * ========================================================================= */

char *prospecta_ext_can_read_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_ext_can_read_json, req_json);
}

char *prospecta_ext_strict_scope_meet_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_ext_strict_scope_meet_json, req_json);
}

char *prospecta_ext_is_visible_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_ext_is_visible_json, req_json);
}

char *prospecta_ext_closed_subgraph_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_ext_closed_subgraph_json, req_json);
}

char *prospecta_ext_merge_nodes_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_ext_merge_nodes_json, req_json);
}

char *prospecta_ext_can_promote_overlay_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_ext_can_promote_overlay_json, req_json);
}

char *prospecta_ext_eligible_rollup_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_ext_eligible_rollup_json, req_json);
}

/* =========================================================================
 * EpochSkeletal
 * ========================================================================= */

char *prospecta_epoch_skeletonize_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_epoch_skeletonize_json, req_json);
}

/* =========================================================================
 * GhostProbe
 * ========================================================================= */

char *prospecta_ghost_probe_compile_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_ghost_probe_compile_json, req_json);
}

char *prospecta_ghost_probe_escalate_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_ghost_probe_escalate_json, req_json);
}

char *prospecta_ghost_can_see_epoch_json(const char *req_json) {
    return call_lean_str1(prospecta_lean_ghost_can_see_epoch_json, req_json);
}

typedef struct {
    lean_object *owner;
    prospecta_http_header_t fields[];
} http_head_t;

static char *copy_http_bytes(lean_object *bytes) {
    size_t n = lean_sarray_size(bytes);
    char *out = malloc(n + 1);
    if (out) {
        memcpy(out, lean_sarray_cptr(bytes), n);
        out[n] = 0;
    }
    return out;
}

char *prospecta_http_error_json(const char *message) {
    if (prospecta_core_init() != 0) return NULL;
    lean_object *bytes = prospecta_lean_engine_http_error(lean_mk_string(message));
    char *out = copy_http_bytes(bytes);
    lean_dec(bytes);
    return out;
}

char *prospecta_http_reply_head(const prospecta_http_response_t *res, bool keep, bool head, size_t *send_len) {
    if (prospecta_core_init() != 0) return NULL;
    lean_object *result = prospecta_lean_engine_http_reply((uint32_t)res->status,
        lean_mk_string(res->content_type ? res->content_type : ""), res->body_len, keep, head);
    if (lean_is_scalar(result)) return NULL;
    lean_object *pair = lean_ctor_get(result, 0);
    *send_len = lean_usize_of_nat(lean_ctor_get(pair, 0));
    char *out = copy_http_bytes(lean_ctor_get(pair, 1));
    lean_dec(result);
    return out;
}

void *prospecta_http_head(const void *bytes, size_t length, prospecta_http_request_t *req,
                          size_t *body_len, bool *keep_alive) {
    if (prospecta_core_init() != 0) return NULL;
    lean_object *raw = lean_alloc_sarray(1, length, length);
    memcpy(lean_sarray_cptr(raw), bytes, length);
    lean_object *owner = prospecta_lean_engine_http_head(raw);
    if (lean_is_scalar(owner)) return NULL;
    lean_object *pair = lean_ctor_get(owner, 0);
    lean_object *fields = lean_ctor_get(pair, 1);
    size_t n = (lean_array_size(fields) - 5) / 2;
    http_head_t *head = malloc(sizeof(*head) + n * sizeof(*head->fields));
    if (!head) { lean_dec(owner); return NULL; }
    head->owner = owner;
    *body_len = lean_usize_of_nat(lean_ctor_get(pair, 0));
#define FIELD(i) lean_string_cstr(lean_array_uget_borrowed(fields, (i)))
    req->method = FIELD(0);
    req->target = FIELD(1);
    req->path = FIELD(2);
    req->query = FIELD(3);
    *keep_alive = FIELD(4)[0] == '1';
    for (size_t i = 0; i < n; ++i)
        head->fields[i] = (prospecta_http_header_t){FIELD(5 + i*2), FIELD(6 + i*2)};
#undef FIELD
    req->headers = head->fields;
    req->num_headers = n;
    return head;
}

void prospecta_http_head_drop(void *head) {
    lean_dec(((http_head_t *)head)->owner);
    free(head);
}

bool prospecta_http_query_param(const char *query, const char *key, char *out, size_t cap) {
    if (!query || !key || !out || !cap || prospecta_core_init() != 0) return false;
    lean_object *result = prospecta_lean_engine_http_param(lean_mk_string(query), lean_mk_string(key));
    if (lean_is_scalar(result)) return false;
    lean_object *value = lean_ctor_get(result, 0);
    size_t n = lean_string_size(value);
    if (n <= cap) memcpy(out, lean_string_cstr(value), n);
    lean_dec(result);
    return n <= cap;
}

char *prospecta_cli_url_encode(const char *s) {
    if (!s || prospecta_core_init() != 0) return NULL;
    return dup_and_dec_lean_str(prospecta_lean_engine_http_encode(lean_mk_string(s)));
}

program_t *engine_start(const char *op, const char *bank, const void *bytes, size_t length,
                        uint32_t dimension, bool can_embed) {
    if (!op || !bank || (!bytes && length) || prospecta_core_init() != 0) return NULL;
    lean_object *payload = lean_alloc_sarray(1, length, length);
    if (length) memcpy(lean_sarray_cptr(payload), bytes, length);
    return (program_t *)prospecta_lean_engine_start(lean_mk_string(op), lean_mk_string(bank),
                                                     payload, dimension, can_embed);
}

jmin_val_t *engine_inspect(program_t *p) {
    lean_inc((lean_object *)p);
    return (jmin_val_t *)prospecta_lean_engine_inspect((lean_object *)p);
}

program_t *engine_advance(program_t *p, bool success, const char *tag, const char *const *cells,
                          size_t count, size_t width, uint32_t dim) {
    return (program_t *)prospecta_lean_engine_advance((lean_object *)p, lean_mk_string(tag),
        nullable_rows(cells, count, width), success, dim);
}

program_t *engine_child(program_t *p, size_t i) {
    lean_inc((lean_object *)p);
    lean_object *job = prospecta_lean_engine_child((lean_object *)p, i);
    lean_mark_mt(job);
    return (program_t *)job;
}

void engine_drop(program_t *p) {
    if (p) lean_dec((lean_object *)p);
}
