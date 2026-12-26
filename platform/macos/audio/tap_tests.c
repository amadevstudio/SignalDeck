#include "tap_logic.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>

int main(void) {
    float src[] = {.8f, -.8f, 1.f, -1.f, NAN, INFINITY, 10.f, -10.f};
    float output[8] = {0};
    float gain = .5f;
    assert(sd_render_stereo(src, output, 4, .5f, &gain, .1f));
    assert(fabsf(output[0] - .4f) < .00001f && fabsf(output[1] + .4f) < .00001f);
    assert(output[2] == .5f && output[3] == -.5f);
    assert(output[4] == 0.f && output[5] == 0.f && output[6] == 1.f && output[7] == -1.f);
    assert(gain == .5f);
    gain = 0.f;
    assert(sd_render_stereo(src, output, 2, 1.f, &gain, .25f));
    assert(gain == .5f && fabsf(output[0] - .2f) < .00001f && output[2] == .5f);
    assert(sd_render_stereo(src, output, 2, 0.f, &gain, .25f));
    assert(gain == 0.f && output[2] == 0.f);
    assert(!sd_render_stereo(src, output, 2, 1.1f, &gain, .25f));
    assert(!sd_render_stereo(src, output, 2, 1.f, &gain, 0.f));
    assert(!sd_render_stereo(NULL, output, 2, 1.f, &gain, .25f));
    puts("Synthetic stereo render tests passed");
    return 0;
}
