#ifndef SD_PORTS_H
#define SD_PORTS_H

#include <stddef.h>
#include <stdint.h>

typedef struct {
    int32_t pid;
    uint16_t port;
    char process[64];
    char project[128];
} SDPortEntry;

// In-process libproc enumeration (zero lsof subprocesses).
size_t sd_ports_collect(SDPortEntry *entries, size_t max_entries);
int32_t sd_ports_kill(int32_t pid, int confirmed);
int32_t sd_ports_snapshot(uint8_t *out, size_t cap);

#endif
