#include "protocol.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static void checksum(uint8_t *reply) {
    uint8_t hash = 0x50;
    for (unsigned i = 0; i < 10; ++i) hash ^= reply[i];
    reply[10] = hash;
}
int main(void) {
    uint32_t n = 0;
    assert(sd_parse_uint32("0", &n) && n == 0);
    assert(sd_parse_uint32("4294967295", &n) && n == UINT32_MAX);
    assert(!sd_parse_uint32("4294967296", &n));
    assert(!sd_parse_uint32("-1", &n));
    assert(!sd_parse_uint32("+1", &n));
    assert(!sd_parse_uint32("", &n));
    assert(!sd_parse_uint32("1.0", &n));
    assert(!sd_parse_uint32("1 ", &n));
    assert(!sd_parse_uint32(" 1", &n));
    assert(!sd_parse_uint32("123abc", &n));

    uint8_t get[4], set[6];
    assert(SD_SET_REPETITIONS == 2); // first write may be acknowledged and ignored
    sd_ddc_get_packet(get, false);
    assert(!memcmp(get, (uint8_t[]){0x82, 0x01, 0x10, 0xac}, sizeof get));
    sd_ddc_get_packet(get, true);
    assert(!memcmp(get, (uint8_t[]){0x82, 0x01, 0x10, 0xfd}, sizeof get));
    sd_ddc_set_packet(set, 100);
    assert(!memcmp(set, (uint8_t[]){0x84, 0x03, 0x10, 0x00, 0x64, 0xcc}, sizeof set));

    uint8_t reply[11] = {0x6e, 0x88, 0x02, 0, 0x10, 0, 0, 100, 0, 50, 0xf2};
    SDVCP value;
    assert(sd_ddc_parse_reply(reply, sizeof reply, &value));
    assert(value.maximum == 100 && value.current == 50 && sd_percent(value) == 50);
    reply[1] = 0x51;
    assert(sd_ddc_parse_reply(reply, sizeof reply, &value)); // IOKit offset echo
    reply[1] = 0x88;
    assert(!sd_ddc_parse_reply(reply, 10, &value));
    reply[10] ^= 0x01;
    assert(!sd_ddc_parse_reply(reply, 11, &value));
    reply[3] = 1; checksum(reply);
    assert(!sd_ddc_parse_reply(reply, 11, &value));
    reply[3] = 0; reply[4] = 0x12; checksum(reply);
    assert(!sd_ddc_parse_reply(reply, 11, &value));
    reply[4] = 0x10; reply[7] = 0; checksum(reply);
    assert(!sd_ddc_parse_reply(reply, 11, &value));
    reply[7] = 20; checksum(reply);
    assert(!sd_ddc_parse_reply(reply, 11, &value)); // current > max
    reply[6] = 1; reply[7] = 0; reply[8] = 0; reply[9] = 128; checksum(reply);
    assert(sd_ddc_parse_reply(reply, 11, &value) && sd_percent(value) == 50);
    assert(sd_scaled(50, 255) == 128);
    assert(sd_scaled(100, 65535) == 65535);
    assert(sd_scaled(0, 65535) == 0);
    assert(sd_scaled(110, 65535) == 65535);

    uint8_t edid[128] = {0, 255, 255, 255, 255, 255, 255, 0, 0x22, 0xf6, 0x25, 0x6a, 0x22, 0xf6, 0x80, 0xc0};
    uint8_t sum = 0;
    for (unsigned i = 0; i < 127; ++i) sum = (uint8_t)(sum + edid[i]);
    edid[127] = (uint8_t)(0 - sum);
    SDIdentity hardware;
    assert(sd_framebuffer_port("dispext0:dcpav-service-epic:0", "dispext0"));
    assert(!sd_framebuffer_port("dispext10:dcpav-service-epic:0", "dispext1"));
    assert(!sd_framebuffer_port("", ""));
    assert(sd_edid_identity(edid, sizeof edid, &hardware));
    assert(sd_identity_matches(hardware, (SDIdentity){8950, 27173, 3229677090u}));
    assert(!sd_identity_matches(hardware, (SDIdentity){8950, 27173, 123}));
    assert(!sd_edid_identity(edid, 16, &hardware));
    edid[127] ^= 1;
    assert(!sd_edid_identity(edid, sizeof edid, &hardware));

    // XDR LUT factor & double-multiply protection tests
    double f30 = sd_xdr_factor(30, 16.0);
    assert(f30 > 1.299 && f30 < 1.301);
    double fcap = sd_xdr_factor(60, 1.45);
    assert(fcap > 1.449 && fcap < 1.451);
    double fhi = sd_xdr_factor(99, 16.0);
    assert(fhi > 1.599 && fhi < 1.601);
    float base[3] = {0.0f, 0.5f, 1.3f};
    float out[3] = {0};
    sd_xdr_scale_lut(base, out, 3, f30);
    assert(out[0] == 0.0f);
    assert(out[1] > 0.649f && out[1] < 0.651f);
    assert(out[2] > 1.299f && out[2] < 1.301f); // 1.3 clamped to 1.0 before * 1.3
    puts("PASS: argument parsing, packet bytes, DDC validation and scaling, EDID identity, XDR LUT math");
}
