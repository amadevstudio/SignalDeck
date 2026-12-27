#import "menu_internal.h"
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include "../log.h"

extern void sd_job_set_wake(void (*cb)(void)) __attribute__((weak));
extern void sd_blood_pump(uint64_t box_id) __attribute__((weak));

static NSMutableArray<NSString *> *events;
static NSStatusItem *item, *displayItem, *audioItem;
static __weak NSStatusBarButton *anchor;
static NSPanel *menuPanel;
static NSWindow *window;
static NSSplitViewController *splitController;
static SDPanel *mainPanel, *smallPanel;
static NSString *snapshot;
static id globalClickMonitor, localClickMonitor;
static NSTimer *trackingPumpTimer;
static uint64_t activePumpBox = 0;
static BOOL pumpingBlood = NO;

SDPanel *sd_ui_main_panel(void) { return mainPanel; }
SDPanel *sd_ui_small_panel(void) { return smallPanel; }
NSWindow *sd_ui_window(void) { return window; }
NSPanel *sd_ui_menu_panel(void) { return menuPanel; }
NSStatusItem *sd_ui_main_item(void) { return item; }
NSStatusItem *sd_ui_display_item(void) { return displayItem; }
NSStatusItem *sd_ui_audio_item(void) { return audioItem; }
NSString *sd_ui_snapshot(void) { return snapshot; }
void sd_ui_set_snapshot(NSString *s) { snapshot = s; }

BOOL sd_ui_motion(void) {
    return !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
}

void sd_ui_enqueue(NSString *event) {
    if (events.count < 64) {
        sd_logf("ui", "event %s", event.UTF8String);
        [events addObject:event];
    }
}

void sd_ui_enqueue_coalesced(NSString *prefix, NSString *event) {
    if ([events.lastObject hasPrefix:prefix]) [events removeLastObject];
    sd_ui_enqueue(event);
}

void sd_ui_pump_blood(void) {
    if (pumpingBlood || !sd_blood_pump || !activePumpBox) return;
    pumpingBlood = YES;
    @autoreleasepool { sd_blood_pump(activePumpBox); }
    pumpingBlood = NO;
}

void sd_ui_stop_tracking_pump(void) {
    if (trackingPumpTimer) {
        [trackingPumpTimer invalidate];
        trackingPumpTimer = nil;
    }
}

void sd_ui_ensure_tracking_pump(void) {
    if (trackingPumpTimer || !sd_blood_pump || !activePumpBox) return;
    trackingPumpTimer = [NSTimer timerWithTimeInterval:0.016 repeats:YES block:^(__unused NSTimer *t) {
        sd_ui_pump_blood();
    }];
    [NSRunLoop.mainRunLoop addTimer:trackingPumpTimer forMode:NSEventTrackingRunLoopMode];
}

void sd_ui_flush_deferred_renders(void) {
    if (window.visible) [mainPanel renderIfNeeded];
    if (menuPanel.visible) [smallPanel renderIfNeeded];
}

static void sd_wake_runloop(void) {
    NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
        location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0
        context:nil subtype:0 data1:0 data2:0];
    [NSApp postEvent:wake atStart:YES];
}

// Borderless floating panel below the menu bar (no popover arrow/beak).
@implementation SDMenuPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
- (void)cancelOperation:(id)sender { (void)sender; sd_ui_close_menu_panel(); }
@end

static NSRect menuPanelFrameForSize(NSSize size) {
    NSStatusBarButton *btn = anchor ?: item.button ?: displayItem.button ?: audioItem.button;
    NSWindow *btnWin = btn.window;
    NSScreen *screen = btnWin.screen ?: NSScreen.mainScreen;
    NSRect visible = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 900);
    CGFloat x = NSMidX(visible) - size.width / 2.0;
    CGFloat topY = NSMaxY(visible) - 6.0;
    if (btn && btnWin) {
        NSRect r = [btn convertRect:btn.bounds toView:nil];
        NSRect sr = [btnWin convertRectToScreen:r];
        x = round(NSMidX(sr) - size.width / 2.0);
        topY = round(NSMinY(sr) - 6.0);
    }
    CGFloat y = topY - size.height;
    CGFloat minX = NSMinX(visible) + 6.0;
    CGFloat maxX = NSMaxX(visible) - size.width - 6.0;
    if (x < minX) x = minX;
    if (x > maxX) x = maxX;
    CGFloat minY = NSMinY(visible) + 6.0;
    if (y < minY) y = minY;
    return NSMakeRect(x, y, size.width, size.height);
}

void sd_ui_position_menu_panel(NSSize size) {
    if (!menuPanel) return;
    NSRect frame = menuPanelFrameForSize(size);
    if (NSEqualRects(menuPanel.frame, frame)) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [menuPanel setFrame:frame display:YES];
    [CATransaction commit];
}

static void removeDismissMonitors(void) {
    if (globalClickMonitor) { [NSEvent removeMonitor:globalClickMonitor]; globalClickMonitor = nil; }
    if (localClickMonitor) { [NSEvent removeMonitor:localClickMonitor]; localClickMonitor = nil; }
}

void sd_ui_close_menu_panel(void) {
    sd_ui_stop_tracking_pump();
    removeDismissMonitors();
    if (!menuPanel || !menuPanel.visible) return;
    [menuPanel orderOut:nil];
    [smallPanel clearContent];
}

void sd_ui_open_settings(void) {
    sd_ui_close_menu_panel();
    [mainPanel tab:mainPanel.tabs[2]];
    sd_ui_enqueue(@"open\t0\t0");
}

static void ensureMenuPanel(void) {
    if (menuPanel) return;
    smallPanel = [[SDPanel alloc] initCompact:YES];
    menuPanel = [[SDMenuPanel alloc] initWithContentRect:smallPanel.view.frame
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    menuPanel.releasedWhenClosed = NO;
    menuPanel.opaque = NO;
    menuPanel.backgroundColor = NSColor.clearColor;
    menuPanel.hasShadow = YES;
    menuPanel.level = NSPopUpMenuWindowLevel;
    menuPanel.hidesOnDeactivate = NO;
    menuPanel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
        NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle;
    menuPanel.contentViewController = smallPanel;
}

static BOOL isStatusButtonWindow(NSWindow *win) {
    return win && (win == item.button.window || win == displayItem.button.window || win == audioItem.button.window);
}

static void installDismissMonitors(void) {
    removeDismissMonitors();
    NSEventMask mask = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown;
    globalClickMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:mask handler:^(__unused NSEvent *e) {
        sd_ui_close_menu_panel();
    }];
    localClickMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^NSEvent *(NSEvent *e) {
        if (e.window != menuPanel && !isStatusButtonWindow(e.window)) sd_ui_close_menu_panel();
        return e;
    }];
}

void sd_menu_raise(void) {
    [mainPanel renderIfNeeded];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:nil];
    if (mainPanel.selected == 1) sd_ui_enqueue(@"audio\t0\t0");
}

@interface SDTarget : NSObject <NSApplicationDelegate, NSWindowDelegate>
@end
static SDTarget *target;
@implementation SDTarget
- (void)toggle:(id)sender {
    if (menuPanel.visible) {
        BOOL same = (anchor == sender);
        sd_ui_close_menu_panel();
        if (same) return;
    }
    ensureMenuPanel();
    anchor = sender;
    BOOL single = sender != item.button;
    if (smallPanel.navigation.hidden != single) {
        smallPanel.navigation.hidden = single;
        [smallPanel clearContent];
    }
    NSInteger section = single ? (sender == audioItem.button ? 1 : 0) : smallPanel.selected;
    [smallPanel tab:smallPanel.tabs[section]];
    [smallPanel renderIfNeeded];
    sd_ui_position_menu_panel(menuPanel.frame.size);
    if (sd_ui_motion()) {
        menuPanel.alphaValue = 0.0;
        [menuPanel orderFrontRegardless];
        [menuPanel makeKeyWindow];
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = 0.14;
            ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
            menuPanel.animator.alphaValue = 1.0;
        } completionHandler:nil];
    } else {
        menuPanel.alphaValue = 1.0;
        [menuPanel orderFrontRegardless];
        [menuPanel makeKeyWindow];
    }
    installDismissMonitors();
    if (smallPanel.selected == 1) sd_ui_enqueue(@"audio\t0\t0");
}
- (void)windowWillClose:(NSNotification *)note {
    if (note.object == window) [mainPanel clearContent];
}
- (void)windowDidResignKey:(NSNotification *)note {
    if (note.object == menuPanel && !NSApp.active) sd_ui_close_menu_panel();
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    (void)app; (void)visible;
    sd_menu_raise();
    return NO;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    (void)app;
    sd_ui_enqueue(@"quit\t0\t0");
    return NSTerminateCancel;
}
- (void)changed:(NSNotification *)note {
    (void)note;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refresh) object:nil];
    [self performSelector:@selector(refresh) withObject:nil afterDelay:0.65];
}
- (void)appBecameActive:(NSNotification *)note {
    (void)note;
    sd_ui_pump_blood();
}
- (void)refresh { sd_ui_enqueue(@"refresh\t0\t0"); }
- (void)sleep:(NSNotification *)note { (void)note; sd_ui_close_menu_panel(); sd_ui_enqueue(@"sleep\t0\t0"); }
@end

static NSStatusItem *statusIconWithImage(NSStatusItem *current, BOOL show, NSImage *image, NSString *label) {
    if (current && !show) {
        if (anchor == current.button) sd_ui_close_menu_panel();
        [NSStatusBar.systemStatusBar removeStatusItem:current];
        return nil;
    }
    if (!show || current) return current;
    NSStatusItem *result = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    result.button.image = image;
    result.button.toolTip = label;
    result.button.target = target;
    result.button.action = @selector(toggle:);
    return result;
}

static NSStatusItem *statusIcon(NSStatusItem *current, BOOL show, NSString *symbol, NSString *label) {
    NSImage *image = show ? [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label] : nil;
    return statusIconWithImage(current, show, image, label);
}

void sd_ui_set_pins(BOOL displays, BOOL audio) {
    displayItem = statusIcon(displayItem, displays, @"display", @"SignalDeck Displays");
    audioItem = statusIcon(audioItem, audio, @"speaker.wave.2", @"SignalDeck Audio");
}

void sd_ui_set_main_icon(BOOL show) {
    item = statusIconWithImage(item, show, show ? sd_ui_brand_status_icon() : nil, @"SignalDeck");
}

int32_t sd_menu_install(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        events = [NSMutableArray new];
        sd_ui_reset_gain_cache();
        target = [SDTarget new];
        NSApp.delegate = target;
        NSMenu *bar = [NSMenu new], *menu = [NSMenu new];
        NSMenuItem *root = [bar addItemWithTitle:@"SignalDeck" action:nil keyEquivalent:@""];
        root.submenu = menu;
        NSMenuItem *settings = [menu addItemWithTitle:@"Settings…" action:@selector(open:) keyEquivalent:@","];
        [menu addItem:NSMenuItem.separatorItem];
        [menu addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];
        [menu addItemWithTitle:@"Quit SignalDeck" action:@selector(terminate:) keyEquivalent:@"q"];
        NSApp.mainMenu = bar;
        [NSApp finishLaunching];
        mainPanel = [[SDPanel alloc] initCompact:NO];
        settings.target = mainPanel;
        splitController = [NSSplitViewController new];
        NSSplitViewItem *sideItem = [NSSplitViewItem sidebarWithViewController:mainPanel.sidebarController];
        sideItem.minimumThickness = 176;
        sideItem.maximumThickness = 176;
        sideItem.canCollapse = NO;
        NSSplitViewItem *contentItem = [NSSplitViewItem splitViewItemWithViewController:mainPanel];
        contentItem.minimumThickness = 360;
        [splitController addSplitViewItem:sideItem];
        [splitController addSplitViewItem:contentItem];
        window = [NSWindow windowWithContentViewController:splitController];
        window.delegate = target;
        window.styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView;
        window.minSize = NSMakeSize(536, 220);
        [window setContentSize:NSMakeSize(652, 696)];
        window.titleVisibility = NSWindowTitleHidden;
        window.titlebarAppearsTransparent = YES;
        window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
        sd_ui_apply_preferences(sd_menu_appearance(), sd_menu_floating());
        sd_ui_apply_hide_dock(sd_menu_hide_dock());
        window.releasedWhenClosed = NO;
        window.title = @"SignalDeck";
        [window center];
        sd_ui_set_main_icon(sd_menu_pinned(2) != 0);
        sd_ui_set_pins(sd_menu_pinned(0) != 0, sd_menu_pinned(1) != 0);
        if (sd_job_set_wake) sd_job_set_wake(sd_wake_runloop);
        [NSNotificationCenter.defaultCenter addObserver:target selector:@selector(changed:) name:NSApplicationDidChangeScreenParametersNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:target selector:@selector(appBecameActive:) name:NSApplicationDidBecomeActiveNotification object:nil];
        NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
        for (NSString *name in @[NSWorkspaceDidWakeNotification, NSWorkspaceScreensDidWakeNotification])
            [workspace addObserver:target selector:@selector(changed:) name:name object:nil];
        for (NSString *name in @[NSWorkspaceWillSleepNotification, NSWorkspaceScreensDidSleepNotification])
            [workspace addObserver:target selector:@selector(sleep:) name:name object:nil];
        sd_menu_raise();
        return 0;
    }
}

void sd_menu_wait(int32_t ms, uint64_t pump_box) {
    activePumpBox = pump_box;
    @autoreleasepool {
        NSDate *end = ms < 0 ? NSDate.distantFuture : [NSDate dateWithTimeIntervalSinceNow:ms / 1000.0];
        while (!events.count) {
            BOOL stop = NO;
            @autoreleasepool {
                NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:end inMode:NSDefaultRunLoopMode dequeue:YES];
                if (!event || event.type == NSEventTypeApplicationDefined) {
                    stop = YES;
                } else {
                    [NSApp sendEvent:event];
                }
            }
            if (stop || (ms >= 0 && end.timeIntervalSinceNow <= 0)) break;
        }
    }
    activePumpBox = 0;
}

static int32_t section_visible(NSString *name) {
    if (window.visible && [mainPanel.tabs[mainPanel.selected].identifier isEqual:name]) return 1;
    if (menuPanel.visible && smallPanel && [smallPanel.tabs[smallPanel.selected].identifier isEqual:name]) return 1;
    return 0;
}

int32_t sd_menu_audio_visible(void) {
    return section_visible(@"Audio");
}

int32_t sd_menu_system_visible(void) {
    return section_visible(@"System");
}

int32_t sd_menu_network_visible(void) {
    return section_visible(@"Network");
}

int32_t sd_menu_disks_visible(void) {
    return section_visible(@"Disks");
}

int32_t sd_menu_ports_visible(void) {
    return section_visible(@"Ports");
}

void sd_menu_snapshot(const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:bytes length:n encoding:NSUTF8StringEncoding];
        if (!s || [s isEqualToString:snapshot]) return;
        snapshot = s;
        if (window.visible) [mainPanel render:s];
        else mainPanel.needsRender = YES;
        if (menuPanel.visible) [smallPanel render:s];
        else if (smallPanel) smallPanel.needsRender = YES;
    }
}

int32_t sd_menu_poll(uint8_t *out, size_t cap) {
    @autoreleasepool {
        if (!events.count) return 0;
        NSString *event = events.firstObject;
        [events removeObjectAtIndex:0];
        const char *s = event.UTF8String;
        if (!s || strlen(s) >= cap) return -1;
        memcpy(out, s, strlen(s) + 1);
        return 1;
    }
}

void sd_menu_remove(void) {
    if (sd_job_set_wake) sd_job_set_wake(NULL);
    [NSNotificationCenter.defaultCenter removeObserver:target];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:target];
    sd_ui_close_menu_panel();
    sd_ui_set_pins(NO, NO);
    sd_ui_set_main_icon(NO);
    [window orderOut:nil];
    [mainPanel clearContent];
    sd_ui_clear_icon_cache();
    snapshot = nil;
    splitController = nil;
    smallPanel = nil;
    menuPanel = nil;
}
