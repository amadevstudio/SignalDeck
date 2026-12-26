#include "audio_logic.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    uint32_t v = 9999;
    assert(sd_parse_unsigned("0", 100, &v) && v == 0);
    assert(sd_parse_unsigned("100", 100, &v) && v == 100);
    assert(sd_parse_unsigned("4294967295", UINT32_MAX, &v) && v == UINT32_MAX);
    const char *invalid[] = {"101", "42949672960", "", " 10", "10 ", "+10", "-1", "1.5", "1x", "\t2", "\n5", NULL};
    for (size_t i = 0; i < sizeof(invalid)/sizeof(*invalid); ++i) assert(!sd_parse_unsigned(invalid[i], 100, &v));
    assert(!sd_parse_unsigned("4294967296", UINT32_MAX, &v));
    assert(!sd_parse_unsigned("1", 0, &v));
    assert(!sd_parse_unsigned("0", 1, NULL));
    assert(sd_percent(0.f) == 0 && sd_percent(1.f) == 100 && sd_percent(.314f) == 31);
    assert(sd_percent(-.01f) == -1 && sd_percent(1.01f) == -1);
    assert(sd_percent(INFINITY) == -1 && sd_percent(NAN) == -1);
    char name[] = "foo\tбар\n\r\x7f";
    sd_sanitize_tsv(name);
    assert(strcmp(name, "foo бар   ") == 0);
    float old[2] = {.4f, .8f}, next[2];
    assert(sd_scale_channels(old, next, 2, .5f));
    assert(fabsf(next[0] - .25f) < .00001f && fabsf(next[1] - .5f) < .00001f);
    assert(sd_scale_channels(old, next, 2, 0.f) && next[0] == 0.f && next[1] == 0.f);
    float muted[2] = {0.f, 0.f};
    assert(sd_scale_channels(muted, next, 2, .7f) && next[0] == .7f && next[1] == .7f);
    assert(!sd_scale_channels(old, next, 2, -1.f));
    assert(!sd_scale_channels(old, next, 0, .7f));
    old[0] = NAN;
    assert(!sd_scale_channels(old, next, 2, .5f));

    int gain = 0;
    char st[128] = "";
    int g_native[2] = {100, 100};
    const char *s_native[2] = {"native", "native"};
    sd_merge_app_members(g_native, s_native, 2, &gain, st, sizeof(st));
    assert(gain == 100 && strcmp(st, "native") == 0);

    int g_same[2] = {40, 40};
    const char *s_same[2] = {"active", "active"};
    sd_merge_app_members(g_same, s_same, 2, &gain, st, sizeof(st));
    assert(gain == 40 && strcmp(st, "active") == 0);

    // Regression: newly spawned audio process at 100% while existing one plays at 40%.
    int g_mixed1[2] = {40, 100};
    const char *s_mixed1[2] = {"active", "native"};
    sd_merge_app_members(g_mixed1, s_mixed1, 2, &gain, st, sizeof(st));
    assert(gain == 40 && strcmp(st, "partial") == 0);

    int g_mixed2[2] = {100, 40};
    const char *s_mixed2[2] = {"native", "active"};
    sd_merge_app_members(g_mixed2, s_mixed2, 2, &gain, st, sizeof(st));
    assert(gain == 40 && strcmp(st, "partial") == 0);

    int g_drift[2] = {40, 70};
    const char *s_drift[2] = {"active", "active"};
    sd_merge_app_members(g_drift, s_drift, 2, &gain, st, sizeof(st));
    assert(gain == 40 && strcmp(st, "partial") == 0);

    // Pending / restoring takes precedence over partial so taps are not spammed while starting.
    int g_pend[2] = {40, -1};
    const char *s_pend[2] = {"active", "pending"};
    sd_merge_app_members(g_pend, s_pend, 2, &gain, st, sizeof(st));
    assert(gain == 40 && strcmp(st, "pending") == 0);

    int g_rest[2] = {40, -1};
    const char *s_rest[2] = {"active", "restoring"};
    sd_merge_app_members(g_rest, s_rest, 2, &gain, st, sizeof(st));
    assert(gain == 40 && strcmp(st, "restoring") == 0);

    int g_err[2] = {40, 100};
    const char *s_err[2] = {"active", "error tap failed"};
    sd_merge_app_members(g_err, s_err, 2, &gain, st, sizeof(st));
    assert(gain == -1 && strcmp(st, "error tap failed") == 0);

    puts("Audio logic tests passed");
    return 0;
}
