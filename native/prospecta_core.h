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

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_CORE_H */
