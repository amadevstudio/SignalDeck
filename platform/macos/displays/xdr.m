#import <AppKit/AppKit.h>
#include "xdr.h"
#include <stdio.h>

// 1.0.1 safety release: never create an EDR overlay. The macOS compositor
// may render the multiply filter as an opaque white region. Keep the
// read-only capability probe for diagnostics, but advertise no eligibility.
int sd_xdr_list(void) {
    @autoreleasepool {
        for (NSScreen *screen in NSScreen.screens) {
            uint32_t id = [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
            printf("%u\t%.3f\t%.3f\t0\n", id,
                   screen.maximumPotentialExtendedDynamicRangeColorComponentValue,
                   screen.maximumExtendedDynamicRangeColorComponentValue);
        }
    }
    return 0;
}

int sd_xdr_run(uint32_t display_id, unsigned boost, uint32_t parent_pid) {
    (void)display_id; (void)boost;
    if (parent_pid <= 1) return 2;
    fputs("XDR boost disabled in safety release 1.0.1\n", stderr);
    return 1;
}
