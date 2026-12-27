#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include "protocol.h"
#include "xdr.h"
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static volatile sig_atomic_t g_stop = 0;
static CGDirectDisplayID g_xdr_display = 0;
static CGGammaValue g_ro[256], g_go[256], g_bo[256];
static uint32_t g_lut_count = 0;
static BOOL g_lut_saved = NO;

static void handle_stop(int sig) {
    (void)sig;
    g_stop = 1;
}

static void restore_display_lut(void) {
    if (g_lut_saved && g_xdr_display && g_lut_count > 0) {
        CGSetDisplayTransferByTable(g_xdr_display, g_lut_count, g_ro, g_go, g_bo);
        g_lut_saved = NO;
    }
}

static BOOL is_battery_low(void) {
    CFTypeRef blob = IOPSCopyPowerSourcesInfo();
    if (!blob) return NO;
    CFArrayRef list = IOPSCopyPowerSourcesList(blob);
    BOOL low = NO;
    if (list) {
        CFIndex n = CFArrayGetCount(list);
        for (CFIndex i = 0; i < n; i++) {
            CFDictionaryRef ps = IOPSGetPowerSourceDescription(blob, CFArrayGetValueAtIndex(list, i));
            if (!ps) continue;
            CFStringRef state = CFDictionaryGetValue(ps, CFSTR(kIOPSPowerSourceStateKey));
            if (!state || CFStringCompare(state, CFSTR(kIOPSBatteryPowerValue), 0) != kCFCompareEqualTo) continue;
            CFNumberRef cur = CFDictionaryGetValue(ps, CFSTR(kIOPSCurrentCapacityKey));
            CFNumberRef max = CFDictionaryGetValue(ps, CFSTR(kIOPSMaxCapacityKey));
            int cv = 0, mv = 0;
            if (cur && max && CFNumberGetValue(cur, kCFNumberIntType, &cv) && CFNumberGetValue(max, kCFNumberIntType, &mv) && mv > 0) {
                if (((double)cv * 100.0) / (double)mv < 20.0) { low = YES; break; }
            }
        }
        CFRelease(list);
    }
    CFRelease(blob);
    return low;
}

static NSScreen *find_screen(uint32_t display_id) {
    for (NSScreen *s in NSScreen.screens) {
        uint32_t id = [s.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
        if (id == display_id) return s;
    }
    return nil;
}

static BOOL capture_and_apply_lut(uint32_t display_id, double factor) {
    CGGammaValue r[256], g[256], b[256];
    CGGammaValue rb[256], gb[256], bb[256];
    uint32_t count = 0;
    if (CGGetDisplayTransferByTable((CGDirectDisplayID)display_id, 256, r, g, b, &count) != kCGErrorSuccess || count == 0) {
        return NO;
    }
    if (!g_lut_saved) {
        g_xdr_display = (CGDirectDisplayID)display_id;
        g_lut_count = count;
        for (uint32_t i = 0; i < count; i++) {
            g_ro[i] = r[i] > 1.0f ? 1.0f : (r[i] < 0.0f ? 0.0f : r[i]);
            g_go[i] = g[i] > 1.0f ? 1.0f : (g[i] < 0.0f ? 0.0f : g[i]);
            g_bo[i] = b[i] > 1.0f ? 1.0f : (b[i] < 0.0f ? 0.0f : b[i]);
        }
        g_lut_saved = YES;
        atexit(restore_display_lut);
    }
    sd_xdr_scale_lut(r, rb, count, factor);
    sd_xdr_scale_lut(g, gb, count, factor);
    sd_xdr_scale_lut(b, bb, count, factor);
    return CGSetDisplayTransferByTable((CGDirectDisplayID)display_id, count, rb, gb, bb) == kCGErrorSuccess;
}

// Read-only capability probe. Advertises eligibility (1) on any EDR-capable display.
int sd_xdr_list(void) {
    @autoreleasepool {
        for (NSScreen *screen in NSScreen.screens) {
            uint32_t id = [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
            double pot = screen.maximumPotentialExtendedDynamicRangeColorComponentValue;
            double cur = screen.maximumExtendedDynamicRangeColorComponentValue;
            int eligible = (pot > 1.0) ? 1 : 0;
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
        // Write > 1.0 into RGBA16Float extendedLinearDisplayP3 drawable to unlock EDR headroom.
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

// Production BrightIntosh-style GammaTechnique XDR boost:
// - Tiny 1x1pt corner non-activating window hosting an extendedLinearDisplayP3 CAMetalLayer
//   to unlock mini-LED EDR headroom (cannot cover or turn the screen white).
// - Scales the target display LUT via CGSetDisplayTransferByTable using sd_xdr_scale_lut
//   (clamps base <= 1.0, factor capped to min(1.6, max_pot)).
// - Restores ONLY target display_id LUT on exit, sleep, screen lock, thermal serious,
//   low battery (<20% on battery), or display reconfiguration/SDR mirroring.
// - Re-applies gently if Night Shift / macOS resets LUT back <= 1.02.
int sd_xdr_run(uint32_t display_id, unsigned boost, uint32_t parent_pid) {
    if (parent_pid <= 1) return 2;
    if (boost < 1 || boost > 60) {
        fputs("XDR boost must be between 1 and 60 (percent above SDR)\n", stderr);
        return 2;
    }
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSScreen *target = find_screen(display_id);
        if (!target || target.maximumPotentialExtendedDynamicRangeColorComponentValue <= 1.0) {
            fputs("XDR unavailable on target display\n", stderr);
            return 1;
        }
        if (NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateSerious) {
            fputs("XDR paused: thermal limit\n", stderr);
            fflush(stderr);
            return 1;
        }
        if (is_battery_low()) {
            fputs("XDR paused: battery below 20%\n", stderr);
            fflush(stderr);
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

        NSNotificationCenter *wnc = NSWorkspace.sharedWorkspace.notificationCenter;
        id sleepObs = [wnc addObserverForName:NSWorkspaceWillSleepNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            (void)note; g_stop = 1;
        }];
        id screenSleepObs = [wnc addObserverForName:NSWorkspaceScreensDidSleepNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            (void)note; g_stop = 1;
        }];

        double max_pot = target.maximumPotentialExtendedDynamicRangeColorComponentValue;
        double factor = sd_xdr_factor(boost, max_pot);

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
        CGColorSpaceRef p3 = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearDisplayP3);
        if (p3) {
            layer.colorspace = p3;
            CGColorSpaceRelease(p3);
        }
        view.layer = layer;
        anchor.contentView = view;
        [anchor orderFrontRegardless];

        if (!render_hdr_frame(layer, queue, factor)) {
            [anchor orderOut:nil];
            [wnc removeObserver:sleepObs];
            [wnc removeObserver:screenSleepObs];
            return 1;
        }
        capture_and_apply_lut(display_id, factor);
        puts("ready");
        fflush(stdout);

        unsigned ticks = 0;
        const char *stop_reason = NULL;
        while (!g_stop && CGDisplayIsOnline(display_id) && kill((pid_t)parent_pid, 0) == 0) {
            @autoreleasepool {
                CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.2, false);
            }
            ticks++;
            if (ticks % 10 == 0) {
                NSScreen *cur = find_screen(display_id);
                if (!cur || cur.maximumPotentialExtendedDynamicRangeColorComponentValue <= 1.0) {
                    stop_reason = "XDR stopped: display changed";
                    break;
                }
                if (NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateSerious) {
                    stop_reason = "XDR paused: thermal limit";
                    break;
                }
                if (is_battery_low()) {
                    stop_reason = "XDR paused: battery below 20%";
                    break;
                }
                if (!render_hdr_frame(layer, queue, factor)) {
                    stop_reason = "XDR stopped: display changed";
                    break;
                }
                // Re-apply gently if Night Shift / macOS overwrote LUT back <= 1.02.
                CGGammaValue check_r[256], check_g[256], check_b[256];
                uint32_t cc = 0;
                if (CGGetDisplayTransferByTable((CGDirectDisplayID)display_id, 256, check_r, check_g, check_b, &cc) == kCGErrorSuccess &&
                    cc > 0 && check_r[cc - 1] <= 1.02f) {
                    capture_and_apply_lut(display_id, factor);
                }
            }
        }

        [anchor orderOut:nil];
        [wnc removeObserver:sleepObs];
        [wnc removeObserver:screenSleepObs];
        restore_display_lut();
        if (stop_reason) {
            fprintf(stderr, "%s\n", stop_reason);
            fflush(stderr);
            return 1;
        }
    }
    return 0;
}
