#ifndef PROSPECTA_CORE_H
#define PROSPECTA_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * ABI version for libprospecta_core.
 * Must match prospecta._core_ffi.PROSPECTA_CORE_ABI_VERSION.
 */
#define PROSPECTA_CORE_ABI_VERSION 1u

char *prospecta_feedback_delta(const char *signal);
char *prospecta_feedback_sql(uint8_t summary);
/* One 10-column feedback row, or 18 columns per summary row. */
char *prospecta_feedback_reply(const char *const *cells, size_t count, uint8_t summary);

uint8_t prospecta_lean_accept_revision(uint8_t present, uint64_t expected, uint64_t actual);
void prospecta_proposal_id(const char *kind, const char *bank, const char *const *ids,
                           size_t count, char out[17]);

/* Internal embedding transport bridge. Validated non-null batch arguments only.
 * Free request and successful row-major float buffer with prospecta_core_free. */
char *prospecta_embed_request(const char *url, const char *model, const char *const *texts,
                              size_t count, uint32_t width);
int prospecta_embed_response(const char *bytes, size_t len, const char *model, const char *const *texts,
                            size_t count, size_t *width, float **out);

/* =========================================================================
 * Runtime (ProspectaSpec.FFI.Runtime)
 * ========================================================================= */

/**
 * Initialize the Lean 4.35 runtime and all 12 ProspectaSpec.FFI.* modules.
 * Idempotent and thread-safe; safe to call multiple times.
 * Returns 0 on success, non-zero on initialization failure.
 */
int32_t prospecta_core_init(void);

/**
 * Return whether prospecta_core_init() has completed successfully (1) or not (0).
 */
int32_t prospecta_core_is_initialized(void);

/**
 * Return the ABI version compiled into libprospecta_core.
 */
uint32_t prospecta_core_abi_version(void);

/**
 * Return a static NUL-terminated version string (e.g., "1.0.0-lean4.35").
 */
const char *prospecta_core_version(void);

/**
 * Free a heap buffer allocated by libprospecta_core (e.g., JSON/string responses).
 * Passing NULL is a no-op.
 */
void prospecta_core_free(void *ptr);

/**
 * Ping the Lean 4.35 runtime via an @[export] Lean function.
 * Initializes the runtime if needed and returns the Lean runtime ping value (42),
 * or negative on initialization failure.
 */
int32_t prospecta_core_ping(void);

/* =========================================================================
 * Scorecut (ProspectaSpec.FFI.Scorecut)
 * ========================================================================= */

/**
 * Scorecut: conservative token estimate from character length (`char_len / 4 + 1`).
 */
uint64_t prospecta_scorecut_estimate_tokens_len(uint64_t char_len);

/**
 * Scorecut: resolve recall depth (`-1` = none, `0` = standard, `1` = deep).
 * Returns `0` (standard), `1` (deep), or `-1` on invalid depth code or init failure.
 */
int32_t prospecta_scorecut_resolve_depth(int32_t depth, int32_t cfg_depth);

/**
 * Scorecut: JSON-in/JSON-out `pool_min_rel`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_scorecut_pool_min_rel_json(const char *req_json);

/**
 * Scorecut: JSON-in/JSON-out `rel_cut`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_scorecut_rel_cut_json(const char *req_json);

/**
 * Scorecut: JSON-in/JSON-out `split_batches`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_scorecut_split_batches_json(const char *req_json);

/* =========================================================================
 * Cited (ProspectaSpec.FFI.Cited)
 * ========================================================================= */

/**
 * Cited: classify match kind over booleans (`exact`, `lexical`, `semantic`, `date`).
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_cited_match_kind(uint8_t exact, uint8_t lexical, uint8_t semantic, uint8_t date);

/**
 * Cited: extract supporting snippet from `(chunk, claim)`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_cited_supporting_snippet(const char *chunk, const char *claim);

/**
 * Cited: JSON-in/JSON-out `buildCitations`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_cited_build_citations(const char *req_json);

/**
 * Cited: JSON-in/JSON-out `renderAnswer`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_cited_render_answer(const char *req_json);

/* =========================================================================
 * DocsChunker (ProspectaSpec.FFI.DocsChunker)
 * ========================================================================= */

/**
 * DocsStore: compute lossless JSON reverse delta transforming `new_text` -> `old_text`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_doc_compute_reverse_delta(const char *new_text, const char *old_text);

/**
 * DocsStore: apply a JSON reverse delta to `current_text`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_doc_apply_reverse_delta(const char *current_text, const char *delta_json);

/**
 * DocsStore: JSON-in/JSON-out `docPut` CAS transition.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_doc_put(const char *req_json);

/* Fixed positional wire arrays for the native transaction boundary. */
char *prospecta_doc_write_plan(const char *const fields[7], uint64_t actual,
                              uint64_t expected, uint8_t cas, uint8_t explicit_fields);
char *prospecta_retain_plan(const char *const fields[9]);
char *prospecta_retain_reply(const char *id, const char *status);
char *prospecta_doc_write_reply(const char *const fields[8], uint64_t rev, uint64_t bytes);

/**
 * DocsStore: JSON-in/JSON-out `docGet` read.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_doc_get(const char *req_json);
uint8_t prospecta_profile_recall_allowed(const char *profile, const char *config);
enum { LOOKUP_SKIP, LOOKUP_WINDOW, LOOKUP_TEXT };
uint8_t prospecta_lean_lookup_mode(uint8_t no_stem, uint8_t no_simple, uint8_t window);
uint32_t prospecta_lean_lookup_pool(uint32_t limit);
char *prospecta_lookup_sql(const char *query, uint8_t window, uint32_t width);
/* Thirteen nullable text columns per row, owned by the caller. */
char *prospecta_lookup_reply(const char *const *cells, size_t count, const char *const fields[4],
                            uint32_t limit, uint8_t explain);
/* Ten nullable text columns per row, owned by the caller. */
char *prospecta_doc_page_reply(const char *const *cells, size_t count, const char *retention,
                              uint8_t history, uint64_t offset);
char *prospecta_doc_read_reply(const char *const head[13], const char *const *rows, size_t count,
                              uint64_t rev, uint64_t offset, uint64_t limit);

/**
 * DocsStore: JSON-in/JSON-out 1-indexed line-range slicing (`sliceDocLines`).
 * Input: `{"text": "...", "offset"?: nat, "limit"?: nat}`.
 * Output: `{"ok":true,"content":"...","total_lines":N,"line_offset":M,"lines_returned":K,"truncated":bool}`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_doc_slice_lines(const char *req_json);

/**
 * ChunkerRegistry: chunk `text` into paragraphs of at most `max_chars` with `overlap`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_chunk_paragraphs(const char *text, uint32_t max_chars, int32_t overlap);

/**
 * ChunkerRegistry: validate a `channel_config` JSON array.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_validate_channel_config(const char *config_json);

/**
 * ChunkerRegistry: compute effective/ignored/built channels from stored `channel_config` JSON.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_effective_channel_config(const char *stored_json);

/* =========================================================================
 * Dream (ProspectaSpec.FFI.Dream)
 * ========================================================================= */

/**
 * Dream: JSON-in/JSON-out `planNoteProposals`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
int32_t prospecta_dream_accept_target(const char *status);
char *prospecta_retain_locks(void);
char *prospecta_dream_promotion_sql(void);
char *prospecta_dream_snapshot_sql(void);
char *prospecta_dream_bind(const char *request, const char *profile, const char *config);
int32_t prospecta_dream_target_allowed(const char *profile);
char *prospecta_dream_rows(const char *request, const char *const *cells, size_t count);
char *prospecta_dream_run(const char *request);
char *prospecta_dream_context(const char *payload, const char *receipt);
char *prospecta_dream_finish(const char *report, const char *receipts);
char *prospecta_dream_plan_note_proposals_json(const char *req_json);

/**
 * Dream: JSON-in/JSON-out `applyProposals`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_dream_apply_proposals_json(const char *req_json);

/**
 * Dream: JSON-in/JSON-out `clusterNearDuplicates`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_dream_cluster_near_duplicates_json(const char *req_json);

/**
 * Dream: return `reviewHarmfulMin` constant (0 on init failure).
 */
uint32_t prospecta_dream_review_harmful_min(void);

/**
 * Dream: return `reviewRecalledWithoutUseMin` constant (0 on init failure).
 */
uint32_t prospecta_dream_review_recalled_without_use_min(void);

/**
 * Dream: return `defaultPromoteUsedMin` constant (0 on init failure).
 */
uint32_t prospecta_dream_default_promote_used_min(void);

/* =========================================================================
 * Eval (ProspectaSpec.FFI.Eval)
 * ========================================================================= */

/**
 * Eval: normalize a note name.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_eval_norm_note_name(const char *name);

/**
 * Eval: JSON-in/JSON-out `scoreRanking`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_eval_score_ranking(const char *req_json);

/**
 * Eval: JSON-in/JSON-out `abstentionCounts`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_eval_abstention_counts(const char *req_json);

/**
 * Eval: JSON-in/JSON-out `summarize`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_eval_summarize(const char *req_json);

/**
 * Eval: parse evaluation questions from markdown text.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_eval_parse_questions(const char *text);

/**
 * Eval: JSON-in/JSON-out `ablationVerdict`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_eval_ablation_verdict(const char *req_json);

/* =========================================================================
 * Expand (ProspectaSpec.FFI.Expand)
 * ========================================================================= */

/**
 * Expand: JSON-in/JSON-out `cleanWindow`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_expand_clean_window(const char *req_json);

/**
 * Expand: normalize a verbatim search term.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_expand_norm_term(const char *term);

/**
 * Expand: JSON-in/JSON-out `guardTerms`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_expand_guard_terms(const char *req_json);

/**
 * Expand: JSON-in/JSON-out `normalizeDecision`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_expand_normalize_decision(const char *req_json);

/**
 * Expand: JSON-in/JSON-out `deduplicateByMeaning`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_expand_deduplicate_by_meaning(const char *req_json);

/**
 * Expand: JSON-in/JSON-out `mergeRecords`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_expand_merge_records(const char *req_json);

/* =========================================================================
 * FiltersIgnore (ProspectaSpec.FFI.FiltersIgnore)
 * ========================================================================= */

/**
 * FiltersIgnore: JSON-in/JSON-out `coerceDate`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_coerce_date(const char *req_json);

/**
 * FiltersIgnore: JSON-in/JSON-out `filterFields`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_filter_fields(const char *req_json);

/**
 * FiltersIgnore: JSON-in/JSON-out `docMetadata`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_doc_metadata(const char *req_json);
char *prospecta_retain_projection(const char *content, const char *metadata);

/**
 * FiltersIgnore: compute `(body, offset)` from `content` and `parsed_body`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_body_and_offset(const char *content, const char *parsed_body);

/**
 * FiltersIgnore: parse `.memoryignore` content into patterns.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_parse_ignore_patterns(const char *content);

/**
 * FiltersIgnore: JSON-in/JSON-out `shouldIgnore`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_should_ignore(const char *req_json);

/**
 * FiltersIgnore: JSON-in/JSON-out `resolveReindexMode`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_resolve_reindex_mode(const char *req_json);
enum { INDEX_REJECT, INDEX_KEEP, INDEX_CLEAR, INDEX_REPLACE };
uint8_t prospecta_index_action(const char *mode, uint8_t changed);

/* =========================================================================
 * Fusion (ProspectaSpec.FFI.Fusion)
 * ========================================================================= */

/**
 * Fusion: JSON-in/JSON-out RRF `fuse`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_fusion_fuse_json(const char *req_json);

/**
 * Fusion: return `defaultRrfK` constant (0 on init failure).
 */
uint32_t prospecta_fusion_default_rrf_k(void);

/* =========================================================================
 * ProfilePolicy (ProspectaSpec.FFI.ProfilePolicy)
 * ========================================================================= */

/**
 * ProfilePolicy: validate a `BankProfile` string (`1` = valid, `0` = invalid).
 */
int32_t prospecta_validate_bank_profile(const char *profile_str);

/**
 * ProfilePolicy: return canonical default `EffectiveProfileConfig` JSON for `profile_str`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_default_profile_config(const char *profile_str);

/**
 * ProfilePolicy: validate JSON-encoded `profile_config` against optional JSON/string profile.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_validate_profile_config(const char *config_json, const char *profile_json);

/**
 * ProfilePolicy: merge `defaultProfileConfig` with `stored_json`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_effective_profile_config(const char *profile_str, const char *stored_json);

/**
 * ProfilePolicy: return `retireBlockReason` status code:
 * `0` = allowed, `1` = `lived_experience_protected`, `2` = `auto_retire_disabled`, `255` = invalid.
 */
uint32_t prospecta_retire_block_code(const char *profile_str, const char *stored_json);

/* =========================================================================
 * SourceContract (ProspectaSpec.FFI.SourceContract)
 * ========================================================================= */

/**
 * SourceContract: clamp requested indexing concurrency to `[1, 32]` (0 on init failure).
 */
uint32_t prospecta_source_clamp_concurrency(int64_t n);

/**
 * SourceContract: validate a SQL identifier (`1` = valid, `0` = invalid).
 */
int32_t prospecta_source_is_valid_ident(const char *s);

/**
 * SourceContract: validate a bank identifier (`1` = valid, `0` = invalid).
 */
int32_t prospecta_source_is_valid_bank_id(const char *s);
/* dim=0 returns the index name; positive dim returns CREATE INDEX. Free with prospecta_core_free. */
char *prospecta_bank_index(const char *bank, const char *stem, const char *suffix, uint64_t dim);

/**
 * SourceContract: JSON-in/JSON-out `validateSourceConfig`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_source_validate_config(const char *req_json);

/**
 * SourceContract: JSON-in/JSON-out `sourceConfigFromEnv`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_source_config_from_env(const char *req_json);

/**
 * SourceContract: compute `documentRecordId` for `(project, title)`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_source_document_record_id(const char *project, const char *title);

/**
 * SourceContract: JSON-in/JSON-out `refMetadata`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_source_ref_metadata(const char *req_json);

/**
 * SourceContract: JSON-in/JSON-out `tallyCoverage`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_source_tally_coverage(const char *req_json);

/* =========================================================================
 * Stages (ProspectaSpec.FFI.Stages)
 * ========================================================================= */

/**
 * Stages: JSON-in/JSON-out `validateRecallConfig`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_stages_validate_recall_config(const char *req_json);

/**
 * Stages: JSON-in/JSON-out `deduplicateNearCopies`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_stages_deduplicate_near_copies(const char *req_json);

/* =========================================================================
 * EpochSkeletal (ProspectaSpec.FFI.EpochSkeletal)
 * ========================================================================= */

/**
 * EpochSkeletal: JSON-in/JSON-out `skeletonizeEpoch` (0 LLM calls).
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_epoch_skeletonize_json(const char *req_json);

/* =========================================================================
 * GhostProbe (ProspectaSpec.FFI.GhostProbe)
 * ========================================================================= */

/**
 * GhostProbe: JSON-in/JSON-out `compileProbe`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_ghost_probe_compile_json(const char *req_json);

/**
 * GhostProbe: JSON-in/JSON-out `evaluateEscalation`.
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_ghost_probe_escalate_json(const char *req_json);

/**
 * GhostProbe: JSON-in/JSON-out `canGhostSeeEpoch` (ACL .ghostProbe + Provenance.isVisible).
 * Caller must free non-NULL return value with `prospecta_core_free()`.
 */
char *prospecta_ghost_can_see_epoch_json(const char *req_json);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_CORE_H */
