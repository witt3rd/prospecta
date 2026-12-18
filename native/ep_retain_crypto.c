#define _POSIX_C_SOURCE 200809L

#include "ep_retain_crypto.h"
#include "prospecta_core.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

void prospecta_ep_retain_today_iso(char out_iso[11]) {
    if (!out_iso) return;
    time_t now = time(NULL);
    struct tm tm_buf;
    const char *tz = getenv("PROSPECTA_TIMEZONE");
    if (tz && tz[0] != '\0') {
        const char *old_tz = getenv("TZ");
        char *saved_tz = old_tz ? strdup(old_tz) : NULL;
        setenv("TZ", tz, 1);
        tzset();
        if (localtime_r(&now, &tm_buf) == NULL) gmtime_r(&now, &tm_buf);
        if (saved_tz) {
            setenv("TZ", saved_tz, 1);
            free(saved_tz);
        } else {
            unsetenv("TZ");
        }
        tzset();
    } else {
        gmtime_r(&now, &tm_buf);
    }
    unsigned yr = (unsigned)(tm_buf.tm_year + 1900) % 10000u;
    unsigned mo = (unsigned)(tm_buf.tm_mon + 1) % 100u;
    unsigned dy = (unsigned)tm_buf.tm_mday % 100u;
    snprintf(out_iso, 11u, "%04u-%02u-%02u", yr, mo, dy);
}
