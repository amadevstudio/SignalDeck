#ifndef SD_TAP_LOGIC_H
#define SD_TAP_LOGIC_H
#include <stdbool.h>
#include <stddef.h>
// Stereo interleaved Float32. Apply a short continuous gain ramp; no allocation.
bool sd_render_stereo(const float *input, float *output, size_t frames,
                      float target, float *current, float step);
#endif
