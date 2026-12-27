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
    int vpn_active;
} SDNetTotals;

// Pure testable aggregation: never double-counts utun* bytes over physical en* interfaces.
SDNetTotals sd_net_aggregate(const SDNetIfaceBytes *ifaces, size_t count);
int sd_net_has_nstat_api(void);
int32_t sd_network_snapshot(uint8_t *out, size_t cap);

#endif
