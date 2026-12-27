#include "protocol.h"
#include <limits.h>
#include <string.h>

static uint16_t big16(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] << 8 | p[1]);
}
static uint16_t little16(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[1] << 8 | p[0]);
}
static uint32_t little32(const uint8_t *p) {
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 |
           (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}
bool sd_edid_identity(const uint8_t *bytes, size_t count, SDIdentity *identity) {
    static const uint8_t header[8] = {0, 255, 255, 255, 255, 255, 255, 0};
    if (!bytes || !identity || count < 128 || memcmp(bytes, header, sizeof header)) return false;
    uint8_t sum = 0;
    for (size_t i = 0; i < 128; i++) sum = (uint8_t)(sum + bytes[i]);
    if (sum) return false;
    *identity = (SDIdentity){big16(bytes + 8), little16(bytes + 10), little32(bytes + 12)};
    return true;
}
bool sd_identity_matches(SDIdentity a, SDIdentity b) {
    return a.vendor != 0 && a.product != 0 &&
           a.vendor == b.vendor && a.product == b.product && a.serial == b.serial;
}
bool sd_parse_uint32(const char *text, uint32_t *value) {
    if (!text || !*text || !value) return false;
    uint32_t n = 0;
    for (const unsigned char *p = (const unsigned char *)text; *p; ++p) {
        if (*p < '0' || *p > '9') return false;
        uint32_t digit = (uint32_t)(*p - '0');
        if (n > (UINT32_MAX - digit) / 10u) return false;
        n = n * 10u + digit;
    }
    *value = n;
    return true;
}
static uint8_t xor_bytes(uint8_t seed, const uint8_t *bytes, size_t count) {
    for (size_t i = 0; i < count; ++i) seed ^= bytes[i];
    return seed;
}
void sd_ddc_get_packet(uint8_t packet[4], bool omit_source) {
    packet[0] = 0x82;
    packet[1] = 0x01;
    packet[2] = 0x10;
    // Some IOAVService/DCP combinations require the read-request checksum to
    // omit the implicit host source address (documented empirically in m1ddc).
    packet[3] = xor_bytes(omit_source ? 0x6e : (0x6e ^ 0x51), packet, 3);
}
void sd_ddc_set_packet(uint8_t packet[6], uint16_t value) {
    packet[0] = 0x84;
    packet[1] = 0x03;
    packet[2] = 0x10;
    packet[3] = (uint8_t)(value >> 8);
    packet[4] = (uint8_t)value;
    packet[5] = xor_bytes(0x6e ^ 0x51, packet, 5);
}
bool sd_ddc_parse_reply(const uint8_t *reply, size_t size, SDVCP *value) {
    if (!reply || !value || size < 11 ||
        reply[0] != 0x6e || (reply[1] != 0x88 && reply[1] != 0x51) ||
        reply[2] != 0x02 || reply[3] != 0 || reply[4] != 0x10 || reply[5] != 0) return false;
    // The IOAVService register offset can replace reply byte 1; still require
    // the checksum for the actual VCP length (0x88), never accept blindly.
    uint8_t hash = xor_bytes(0x50 ^ 0x6e ^ 0x88, reply + 2, 9);
    if (hash != 0) return false;
    SDVCP result = {big16(reply + 6), big16(reply + 8)};
    if (!result.maximum || result.current > result.maximum) return false;
    *value = result;
    return true;
}
unsigned sd_percent(SDVCP value) {
    return value.maximum ? ((unsigned)value.current * 100u + value.maximum / 2u) / value.maximum : 0;
}
uint16_t sd_scaled(unsigned percent, uint16_t maximum) {
    if (percent > 100) percent = 100;
    return (uint16_t)((percent * (uint32_t)maximum + 50u) / 100u);
}

bool sd_framebuffer_port(const char *endpoint, const char *port) {
    if (!port || !*port || !endpoint) return false;
    size_t n=strlen(port);
    return !strncmp(endpoint,port,n) && endpoint[n]==':';
}

double sd_xdr_factor(unsigned boost_pct, double max_pot) {
    if (boost_pct < 1) return 1.0;
    if (boost_pct > 60) boost_pct = 60;
    double cap = max_pot < 1.6 ? max_pot : 1.6;
    if (cap < 1.0) return 1.0;
    double factor = 1.0 + ((double)boost_pct / 100.0);
    return factor > cap ? cap : factor;
}

void sd_xdr_scale_lut(const float *base, float *out, uint32_t count, double factor) {
    if (!base || !out || count == 0) return;
    if (factor < 1.0) factor = 1.0;
    for (uint32_t i = 0; i < count; i++) {
        // Clamp base <= 1.0 so re-applying can never double-multiply (1.3 * 1.3).
        float v = base[i];
        if (v < 0.0f) v = 0.0f;
        if (v > 1.0f) v = 1.0f;
        out[i] = v * (float)factor;
    }
}
