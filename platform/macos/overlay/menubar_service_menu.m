#import "menubar_folders_internal.h"

@implementation SDServiceMenuItemSnapshot
@end

static BOOL isPopupMenuWindowLayer(int layer) {
    int popupLayer = CGWindowLevelForKey(kCGPopUpMenuWindowLevelKey);
    int statusLayer = CGWindowLevelForKey(kCGStatusWindowLevelKey);
    return layer == popupLayer || (layer > statusLayer && layer <= popupLayer);
}

static BOOL hasOpenPopupWindow(pid_t pid) {
    if (pid <= 0) return NO;
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, 0));
    for (NSDictionary *window in windows) {
        if ([window[@"kCGWindowOwnerPID"] intValue] != pid) continue;
        if (!isPopupMenuWindowLayer([window[@"kCGWindowLayer"] intValue])) continue;
        CGRect frame;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)window[@"kCGWindowBounds"], &frame)) continue;
        if (frame.size.width >= 20 && frame.size.height >= 20) return YES;
    }
    return NO;
}

static id trackingMenu(pid_t pid) {
    if (pid <= 0) return nil;
    NSArray *windows=CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly,0));
    for (NSDictionary *window in windows) {
        if ([window[@"kCGWindowOwnerPID"] intValue]!=pid ||
            !isPopupMenuWindowLayer([window[@"kCGWindowLayer"] intValue])) continue;
        CGRect frame;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)window[@"kCGWindowBounds"],&frame)) continue;
        if (frame.size.width < 20 || frame.size.height < 20) continue;
        AXUIElementRef sys=AXUIElementCreateSystemWide();
        AXUIElementSetMessagingTimeout(sys,0.12);
        for (CGFloat y=MAX(35,CGRectGetMinY(frame)+10);y<CGRectGetMaxY(frame);y+=22) {
            AXUIElementRef hit=NULL;
            AXUIElementCopyElementAtPosition(sys,CGRectGetMidX(frame),y,&hit);
            if (!hit) continue;
            pid_t owner=0;
            AXUIElementGetPid(hit,&owner);
            id node=CFBridgingRelease(hit);
            if (owner!=pid) continue;
            for (int i=0; node && i<4;i++,node=sd_mb_ax_attribute(node,kAXParentAttribute)) {
                if ([sd_mb_ax_attribute(node,kAXRoleAttribute) isEqual:@"AXMenu"]) {
                    CFRelease(sys);
                    return node;
                }
            }
        }
        CFRelease(sys);
    }
    return nil;
}

static id findLiveMenu(const SDServiceMenuPort *port, id statusElement, pid_t pid, BOOL *outPopupOpen) {
    id child = port->staticMenu(statusElement);
    if (child && port->hasLiveChildren(child)) {
        if (outPopupOpen && port->hasPopupWindow(pid)) *outPopupOpen = YES;
        return child;
    }
    id tracked = port->trackingMenu(pid);
    if (tracked) {
        if (outPopupOpen) *outPopupOpen = YES;
        return tracked;
    }
    if (outPopupOpen && port->hasPopupWindow(pid)) *outPopupOpen = YES;
    return nil;
}

static id openContext(const SDServiceMenuPort *port, NSString *bid, pid_t pid, id statusElement, BOOL *outPopupOpen) {
    if (outPopupOpen) *outPopupOpen = NO;
    id existing = port->trackingMenu(pid);
    if (existing) {
        if (outPopupOpen) *outPopupOpen = YES;
        return existing;
    }
    BOOL triggered = port->showMenu(bid, pid);
    BOOL popupOpen = NO;
    id menu = findLiveMenu(port, statusElement, pid, &popupOpen);
    if (!menu && triggered && !NSThread.isMainThread) {
        int extraAfterPopup = 0;
        for (int i = 0; i < 20 && !menu; i++) {
            [NSThread sleepForTimeInterval:.025];
            menu = findLiveMenu(port, statusElement, pid, &popupOpen);
            if (popupOpen && !menu && ++extraAfterPopup >= 6) break;
        }
    }
    if (outPopupOpen) *outPopupOpen = popupOpen || (menu != nil);
    return menu;
}

static void cancelContext(id menu,pid_t pid) {
    if (menu && AXUIElementPerformAction((__bridge AXUIElementRef)menu,kAXCancelAction)!=kAXErrorSuccess && trackingMenu(pid)) {
        for (int i=0;i<2;i++) {
            CGEventRef event=CGEventCreateKeyboardEvent(NULL,53,i==0);
            CGEventPostToPid(pid,event);
            CFRelease(event);
        }
    }
}

static NSArray<SDServiceMenuItemSnapshot *> *snapshotCommands(id source, NSArray *path);

static NSArray<SDServiceMenuItemSnapshot *> *defaultSnapshotMenu(id menuRoot) {
    return snapshotCommands(menuRoot, @[]);
}

static BOOL defaultHasLiveChildren(id menuRoot) {
    return sd_mb_ax_children(menuRoot).count > 0;
}

static BOOL defaultInvokePath(id root, NSArray *path) {
    id menu = root, command = nil;
    for (NSArray *step in path) {
        NSArray *rows = sd_mb_ax_children(menu);
        NSUInteger index = [step[0] unsignedIntegerValue];
        command = index < rows.count ? rows[index] : nil;
        if (![sd_mb_ax_attribute(command, kAXTitleAttribute) isEqual:step[1]]) { command = nil; break; }
        menu = sd_mb_ax_child_menu(command);
    }
    if (!command || menu || ![sd_mb_ax_attribute(command, kAXEnabledAttribute) boolValue]) return NO;
    return AXUIElementPerformAction((__bridge AXUIElementRef)command, kAXPressAction) == kAXErrorSuccess;
}

@implementation SDServiceMenuCache {
    NSMutableDictionary<NSString *, NSMutableDictionary<NSNumber *, NSMenu *> *> *_menus;
}
- (instancetype)init {
    if ((self=[super init])) _menus=[NSMutableDictionary new];
    return self;
}
- (void)store:(NSMenu *)menu bundle:(NSString *)bid pid:(pid_t)pid {
    if (!bid.length || pid<=0) return;
    if (menu && !_menus[bid]) _menus[bid]=[NSMutableDictionary new];
    _menus[bid][@(pid)]=menu;
    if (!_menus[bid].count) [_menus removeObjectForKey:bid];
}
- (NSMenu *)menuFor:(NSString *)bid pid:(pid_t)pid {
    return _menus[bid][@(pid)];
}
- (void)keepBundles:(NSSet *)ids {
    for (NSString *bid in _menus.allKeys)
        if (![ids containsObject:bid]) [_menus removeObjectForKey:bid];
}
@end

static SDServiceMenuCache *serviceCache(void) {
    static SDServiceMenuCache *cache;
    if (!cache) cache=[SDServiceMenuCache new];
    return cache;
}

static pid_t servicePID(NSString *bid) {
    return sd_menubar_instances_for_bundle(bid).firstObject.processIdentifier;
}

static BOOL ownsService(NSString *bid,pid_t pid) {
    NSRunningApplication *app=[NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    return app && !app.terminated && [app.bundleIdentifier isEqual:bid];
}

static id defaultStatusItem(NSString *bid, pid_t preferredPID, pid_t *outPID) {
    pid_t ownerPID = 0;
    id element = sd_mb_status_item_for_bundle_and_pid(bid, preferredPID, &ownerPID);
    if (element && ownerPID <= 0) {
        AXUIElementGetPid((__bridge AXUIElementRef)element, &ownerPID);
    }
    if (outPID) *outPID = ownerPID;
    return element;
}

static const SDServiceMenuPort kDefaultServiceMenuPort = {
    .ownsProcess = ownsService,
    .defaultPID = servicePID,
    .statusItem = defaultStatusItem,
    .showMenu = sd_menubar_show_menu_for_pid,
    .staticMenu = sd_mb_ax_child_menu,
    .trackingMenu = trackingMenu,
    .hasPopupWindow = hasOpenPopupWindow,
    .snapshotMenu = defaultSnapshotMenu,
    .hasLiveChildren = defaultHasLiveChildren,
    .invokePath = defaultInvokePath,
    .cancelMenu = cancelContext,
    .isCollapsed = sd_spacer_collapsed,
    .revealOnly = sd_menubar_reveal_only,
    .collapse = sd_spacer_collapse,
    .revealDelayMs = 520,
};

static SDServiceMenuPort g_overridePortStorage;
static BOOL g_useOverridePort = NO;

const SDServiceMenuPort *sd_service_menu_default_port(void) {
    return &kDefaultServiceMenuPort;
}

void sd_service_menu_set_port_for_testing(const SDServiceMenuPort *port) {
    if (port) {
        g_overridePortStorage = *port;
        g_useOverridePort = YES;
    } else {
        g_useOverridePort = NO;
    }
}

static const SDServiceMenuPort *activePort(void) {
    return g_useOverridePort ? &g_overridePortStorage : &kDefaultServiceMenuPort;
}

void sd_forget_service_menu(NSString *bid,pid_t pid) {
    [serviceCache() store:nil bundle:bid pid:pid];
}

NSMenu *sd_cached_service_menu_for_pid(NSString *bid, pid_t preferredPID) {
    if (!bid.length) return nil;
    const SDServiceMenuPort *port = activePort();
    pid_t pid = preferredPID > 0 ? preferredPID : port->defaultPID(bid);
    return pid > 0 && port->ownsProcess(bid, pid) ? [serviceCache() menuFor:bid pid:pid] : nil;
}

NSMenu *sd_cached_service_menu(NSString *bid) {
    return sd_cached_service_menu_for_pid(bid, 0);
}

@interface SDMenuCommand : NSObject
@property(nonatomic,copy) NSString *bundleID;
@property(nonatomic) pid_t pid;
@property(nonatomic,strong) id source;
@property(nonatomic,copy) NSArray *path;
@property(nonatomic,copy) void (^finished)(void);
@end
@implementation SDMenuCommand
- (BOOL)invokeWithPort:(const SDServiceMenuPort *)port root:(id)root tracking:(BOOL)tracking {
    pid_t pid = self.pid;
    if (!port->ownsProcess(self.bundleID, pid)) return NO;
    if (!root || !port->invokePath(root, self.path)) {
        if (tracking && root) port->cancelMenu(root, pid);
        return NO;
    }
    return YES;
}
- (void)finishWithPort:(const SDServiceMenuPort *)port ok:(BOOL)ok restore:(BOOL)restore {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!ok) {
            sd_forget_service_menu(self.bundleID, self.pid);
            NSBeep();
        }
        if (restore) port->collapse();
        if (self.finished) self.finished();
    });
}
- (void)performWithRevealUsingPort:(const SDServiceMenuPort *)port {
    BOOL restore = port->isCollapsed();
    if (restore) port->revealOnly(self.bundleID);
    uint64_t delayMs = restore ? (port->revealDelayMs ?: 520) : 0;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delayMs * NSEC_PER_MSEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL ok = NO;
        if (port->ownsProcess(self.bundleID, self.pid)) {
            id element = port->statusItem(self.bundleID, self.pid, NULL);
            id root = port->staticMenu(element);
            BOOL tracking = !(root && port->hasLiveChildren(root));
            if (tracking) root = openContext(port, self.bundleID, self.pid, element, NULL);
            ok = [self invokeWithPort:port root:root tracking:tracking];
            if (!ok && !tracking && element) {
                id liveRoot = openContext(port, self.bundleID, self.pid, element, NULL);
                ok = [self invokeWithPort:port root:liveRoot tracking:YES];
            }
        }
        [self finishWithPort:port ok:ok restore:restore];
    });
}
- (void)perform:(id)sender {
    (void)sender;
    const SDServiceMenuPort *port = activePort();
    if (!port->ownsProcess(self.bundleID, self.pid)) { NSBeep(); return; }
    // A retained AXMenu can outlive its window. Never press a cached row
    // without validating its entire path against the live process.
    if (self.source && port->hasLiveChildren(self.source)) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            BOOL ok = [self invokeWithPort:port root:self.source tracking:NO];
            if (ok) {
                [self finishWithPort:port ok:YES restore:NO];
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self performWithRevealUsingPort:port];
                });
            }
        });
        return;
    }
    [self performWithRevealUsingPort:port];
}
@end

static NSArray<SDServiceMenuItemSnapshot *> *snapshotCommands(id source, NSArray *path) {
    if (!source || path.count > 5) return @[];
    NSMutableArray<SDServiceMenuItemSnapshot *> *items = [NSMutableArray new];
    BOOL separator = NO;
    NSArray *rows = sd_mb_ax_children(source);
    for (NSUInteger i = 0; i < rows.count; i++) {
        id row = rows[i];
        NSString *title = sd_mb_ax_attribute(row, kAXTitleAttribute);
        if (!title.length) { separator = items.count > 0; continue; }
        if ([sd_mb_ax_attribute(row, CFSTR("AXHidden")) boolValue]) continue;
        NSArray *next = [path arrayByAddingObject:@[@(i), title]];
        SDServiceMenuItemSnapshot *snap = [SDServiceMenuItemSnapshot new];
        snap.title = title;
        snap.enabled = [sd_mb_ax_attribute(row, kAXEnabledAttribute) boolValue];
        snap.checked = [sd_mb_ax_attribute(row, kAXMenuItemMarkCharAttribute) length] > 0;
        snap.separatorBefore = separator;
        snap.path = next;
        id sub = sd_mb_ax_child_menu(row);
        if (sub) snap.children = snapshotCommands(sub, next);
        [items addObject:snap];
        separator = NO;
    }
    return items;
}

NSMenu *sd_service_menu_build_from_snapshots(NSArray<SDServiceMenuItemSnapshot *> *snapshots,
                                             NSString *bundleID,
                                             pid_t pid,
                                             id sourceRoot,
                                             void (^finished)(void)) {
    if (!snapshots.count) return nil;
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    for (SDServiceMenuItemSnapshot *snap in snapshots) {
        if (snap.separatorBefore && menu.numberOfItems > 0) {
            [menu addItem:NSMenuItem.separatorItem];
        }
        NSMenuItem *item = [menu addItemWithTitle:snap.title ?: @"" action:NULL keyEquivalent:@""];
        item.enabled = snap.enabled;
        if (snap.checked) item.state = NSControlStateValueOn;
        if (snap.children != nil) {
            item.submenu = sd_service_menu_build_from_snapshots(snap.children, bundleID, pid, sourceRoot, finished);
            if (!item.submenu.numberOfItems) item.enabled = NO;
        } else {
            SDMenuCommand *cmd = [SDMenuCommand new];
            cmd.bundleID = bundleID;
            cmd.pid = pid;
            cmd.source = sourceRoot;
            cmd.path = snap.path;
            cmd.finished = finished;
            item.representedObject = cmd;
            item.target = cmd;
            item.action = @selector(perform:);
        }
    }
    return menu.numberOfItems ? menu : nil;
}

static NSMenu *copyCommands(const SDServiceMenuPort *port, id source, NSString *bid, pid_t pid, id root, void (^finished)(void)) {
    NSArray<SDServiceMenuItemSnapshot *> *snaps = source ? port->snapshotMenu(source) : @[];
    return sd_service_menu_build_from_snapshots(snaps, bid, pid, root, finished);
}

BOOL sd_service_menu_is_open_for_pid(NSString *bid, pid_t preferredPID) {
    const SDServiceMenuPort *port = activePort();
    pid_t pid = preferredPID > 0 ? preferredPID : port->defaultPID(bid);
    return pid > 0 && (port->trackingMenu(pid) != nil || port->hasPopupWindow(pid));
}

BOOL sd_service_menu_is_open(NSString *bid) {
    return sd_service_menu_is_open_for_pid(bid, 0);
}

BOOL sd_service_menu_keep_native(BOOL dynamic, BOOL allowsNative) {
    return dynamic && allowsNative;
}

SDServiceMenuOutcome sd_service_menu_decide_outcome(BOOL fromCache,
                                                    BOOL dynamic,
                                                    BOOL allowsNative,
                                                    BOOL hasExtractedMenu,
                                                    BOOL nativeWindowOpen) {
    if (fromCache) return SDServiceMenuOutcomeShowInFolder;
    if (dynamic) {
        if (sd_service_menu_keep_native(dynamic, allowsNative) && (hasExtractedMenu || nativeWindowOpen)) {
            return SDServiceMenuOutcomeKeepNative;
        }
        return hasExtractedMenu ? SDServiceMenuOutcomeShowInFolder : SDServiceMenuOutcomeFallback;
    }
    return hasExtractedMenu ? SDServiceMenuOutcomeShowInFolder : SDServiceMenuOutcomeFallback;
}

static SDServiceMenuOutcome discoverServiceMenu(const SDServiceMenuPort *port,
                                                NSString *bid,
                                                pid_t preferredPID,
                                                BOOL allowsNative,
                                                pid_t *outPID,
                                                id *outRoot,
                                                NSArray<SDServiceMenuItemSnapshot *> **outSnaps) {
    if (outPID) *outPID = 0;
    if (outRoot) *outRoot = nil;
    if (outSnaps) *outSnaps = @[];
    pid_t pid = 0;
    id element = port->statusItem(bid, preferredPID, &pid);
    if (!element || pid <= 0 || pid == getpid()) return SDServiceMenuOutcomeFallback;
    id root = port->staticMenu(element);
    BOOL dynamic = !(root && port->hasLiveChildren(root));
    BOOL popupOpen = NO;
    if (dynamic) root = openContext(port, bid, pid, element, &popupOpen);
    NSArray<SDServiceMenuItemSnapshot *> *snaps = root ? port->snapshotMenu(root) : @[];
    SDServiceMenuOutcome outcome = sd_service_menu_decide_outcome(NO, dynamic, allowsNative, snaps.count > 0, popupOpen);
    if (dynamic && outcome != SDServiceMenuOutcomeKeepNative && root) {
        port->cancelMenu(root, pid);
    }
    if (outPID) *outPID = pid;
    if (outRoot) *outRoot = root;
    if (outSnaps) *outSnaps = snaps;
    return outcome;
}

void sd_service_menu_fetch_async(NSString *bid,
                                 pid_t preferredPID,
                                 BOOL allowsNative,
                                 void (^finished)(void),
                                 void (^completion)(SDServiceMenuOutcome outcome, NSMenu *menu)) {
    if (!completion) return;
    if (!bid.length) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(SDServiceMenuOutcomeFallback, nil); });
        return;
    }
    const SDServiceMenuPort *port = activePort();
    NSMenu *cached = NSThread.isMainThread ? sd_cached_service_menu_for_pid(bid, preferredPID) : nil;
    if (cached) {
        completion(SDServiceMenuOutcomeShowInFolder, cached);
        return;
    }
    NSString *bundleCopy = [bid copy];
    void (^finishedCopy)(void) = [finished copy];
    void (^completionCopy)(SDServiceMenuOutcome, NSMenu *) = [completion copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        pid_t pid = 0;
        id root = nil;
        NSArray<SDServiceMenuItemSnapshot *> *snaps = nil;
        SDServiceMenuOutcome outcome = discoverServiceMenu(port, bundleCopy, preferredPID, allowsNative, &pid, &root, &snaps);
        dispatch_async(dispatch_get_main_queue(), ^{
            NSMenu *built = pid > 0 ? sd_service_menu_build_from_snapshots(snaps, bundleCopy, pid, root, finishedCopy) : nil;
            if (built) [serviceCache() store:built bundle:bundleCopy pid:pid];
            completionCopy(outcome, outcome == SDServiceMenuOutcomeShowInFolder ? built : nil);
        });
    });
}

NSMenu *sd_service_menu_or_native_for_pid(NSString *bid, pid_t preferredPID, BOOL *openedNative, void (^finished)(void)) {
    if (openedNative) *openedNative = NO;
    NSMenu *cached = sd_cached_service_menu_for_pid(bid, preferredPID);
    if (cached) return cached;
    const SDServiceMenuPort *port = activePort();
    pid_t pid = 0;
    id root = nil;
    NSArray<SDServiceMenuItemSnapshot *> *snaps = nil;
    SDServiceMenuOutcome outcome = discoverServiceMenu(port, bid, preferredPID, openedNative != NULL, &pid, &root, &snaps);
    NSMenu *result = pid > 0 ? sd_service_menu_build_from_snapshots(snaps, bid, pid, root, finished) : nil;
    if (result) [serviceCache() store:result bundle:bid pid:pid];
    if (outcome == SDServiceMenuOutcomeKeepNative) {
        if (openedNative) *openedNative = YES;
        return nil;
    }
    return outcome == SDServiceMenuOutcomeShowInFolder ? result : nil;
}

NSMenu *sd_service_menu_or_native(NSString *bid, BOOL *openedNative, void (^finished)(void)) {
    return sd_service_menu_or_native_for_pid(bid, 0, openedNative, finished);
}

NSMenu *sd_service_menu(NSString *bid, void (^finished)(void)) {
    return sd_service_menu_or_native(bid, NULL, finished);
}

// Only read menus already exposed by Accessibility. Never post an input
// event during launch, application activation or folder preparation.
void sd_prepare_service_menus(NSSet *ids, void (^finished)(void)) {
    const SDServiceMenuPort *port = activePort();
    [serviceCache() keepBundles:ids];
    for (NSString *bid in ids) for (NSRunningApplication *app in sd_menubar_instances_for_bundle(bid)) {
        pid_t pid=app.processIdentifier;
        if (pid<=0 || pid==getpid() || sd_cached_service_menu_for_pid(bid,pid)) continue;
        id root = port->staticMenu(port->statusItem(bid, pid, NULL));
        if (!root) continue;
        NSMenu *menu = copyCommands(port, root, bid, pid, root, finished);
        if (menu) [serviceCache() store:menu bundle:bid pid:pid];
    }
}
