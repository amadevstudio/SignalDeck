#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Metal/Metal.h>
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

static void render_hdr_frame(CAMetalLayer *layer, id<MTLCommandQueue> queue, double edr_value) {
    @autoreleasepool {
        id<CAMetalDrawable> drawable = [layer nextDrawable];
        if (!drawable) return;
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = drawable.texture;
        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
        // Write > 1.0 into RGBA16Float Display P3 drawable to signal macOS EDR headroom.
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(edr_value, edr_value, edr_value, 1.0);
        id<MTLCommandBuffer> cmd = [queue commandBuffer];
        id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rpd];
        [enc endEncoding];
        [cmd presentDrawable:drawable];
        [cmd commit];
        [cmd waitUntilCompleted];
    }
}

// Safe BrightIntosh-style XDR boost:
// - NEVER creates a fullscreen multiply-compositing Metal overlay (which caused the white bar in 1.0.0).
// - Creates a tiny 1x1pt corner non-activating window hosting an EDR Display P3 CAMetalLayer
//   and renders a single RGBA16Float frame > 1.0 to raise the mini-LED backlight headroom.
// - Applies CGSetDisplayTransferByFormula to scale SDR UI cleanly with the raised backlight,
//   and ALWAYS restores ColorSync settings on exit, SIGINT, SIGTERM, or parent exit.
// - Fails closed unless SD_XDR_EXPERIMENTAL=1 is set and target display supports EDR > 1.0.
int sd_xdr_run(uint32_t display_id, unsigned boost, uint32_t parent_pid) {
    if (parent_pid <= 1) return 2;
    if (!xdr_experimental_enabled()) {
        fputs("XDR boost disabled (set SD_XDR_EXPERIMENTAL=1 to opt into experimental EDR anchor)\n", stderr);
        return 1;
    }
    if (boost < 1 || boost > 60) {
        fputs("XDR boost must be between 1 and 60 (percent above SDR)\n", stderr);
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
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> queue = device ? [device newCommandQueue] : nil;
        if (!device || !queue) {
            fputs("Metal device unavailable\n", stderr);
            return 1;
        }

        signal(SIGINT, handle_stop);
        signal(SIGTERM, handle_stop);

        double max_pot = target.maximumPotentialExtendedDynamicRangeColorComponentValue;
        double edr_target = 1.0 + ((double)boost / 100.0);
        if (edr_target > max_pot) edr_target = max_pot;
        if (edr_target < 1.05) edr_target = 1.05;

        NSRect frame = NSMakeRect(NSMinX(target.frame), NSMinY(target.frame), 1, 1);
        NSWindow *anchor = [[NSWindow alloc] initWithContentRect:frame
                                                       styleMask:NSWindowStyleMaskBorderless
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
        anchor.opaque = NO;
        anchor.backgroundColor = NSColor.clearColor;
        anchor.alphaValue = 1.0;
        anchor.ignoresMouseEvents = YES;
        anchor.level = NSScreenSaverWindowLevel;
        anchor.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                    NSWindowCollectionBehaviorStationary |
                                    NSWindowCollectionBehaviorIgnoresCycle;
        NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
        view.wantsLayer = YES;
        CAMetalLayer *layer = [CAMetalLayer layer];
        layer.device = device;
        layer.frame = CGRectMake(0, 0, 1, 1);
        layer.drawableSize = CGSizeMake(1, 1);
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

        // Scale SDR transfer curve gently to preserve highlight headroom when backlight lifts.
        float sdr_gain = (float)(1.0 / edr_target);
        if (sdr_gain < 0.62f) sdr_gain = 0.62f;
        if (sdr_gain > 1.0f) sdr_gain = 1.0f;
        CGSetDisplayTransferByFormula((CGDirectDisplayID)display_id,
                                      0.0f, sdr_gain, 1.0f,
                                      0.0f, sdr_gain, 1.0f,
                                      0.0f, sdr_gain, 1.0f);

        render_hdr_frame(layer, queue, edr_target);
        fprintf(stdout, "active\n");
        fflush(stdout);

        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        unsigned ticks = 0;
        while (!g_stop && kill((pid_t)parent_pid, 0) == 0) {
            @autoreleasepool {
                CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.2, false);
            }
            ticks++;
            // Re-assert single 1x1 HDR frame occasionally (every ~2s) in case Space changed
            if (ticks % 10 == 0) render_hdr_frame(layer, queue, edr_target);
        }

        [anchor orderOut:nil];
        CGDisplayRestoreColorSyncSettings();
    }
    return 0;
}
