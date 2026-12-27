#ifndef SD_DDC_PROTOCOL_H
#define SD_DDC_PROTOCOL_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { SD_SET_REPETITIONS = 2 };
typedef struct { uint32_t vendor, product, serial; } SDIdentity;
typedef struct { uint16_t maximum, current; } SDVCP;
bool sd_framebuffer_port(const char *endpoint, const char *port);
bool sd_edid_identity(const uint8_t *bytes, size_t count, SDIdentity *identity);
bool sd_identity_matches(SDIdentity a, SDIdentity b);
bool sd_parse_uint32(const char *text, uint32_t *value);
void sd_ddc_get_packet(uint8_t packet[4], bool omit_source);
void sd_ddc_set_packet(uint8_t packet[6], uint16_t value);
bool sd_ddc_parse_reply(const uint8_t *reply, size_t size, SDVCP *value);
unsigned sd_percent(SDVCP value);
uint16_t sd_scaled(unsigned percent, uint16_t maximum);
double sd_xdr_factor(unsigned boost_pct, double max_pot);
void sd_xdr_scale_lut(const float *base, float *out, uint32_t count, double factor);
#endif
