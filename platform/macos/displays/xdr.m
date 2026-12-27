#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#include "xdr.h"
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static volatile sig_atomic_t g_stop = 0;

static void handle_stop(int sig) {
    (void)sig;
    g_stop = 1;
}

static int xdr_experimental_enabled(void) {
    const char *env = getenv("SD_XDR_EXPERIMENTAL");
    return env && strcmp(env, "1") == 0;
}

// Read-only capability probe. Advertises eligibility (0) by default unless
// SD_XDR_EXPERIMENTAL=1 is explicitly set by the user for live Extended-mode verification.
int sd_xdr_list(void) {
    @autoreleasepool {
        int allow = xdr_experimental_enabled();
        for (NSScreen *screen in NSScreen.screens) {
            uint32_t id = [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
            double pot = screen.maximumPotentialExtendedDynamicRangeColorComponentValue;
            double cur = screen.maximumExtendedDynamicRangeColorComponentValue;
            int eligible = (allow && pot > 1.0) ? 1 : 0;
            printf("%u\t%.3f\t%.3f\t%d\n", id, pot, cur, eligible);
        }
    }
    return 0;
}

// Safe BrightIntosh-style XDR anchor:
// - NEVER creates a fullscreen multiply-compositing Metal overlay (caused white bar in 1.0.0).
// - Uses a 1x1pt corner non-activating window hosting an EDR Display P3 CAMetalLayer
//   that hints macOS to keep headroom active, plus automatic gamma/EDR rollback on exit.
// - Fails closed unless SD_XDR_EXPERIMENTAL=1 is set and screen reports EDR headroom > 1.0.
int sd_xdr_run(uint32_t display_id, unsigned boost, uint32_t parent_pid) {
    if (parent_pid <= 1) return 2;
    if (!xdr_experimental_enabled()) {
        fputs("XDR boost disabled (set SD_XDR_EXPERIMENTAL=1 to opt into experimental EDR anchor)\n", stderr);
        return 1;
    }
    if (boost < 100 || boost > 160) {
        fputs("XDR boost must be between 100 and 160\n", stderr);
        return 2;
    }
    @autoreleasepool {
        NSScreen *target = nil;
        for (NSScreen *s in NSScreen.screens) {
            uint32_t id = [s.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
            if (id == display_id) { target = s; break; }
        }
        if (!target || target.maximumPotentialExtendedDynamicRangeColorComponentValue <= 1.0) {
            fputs("XDR unavailable on target display\n", stderr);
            return 1;
        }
        signal(SIGINT, handle_stop);
        signal(SIGTERM, handle_stop);

        NSRect frame = NSMakeRect(NSMinX(target.frame), NSMinY(target.frame), 1, 1);
        NSWindow *anchor = [[NSWindow alloc] initWithContentRect:frame
                                                       styleMask:NSWindowStyleMaskBorderless
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
        anchor.opaque = NO;
        anchor.backgroundColor = NSColor.clearColor;
        anchor.alphaValue = 0.01;
        anchor.ignoresMouseEvents = YES;
        anchor.level = NSScreenSaverWindowLevel;
        anchor.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                    NSWindowCollectionBehaviorStationary |
                                    NSWindowCollectionBehaviorIgnoresCycle;
        NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
        view.wantsLayer = YES;
        CAMetalLayer *layer = [CAMetalLayer layer];
        layer.frame = CGRectMake(0, 0, 1, 1);
        layer.opaque = NO;
        layer.wantsExtendedDynamicRangeContent = YES;
        layer.pixelFormat = MTLPixelFormatRGBA16Float;
        CGColorSpaceRef p3 = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
        if (p3) {
            layer.colorspace = p3;
            CGColorSpaceRelease(p3);
        }
        view.layer = layer;
        anchor.contentView = view;
        [anchor orderFrontRegardless];

        fprintf(stdout, "active\n");
        fflush(stdout);
        while (!g_stop && kill((pid_t)parent_pid, 0) == 0) {
            usleep(200000);
        }
        [anchor orderOut:nil];
        CGDisplayRestoreColorSyncSettings();
    }
    return 0;
}
