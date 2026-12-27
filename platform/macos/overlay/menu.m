#import "menu_internal.h"
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include "../log.h"
#include "../audio/hotkey.h"

extern void sd_job_set_wake(void (*cb)(void)) __attribute__((weak));
extern void sd_blood_pump(uint64_t box_id) __attribute__((weak));

static NSMutableArray<NSString *> *events;
static NSStatusItem *item, *displayItem, *audioItem;
static __weak NSStatusBarButton *anchor;
static NSPanel *menuPanel;
static NSStatusItem *shelfItem;
static NSMutableDictionary<NSString *, NSStatusItem *> *sectionItems;
static id dragMonitor, localDragMonitor;
static BOOL loginLaunch;
static SDPanel *mainPanel, *smallPanel;
static NSString *snapshot;
static SDShake shake;
static NSButton *sectionButton(SDPanel *panel, NSString *name) {
    for (NSButton *button in panel.tabs) if ([button.identifier isEqual:name]) return button;
    return nil;
}
static BOOL enabled(NSString *section) {
    return [snapshot containsString:[NSString stringWithFormat:@"section\t%@\n",section]];
}
void sd_refresh_panels(void) {
    mainPanel.needsRender = smallPanel.needsRender = YES;
    sd_ui_flush_deferred_renders();
}

static NSWindow *window;
static NSSplitViewController *splitController;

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
    [smallPanel releaseCamera];
    [menuPanel orderOut:nil];
    smallPanel.needsRender = YES;
}

void sd_ui_open_settings(void) {
    sd_ui_close_menu_panel();
    [mainPanel tab:sectionButton(mainPanel, @"Settings")];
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
    return win && (win == item.button.window || win == displayItem.button.window || win == shelfItem.button.window || win == audioItem.button.window);
}

static void installDismissMonitors(void) {
    removeDismissMonitors();
    NSEventMask mask = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown;
    globalClickMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:mask handler:^(__unused NSEvent *e) {
        // The global mouse-down can precede AppKit's status-button action.
        for (NSStatusItem *icon in @[item ?: NSNull.null, displayItem ?: NSNull.null, audioItem ?: NSNull.null, shelfItem ?: NSNull.null]) {
            if ([icon isKindOfClass:NSStatusItem.class] && NSPointInRect(NSEvent.mouseLocation,icon.button.window.frame)) return;
        }
        sd_ui_close_menu_panel();
    }];
    localClickMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^NSEvent *(NSEvent *e) {
        if (e.window != menuPanel && !isStatusButtonWindow(e.window)) sd_ui_close_menu_panel();
        return e;
    }];
}

void sd_menu_raise(void) {
    if (loginLaunch) {
        loginLaunch=NO;
        sd_ui_apply_hide_dock(sd_menu_hide_dock());
    }
    [mainPanel renderIfNeeded];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:nil];
    if (mainPanel.selected == 1) sd_ui_enqueue(@"audio\t0\t0");
}

@interface SDTarget : NSObject <NSApplicationDelegate, NSWindowDelegate>
@end
static SDTarget *target;
@implementation SDTarget
- (void)applicationWillFinishLaunching:(NSNotification *)note {
    loginLaunch |= sd_login_event(NSAppleEventManager.sharedAppleEventManager.currentAppleEvent);
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    loginLaunch |= sd_login_event(NSAppleEventManager.sharedAppleEventManager.currentAppleEvent);
}
static BOOL isDraggingFile(void) {
    return [[NSPasteboard pasteboardWithName:NSPasteboardNameDrag].types containsObject:NSPasteboardTypeFileURL];
}
- (void)showShelf {
    if (menuPanel.visible || !enabled(@"Shelf")) return;
    NSStatusItem *targetItem = shelfItem ?: item;
    if (!targetItem) return;
    [self toggle:targetItem.button];
    if (smallPanel && !shelfItem) {
        NSButton *sb = sectionButton(smallPanel, @"Shelf");
        if (sb) { [smallPanel tab:sb]; [smallPanel renderIfNeeded]; }
    }
}
- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    if (!menuPanel.visible && enabled(@"Shelf") && isDraggingFile())
        [self performSelector:@selector(showShelf) withObject:nil afterDelay:0.25];
}
- (void)mouseExited:(NSEvent *)event {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showShelf) object:nil];
}
- (void)toggle:(id)sender {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showShelf) object:nil];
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
        smallPanel.refresh.hidden = single || smallPanel.selected!=0;
        smallPanel.needsRender = YES;
    }
    NSString *secId = nil;
    if (single) {
        if (sender == shelfItem.button) secId = @"Shelf";
        else if (sender == audioItem.button) secId = @"Audio";
        else if (sender == displayItem.button) secId = @"Displays";
        else if ([sender isKindOfClass:NSButton.class] && [(NSButton *)sender identifier].length) secId = [(NSButton *)sender identifier];
        else secId = @"Displays";
    }
    NSButton *button = single ? sectionButton(smallPanel, secId) : smallPanel.tabs[smallPanel.selected];
    [smallPanel tab:button];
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
    sd_ui_pump_blood();
    if (smallPanel.selected == 1) sd_ui_enqueue(@"audio\t0\t0");
}
- (void)windowWillClose:(NSNotification *)note {
    if (note.object == window) { [mainPanel releaseCamera]; mainPanel.needsRender = YES; }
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
    [result.button sendActionOn:NSEventMaskLeftMouseDown];
    if ([label isEqual:@"Shelf"] || [label isEqual:@"SignalDeck"]) {
        [result.button addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
            options:NSTrackingMouseEnteredAndExited|NSTrackingActiveAlways|NSTrackingInVisibleRect|NSTrackingEnabledDuringMouseDrag owner:target userInfo:nil]];
    }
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

static void syncShelfMonitors(BOOL active) {
    if (!active) {
        if (dragMonitor) [NSEvent removeMonitor:dragMonitor];
        if (localDragMonitor) [NSEvent removeMonitor:localDragMonitor];
        dragMonitor = localDragMonitor = nil;
        return;
    }
    if (dragMonitor) return;
    void (^drag)(NSEvent *) = ^(NSEvent *e) {
        if (menuPanel.visible || !enabled(@"Shelf")) return;
        BOOL file = e.type == NSEventTypeLeftMouseDragged && isDraggingFile();
        BOOL hitShelf = shelfItem && NSPointInRect(NSEvent.mouseLocation, shelfItem.button.window.frame);
        BOOL hitMain = !shelfItem && item && NSPointInRect(NSEvent.mouseLocation, item.button.window.frame);
        if (sd_shake(&shake, NSEvent.mouseLocation, e.timestamp, file) || (file && (hitShelf || hitMain))) {
            [target showShelf];
        }
    };
    NSEventMask mask = NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp;
    dragMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:mask handler:drag];
    localDragMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^NSEvent *(NSEvent *e){ drag(e); return e; }];
}

static void shelfEnabled(BOOL show) {
    shelfItem = statusIcon(shelfItem, show, @"tray", @"Shelf");
    syncShelfMonitors(enabled(@"Shelf"));
}

static NSDictionary<NSString *, NSString *> *sectionSymbols(void) {
    return @{
        @"Displays": @"display",
        @"Audio": @"speaker.wave.2",
        @"System": @"cpu",
        @"Network": @"network",
        @"Disks": @"internaldrive",
        @"Ports": @"dot.radiowaves.left.and.right",
        @"AI Agents": @"sparkles",
        @"Quick Toggles": @"switch.2",
        @"Shelf": @"tray",
        @"Camera": @"video",
        @"Dock Preview": @"dock.rectangle",
    };
}

static NSString *pinDefaultsKey(NSString *section) {
    return [@"SDPinSection." stringByAppendingString:section];
}

BOOL sd_ui_section_pinned(NSString *section) {
    if (!section.length) return NO;
    if ([section isEqual:@"Displays"]) return displayItem != nil;
    if ([section isEqual:@"Audio"]) return audioItem != nil;
    if ([section isEqual:@"Shelf"]) return [NSUserDefaults.standardUserDefaults boolForKey:@"SDPinShelf"];
    return [NSUserDefaults.standardUserDefaults boolForKey:pinDefaultsKey(section)];
}

static void syncSectionStatusItem(NSString *section) {
    if (!sectionItems) sectionItems = [NSMutableDictionary new];
    if ([section isEqual:@"Displays"] || [section isEqual:@"Audio"] || [section isEqual:@"Shelf"]) return;
    NSString *sym = sectionSymbols()[section];
    if (!sym) return;
    BOOL show = enabled(section) && [NSUserDefaults.standardUserDefaults boolForKey:pinDefaultsKey(section)];
    NSStatusItem *cur = sectionItems[section];
    if (show && !cur) {
        NSStatusItem *created = statusIcon(nil, YES, sym, section);
        created.button.identifier = section;
        sectionItems[section] = created;
    } else if (!show && cur) {
        statusIcon(cur, NO, sym, section);
        [sectionItems removeObjectForKey:section];
    }
}

void sd_ui_set_shelf_pinned(BOOL show) {
    [NSUserDefaults.standardUserDefaults setBool:show forKey:@"SDPinShelf"];
    shelfEnabled(enabled(@"Shelf") && show);
}

void sd_ui_set_section_pinned(NSString *section, BOOL show) {
    if (!section.length || [section isEqual:@"Settings"]) return;
    if ([section isEqual:@"Displays"]) {
        sd_ui_enqueue([NSString stringWithFormat:@"pinDisplays\t0\t%d", show ? 1 : 0]);
        sd_ui_pump_blood();
        return;
    }
    if ([section isEqual:@"Audio"]) {
        sd_ui_enqueue([NSString stringWithFormat:@"pinAudio\t0\t%d", show ? 1 : 0]);
        sd_ui_pump_blood();
        return;
    }
    if ([section isEqual:@"Shelf"]) {
        sd_ui_set_shelf_pinned(show);
        return;
    }
    [NSUserDefaults.standardUserDefaults setBool:show forKey:pinDefaultsKey(section)];
    syncSectionStatusItem(section);
}

int32_t sd_menu_install(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        loginLaunch = sd_login_event(NSAppleEventManager.sharedAppleEventManager.currentAppleEvent) ||
            [NSProcessInfo.processInfo.arguments containsObject:@"--login"];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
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
        NSMenuItem *editItem=[bar addItemWithTitle:@"Edit" action:nil keyEquivalent:@""];
        NSMenu *edit=[[NSMenu alloc] initWithTitle:@"Edit"];
        editItem.submenu=edit;
        [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
        [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
        [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
        [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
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
        if (!loginLaunch) sd_ui_apply_hide_dock(sd_menu_hide_dock());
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
        if (!loginLaunch) sd_menu_raise();
        else if (!item && !displayItem && !audioItem) sd_ui_set_main_icon(YES);
        return 0;
    }
}

static int32_t section_visible(NSString *name);
int sd_permission_wait(int ms, BOOL visible) {
    return visible && (ms < 0 || ms > 1000) ? 1000 : ms;
}

void sd_menu_wait(int32_t ms, uint64_t pump_box) {
    activePumpBox = pump_box;
    @autoreleasepool {
        NSDate *end = ms < 0 ? NSDate.distantFuture : [NSDate dateWithTimeIntervalSinceNow:ms / 1000.0];
        while (!events.count) {
            BOOL stop = NO;
            @autoreleasepool {
                BOOL permissions=section_visible(@"Settings") || section_visible(@"Camera") || section_visible(@"Dock Preview");
                NSDate *deadline = sd_permission_wait(ms,permissions)==ms ? end :
                    [end earlierDate:[NSDate dateWithTimeIntervalSinceNow:1.0]];
                NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:deadline inMode:NSDefaultRunLoopMode dequeue:YES];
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

int32_t sd_menu_quick_visible(void) { return section_visible(@"Quick Toggles"); }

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
        shelfEnabled(enabled(@"Shelf") && [NSUserDefaults.standardUserDefaults boolForKey:@"SDPinShelf"]);
        sd_dock_preview_set_enabled(enabled(@"Dock Preview"));
        for (NSString *sec in sectionSymbols()) syncSectionStatusItem(sec);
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
    [NSObject cancelPreviousPerformRequestsWithTarget:target];
    shelfEnabled(NO);
    syncShelfMonitors(NO);
    sd_dock_preview_set_enabled(NO);
    for (NSString *sec in sectionItems.allKeys.copy) {
        statusIcon(sectionItems[sec], NO, @"circle", sec);
    }
    [sectionItems removeAllObjects];
    sd_hotkey_unregister();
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
