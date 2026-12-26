#include "tap_logic.h"
#include <math.h>
#include <stdint.h>

bool sd_render_stereo(const float *input, float *output, size_t frames,
                      float target, float *current, float step) {
    if (!input || !output || !current || frames > SIZE_MAX / 2 || !isfinite(target) ||
        target < 0.f || target > 1.f || !isfinite(*current) || *current < 0.f || *current > 1.f ||
        !isfinite(step) || step <= 0.f || step > 1.f) return false;
    float gain = *current;
    for (size_t frame = 0; frame < frames; ++frame) {
        if (gain < target) gain = fminf(target, gain + step);
        if (gain > target) gain = fmaxf(target, gain - step);
        for (size_t c = 0; c < 2; ++c) {
            size_t i = 2 * frame + c;
            float sample = input[i];
            // Avoid emitting NaN, Inf, and out-of-range values.
            output[i] = isfinite(sample) ? fminf(1.f, fmaxf(-1.f, sample * gain)) : 0.f;
        }
    }
    *current = gain;
    return true;
}
