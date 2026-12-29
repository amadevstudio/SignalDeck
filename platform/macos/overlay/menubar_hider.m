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
static BOOL g_hooksInstalled = NO;
static BOOL g_observerInstalled = NO;
static BOOL g_refreshScheduled = NO;
static void *kSDRunningAppsContext = &kSDRunningAppsContext;

NSArray<NSString *> *sd_menubar_build_allowed_bundles(NSSet<NSString *> *runningIDs,
                                                      NSSet<NSString *> *pendingLaunchIDs,
                                                      NSSet<NSString *> *hiddenIDs,
                                                      NSString *selfBundleID) {
    NSMutableOrderedSet<NSString *> *allowed = [NSMutableOrderedSet orderedSet];
    [allowed addObject:@"local.signaldeck.app"];
    [allowed addObject:@"com.apple.TextInputMenuAgent"];
    [allowed addObject:@"com.apple.controlcenter"];
    [allowed addObject:@"com.apple.MenuBarAgent"];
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

static void on_term_restore(void) {
    id old = g_activeAssertion;
    g_activeAssertion = nil;
    g_lastHidden = nil;
    g_lastAllowed = nil;
    [g_pendingAllowed removeAllObjects];
    g_refreshScheduled = NO;
    folded = NO;
    invalidate_assertion(old);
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
            ![bid isEqual:@"com.apple.MenuBarAgent"]) {
            [clean addObject:bid];
        }
    }
    return clean;
}

static BOOL activate_hidden_assertion(NSSet<NSString *> *clean) {
    if (!clean.count) {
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
        if (folded && selected.count) activate_hidden_assertion(selected);
    });
}

@interface SDHideObserver : NSObject
@end
@implementation SDHideObserver
- (void)appWillLaunch:(NSNotification *)n {
    if (!folded || !selected.count) return;
    NSRunningApplication *app = n.userInfo[NSWorkspaceApplicationKey];
    NSString *bid = app.bundleIdentifier;
    if (!bid.length) return;
    if (!g_pendingAllowed) g_pendingAllowed = [NSMutableSet new];
    if ([selected containsObject:bid]) return;
    [g_pendingAllowed addObject:bid];
    if (!sd_menubar_needs_allowed_refresh([NSSet setWithObject:bid], selected, g_lastAllowed)) return;
    // Immediate activation before the launching app creates its menu bar item.
    if (NSThread.isMainThread) {
        activate_hidden_assertion(selected);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (folded && selected.count) activate_hidden_assertion(selected);
        });
    }
}
- (void)appLaunched:(NSNotification *)n {
    if (!folded || !selected.count) return;
    NSRunningApplication *app = n.userInfo[NSWorkspaceApplicationKey];
    NSString *bid = app.bundleIdentifier;
    if (!bid.length) return;
    [g_pendingAllowed removeObject:bid];
    if (!sd_menubar_needs_allowed_refresh([NSSet setWithObject:bid], selected, g_lastAllowed)) return;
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
    if (!folded || !selected.count) return;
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
        if (!folded || !selected.count) return;
        if (!sd_menubar_needs_allowed_refresh(candidates, selected, g_lastAllowed)) return;
        scheduleCoalescedRefresh();
    });
}
@end

BOOL sd_spacer_collapsed(void) { return folded; }
BOOL sd_menubar_hider_supported(void) { return menubar_api()->available; }

void sd_spacer_reveal(void) {
    on_term_restore();
}

void sd_menubar_reveal_only(NSString *bundleID) {
    if (!bundleID.length || !selected.count || !folded) {
        sd_spacer_reveal();
        return;
    }
    NSMutableSet<NSString *> *remaining = [selected mutableCopy];
    [remaining removeObject:bundleID];
    if (!remaining.count) {
        on_term_restore();
        return;
    }
    activate_hidden_assertion(remaining);
}

void sd_spacer_collapse(void) {
    if (!selected.count) return;
    activate_hidden_assertion(selected);
}

void sd_menubar_restore_all(void) {
    on_term_restore();
    selected = nil;
}

BOOL sd_menubar_apply_hidden_bundles(NSSet<NSString *> *ids) {
    NSSet<NSString *> *clean = clean_hidden_ids(ids);
    if (!clean.count) {
        sd_menubar_restore_all();
        return YES;
    }
    if (!selected || ![selected isEqual:clean]) {
        [g_pendingAllowed removeAllObjects];
    }
    selected = [clean copy];
    if (!g_observerInstalled) {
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
        g_observerInstalled = YES;
    }
    return activate_hidden_assertion(clean);
}

// Some status items publish their commands only while tracking a context menu.
// Inspect only the requested process's menu, never application windows.
