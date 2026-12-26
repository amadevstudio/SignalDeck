#ifndef SD_AUDIO_LOGIC_H
#define SD_AUDIO_LOGIC_H
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
// Protocol parsers never accept whitespace, negative values, suffixes or overflows.
bool sd_parse_unsigned(const char *text, uint32_t max, uint32_t *value);
int sd_percent(float scalar);
void sd_sanitize_tsv(char *text);
// Balance-preserving fallback. Given prior scalars, scale all relative to the
// loudest channel. If all channels were muted, set all equally.
bool sd_scale_channels(const float *previous, float *next, size_t count, float target);
#endif
