#include "audio_logic.h"
#include <math.h>

bool sd_parse_unsigned(const char *text, uint32_t max, uint32_t *value) {
    if (!text || !*text || !value) return false;
    uint32_t result = 0;
    for (const unsigned char *p = (const unsigned char *)text; *p; ++p) {
        if (*p < '0' || *p > '9') return false;
        uint32_t digit = (uint32_t)(*p - '0');
        if (digit > max || result > (max - digit) / 10u) return false;
        result = result * 10u + digit;
    }
    *value = result;
    return true;
}

int sd_percent(float scalar) {
    if (!isfinite(scalar) || scalar < 0.f || scalar > 1.f) return -1;
    return (int)lroundf(scalar * 100.f);
}

void sd_sanitize_tsv(char *text) {
    if (!text) return;
    for (unsigned char *p = (unsigned char *)text; *p; ++p) {
        if (*p < 0x20 || *p == 0x7f) *p = ' ';
    }
}

bool sd_scale_channels(const float *previous, float *next, size_t count, float target) {
    if (!previous || !next || !count || sd_percent(target) < 0) return false;
    float peak = 0.f;
    for (size_t i = 0; i < count; ++i) {
        if (sd_percent(previous[i]) < 0) return false;
        if (previous[i] > peak) peak = previous[i];
    }
    for (size_t i = 0; i < count; ++i) {
        // Divide before multiplying so the coefficient never overflows for tiny peaks.
        next[i] = peak > 0.f ? (previous[i] / peak) * target : target;
    }
    return true;
}
