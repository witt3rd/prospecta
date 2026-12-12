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
 * Filter fields extracted from caller metadata and YAML frontmatter
 * (mirrors `prospecta._filters.filter_fields`).
 *
 * Any non-NULL string field is heap-allocated and freed by
 * `prospecta_ep_retain_filter_fields_free()`.
 */
typedef struct prospecta_ep_retain_filter_fields {
    char *created_on;   /* ISO "YYYY-MM-DD" or NULL when absent/invalid. */
    char *person;       /* Trimmed non-empty string or NULL. */
    char *source_kind;  /* Trimmed non-empty string or NULL. */
} prospecta_ep_retain_filter_fields_t;

/**
 * Compute the raw 32-byte SHA-256 digest of `data[0..len)`.
 * `out` must be non-NULL (32 bytes). Passing `data == NULL` with `len == 0`
 * hashes the empty byte string.
 */
void prospecta_ep_retain_sha256_bytes(const uint8_t *data, size_t len, uint8_t out[32]);

/**
 * Compute the lowercase 64-char hex SHA-256 digest of `text[0..len)`
 * and write NUL-terminated output into `out_hex[65]`.
 * Passing `text == NULL` with `len == 0` hashes the empty string.
 */
void prospecta_ep_retain_sha256_hex(const char *text, size_t len, char out_hex[65]);

/**
 * Parse YAML frontmatter from `content` (matching `prospecta._parser.parse_frontmatter`),
 * returning:
 *   - `*out_frontmatter_json`: heap-allocated JSON object string representing the
 *     parsed frontmatter dictionary (`"{}"` when absent/malformed/non-mapping).
 *     Caller must `free()` it. May be NULL if not needed.
 *   - `*out_parsed_body`: heap-allocated NUL-terminated body string after stripping
 *     leading/trailing whitespace and the `---...---` frontmatter block (and leading
 *     `\n` on the remaining body). Caller must `free()` it. May be NULL if not needed.
 *
 * Returns 0 on success, -1 on invalid argument (`content == NULL`) or OOM.
 */
int prospecta_ep_retain_parse_frontmatter(
    const char *content,
    char **out_frontmatter_json,
    char **out_parsed_body
);

/**
 * Compute `(body, offset)` from `content` and `parsed_body` via
 * `prospecta_body_and_offset()` (Lean `ProspectaSpec.FFI.FiltersIgnore.leanBodyAndOffset`),
 * falling back to C parity if the Lean runtime is unavailable.
 *
 * - `*out_body`: heap-allocated NUL-terminated body string (caller must `free()`).
 * - `*out_offset`: character/byte offset of `*out_body` in `content` (0 when blank/not found).
 *
 * Returns 0 on success, -1 on invalid argument (`content == NULL` or `out_body == NULL`) or OOM.
 */
int prospecta_ep_retain_body_and_offset(
    const char *content,
    char **out_body,
    size_t *out_offset
);

/**
 * Compute `documents.document_metadata` JSON string by merging caller `metadata_json`
 * over frontmatter-derived filter fields (`created`, `created_on`, `person`) via
 * `prospecta_doc_metadata()` (Lean `ProspectaSpec.FFI.FiltersIgnore.leanDocMetadata`),
 * falling back to C parity if the Lean runtime is unavailable.
 *
 * - `metadata_json`: optional JSON object string (NULL or `""` treated as `"{}"`).
 * - `original_text`: optional note text (NULL treated as `""`).
 * - `*out_metadata_json`: heap-allocated compact JSON object string (caller must `free()`).
 *
 * Returns 0 on success, -1 on invalid argument or OOM.
 */
int prospecta_ep_retain_doc_metadata(
    const char *metadata_json,
    const char *original_text,
    char **out_metadata_json
);

/**
 * Extract `(created_on, person, source_kind)` filter fields from caller `metadata_json`
 * and YAML frontmatter parsed from `original_text` (caller metadata wins), via
 * `prospecta_filter_fields()` (Lean `ProspectaSpec.FFI.FiltersIgnore.leanFilterFields`),
 * falling back to C parity if the Lean runtime is unavailable.
 *
 * Returns 0 on success, -1 on invalid argument (`out_fields == NULL`) or OOM.
 * Caller must release `*out_fields` with `prospecta_ep_retain_filter_fields_free()`.
 */
int prospecta_ep_retain_filter_fields(
    const char *metadata_json,
    const char *original_text,
    prospecta_ep_retain_filter_fields_t *out_fields
);

/**
 * Free heap-allocated strings inside `fields` and zero the struct.
 * Passing NULL is a no-op.
 */
void prospecta_ep_retain_filter_fields_free(prospecta_ep_retain_filter_fields_t *fields);

/**
 * Return today's date in `PROSPECTA_TIMEZONE` (or UTC when unset/unavailable)
 * as a NUL-terminated `"YYYY-MM-DD"` string in `out_iso[11]`.
 */
void prospecta_ep_retain_today_iso(char out_iso[11]);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_EP_RETAIN_CRYPTO_H */
