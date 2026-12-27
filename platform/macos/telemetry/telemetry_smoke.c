#include "telemetry.h"
#include <stdio.h>
#include <stdlib.h>

int main(void) {
    SDTelemetrySnapshot snap = {0};
    sd_tel_collect(&snap);
    char out[4096];
    sd_tel_format_snapshot(&snap, out, sizeof(out));
    printf("%s", out);
    if (snap.total_cores == 0 || snap.ram_total == 0 || snap.ram_used == 0) {
        fprintf(stderr, "smoke check failed: cores=%u ram_total=%llu ram_used=%llu\n",
                snap.total_cores, (unsigned long long)snap.ram_total, (unsigned long long)snap.ram_used);
        return 1;
    }
    return 0;
}
