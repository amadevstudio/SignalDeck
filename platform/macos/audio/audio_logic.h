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
// Aggregate per-PID mixer states belonging to one application group.
// Reports "partial" whenever members disagree (e.g. a newly spawned process at 100%
// alongside an active member at 40%), so callers can reconcile the whole group.
void sd_merge_app_members(const int *gains, const char *const *statuses, size_t count,
                          int *out_gain, char *out_status, size_t status_cap);
#endif
