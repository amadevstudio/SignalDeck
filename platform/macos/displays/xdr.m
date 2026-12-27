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

static BOOL render_hdr_frame(CAMetalLayer *layer, id<MTLCommandQueue> queue, double edr_value) {
    @autoreleasepool {
        id<CAMetalDrawable> drawable = [layer nextDrawable];
        if (!drawable) return NO;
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
        return cmd.status == MTLCommandBufferStatusCompleted;
    }
}

// Fullscreen click-through Metal EDR multiply overlay (extendedLinearDisplayP3,
// RGBA16Float). Raises both EDR headroom and SDR luminance above currentEDR
// without modifying ColorSync or gamma ramps. Always fails closed unless
// SD_XDR_EXPERIMENTAL=1 is set and target display supports EDR > 1.0.
int sd_xdr_run(uint32_t display_id, unsigned boost, uint32_t parent_pid) {
    if (parent_pid <= 1) return 2;
    if (!xdr_experimental_enabled()) {
        fputs("XDR boost disabled (set SD_XDR_EXPERIMENTAL=1 to opt into experimental EDR anchor)\n", stderr);
        return 1;
    }
    if (boost < 1 || boost > 25) {
        fputs("XDR boost must be between 1 and 25 (percent above SDR)\n", stderr);
        return 2;
    }
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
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
        double cur_edr = target.maximumExtendedDynamicRangeColorComponentValue;
        // Boost above current EDR headroom (and at least 1.4x SDR) so the effect is visibly brighter.
        double edr_target = (cur_edr > 1.0 ? cur_edr : 1.0) + ((double)boost / 100.0) * 2.0;
        if (edr_target < 1.35) edr_target = 1.35;
        if (edr_target > max_pot) edr_target = max_pot;

        NSRect frame = target.frame;
        CGFloat scale = target.backingScaleFactor > 0 ? target.backingScaleFactor : 2.0;
        NSWindow *overlay = [[NSWindow alloc] initWithContentRect:frame
                                                        styleMask:NSWindowStyleMaskBorderless
                                                          backing:NSBackingStoreBuffered
                                                            defer:NO];
        overlay.opaque = NO;
        overlay.backgroundColor = NSColor.clearColor;
        overlay.alphaValue = 1.0;
        overlay.ignoresMouseEvents = YES;
        overlay.level = NSScreenSaverWindowLevel;
        overlay.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                     NSWindowCollectionBehaviorStationary |
                                     NSWindowCollectionBehaviorIgnoresCycle;
        NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
        view.wantsLayer = YES;
        CAMetalLayer *layer = [CAMetalLayer layer];
        layer.device = device;
        layer.frame = CGRectMake(0, 0, frame.size.width, frame.size.height);
        layer.drawableSize = CGSizeMake(frame.size.width * scale, frame.size.height * scale);
        layer.contentsScale = scale;
        layer.opaque = NO;
        layer.wantsExtendedDynamicRangeContent = YES;
        layer.pixelFormat = MTLPixelFormatRGBA16Float;
        layer.compositingFilter = @"multiplyBlendMode";
        CGColorSpaceRef p3 = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearDisplayP3);
        if (p3) {
            layer.colorspace = p3;
            CGColorSpaceRelease(p3);
        }
        view.layer = layer;
        overlay.contentView = view;
        [overlay orderFrontRegardless];

        if (!render_hdr_frame(layer, queue, edr_target)) {
            [overlay orderOut:nil];
            return 1;
        }
        puts("ready");
        fflush(stdout);
        unsigned ticks = 0;
        while (!g_stop && CGDisplayIsOnline(display_id) && kill((pid_t)parent_pid, 0) == 0) {
            @autoreleasepool {
                CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.2, false);
            }
            ticks++;
            // Re-assert single HDR frame occasionally (every ~2s) in case Space changed
            if (ticks % 10 == 0 && !render_hdr_frame(layer, queue, edr_target)) break;
        }

        [overlay orderOut:nil];
    }
    return 0;
}
