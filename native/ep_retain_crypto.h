#ifndef PROSPECTA_EP_RETAIN_CRYPTO_H
#define PROSPECTA_EP_RETAIN_CRYPTO_H

#include "json_min.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Compute the raw 32-byte SHA-256 digest of `data[0..len)`.
 * `out` must be non-NULL (32 bytes). Passing `data == NULL` with `len == 0`
 * hashes the empty byte string.
 */
bool prospecta_ep_retain_sha256_bytes(const uint8_t *data, size_t len, uint8_t out[32]);

/**
 * Compute the lowercase 64-char hex SHA-256 digest of `text[0..len)`
 * and write NUL-terminated output into `out_hex[65]`.
 * Passing `text == NULL` with `len == 0` hashes the empty string.
 */
bool prospecta_ep_retain_sha256_hex(const char *text, size_t len, char out_hex[65]);

/**
 * Return today's date in `PROSPECTA_TIMEZONE` (or UTC when unset/unavailable)
 * as a NUL-terminated `"YYYY-MM-DD"` string in `out_iso[11]`.
 */
void prospecta_ep_retain_today_iso(char out_iso[11]);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_EP_RETAIN_CRYPTO_H */
