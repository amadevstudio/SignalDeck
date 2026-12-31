#import "folders_panel_internal.h"

// One listen-only mouse tap feeds two gestures: apps dragged out of the Dock,
// and Command-dragged status items dropped on a folder in the menu bar.

static CGEventRef dragTapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *userInfo) {
    (void)proxy;
    SDFoldersCoordinator *coord = (__bridge SDFoldersCoordinator *)userInfo;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (coord.menuDragTap) CGEventTapEnable(coord.menuDragTap, true);
        return event;
    }
    CGPoint cg = CGEventGetLocation(event);
    NSPoint point = NSMakePoint(cg.x, NSMaxY(NSScreen.screens.firstObject.frame) - cg.y);
    if (type == kCGEventLeftMouseDown) {
        if (cg.y > SDMenuBarStripHeight) {
            if (sd_dock_strip_contains(point)) [coord.dockDrag beginAt:point dockPoint:cg];
        } else if (CGEventGetFlags(event) & kCGEventFlagMaskCommand) {
            [coord beginCmdDragAt:cg];
        }
    } else if (type == kCGEventLeftMouseDragged) {
        if (![coord.dockDrag moveTo:point]) [coord moveCmdDragTo:point];
    } else if (type == kCGEventLeftMouseUp) {
        if (![coord.dockDrag endAt:point]) [coord endCmdDragAt:point eventPoint:cg];
    }
    return event;
}

// The app behind a menu bar item, unless it is a system item or SignalDeck. Blocks on AX.
static NSRunningApplication *statusItemOwner(CGPoint point) {
    AXUIElementRef sys = AXUIElementCreateSystemWide(), hit = NULL;
    AXUIElementSetMessagingTimeout(sys, 0.25f);
    AXError err = AXUIElementCopyElementAtPosition(sys, (float)point.x, (float)point.y, &hit);
    CFRelease(sys);
    if (err != kAXErrorSuccess || !hit) return nil;
    pid_t pid = 0;
    AXUIElementGetPid(hit, &pid);
    CFRelease(hit);
    if (pid <= 0 || pid == getpid()) return nil;
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    NSArray *system = @[@"com.apple.MenuBarAgent", @"com.apple.TextInputMenuAgent", @"com.apple.controlcenter", @"local.signaldeck.app"];
    return [system containsObject:app.bundleIdentifier ?: @""] ? nil : app;
}

@implementation SDFoldersCoordinator (DragTap)

- (void)syncMenuBarDragTap {
    if (!AXIsProcessTrusted() || (!self.statusItems.count && ![self dockFolderIDs].count)) {
        [self stopMenuBarDragTap];
        return;
    }
    if (!self.dockDrag) self.dockDrag = [[SDDockDrag alloc] initWithHost:self reader:[SDLiveDock new]];
    if (!self.cmdDragState) {
        self.cmdDragState = [SDCmdDragState new];
        __weak typeof(self) weakSelf = self;
        self.cmdDragState.onDrop = ^(NSString *fid, NSString *bid, NSString *name, NSString *path) {
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf cmdDropBundle:bid name:name path:path intoFolder:fid]; });
        };
    }
    if (self.menuDragTap) return;
    CGEventMask mask = CGEventMaskBit(kCGEventLeftMouseDown) |
                       CGEventMaskBit(kCGEventLeftMouseDragged) |
                       CGEventMaskBit(kCGEventLeftMouseUp);
    CFMachPortRef tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionListenOnly,
                                         mask, dragTapCallback, (__bridge void *)self);
    if (!tap) return;
    CFRunLoopSourceRef src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), src, kCFRunLoopCommonModes);
    CGEventTapEnable(tap, true);
    self.menuDragTap = tap;
    self.menuDragSource = src;
}

- (void)stopMenuBarDragTap {
    [self.dockDrag cancel];
    [self setCmdDragHover:nil];
    if (self.cmdDragState) [self.cmdDragState cancelToken:self.cmdDragState.token];
    if (self.menuDragSource) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), self.menuDragSource, kCFRunLoopCommonModes);
        CFRelease(self.menuDragSource);
        self.menuDragSource = NULL;
    }
    if (self.menuDragTap) {
        CFMachPortInvalidate(self.menuDragTap);
        CFRelease(self.menuDragTap);
        self.menuDragTap = NULL;
    }
}

- (void)setCmdDragHover:(NSStatusBarButton *)button {
    NSStatusBarButton *old = self.cmdDragHoverButton;
    if (old == button) return;
    self.cmdDragHoverButton = button;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (old) sd_folder_animate_hover(old, NO);
        if (button) sd_folder_animate_hover(button, YES);
    });
}

- (NSString *)folderIDUnderCursor:(NSPoint)point {
    NSMutableDictionary<NSString *, NSValue *> *frames = [NSMutableDictionary dictionaryWithCapacity:self.statusItems.count];
    for (NSString *fid in self.statusItems) {
        NSWindow *window = self.statusItems[fid].button.window;
        if (window) frames[fid] = [NSValue valueWithRect:window.frame];
    }
    return sd_folder_id_at_point(frames, point);
}

- (void)beginCmdDragAt:(CGPoint)point {
    if (!self.statusItems.count) return;
    SDCmdDragState *drag = self.cmdDragState;
    NSUInteger token = [drag beginAtPoint:point];
    __weak typeof(self) weakSelf = self;
    // All AX IPC and icon pre-capture run strictly off the CGEventTap callback.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSRunningApplication *app = statusItemOwner(point);
        NSString *bid = app.bundleIdentifier;
        if (!bid.length) {
            [drag cancelToken:token];
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf captureIconBeforeDrop:bid]; });
        [drag resolveToken:token bundleID:bid name:app.localizedName ?: bid path:app.bundleURL.path ?: @""];
    });
}

- (void)captureIconBeforeDrop:(NSString *)bid {
    if (self.iconCache[bid] || !CGPreflightScreenCaptureAccess()) return;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        sd_menubar_icons([NSSet setWithObject:bid], ^(NSDictionary *icons) {
            if (icons.count) dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.iconCache addEntriesFromDictionary:icons]; });
        });
    });
}

- (void)moveCmdDragTo:(NSPoint)point {
    if (!self.cmdDragState.active) return;
    NSString *fid = [self folderIDUnderCursor:point];
    [self setCmdDragHover:fid ? self.statusItems[fid].button : nil];
}

- (void)endCmdDragAt:(NSPoint)point eventPoint:(CGPoint)eventPoint {
    if (!self.cmdDragState.active) return;
    // An accepted drop animates the button itself.
    if ([self.cmdDragState endAtPoint:eventPoint targetFolderID:[self folderIDUnderCursor:point]]) self.cmdDragHoverButton = nil;
    else [self setCmdDragHover:nil];
}

- (void)cmdDropBundle:(NSString *)bid name:(NSString *)name path:(NSString *)path intoFolder:(NSString *)fid {
    SDFolder *folder = [self.store folderWithID:fid];
    NSStatusBarButton *button = self.statusItems[fid].button;
    if (![folder addItem:[[SDFolderItem alloc] initWithPath:(path ?: @"") bundleID:bid name:(name ?: bid)]]) {
        NSSet *hidden = folder ? [self.store hiddenMenuBarBundleIDs] : nil;
        if (hidden.count) {
            ++self.syncToken;
            sd_menubar_apply_hidden_bundles(hidden);
        }
        if (button) sd_folder_animate_hover(button, NO);
        return;
    }
    [self.store save];
    [self regenerateHelper:folder];
    if (button) sd_folder_animate_absorb(button);
    [self syncMenuBarItems];
    [self syncDockHelpers];
    [self observeStatusItems:[self liveBundleIDs]];
    NSSet *hidden = [self.store hiddenMenuBarBundleIDs];
    NSUInteger token = ++self.syncToken;
    if (folder.useLiveIcons && !self.iconCache[bid] && CGPreflightScreenCaptureAccess()) {
        [self warmIcons:[NSSet setWithObject:bid] beforeHiding:hidden token:token attempts:3];
    } else if (hidden.count) {
        sd_menubar_apply_hidden_bundles(hidden);
    }
    [self reloadManagerIfVisible];
}

@end
