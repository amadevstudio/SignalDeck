#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <CoreGraphics/CoreGraphics.h>
#include "xdr.h"
#include <signal.h>
#include <stdio.h>
#include <unistd.h>

static volatile sig_atomic_t stopped = 0;
static void handle_stop(int sig) { (void)sig; stopped = 1; }

static CGDirectDisplayID screen_id(NSScreen *screen) {
    return [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
}
static NSScreen *screen_for(uint32_t id) {
    for (NSScreen *screen in NSScreen.screens) {
        if (screen_id(screen) == id && CGDisplayIsBuiltin(id) &&
            CGDisplayIsActive(id) && !CGDisplayIsAsleep(id)) return screen;
    }
    return nil;
}
static BOOL eligible(NSScreen *screen) {
    if (!screen) return NO;
    CGDirectDisplayID id = screen_id(screen);
    return id && CGDisplayIsBuiltin(id) && CGDisplayIsActive(id) &&
           !CGDisplayIsAsleep(id) &&
           screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.05;
}
static BOOL power_safe(void) {
    NSProcessInfo *info = NSProcessInfo.processInfo;
    if (info.thermalState >= NSProcessInfoThermalStateSerious || info.lowPowerModeEnabled) return NO;
    CFTypeRef state = IOPSCopyPowerSourcesInfo();
    if (!state) return NO;
    CFStringRef source = IOPSGetProvidingPowerSourceType(state);
    BOOL ac = source && CFEqual(source, CFSTR(kIOPSACPowerValue));
    CFRelease(state);
    return ac;
}
int sd_xdr_list(void) {
    @autoreleasepool {
        for (NSScreen *screen in NSScreen.screens) {
            printf("%u\t%.3f\t%.3f\t%d\n", screen_id(screen),
                   screen.maximumPotentialExtendedDynamicRangeColorComponentValue,
                   screen.maximumExtendedDynamicRangeColorComponentValue,
                   eligible(screen));
        }
    }
    return 0;
}

static BOOL render(CAMetalLayer *layer, id<MTLCommandQueue> queue, double gain) {
    // One static drawable, no GPU spin loop and no screen capture.
    id<CAMetalDrawable> drawable = [layer nextDrawable];
    if (!drawable) return NO;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = drawable.texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(gain, gain, gain, 1.0);
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    if (!buffer || !encoder) return NO;
    [encoder endEncoding];
    [buffer presentDrawable:drawable];
    [buffer commit];
    return YES;
}

int sd_xdr_run(uint32_t display_id, unsigned boost, uint32_t parent_pid) {
    @autoreleasepool {
        if (boost < 1 || boost > 25 || parent_pid <= 1 || (uint32_t)getppid() != parent_pid) return 2;
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        NSScreen *screen = screen_for(display_id);
        if (!eligible(screen) || !power_safe()) {
            fputs("XDR unavailable: require visible internal EDR panel, AC power and no thermal or low-power warning\n", stderr);
            return 1;
        }
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (!device || !queue) return 1;
        pid_t parent = (pid_t)parent_pid;
        signal(SIGINT, handle_stop); signal(SIGTERM, handle_stop); signal(SIGHUP, handle_stop);
        // Keep the menu and Dock available to stop the boost, never above the
        // screen saver/login window. This does not capture user content.
        NSRect area = screen.visibleFrame;
        NSPanel *panel = [[NSPanel alloc] initWithContentRect:area
            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
            backing:NSBackingStoreBuffered defer:NO screen:screen];
        panel.opaque = NO;
        panel.backgroundColor = NSColor.clearColor;
        panel.hasShadow = NO;
        panel.ignoresMouseEvents = YES;
        panel.level = NSScreenSaverWindowLevel - 1;
        panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                   NSWindowCollectionBehaviorFullScreenAuxiliary |
                                   NSWindowCollectionBehaviorIgnoresCycle;
        panel.hidesOnDeactivate = NO;
        panel.sharingType = NSWindowSharingNone;
        NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, area.size.width, area.size.height)];
        CAMetalLayer *layer = [CAMetalLayer layer];
        layer.device = device;
        layer.pixelFormat = MTLPixelFormatRGBA16Float;
        layer.wantsExtendedDynamicRangeContent = YES;
        layer.opaque = NO;
        layer.framebufferOnly = YES;
        layer.allowsNextDrawableTimeout = YES;
        layer.contentsScale = screen.backingScaleFactor;
        // A tiny uniform texture is scaled by the compositor, rather than a
        // full-screen texture rendered continuously. Multiply maps a neutral
        // white factor to underlying content; no gamma-table mutation.
        layer.drawableSize = CGSizeMake(32, 32);
        CGColorSpaceRef colorspace = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
        if (!colorspace) return 1;
        layer.colorspace = colorspace;
        CGColorSpaceRelease(colorspace);
        layer.compositingFilter = @"multiplyBlendMode";
        view.wantsLayer = YES;
        view.layer = layer;
        panel.contentView = view;
        [panel setFrame:area display:NO];

        __block BOOL screenChanged = NO;
        NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
        NSArray<NSString *> *notifications = @[NSWorkspaceWillSleepNotification,
            NSWorkspaceScreensDidSleepNotification, NSWorkspaceSessionDidResignActiveNotification];
        NSMutableArray *tokens = [NSMutableArray array];
        for (NSString *name in notifications) {
            [tokens addObject:[workspace addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) { (void)note; screenChanged = YES; }]];
        }
        id change = [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidChangeScreenParametersNotification
            object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(NSNotification *note) { (void)note; screenChanged = YES; }];

        const double requested = 1.0 + boost / 100.0;
        double gain = 1.0;
        // Request EDR with a barely elevated first frame, then obey the live
        // headroom; do not treat potential headroom as sustained headroom.
        [panel orderFrontRegardless];
        BOOL ok = render(layer, queue, 1.01);
        BOOL ready = NO;
        NSRunLoop *loop = NSRunLoop.currentRunLoop;
        NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
        while (ok && !stopped && !screenChanged && power_safe() && eligible(screen_for(display_id)) &&
               getppid() == parent &&
               NSProcessInfo.processInfo.systemUptime - start < 600.0) {
            @autoreleasepool {
                [loop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.25]];
                NSScreen *live = screen_for(display_id);
                double available = live.maximumExtendedDynamicRangeColorComponentValue;
                if (available <= 1.005) {
                    if (NSProcessInfo.processInfo.systemUptime - start > 2.0) break;
                    continue;
                }
                double next = fmin(requested, 1.0 + 0.9 * (available - 1.0));
                if (fabs(next - gain) > 0.005) {
                    gain = next;
                    ok = render(layer, queue, gain);
                    if (ok && !ready) {
                        ready = YES;
                        puts("ready"); fflush(stdout);
                    }
                }
            }
        }
        [panel orderOut:nil];
        [panel close];
        for (id token in tokens) [workspace removeObserver:token];
        [NSNotificationCenter.defaultCenter removeObserver:change];
        if (!ready) fputs("XDR headroom did not activate\n", stderr);
        return ok && ready ? 0 : 1;
    }
}
