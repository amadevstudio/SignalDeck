#include "audio_logic.h"
#include <math.h>
#include <stdio.h>
#include <string.h>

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

void sd_merge_app_members(const int *gains, const char *const *statuses, size_t count,
                          int *out_gain, char *out_status, size_t status_cap) {
    if (out_gain) *out_gain = 100;
    if (out_status && status_cap) snprintf(out_status, status_cap, "native");
    if (!gains || !statuses || !count) return;

    int min_known = 101;
    int max_known = -1;
    bool has_pending = false;
    bool has_restoring = false;
    bool has_active = false;
    bool has_native = false;
    const char *first_error = NULL;

    for (size_t i = 0; i < count; ++i) {
        const char *st = statuses[i] ? statuses[i] : "native";
        int g = gains[i];
        if (strncmp(st, "error", 5) == 0) {
            if (!first_error) first_error = st;
            continue;
        }
        if (strcmp(st, "restoring") == 0) {
            has_restoring = true;
        } else if (strcmp(st, "pending") == 0 || g < 0) {
            has_pending = true;
        } else if (g >= 0 && g < 100) {
            has_active = true;
            if (g < min_known) min_known = g;
            if (g > max_known) max_known = g;
        } else {
            has_native = true;
            if (100 < min_known) min_known = 100;
            if (100 > max_known) max_known = 100;
        }
    }

    if (first_error) {
        if (out_gain) *out_gain = -1;
        if (out_status && status_cap) snprintf(out_status, status_cap, "%s", first_error);
        return;
    }
    if (has_restoring || has_pending) {
        if (out_gain) *out_gain = min_known <= 100 ? min_known : -1;
        if (out_status && status_cap) snprintf(out_status, status_cap, "%s", has_restoring ? "restoring" : "pending");
        return;
    }
    if (has_active && (has_native || min_known != max_known)) {
        if (out_gain) *out_gain = min_known <= 100 ? min_known : 100;
        if (out_status && status_cap) snprintf(out_status, status_cap, "partial");
        return;
    }
    if (has_active) {
        if (out_gain) *out_gain = min_known;
        if (out_status && status_cap) snprintf(out_status, status_cap, "active");
        return;
    }
    if (out_gain) *out_gain = 100;
    if (out_status && status_cap) snprintf(out_status, status_cap, "native");
}
