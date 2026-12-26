#ifndef SD_MIXER_H
#define SD_MIXER_H
#include <sys/types.h>
#include <stdbool.h>
#include <stddef.h>
// Returns -2 if controller absent, -1 if pending/unavailable, 100 if native.
int sd_mixer_status(pid_t owner, pid_t target);
bool sd_mixer_status_text(pid_t owner, pid_t target, char *out, size_t cap);
int sd_mixer_gain(pid_t owner, pid_t target);
int sd_mixer_set(pid_t owner, pid_t target, unsigned gain);
int sd_mixer_stop(pid_t owner);
int sd_mixer_serve(pid_t owner);
bool sd_mixer_same_user(pid_t pid);
#endif
