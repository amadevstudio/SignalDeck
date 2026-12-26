#ifndef SD_DISPLAY_DRIVER_H
#define SD_DISPLAY_DRIVER_H
#include "protocol.h"
#include <stdint.h>
#include <stdbool.h>

typedef struct {
    uint32_t id;
    SDIdentity hardware;
    int lock_fd;
    void *service;
    uint16_t maximum;
    uint16_t last_written;
    bool has_written;
    uint64_t last_i2c_ms;
} SDDDCSession;

int sd_enumerate(void); // private worker prints ID and sanitized name only
int sd_probe(uint32_t id, bool allow_ddc); // private worker prints brightness only
int sd_set(uint32_t id, unsigned percent, bool verify);
int sd_set_native(uint32_t id, unsigned percent);
bool sd_ddc_open(SDDDCSession *session, uint32_t id, unsigned *out_percent);
int sd_ddc_drag(SDDDCSession *session, unsigned percent);
int sd_ddc_probe(SDDDCSession *session, unsigned *out_percent);
void sd_ddc_close(SDDDCSession *session);
#endif
