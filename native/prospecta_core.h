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

/**
 * Initialize the Lean 4.35 runtime and ProspectaSpec FFI modules.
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

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_CORE_H */
