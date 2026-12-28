#ifndef SD_NETWORK_H
#define SD_NETWORK_H

#include <stddef.h>
#include <stdint.h>

typedef struct {
    char name[32];
    int is_vpn_tunnel;
    int is_loopback;
    uint64_t rx_bytes;
    uint64_t tx_bytes;
} SDNetIfaceBytes;

typedef struct {
    uint64_t rx_bytes;
    uint64_t tx_bytes;
} SDNetTotals;

// Pure testable aggregation: never double-counts utun* bytes over physical en* interfaces.
SDNetTotals sd_net_aggregate(const SDNetIfaceBytes *ifaces, size_t count);
int sd_net_link_bytes(const void *messages, size_t len, unsigned index, SDNetIfaceBytes *out);
int sd_net_tunnel(const char *interface_name);
int sd_net_history_format(const double *samples, size_t count, char *out, size_t cap);
// Process-only TCP/UDP samples. The CSV parser never retains nettop's label.
typedef struct {
    int32_t pid;
    uint64_t rx_bytes, tx_bytes;
    uint64_t start_sec, start_usec;
    uint32_t uid;
    int identity_valid;
} SDNetProcessSample;

int sd_net_parse_process_row(const char *line, SDNetProcessSample *out);
int sd_net_process_delta(const SDNetProcessSample *prev, const SDNetProcessSample *cur,
                         uint64_t elapsed_ns, double *rx_bps, double *tx_bps);
int sd_net_bundle_key(const char *path, char *out, size_t cap);
void sd_network_deactivate(void);
void sd_network_shutdown(void);
int32_t sd_network_latest(uint8_t *out, size_t cap);
int32_t sd_network_snapshot(uint8_t *out, size_t cap);

#endif
