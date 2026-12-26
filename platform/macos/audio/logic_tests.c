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
    puts("Audio logic tests passed");
    return 0;
}
