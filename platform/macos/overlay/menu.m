#import "menu_internal.h"
#import "folders_panel.h"
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <utmpx.h>
#include "../log.h"
#include "../telemetry/completion.h"
#include "../audio/hotkey.h"

extern void sd_job_set_wake(void (*cb)(void)) __attribute__((weak));
extern void sd_blood_pump(uint64_t box_id) __attribute__((weak));

static NSMutableArray<NSString *> *events;
static NSStatusItem *item, *displayItem, *audioItem;
static __weak NSStatusBarButton *anchor;
static NSPanel *menuPanel;
static NSTimeInterval menuPanelOpenedAt = 0;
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
static NSRect lastFrame;
static NSInteger lastTab;
static void ensureMainWindow(void);
static NSSplitViewController *splitController;

static id globalClickMonitor, localClickMonitor, statusContextMonitor;
static __weak NSStatusBarButton *contextPress;
static NSEventType contextDownType;
static BOOL contextMenuTracking, contextMenuBegan;
static __weak NSStatusItem *contextMenuItem;
static NSMenu *contextNativeMenu;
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

static void sd_wake_runloop(void);
static BOOL waitingForEvent;

void sd_ui_enqueue(NSString *event) {
    if (events.count < 64) {
        sd_logf("ui", "event %s", event.UTF8String);
        [events addObject:event];
        // AppKit runs timers and Apple events inside nextEventMatchingMask.
        // An enqueued command alone cannot end an indefinite wait.
        if (waitingForEvent && events.count==1) sd_wake_runloop();
    }
}

void sd_telemetry_ready(int section) {
    dispatch_async(dispatch_get_main_queue(), ^{
        sd_ui_enqueue(section==SD_NETWORK_READY ? @"networkReady" : @"disksReady");
    });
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
    CGFloat topY = NSMaxY(visible) - 1.0;
    if (btn && btnWin) {
        NSRect r = [btn convertRect:btn.bounds toView:nil];
        NSRect sr = [btnWin convertRectToScreen:r];
        if (!NSIsEmptyRect(sr) && NSMinY(sr) > NSMidY(visible)) {
            x = round(NSMidX(sr) - size.width / 2.0);
            topY = MIN(topY, round(NSMinY(sr) - 1.0));
        }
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
    [menuPanel invalidateShadow];
    [CATransaction commit];
}

static void removeDismissMonitors(void) {
    if (globalClickMonitor) { [NSEvent removeMonitor:globalClickMonitor]; globalClickMonitor = nil; }
    if (localClickMonitor) { [NSEvent removeMonitor:localClickMonitor]; localClickMonitor = nil; }
}

void sd_ui_close_menu_panel(void) {
    sd_ui_stop_tracking_pump();
    removeDismissMonitors();
    [smallPanel cancelShelfDrop];
    if (!menuPanel || !menuPanel.visible) return;
    // Cancel any in-flight fade-in animation so reopening never flashes stale alpha.
    [NSAnimationContext beginGrouping];
    NSAnimationContext.currentContext.duration = 0.0;
    menuPanel.animator.alphaValue = 1.0;
    [NSAnimationContext endGrouping];
    menuPanel.alphaValue = 1.0;
    [menuPanel orderOut:nil];
    [smallPanel clearContent];
    if (!window.visible) sd_ui_clear_icon_cache();
}

void sd_ui_open_settings(void) {
    sd_ui_close_menu_panel();
    ensureMainWindow();
    [mainPanel tab:sectionButton(mainPanel, @"Settings")];
    sd_ui_enqueue(@"open\t0\t0");
}

void sd_ui_open_folders(void) {
    sd_ui_close_menu_panel();
    ensureMainWindow();
    [mainPanel tab:sectionButton(mainPanel, @"Folders")];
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

NSStatusItem *sd_ui_section_item(NSString *section) { return sectionItems[section]; }

static NSArray<NSStatusItem *> *statusItems(void) {
    NSMutableArray *icons=[NSMutableArray arrayWithArray:sectionItems.allValues ?: @[]];
    if (item) [icons addObject:item];
    if (displayItem) [icons addObject:displayItem];
    if (audioItem) [icons addObject:audioItem];
    if (shelfItem) [icons addObject:shelfItem];
    return icons;
}

BOOL sd_ui_status_window(NSWindow *win) {
    if (!win) return NO;
    for (NSStatusItem *icon in statusItems()) if (icon.button.window==win) return YES;
    return NO;
}

static void installDismissMonitors(void) {
    removeDismissMonitors();
    NSEventMask mask = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown;
    globalClickMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:mask handler:^(__unused NSEvent *e) {
        // The global mouse-down can precede AppKit's status-button action.
        for (NSStatusItem *icon in statusItems()) {
            if (NSPointInRect(NSEvent.mouseLocation,icon.button.window.frame)) return;
        }
        sd_ui_close_menu_panel();
    }];
    localClickMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^NSEvent *(NSEvent *e) {
        if (e.window != menuPanel && !sd_ui_status_window(e.window)) sd_ui_close_menu_panel();
        return e;
    }];
}

void sd_menu_raise(void) {
    if (loginLaunch) {
        loginLaunch=NO;
        sd_ui_apply_hide_dock(sd_menu_hide_dock());
    }
    ensureMainWindow();
    [mainPanel renderIfNeeded];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:nil];
    [mainPanel syncShelfDropRegistration];
    if (mainPanel.selected == 1) sd_ui_enqueue(@"audio\t0\t0");
}

BOOL sd_ui_status_context_click(NSEvent *event) {
    if (!event) return NO;
    return event.type == NSEventTypeRightMouseDown || event.type == NSEventTypeRightMouseUp ||
        ((event.type == NSEventTypeLeftMouseDown || event.type == NSEventTypeLeftMouseUp) &&
         (event.modifierFlags & NSEventModifierFlagControl));
}

@interface SDTarget : NSObject <NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate>
- (void)statusClick:(NSStatusBarButton *)sender;
- (void)showStatusContext:(NSStatusBarButton *)sender;
- (void)statusSettings:(id)sender;
- (void)statusFolders:(id)sender;
- (void)statusQuit:(id)sender;
- (void)openShelfForDrag;
@end
static SDTarget *target;

static void ensureMainWindow(void) {
    if (window) return;
    mainPanel = [[SDPanel alloc] initCompact:NO];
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
    window.restorable = NO;
    window.delegate = target;
    window.styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView;
    window.minSize = NSMakeSize(536, 220);
    [window setContentSize:NSMakeSize(652, 696)];
    window.titleVisibility = NSWindowTitleHidden;
    window.titlebarAppearsTransparent = YES;
    window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    sd_ui_apply_preferences(sd_menu_appearance(), sd_menu_floating());
    window.releasedWhenClosed = NO;
    window.title = @"SignalDeck";
    [window center];
    if (!NSIsEmptyRect(lastFrame)) {
        [window setFrame:[window constrainFrameRect:lastFrame toScreen:NSScreen.mainScreen] display:NO];
        if (lastTab>0 && lastTab<mainPanel.tabs.count) [mainPanel tab:mainPanel.tabs[lastTab]];
    }
}

NSMenu *sd_ui_status_context_menu(void) {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"SignalDeck"];
    menu.autoenablesItems = NO;
    menu.delegate = target;
    NSMenuItem *settings = [menu addItemWithTitle:@"Settings…" action:@selector(statusSettings:) keyEquivalent:@""];
    settings.target = target;
    settings.image = [NSImage imageWithSystemSymbolName:@"gearshape" accessibilityDescription:nil];
    NSMenuItem *folders = [menu addItemWithTitle:@"Folders…" action:@selector(statusFolders:) keyEquivalent:@""];
    folders.target = target;
    folders.image = [NSImage imageWithSystemSymbolName:@"folder" accessibilityDescription:nil];
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *quit = [menu addItemWithTitle:@"Quit SignalDeck" action:@selector(statusQuit:) keyEquivalent:@""];
    quit.target = target;
    quit.image = [NSImage imageWithSystemSymbolName:@"power" accessibilityDescription:nil];
    return menu;
}

NSStatusItem *sd_ui_status_item_for_button(NSStatusBarButton *button) {
    if (!button) return nil;
    for (NSStatusItem *icon in statusItems()) if (icon.button==button) return icon;
    return nil;
}

static NSStatusBarButton *statusButtonAtEvent(NSEvent *event) {
    for (NSStatusItem *icon in statusItems()) {
        NSStatusBarButton *button=icon.button;
        if (button.window && (event.window==button.window || event.windowNumber==button.window.windowNumber) &&
            NSPointInRect([button convertPoint:event.locationInWindow fromView:nil],button.bounds)) return button;
    }
    return nil;
}

// Capture the original right/control-left press before status button target/action
// dispatch. AppKit's currentEvent can be stale during delayed button actions.
BOOL sd_ui_route_status_context_event(NSEvent *event, BOOL present) {
    if (!event || contextMenuTracking) return NO;
    NSEventType type=event.type;
    NSStatusBarButton *hit=statusButtonAtEvent(event);
    if (type==NSEventTypeRightMouseDown || type==NSEventTypeLeftMouseDown) {
        contextPress=nil;
        if (!hit || !sd_ui_status_context_click(event)) return NO;
        contextPress=hit;
        contextDownType=type;
        if (present) {
            [NSObject cancelPreviousPerformRequestsWithTarget:target selector:@selector(showShelf) object:nil];
            sd_ui_close_menu_panel();
        }
        return YES;
    }
    if (type==NSEventTypeRightMouseUp || type==NSEventTypeLeftMouseUp) {
        NSStatusBarButton *pressed=contextPress;
        if (pressed && ((contextDownType==NSEventTypeRightMouseDown && type==NSEventTypeRightMouseUp) ||
                        (contextDownType==NSEventTypeLeftMouseDown && type==NSEventTypeLeftMouseUp))) {
            contextPress=nil;
            if (present && pressed==hit) {
                // Consume mouse-up before starting the nested NSMenu tracking loop.
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (pressed.window && !contextMenuTracking) [target showStatusContext:pressed];
                });
            }
            return YES;
        }
        // Do not turn an unmatched right release into a left-click action.
        if (hit && sd_ui_status_context_click(event)) return YES;
    }
    return NO;
}

static void installStatusContextMonitor(void) {
    if (statusContextMonitor) return;
    NSEventMask mask=NSEventMaskLeftMouseDown|NSEventMaskLeftMouseUp|NSEventMaskRightMouseDown|NSEventMaskRightMouseUp;
    statusContextMonitor=[NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^NSEvent *(NSEvent *event) {
        return sd_ui_route_status_context_event(event,YES) ? nil : event;
    }];
}

void sd_ui_show_shelf_for_drag(BOOL leftButtonPressed, BOOL hasFile) {
    if (!leftButtonPressed || !hasFile || contextPress || contextMenuTracking || menuPanel.visible || !enabled(@"Shelf")) return;
    [target openShelfForDrag];
}

@implementation SDTarget
- (void)statusSettings:(id)sender {
    (void)sender;
    sd_ui_open_settings();
}
- (void)statusFolders:(id)sender {
    (void)sender;
    sd_ui_close_menu_panel();
    sd_folders_open_manager();
}
- (void)statusQuit:(id)sender {
    sd_ui_close_menu_panel();
    [NSApp terminate:sender];
}
- (void)statusClick:(NSStatusBarButton *)sender {
    // Normally the local monitor consumes right/control presses. If a special
    // status window invokes its action directly, still resolve the actual item.
    if (contextPress || contextMenuTracking) return;
    NSEvent *event=NSApp.currentEvent;
    if (sd_ui_status_context_click(event) && statusButtonAtEvent(event)==sender) {
        [self showStatusContext:sender];
        return;
    }
    if (!(NSEvent.pressedMouseButtons & 2)) [self toggle:sender];
}
- (void)showStatusContext:(NSStatusBarButton *)sender {
    if (contextMenuTracking) return;
    NSStatusItem *clickedItem=sd_ui_status_item_for_button(sender);
    if (!clickedItem || !sender.window) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showShelf) object:nil];
    sd_ui_close_menu_panel();
    // Let AppKit's status item position its own menu, including multi-display
    // menu bars and screen edges. A view-context popUpMenu can use the pointer
    // rather than the clicked status icon, especially after an asynchronous up.
    contextMenuTracking=YES;
    contextMenuBegan=NO;
    contextMenuItem=clickedItem;
    contextNativeMenu=sd_ui_status_context_menu();
    NSMenu *menu=contextNativeMenu;
    clickedItem.menu=menu;
    [sender performClick:nil];
    // Some AppKit versions track synchronously. Others enqueue tracking; the
    // delegate clears the menu when it closes. Fail open if tracking never begins.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{
        if (contextNativeMenu==menu && (!contextMenuItem || !contextMenuBegan)) {
            if (contextMenuItem.menu==menu) contextMenuItem.menu=nil;
            contextMenuItem=nil;
            contextNativeMenu=nil;
            contextMenuTracking=NO;
        }
    });
}
- (void)menuWillOpen:(NSMenu *)menu {
    if (contextNativeMenu==menu) contextMenuBegan=YES;
    contextMenuTracking=YES;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showShelf) object:nil];
    sd_ui_close_menu_panel();
}
- (void)menuDidClose:(NSMenu *)menu {
    if (contextNativeMenu==menu) {
        if (contextMenuItem.menu==menu) contextMenuItem.menu=nil;
        contextMenuItem=nil;
        contextNativeMenu=nil;
        contextMenuBegan=NO;
    }
    contextMenuTracking=NO;
}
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
    sd_ui_show_shelf_for_drag((NSEvent.pressedMouseButtons & 1)!=0,isDraggingFile());
}
- (void)openShelfForDrag {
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
    if (!contextPress && !contextMenuTracking && (NSEvent.pressedMouseButtons & 1) && !(event.modifierFlags & NSEventModifierFlagCommand) && !menuPanel.visible && enabled(@"Shelf") && isDraggingFile())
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
    menuPanelOpenedAt = NSProcessInfo.processInfo.systemUptime;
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
    [smallPanel syncShelfDropRegistration];
    installDismissMonitors();
    sd_ui_pump_blood();
    if (smallPanel.selected == 1) sd_ui_enqueue(@"audio\t0\t0");
}
- (void)windowWillClose:(NSNotification *)note {
    if (note.object == window) {
        lastFrame=window.frame;
        lastTab=mainPanel.selected;
        [mainPanel clearContent];
        window.delegate=nil;
        window.contentViewController=nil;
        splitController=nil;
        mainPanel=nil;
        window=nil;
        if (!menuPanel.visible) sd_ui_clear_icon_cache();
    }
}
- (void)windowDidMiniaturize:(NSNotification *)note {
    if (note.object == window) [mainPanel cancelShelfDrop];
}
- (void)windowDidDeminiaturize:(NSNotification *)note {
    if (note.object == window) [mainPanel syncShelfDropRegistration];
}
BOOL sd_ui_menu_panel_should_close_on_resign(NSTimeInterval openedAt, NSTimeInterval now) {
    return (now - openedAt) >= 0.28;
}

- (void)windowDidResignKey:(NSNotification *)note {
    if (note.object == menuPanel && !NSApp.active) {
        if (!sd_ui_menu_panel_should_close_on_resign(menuPanelOpenedAt, NSProcessInfo.processInfo.systemUptime)) return;
        sd_ui_close_menu_panel();
    }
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
    result.button.action = @selector(statusClick:);
    [result.button sendActionOn:NSEventMaskLeftMouseDown|NSEventMaskRightMouseUp];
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
        if (e.modifierFlags & NSEventModifierFlagCommand) return;
        if ([[NSPasteboard pasteboardWithName:NSPasteboardNameDrag].types containsObject:@"local.signaldeck.folder-item"]) return;
        if (sd_folders_point_in_status_item(NSEvent.mouseLocation)) return;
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

// AppKit can finish launching before the open-application event is delivered.
BOOL sd_recent_login(BOOL enabled, NSTimeInterval elapsed) {
    return enabled && elapsed>=0 && elapsed<120;
}

static BOOL startingConsoleSession(void) {
    if (!sd_menu_autostart()) return NO;
    struct utmpx line = {.ut_line="console"};
    setutxent();
    struct utmpx *session=getutxline(&line);
    NSTimeInterval elapsed=session && session->ut_type==USER_PROCESS &&
        !strncmp(session->ut_user,NSUserName().UTF8String,sizeof(session->ut_user))
        ? NSDate.date.timeIntervalSince1970-session->ut_tv.tv_sec : -1;
    endutxent();
    return sd_recent_login(YES,elapsed);
}

int32_t sd_menu_install(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        loginLaunch = sd_login_event(NSAppleEventManager.sharedAppleEventManager.currentAppleEvent) ||
            [NSProcessInfo.processInfo.arguments containsObject:@"--login"] || startingConsoleSession();
        if (sd_menu_autostart()) [NSApp disableRelaunchOnLogin];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        events = [NSMutableArray new];
        sd_ui_reset_gain_cache();
        target = [SDTarget new];
        NSApp.delegate = target;
        NSMenu *bar = [NSMenu new], *menu = [NSMenu new];
        NSMenuItem *root = [bar addItemWithTitle:@"SignalDeck" action:nil keyEquivalent:@""];
        root.submenu = menu;
        NSMenuItem *settings = [menu addItemWithTitle:@"Settings…" action:@selector(statusSettings:) keyEquivalent:@","];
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
        settings.target=target;
        if (!loginLaunch) sd_ui_apply_hide_dock(sd_menu_hide_dock());
        else sd_ui_apply_preferences(sd_menu_appearance(),sd_menu_floating());
        sd_ui_set_main_icon(sd_menu_pinned(2) != 0);
        sd_ui_set_pins(sd_menu_pinned(0) != 0, sd_menu_pinned(1) != 0);
        installStatusContextMonitor();
        sd_folders_set_open_handler(^{ sd_ui_open_folders(); });
        sd_folders_start();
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
                waitingForEvent=YES;
                NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:deadline inMode:NSDefaultRunLoopMode dequeue:YES];
                waitingForEvent=NO;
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
        else { [mainPanel cancelShelfDrop]; mainPanel.needsRender = YES; }
        if (menuPanel.visible) [smallPanel render:s];
        else if (smallPanel) { [smallPanel cancelShelfDrop]; smallPanel.needsRender = YES; }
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
    if (statusContextMonitor) { [NSEvent removeMonitor:statusContextMonitor]; statusContextMonitor=nil; }
    contextPress=nil;
    if (contextMenuItem.menu==contextNativeMenu) contextMenuItem.menu=nil;
    contextMenuItem=nil; contextNativeMenu=nil; contextMenuTracking=NO; contextMenuBegan=NO;
    if (sd_job_set_wake) sd_job_set_wake(NULL);
    [NSNotificationCenter.defaultCenter removeObserver:target];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:target];
    sd_ui_close_menu_panel();
    [NSObject cancelPreviousPerformRequestsWithTarget:target];
    shelfEnabled(NO);
    syncShelfMonitors(NO);
    sd_dock_preview_set_enabled(NO);
    sd_folders_shutdown();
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
    mainPanel=nil; window=nil; lastFrame=NSZeroRect; lastTab=0;
    smallPanel = nil;
    menuPanel = nil;
}
