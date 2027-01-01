#import "menubar_folders_internal.h"
#include <dlfcn.h>
#include <signal.h>
#include <stdlib.h>

// Direct macOS 27+ hiding via MenuBarClientCore MBAssessmentModeAssertion.
// Unlike a variable-width spacer item (which MenuBarAgent evicts and forces
// to jump on every app switch), the assertion hides only the selected bundle
// IDs cleanly with zero layout gap and zero menu bar movement.
typedef struct {
    BOOL checked;
    BOOL available;
    Class cfgCls;
    Class asrCls;
    SEL initSel;
    SEL actSel;
    SEL invSel;
} SDMenuBarAPI;

static SDMenuBarAPI *menubar_api(void) {
    static SDMenuBarAPI api;
    if (api.checked) return &api;
    api.checked = YES;
    void *h = dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/Versions/A/MenuBarClientCore", RTLD_LAZY);
    if (!h) h = dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore", RTLD_LAZY);
    if (!h) return &api;
    api.cfgCls = NSClassFromString(@"MBAssessmentModeConfiguration");
    api.asrCls = NSClassFromString(@"MBAssessmentModeAssertion");
    api.initSel = NSSelectorFromString(@"initWithAllowedSystemItems:allowedBundleIdentifiers:");
    api.actSel = NSSelectorFromString(@"activateWithConfiguration:completionHandler:");
    api.invSel = NSSelectorFromString(@"invalidate");
    api.available = (api.cfgCls && api.asrCls &&
                     [api.cfgCls instancesRespondToSelector:api.initSel] &&
                     [api.asrCls instancesRespondToSelector:api.actSel] &&
                     [api.asrCls instancesRespondToSelector:api.invSel]);
    return &api;
}

static id g_activeAssertion = nil;
static NSSet<NSString *> *g_lastHidden = nil;
static NSSet<NSString *> *g_lastAllowed = nil;
static NSMutableSet<NSString *> *g_pendingAllowed = nil;
static NSSet<NSString *> *selected = nil;
static BOOL folded = NO;
static BOOL g_nativeFolded = NO;
static BOOL g_hooksInstalled = NO;
static BOOL g_observerInstalled = NO;
static BOOL g_refreshScheduled = NO;
static void *kSDRunningAppsContext = &kSDRunningAppsContext;
static BOOL g_systemHoverLifted = NO;
static NSUInteger g_systemHoverRestoreGen = 0;

static inline BOOL point_in_rect_strip(NSPoint loc, NSRect frame, CGFloat stripHeight) {
    return NSPointInRect(loc, frame) && loc.y > NSMaxY(frame) - stripHeight;
}

BOOL sd_menubar_point_in_strip(NSPoint loc, NSArray<NSValue *> *screenFrames, CGFloat stripHeight) {
    for (NSValue *v in screenFrames) {
        if (point_in_rect_strip(loc, v.rectValue, stripHeight)) {
            return YES;
        }
    }
    return NO;
}

BOOL sd_menubar_point_in_live_strip(NSPoint loc) {
    for (NSScreen *s in NSScreen.screens) {
        if (point_in_rect_strip(loc, s.frame, SDMenuBarStripHeight)) {
            return YES;
        }
    }
    return NO;
}

BOOL sd_menubar_is_system_trigger_id(NSString *axID) {
    if (!axID.length) return NO;
    return [axID isEqualToString:@"com.apple.menuextra.clock"] ||
           [axID isEqualToString:@"com.apple.menuextra.controlcenter"];
}

static NSString *const kSDHideLiveActivitiesOnlyKey = @"SDHideLiveActivitiesOnly";

static BOOL g_hideLiveActivitiesOnlyLoaded = NO;
static BOOL g_hideLiveActivitiesOnly = NO;
static BOOL g_hasHidingFolder = NO;

static BOOL load_hide_live_activities_only(void) {
    if (!g_hideLiveActivitiesOnlyLoaded) {
        g_hideLiveActivitiesOnly = [NSUserDefaults.standardUserDefaults boolForKey:kSDHideLiveActivitiesOnlyKey];
        g_hideLiveActivitiesOnlyLoaded = YES;
    }
    return g_hideLiveActivitiesOnly;
}

@interface SDMenuBarHideDecision ()
@property(nonatomic, readwrite) SDMenuBarHideMode mode;
@property(nonatomic, readwrite) BOOL assertionActive;
@property(nonatomic, readwrite) BOOL toggleEnabled;
@property(nonatomic, readwrite) BOOL liveActivitiesHidden;
@property(nonatomic, readwrite, copy) NSSet<NSString *> *effectiveHiddenIDs;
@end
@implementation SDMenuBarHideDecision
@end

SDMenuBarHideDecision *sd_menubar_decide_hiding(NSSet<NSString *> *folderHiddenIDs,
                                                BOOL hasHidingFolder,
                                                BOOL hideLiveActivitiesOnly,
                                                NSString *revealOnlyBundleID) {
    BOOL locked = hasHidingFolder || folderHiddenIDs.count > 0;
    NSSet<NSString *> *effective = folderHiddenIDs ?: [NSSet set];
    if (revealOnlyBundleID.length && effective.count > 0) {
        NSMutableSet<NSString *> *reduced = [effective mutableCopy];
        [reduced removeObject:revealOnlyBundleID];
        effective = [reduced copy];
    }
    SDMenuBarHideDecision *d = [SDMenuBarHideDecision new];
    d.effectiveHiddenIDs = effective;
    d.toggleEnabled = !locked;
    if (locked) {
        d.mode = SDMenuBarHideModeFolders;
        d.assertionActive = (effective.count > 0) || hideLiveActivitiesOnly;
        d.liveActivitiesHidden = YES;
    } else if (hideLiveActivitiesOnly) {
        d.mode = SDMenuBarHideModeLiveActivitiesOnly;
        d.assertionActive = YES;
        d.liveActivitiesHidden = YES;
    } else {
        d.mode = SDMenuBarHideModeNone;
        d.assertionActive = NO;
        d.liveActivitiesHidden = NO;
    }
    return d;
}

static SDMenuBarHideDecision *current_decision(NSString *revealOnlyBundleID) {
    return sd_menubar_decide_hiding(selected, g_hasHidingFolder, load_hide_live_activities_only(), revealOnlyBundleID);
}

void sd_menubar_set_has_hiding_folder(BOOL hasHiding) {
    g_hasHidingFolder = hasHiding;
}

static BOOL native_mode_ready(void) {
    return sd_native_hider_enabled() && sd_native_prefs_has_access();
}

static NSSet<NSString *> *running_visible_bundles_excluding(NSSet<NSString *> *hidden) {
    NSMutableSet<NSString *> *vis = [NSMutableSet set];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        NSString *bid = app.bundleIdentifier;
        if (bid.length && ![hidden containsObject:bid]) [vis addObject:bid];
    }
    return vis;
}

BOOL sd_menubar_folders_hide_active(void) {
    if (native_mode_ready()) return NO; // Native per-app switches never block Live Activities.
    return !current_decision(nil).toggleEnabled;
}

BOOL sd_menubar_hide_live_activities_only(void) {
    return load_hide_live_activities_only();
}

static BOOL effective_hiding_active(void) {
    return current_decision(nil).assertionActive;
}

NSArray<NSString *> *sd_menubar_build_allowed_bundles(NSSet<NSString *> *runningIDs,
                                                      NSSet<NSString *> *pendingLaunchIDs,
                                                      NSSet<NSString *> *hiddenIDs,
                                                      NSString *selfBundleID) {
    NSMutableOrderedSet<NSString *> *allowed = [NSMutableOrderedSet orderedSet];
    [allowed addObject:@"local.signaldeck.app"];
    [allowed addObject:@"com.apple.TextInputMenuAgent"];
    [allowed addObject:@"com.apple.controlcenter"];
    [allowed addObject:@"com.apple.MenuBarAgent"];
    [allowed addObject:@"com.apple.systemuiserver"];
    [allowed addObject:@"com.apple.notificationcenterui"];
    if (selfBundleID.length) [allowed addObject:selfBundleID];
    for (NSString *bid in runningIDs) {
        if (bid.length && ![hiddenIDs containsObject:bid]) [allowed addObject:bid];
    }
    for (NSString *bid in pendingLaunchIDs) {
        if (bid.length && ![hiddenIDs containsObject:bid]) [allowed addObject:bid];
    }
    return allowed.array;
}

BOOL sd_menubar_needs_allowed_refresh(NSSet<NSString *> *candidateIDs,
                                      NSSet<NSString *> *hiddenIDs,
                                      NSSet<NSString *> *lastAllowedIDs) {
    for (NSString *bid in candidateIDs) {
        if (!bid.length) continue;
        if ([hiddenIDs containsObject:bid]) continue;
        if (lastAllowedIDs && [lastAllowedIDs containsObject:bid]) continue;
        return YES;
    }
    return NO;
}

static void invalidate_assertion(id assertion) {
    if (!assertion) return;
    SDMenuBarAPI *api = menubar_api();
    if (api->invSel && [assertion respondsToSelector:api->invSel]) {
        ((void (*)(id, SEL))[assertion methodForSelector:api->invSel])(assertion, api->invSel);
    }
}

static void invalidate_current_assertion_only(void) {
    id old = g_activeAssertion;
    g_activeAssertion = nil;
    g_lastHidden = nil;
    g_lastAllowed = nil;
    [g_pendingAllowed removeAllObjects];
    g_refreshScheduled = NO;
    folded = NO;
    invalidate_assertion(old);
}

static void on_term_restore(void) {
    g_systemHoverRestoreGen++;
    g_systemHoverLifted = NO;
    invalidate_current_assertion_only();
    g_nativeFolded = NO;
    sd_native_hider_restore(NULL);
}

static void install_exit_hooks(void) {
    if (g_hooksInstalled) return;
    g_hooksInstalled = YES;
    atexit(on_term_restore);
}

static NSSet<NSString *> *clean_hidden_ids(NSSet<NSString *> *ids) {
    NSMutableSet<NSString *> *clean = [NSMutableSet new];
    for (NSString *bid in ids) {
        if (bid.length &&
            ![bid isEqual:@"local.signaldeck.app"] &&
            ![bid isEqual:@"com.apple.TextInputMenuAgent"] &&
            ![bid isEqual:@"com.apple.controlcenter"] &&
            ![bid isEqual:@"com.apple.MenuBarAgent"] &&
            ![bid isEqual:@"com.apple.systemuiserver"] &&
            ![bid isEqual:@"com.apple.notificationcenterui"]) {
            [clean addObject:bid];
        }
    }
    return clean;
}

static BOOL activate_hidden_assertion(NSSet<NSString *> *clean) {
    if (!clean.count && !load_hide_live_activities_only()) {
        on_term_restore();
        return YES;
    }
    SDMenuBarAPI *api = menubar_api();
    if (!api->available) return NO;

    NSMutableSet<NSString *> *runningIDs = [NSMutableSet new];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        NSString *bid = app.bundleIdentifier;
        if (bid.length) [runningIDs addObject:bid];
    }
    NSArray<NSString *> *allowedArr = sd_menubar_build_allowed_bundles(
        runningIDs,
        g_pendingAllowed,
        clean,
        NSBundle.mainBundle.bundleIdentifier
    );
    NSSet<NSString *> *allowedSet = [NSSet setWithArray:allowedArr];
    if (g_activeAssertion && g_lastHidden && [g_lastHidden isEqual:clean] &&
        g_lastAllowed && [allowedSet isSubsetOfSet:g_lastAllowed]) {
        folded = YES;
        return YES;
    }

    install_exit_hooks();

    // Preserve all native macOS system items (Clock, Wi-Fi, Battery, Control Center, Focus, etc.).
    NSMutableArray<NSNumber *> *sysItems = [NSMutableArray arrayWithCapacity:256];
    for (int i = 0; i <= 255; i++) [sysItems addObject:@(i)];

    id cfg = [api->cfgCls alloc];
    cfg = ((id (*)(id, SEL, id, id))[cfg methodForSelector:api->initSel])(cfg, api->initSel, sysItems, allowedArr);
    if (!cfg) return NO;
    id nextAssertion = [[api->asrCls alloc] init];
    if (!nextAssertion) return NO;

    id previous = g_activeAssertion;
    g_activeAssertion = nextAssertion;
    g_lastHidden = [clean copy];
    g_lastAllowed = [allowedSet copy];
    folded = YES;

    __weak id weakNext = nextAssertion;
    void (^completion)(NSError *) = ^(NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (err) {
                if (g_activeAssertion == weakNext) {
                    g_activeAssertion = nil;
                    g_lastHidden = nil;
                    g_lastAllowed = nil;
                    folded = NO;
                }
                invalidate_assertion(weakNext);
            } else if (previous && previous != weakNext) {
                invalidate_assertion(previous);
            }
        });
    };
    ((void (*)(id, SEL, id, id))[nextAssertion methodForSelector:api->actSel])(nextAssertion, api->actSel, cfg, completion);
    return YES;
}

static void scheduleCoalescedRefresh(void) {
    if (g_refreshScheduled) return;
    g_refreshScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        g_refreshScheduled = NO;
        if (folded && effective_hiding_active()) activate_hidden_assertion(selected ?: [NSSet set]);
    });
}

@interface SDHideObserver : NSObject
@end
@implementation SDHideObserver
- (void)appWillLaunch:(NSNotification *)n {
    if (!folded || !effective_hiding_active()) return;
    NSRunningApplication *app = n.userInfo[NSWorkspaceApplicationKey];
    NSString *bid = app.bundleIdentifier;
    if (!bid.length) return;
    if (!g_pendingAllowed) g_pendingAllowed = [NSMutableSet new];
    if ([selected containsObject:bid]) return;
    [g_pendingAllowed addObject:bid];
    if (!sd_menubar_needs_allowed_refresh([NSSet setWithObject:bid], selected ?: [NSSet set], g_lastAllowed)) return;
    // Immediate activation before the launching app creates its menu bar item.
    if (NSThread.isMainThread) {
        activate_hidden_assertion(selected ?: [NSSet set]);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (folded && effective_hiding_active()) activate_hidden_assertion(selected ?: [NSSet set]);
        });
    }
}
- (void)appLaunched:(NSNotification *)n {
    if (!folded || !effective_hiding_active()) return;
    NSRunningApplication *app = n.userInfo[NSWorkspaceApplicationKey];
    NSString *bid = app.bundleIdentifier;
    if (!bid.length) return;
    [g_pendingAllowed removeObject:bid];
    if (!sd_menubar_needs_allowed_refresh([NSSet setWithObject:bid], selected ?: [NSSet set], g_lastAllowed)) return;
    scheduleCoalescedRefresh();
}
- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    if (context != kSDRunningAppsContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    if (!folded || !effective_hiding_active()) return;
    NSArray *added = change[NSKeyValueChangeNewKey];
    if (![added isKindOfClass:NSArray.class] || !added.count) return;
    NSMutableSet<NSString *> *candidates = [NSMutableSet new];
    for (id obj in added) {
        if (![obj isKindOfClass:NSRunningApplication.class]) continue;
        NSString *bid = ((NSRunningApplication *)obj).bundleIdentifier;
        if (bid.length) [candidates addObject:bid];
    }
    if (!candidates.count) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!folded || !effective_hiding_active()) return;
        if (!sd_menubar_needs_allowed_refresh(candidates, selected ?: [NSSet set], g_lastAllowed)) return;
        scheduleCoalescedRefresh();
    });
}
@end

BOOL sd_spacer_collapsed(void) { return folded || g_nativeFolded; }
BOOL sd_menubar_hider_supported(void) { return menubar_api()->available; }

NSNotificationName const SDMenuBarItemsRevealed = @"SDMenuBarItemsRevealed";

void sd_spacer_reveal(void) {
    on_term_restore();
}

static NSString *ax_string_attr(AXUIElementRef el, CFStringRef attr) {
    CFTypeRef val = NULL;
    if (AXUIElementCopyAttributeValue(el, attr, &val) != kAXErrorSuccess || !val) return nil;
    if (CFGetTypeID(val) == CFStringGetTypeID()) {
        return (__bridge_transfer NSString *)val;
    }
    CFRelease(val);
    return nil;
}

static NSRect ax_frame_attr(AXUIElementRef el) {
    CFTypeRef pRef = NULL, sRef = NULL;
    CGPoint pos = CGPointZero;
    CGSize sz = CGSizeZero;
    BOOL ok = (AXUIElementCopyAttributeValue(el, kAXPositionAttribute, &pRef) == kAXErrorSuccess && pRef &&
               AXUIElementCopyAttributeValue(el, kAXSizeAttribute, &sRef) == kAXErrorSuccess && sRef);
    if (ok) {
        AXValueGetValue((AXValueRef)pRef, kAXValueCGPointType, &pos);
        AXValueGetValue((AXValueRef)sRef, kAXValueCGSizeType, &sz);
    }
    if (pRef) CFRelease(pRef);
    if (sRef) CFRelease(sRef);
    return (ok && sz.width > 0 && sz.height > 0) ? NSMakeRect(pos.x, pos.y, sz.width, sz.height) : NSZeroRect;
}

static BOOL ax_is_system_trigger_element(AXUIElementRef el, NSRect *outAXFrame) {
    NSString *ident = ax_string_attr(el, kAXIdentifierAttribute);
    if (sd_menubar_is_system_trigger_id(ident)) {
        CFTypeRef parentRef = NULL;
        if (AXUIElementCopyAttributeValue(el, kAXParentAttribute, &parentRef) == kAXErrorSuccess && parentRef) {
            AXUIElementRef parent = (AXUIElementRef)parentRef;
            NSString *role = ax_string_attr(parent, kAXRoleAttribute);
            if ([role isEqualToString:(NSString *)kAXGroupRole]) {
                NSRect pf = ax_frame_attr(parent);
                if (!NSIsEmptyRect(pf)) {
                    CFRelease(parentRef);
                    if (outAXFrame) *outAXFrame = pf;
                    return YES;
                }
            }
            CFRelease(parentRef);
        }
        NSRect ef = ax_frame_attr(el);
        if (!NSIsEmptyRect(ef)) {
            if (outAXFrame) *outAXFrame = ef;
            return YES;
        }
        return NO;
    }
    NSString *role = ax_string_attr(el, kAXRoleAttribute);
    if ([role isEqualToString:(NSString *)kAXGroupRole]) {
        CFTypeRef kidsRef = NULL;
        if (AXUIElementCopyAttributeValue(el, kAXChildrenAttribute, &kidsRef) == kAXErrorSuccess && kidsRef) {
            BOOL matched = NO;
            if (CFGetTypeID(kidsRef) == CFArrayGetTypeID()) {
                for (id child in (__bridge NSArray *)kidsRef) {
                    NSString *cid = ax_string_attr((__bridge AXUIElementRef)child, kAXIdentifierAttribute);
                    if (sd_menubar_is_system_trigger_id(cid)) {
                        matched = YES;
                        break;
                    }
                }
            }
            CFRelease(kidsRef);
            if (matched) {
                NSRect gf = ax_frame_attr(el);
                if (!NSIsEmptyRect(gf)) {
                    if (outAXFrame) *outAXFrame = gf;
                    return YES;
                }
            }
        }
    }
    return NO;
}

static BOOL reconcile_assertion(void);

@interface SDSystemHoverMonitor : NSObject
@property(nonatomic, copy) SDFolderHoverHandler folderHover;
@property(nonatomic, copy) NSArray<NSValue *> *screens;
@property(nonatomic) CGFloat primaryHeight;
@property(nonatomic) BOOL wasInStrip;
@property(nonatomic, strong) id eventMonitor;
@property(nonatomic, strong) id screenObserver;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *cachedFrames;
@property(nonatomic) BOOL overTrigger;
@end

@implementation SDSystemHoverMonitor
- (instancetype)init {
    if ((self = [super init])) {
        _cachedFrames = [NSMutableArray new];
    }
    return self;
}
- (void)refreshScreens {
    NSMutableArray *frames = [NSMutableArray new];
    for (NSScreen *screen in NSScreen.screens) {
        NSRect frame = screen.frame;
        if (NSEqualPoints(frame.origin, NSZeroPoint)) self.primaryHeight = NSHeight(frame);
        [frames addObject:[NSValue valueWithRect:frame]];
    }
    self.screens = frames;
    [self.cachedFrames removeAllObjects];
}
- (void)start {
    [self refreshScreens];
    __weak typeof(self) weakSelf = self;
    self.eventMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:(NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged)
                                                               handler:^(NSEvent *e) {
        SDSystemHoverMonitor *monitor = weakSelf;
        CGPoint p = CGEventGetLocation(e.CGEvent);
        [monitor updateAt:NSMakePoint(p.x, monitor.primaryHeight - p.y)
                dragging:e.type == NSEventTypeLeftMouseDragged];
    }];
    self.screenObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidChangeScreenParametersNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
            [weakSelf refreshScreens];
            [weakSelf updateAt:NSEvent.mouseLocation dragging:NO];
        }];
}
- (BOOL)pointOverSystemTrigger:(NSPoint)loc {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSMutableArray<NSDictionary *> *fresh = [NSMutableArray new];
    BOOL hitCached = NO;
    for (NSDictionary *entry in self.cachedFrames) {
        if (now - [entry[@"at"] doubleValue] < 2.0) {
            [fresh addObject:entry];
            if (NSPointInRect(loc, [entry[@"frame"] rectValue])) {
                hitCached = YES;
            }
        }
    }
    self.cachedFrames = fresh;
    if (hitCached) return YES;

    if (!AXIsProcessTrusted()) return NO;
    NSRunningApplication *agent = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.MenuBarAgent"].firstObject;
    if (!agent) return NO;

    CGFloat primaryH = self.primaryHeight;
    CGPoint axPt = CGPointMake(loc.x, primaryH - loc.y);
    AXUIElementRef appAX = AXUIElementCreateApplication(agent.processIdentifier);
    if (!appAX) return NO;
    AXUIElementSetMessagingTimeout(appAX, 0.25f);
    AXUIElementRef hit = NULL;
    BOOL matched = NO;
    NSRect axFrame = NSZeroRect;
    if (AXUIElementCopyElementAtPosition(appAX, (float)axPt.x, (float)axPt.y, &hit) == kAXErrorSuccess && hit) {
        matched = ax_is_system_trigger_element(hit, &axFrame);
        CFRelease(hit);
    }
    CFRelease(appAX);
    if (!matched) return NO;

    NSRect cocoaFrame = NSMakeRect(axFrame.origin.x, primaryH - NSMaxY(axFrame), axFrame.size.width, axFrame.size.height);
    if (!NSPointInRect(loc, cocoaFrame)) return NO;
    [self.cachedFrames addObject:@{
        @"frame": [NSValue valueWithRect:cocoaFrame],
        @"at": @(now),
    }];
    return YES;
}
- (void)updateAt:(NSPoint)loc dragging:(BOOL)dragging {
    BOOL inStrip = sd_menubar_point_in_strip(loc, self.screens, SDMenuBarStripHeight);
    if (!inStrip && !self.wasInStrip && !self.overTrigger) return;
    self.wasInStrip = inStrip;
    BOOL folder = self.folderHover && self.folderHover(loc, inStrip, dragging);
    BOOL over = inStrip && !folder && (folded || g_systemHoverLifted) &&
                effective_hiding_active() && [self pointOverSystemTrigger:loc];
    if (over == self.overTrigger) return;
    self.overTrigger = over;
    if (over) {
        g_systemHoverRestoreGen++;
        g_systemHoverLifted = YES;
        invalidate_current_assertion_only();
        [NSNotificationCenter.defaultCenter postNotificationName:SDMenuBarItemsRevealed object:nil];
    } else if (g_systemHoverLifted) {
        NSUInteger gen = ++g_systemHoverRestoreGen;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (gen != g_systemHoverRestoreGen || !g_systemHoverLifted) return;
            g_systemHoverLifted = NO;
            if (effective_hiding_active()) reconcile_assertion();
        });
    }
}
@end

static SDSystemHoverMonitor *hoverMon;

static void ensure_hover_monitor(void) {
    if (hoverMon) return;
    hoverMon = [SDSystemHoverMonitor new];
    [hoverMon start];
}

void sd_menubar_set_folder_hover_handler(SDFolderHoverHandler handler) {
    if (handler) ensure_hover_monitor();
    hoverMon.folderHover = handler;
}

static void ensure_observer_installed(void) {
    if (g_observerInstalled) return;
    static SDHideObserver *obs;
    obs = [SDHideObserver new];
    NSNotificationCenter *wc = NSWorkspace.sharedWorkspace.notificationCenter;
    [wc addObserver:obs
           selector:@selector(appWillLaunch:)
               name:NSWorkspaceWillLaunchApplicationNotification
             object:nil];
    [wc addObserver:obs
           selector:@selector(appLaunched:)
               name:NSWorkspaceDidLaunchApplicationNotification
             object:nil];
    [NSWorkspace.sharedWorkspace addObserver:obs
                                  forKeyPath:@"runningApplications"
                                     options:NSKeyValueObservingOptionNew
                                     context:kSDRunningAppsContext];
    ensure_hover_monitor();
    g_observerInstalled = YES;
}

SDMenuBarReconcilePlan sd_menubar_plan_reconcile(BOOL nativeReady,
                                                 BOOL hasSelectedBundles,
                                                 BOOL hideLiveActivitiesOnly,
                                                 BOOL hasHidingFolder) {
    SDMenuBarReconcilePlan plan = {0};
    if (nativeReady) {
        plan.applyNative = hasSelectedBundles;
        plan.restoreNative = !hasSelectedBundles;
        plan.activateAssertion = hideLiveActivitiesOnly;
        plan.invalidateAssertion = !hideLiveActivitiesOnly;
        plan.expectNativeFolded = hasSelectedBundles;
        return plan;
    }
    BOOL active = hasSelectedBundles || hideLiveActivitiesOnly;
    (void)hasHidingFolder;
    plan.applyNative = NO;
    plan.restoreNative = YES;
    plan.activateAssertion = active;
    plan.invalidateAssertion = !active;
    plan.expectNativeFolded = NO;
    return plan;
}

BOOL sd_menubar_allow_list_covers(NSString *appPath) {
    return [appPath hasPrefix:@"/Applications/"] || [appPath hasPrefix:@"/System/"];
}

NSString *sd_menubar_hidden_by_macos_note(NSArray<NSString *> *appNames, BOOL nativeMode) {
    if (!appNames.count) return nil;
    return [NSString stringWithFormat:@"macOS also hides apps outside /Applications: %@. Move them there%@.",
            [appNames componentsJoinedByString:@", "], nativeMode ? @"" : @" or turn on Native mode"];
}

NSArray<NSString *> *sd_menubar_names_hidden_by_macos(void) {
    SDMenuBarReconcilePlan plan = sd_menubar_plan_reconcile(native_mode_ready(), selected.count > 0,
                                                            load_hide_live_activities_only(), g_hasHidingFolder);
    if (!plan.activateAssertion || !AXIsProcessTrusted()) return @[];
    NSMutableSet<NSString *> *names = [NSMutableSet set];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        NSString *bid = app.bundleIdentifier, *path = app.bundleURL.path.stringByResolvingSymlinksInPath;
        if (!bid.length || !path.length || [selected containsObject:bid] || sd_menubar_allow_list_covers(path)) continue;
        if (sd_menubar_item_count(app.processIdentifier)) [names addObject:app.localizedName ?: bid];
    }
    return [names.allObjects sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}

static BOOL reconcile_assertion(void) {
    if (g_systemHoverLifted) return YES;
    BOOL nativeReady = native_mode_ready();
    BOOL hideLA = load_hide_live_activities_only();
    SDMenuBarReconcilePlan plan = sd_menubar_plan_reconcile(nativeReady, selected.count > 0, hideLA, g_hasHidingFolder);
    if (plan.applyNative) {
        NSError *err = nil;
        g_nativeFolded = sd_native_hider_apply(selected, running_visible_bundles_excluding(selected), &err);
    } else if (plan.restoreNative) {
        g_nativeFolded = NO;
        sd_native_hider_restore(NULL);
    }
    if (plan.activateAssertion) {
        ensure_observer_installed();
        NSSet<NSString *> *ids = nativeReady ? [NSSet set] : current_decision(nil).effectiveHiddenIDs;
        return activate_hidden_assertion(ids);
    }
    if (plan.invalidateAssertion) {
        invalidate_current_assertion_only();
    }
    return YES;
}

static void reveal_original(NSString *bundleID) {
    if (native_mode_ready()) {
        if (!bundleID.length || !selected.count) {
            g_nativeFolded = NO;
            sd_native_hider_restore(NULL);
            return;
        }
        NSMutableSet<NSString *> *remaining = [selected mutableCopy];
        [remaining removeObject:bundleID];
        if (!remaining.count) {
            g_nativeFolded = NO;
            sd_native_hider_restore(NULL);
            return;
        }
        g_nativeFolded = sd_native_hider_apply(remaining, running_visible_bundles_excluding(remaining), NULL);
        return;
    }
    if (!bundleID.length || !selected.count || !folded) {
        sd_spacer_reveal();
        return;
    }
    SDMenuBarHideDecision *d = current_decision(bundleID);
    if (!d.assertionActive) {
        on_term_restore();
        return;
    }
    activate_hidden_assertion(d.effectiveHiddenIDs);
}

void sd_menubar_reveal_only(NSString *bundleID) {
    BOOL wasHidden = bundleID.length && [selected containsObject:bundleID] && sd_spacer_collapsed();
    reveal_original(bundleID);
    if (!wasHidden) return;
    // Capture verifies the actual owner and stable frame after the transition.
    // Publishing here also covers commands invoked from a cached menu.
    [NSNotificationCenter.defaultCenter postNotificationName:SDMenuBarItemsRevealed object:bundleID];
}

void sd_spacer_collapse(void) {
    if (native_mode_ready()) {
        if (selected.count) reconcile_assertion();
        return;
    }
    if (!effective_hiding_active()) return;
    reconcile_assertion();
}

void sd_menubar_restore_all(void) {
    on_term_restore();
    sd_native_hider_restore(NULL);
    selected = nil;
    g_hasHidingFolder = NO;
}

void sd_menubar_clear_folder_bundles(void) {
    selected = nil;
    g_hasHidingFolder = NO;
    reconcile_assertion();
}

void sd_menubar_set_hide_live_activities_only(BOOL hide) {
    g_hideLiveActivitiesOnly = hide;
    g_hideLiveActivitiesOnlyLoaded = YES;
    [NSUserDefaults.standardUserDefaults setBool:hide forKey:kSDHideLiveActivitiesOnlyKey];
    reconcile_assertion();
}

BOOL sd_menubar_apply_hidden_bundles(NSSet<NSString *> *ids) {
    NSSet<NSString *> *clean = clean_hidden_ids(ids);
    if (!clean.count) {
        sd_menubar_clear_folder_bundles();
        return YES;
    }
    if (!selected || ![selected isEqual:clean]) {
        [g_pendingAllowed removeAllObjects];
    }
    selected = [clean copy];
    return reconcile_assertion();
}

// Some status items publish their commands only while tracking a context menu.
// Inspect only the requested process's menu, never application windows.
