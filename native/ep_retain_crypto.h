#ifndef PROSPECTA_EP_RETAIN_CRYPTO_H
#define PROSPECTA_EP_RETAIN_CRYPTO_H

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Return today's date in `PROSPECTA_TIMEZONE` (or UTC when unset/unavailable)
 * as a NUL-terminated `"YYYY-MM-DD"` string in `out_iso[11]`.
 */
void prospecta_ep_retain_today_iso(char out_iso[11]);

#ifdef __cplusplus
}
#endif

#endif /* PROSPECTA_EP_RETAIN_CRYPTO_H */
