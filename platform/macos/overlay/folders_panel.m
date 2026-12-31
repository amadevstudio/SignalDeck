#import "folders_panel_internal.h"
#include "../log.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <dlfcn.h>

typedef Boolean (*SDCoreDockGetAutoHideFn)(void);
typedef void (*SDCoreDockSetAutoHideFn)(Boolean);

static SDCoreDockGetAutoHideFn sd_core_dock_get_autohide(void) {
    static SDCoreDockGetAutoHideFn fn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ fn = (SDCoreDockGetAutoHideFn)dlsym(RTLD_DEFAULT, "CoreDockGetAutoHideEnabled"); });
    return fn;
}

static SDCoreDockSetAutoHideFn sd_core_dock_set_autohide(void) {
    static SDCoreDockSetAutoHideFn fn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ fn = (SDCoreDockSetAutoHideFn)dlsym(RTLD_DEFAULT, "CoreDockSetAutoHideEnabled"); });
    return fn;
}

#import "folder_events.h"

@interface SDFoldersCoordinator ()
@property(nonatomic,strong) dispatch_queue_t helperQueue;
@property(nonatomic,strong) NSMutableDictionary *templates;
@property(nonatomic,strong) NSMutableSet<NSString *> *pendingIcons;
@property(nonatomic) BOOL iconBatchActive;
@property(nonatomic,copy) dispatch_block_t scheduledCapture;
@property(nonatomic) BOOL revealPending;
@property(nonatomic) NSUInteger observationGeneration;
@property(nonatomic,copy) NSArray<SDStatusIconObservation *> *observations;
@property(nonatomic,strong) NSMutableDictionary<NSString *,NSDictionary *> *requestedHelpers;
@property(nonatomic,strong) NSMutableSet<NSNumber *> *terminatingPIDs;
@property(nonatomic,strong) NSMutableSet<NSNumber *> *handledLaunchPIDs;
@property(nonatomic,strong) NSMutableSet<NSNumber *> *handledTerminatedPIDs;
@property(nonatomic) BOOL observingRunningApps;
@end

static void *kSDFoldersRunningAppsContext = &kSDFoldersRunningAppsContext;

static NSString *helperBinaryPath(void) {
    NSString *bundled = [NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Contents/MacOS/sd-folder-helper"].path;
    return bundled;
}

static NSString *bundleIDForPath(NSString *path) {
    if (!path.length) return @"";
    if ([path.pathExtension.lowercaseString isEqual:@"app"]) {
        NSBundle *b = [NSBundle bundleWithPath:path];
        if (b.bundleIdentifier.length) return b.bundleIdentifier;
    }
    return @"";
}

static BOOL isAppRunning(SDFolderItem *item) {
    if (!item.bundleID.length) return NO;
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if ([app.bundleIdentifier isEqual:item.bundleID]) return YES;
    }
    return NO;
}

@interface SDRunningDotView : NSView
@end
@implementation SDRunningDotView
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [[NSColor.labelColor colorWithAlphaComponent:0.55] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:self.bounds] fill];
}
@end

@implementation SDFoldersCoordinator

- (instancetype)init {
    if ((self = [super init])) {
        _store = [[SDFolderStore alloc] initWithFileURL:[SDFolderStore defaultFileURL]];
        _statusItems = [NSMutableDictionary new];
        _iconCache = [NSMutableDictionary new];
        _templates = [NSMutableDictionary new];
        _pendingIcons = [NSMutableSet new];
        _helperQueue = dispatch_queue_create("local.signaldeck.folder-build", DISPATCH_QUEUE_SERIAL);
        _requestedHelpers = [NSMutableDictionary new];
        _terminatingPIDs = [NSMutableSet new];
        _handledLaunchPIDs = [NSMutableSet new];
        _handledTerminatedPIDs = [NSMutableSet new];
    }
    return self;
}

- (void)dealloc {
    if (_observingRunningApps) {
        [NSWorkspace.sharedWorkspace removeObserver:self
                                         forKeyPath:@"runningApplications"
                                            context:kSDFoldersRunningAppsContext];
        _observingRunningApps = NO;
    }
}

- (NSArray<NSRunningApplication *> *)liveRunningApplications {
    NSArray<NSRunningApplication *> *all = NSWorkspace.sharedWorkspace.runningApplications;
    if (self.terminatingPIDs.count) {
        NSMutableSet<NSNumber *> *present = [NSMutableSet setWithCapacity:all.count];
        for (NSRunningApplication *a in all) {
            if (!a.terminated) [present addObject:@(a.processIdentifier)];
        }
        [self.terminatingPIDs intersectSet:present];
    }
    NSMutableArray<NSRunningApplication *> *live = [NSMutableArray arrayWithCapacity:all.count];
    for (NSRunningApplication *a in all) {
        if (a.terminated) continue;
        if ([self.terminatingPIDs containsObject:@(a.processIdentifier)]) continue;
        [live addObject:a];
    }
    return live;
}

- (NSSet<NSString *> *)runningBundleIDs {
    NSMutableSet<NSString *> *ids = [NSMutableSet new];
    for (NSRunningApplication *a in [self liveRunningApplications]) {
        if (a.bundleIdentifier.length) [ids addObject:a.bundleIdentifier];
    }
    return ids;
}

- (NSSet<NSString *> *)runningAppPaths {
    NSMutableSet<NSString *> *paths = [NSMutableSet new];
    for (NSRunningApplication *a in [self liveRunningApplications]) {
        NSString *p = a.bundleURL.path;
        if (p.length) [paths addObject:[p stringByStandardizingPath]];
    }
    return paths;
}

- (NSArray<NSRunningApplication *> *)runningInstancesForBundleID:(NSString *)bundleID {
    if (!bundleID.length) return @[];
    NSArray<NSRunningApplication *> *apps = sd_menubar_instances_for_bundle(bundleID);
    if (!apps.count) return @[];
    NSMutableArray<NSRunningApplication *> *live = [NSMutableArray arrayWithCapacity:apps.count];
    for (NSRunningApplication *a in apps) {
        if (a.terminated) continue;
        if ([self.terminatingPIDs containsObject:@(a.processIdentifier)]) continue;
        [live addObject:a];
    }
    return live;
}

- (NSArray<SDFolderItem *> *)visibleMenuBarItemsForFolder:(SDFolder *)folder {
    if (!folder) return @[];
    return sd_folder_visible_menubar_items(folder.items, [self runningBundleIDs], [self runningAppPaths]);
}

- (BOOL)folder:(SDFolder *)folder containsApp:(NSRunningApplication *)app {
    if (!folder || !app) return NO;
    NSString *bid = app.bundleIdentifier;
    NSString *stdPath = app.bundleURL.path.length ? [app.bundleURL.path stringByStandardizingPath] : nil;
    for (SDFolderItem *item in folder.items) {
        if (bid.length && [item.bundleID isEqual:bid]) return YES;
        if (stdPath.length && item.path.length && [[item.path stringByStandardizingPath] isEqual:stdPath]) return YES;
    }
    return NO;
}

- (void)start {
    if (![self.store load]) {
        NSLog(@"SignalDeck: folder configuration unavailable, keeping Dock pins unchanged");
        return;
    }
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(originalsRevealed:)
        name:SDMenuBarItemsRevealed object:nil];
    NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
    [workspace addObserver:self selector:@selector(serviceActivated:) name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [workspace addObserver:self selector:@selector(serviceActivated:) name:NSWorkspaceDidDeactivateApplicationNotification object:nil];
    [workspace addObserver:self selector:@selector(iconsAfterWake:) name:NSWorkspaceDidWakeNotification object:nil];
    NSDistributedNotificationCenter *dnc = NSDistributedNotificationCenter.defaultCenter;
    [dnc addObserver:self selector:@selector(onDockFolderClicked:) name:kClickedNotification object:nil];
    [dnc addObserver:self selector:@selector(onDockFolderDropped:) name:kDroppedNotification object:nil];
    [dnc addObserver:self selector:@selector(onAppearanceChanged:) name:@"AppleInterfaceThemeChangedNotification" object:nil];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self
                                                       selector:@selector(onAppLaunched:)
                                                           name:NSWorkspaceDidLaunchApplicationNotification
                                                         object:nil];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(onServiceTerminated:)
        name:NSWorkspaceDidTerminateApplicationNotification object:nil];
    if (!self.observingRunningApps) {
        [NSWorkspace.sharedWorkspace addObserver:self
                                      forKeyPath:@"runningApplications"
                                         options:NSKeyValueObservingOptionNew | NSKeyValueObservingOptionOld
                                         context:kSDFoldersRunningAppsContext];
        self.observingRunningApps = YES;
    }
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(onHostWillTerminate:)
        name:NSApplicationWillTerminateNotification object:nil];
    [dnc addObserver:self selector:@selector(helperReady:) name:kSDFolderReady object:nil];
    [dnc postNotificationName:kSDHostReady object:nil userInfo:nil deliverImmediately:YES];
    [self syncAll];
}

- (void)onAppearanceChanged:(NSNotification *)note {
    (void)note;
    NSURL *dir = [SDFolderStore defaultHelpersDirectory];
    NSArray<SDFolder *> *snapshot = self.store.folders.copy;
    dispatch_async(self.helperQueue, ^{ @autoreleasepool {
        for (SDFolder *f in snapshot) {
            if (f.surface == SDFolderSurfaceMenuBar) continue;
            sd_dock_folder_write_live_icon(f, dir);
        }
    }});
}

- (void)helperReady:(NSNotification *)note {
    NSString *fid=note.object;
    if (![SDFolderStore isValidFolderID:fid] || ![self.store folderWithID:fid]) return;
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:kSDHostReady object:fid userInfo:nil deliverImmediately:YES];
    NSString *label=self.lastDockBadges[fid];
    if (label) sd_dock_folder_send_badge(fid,label);
    else [self refreshDockBadges];
}

- (void)restoreDockAutoHideIfNeeded {
    if (!self.suspendedDockAutoHide) return;
    self.suspendedDockAutoHide = NO;
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"local.signaldeck.app"]) return;
    SDCoreDockSetAutoHideFn setFn = sd_core_dock_set_autohide();
    sd_logf("dock-drag", "restoreDockAutoHide setFn=%d", setFn != NULL);
    if (setFn) setFn(true);
}

- (void)suspendDockAutoHideIfNeeded {
    if (self.suspendedDockAutoHide) return;
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"local.signaldeck.app"]) return;
    SDCoreDockGetAutoHideFn getFn = sd_core_dock_get_autohide();
    SDCoreDockSetAutoHideFn setFn = sd_core_dock_set_autohide();
    BOOL cur = (getFn != NULL) ? (BOOL)getFn() : NO;
    sd_logf("dock-drag", "suspendDockAutoHide cur=%d", cur);
    if (getFn && setFn && cur) {
        self.suspendedDockAutoHide = YES;
        setFn(false);
    }
}

- (void)onHostWillTerminate:(NSNotification *)note {
    (void)note;
    [self restoreDockAutoHideIfNeeded];
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    if (context != kSDFoldersRunningAppsContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    NSDictionary<NSKeyValueChangeKey, id> *snap = change.copy;
    if (NSThread.isMainThread) {
        [self handleRunningApplicationsChange:snap];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self handleRunningApplicationsChange:snap];
        });
    }
}

- (void)handleRunningApplicationsChange:(NSDictionary<NSKeyValueChangeKey, id> *)change {
    NSArray *oldRaw = [change[NSKeyValueChangeOldKey] isKindOfClass:NSArray.class] ? change[NSKeyValueChangeOldKey] : nil;
    NSArray *newRaw = [change[NSKeyValueChangeNewKey] isKindOfClass:NSArray.class] ? change[NSKeyValueChangeNewKey] : nil;
    NSMutableSet<NSNumber *> *oldPIDs = [NSMutableSet setWithCapacity:oldRaw.count];
    NSMutableSet<NSNumber *> *newPIDs = [NSMutableSet setWithCapacity:newRaw.count];
    for (id obj in oldRaw) {
        if ([obj isKindOfClass:NSRunningApplication.class]) [oldPIDs addObject:@(((NSRunningApplication *)obj).processIdentifier)];
    }
    for (id obj in newRaw) {
        if ([obj isKindOfClass:NSRunningApplication.class]) [newPIDs addObject:@(((NSRunningApplication *)obj).processIdentifier)];
    }
    NSMutableArray<NSRunningApplication *> *removed = [NSMutableArray new];
    for (id obj in oldRaw) {
        if (![obj isKindOfClass:NSRunningApplication.class]) continue;
        NSRunningApplication *app = obj;
        if (![newPIDs containsObject:@(app.processIdentifier)]) [removed addObject:app];
    }
    NSMutableArray<NSRunningApplication *> *added = [NSMutableArray new];
    for (id obj in newRaw) {
        if (![obj isKindOfClass:NSRunningApplication.class]) continue;
        NSRunningApplication *app = obj;
        if (![oldPIDs containsObject:@(app.processIdentifier)]) [added addObject:app];
    }
    if (removed.count) [self handleAppsTerminated:removed];
    if (added.count) [self handleAppsLaunched:added];
}

- (void)handleAppsTerminated:(NSArray<NSRunningApplication *> *)apps {
    if (!apps.count) return;
    if (self.handledTerminatedPIDs.count > 256) [self.handledTerminatedPIDs removeAllObjects];
    BOOL matchedMenuBar = NO;
    BOOL hitActivePopup = NO;
    SDFolder *active = (self.popup.visible && !self.trackingService && !self.activeFromDock)
        ? [self.store folderWithID:self.activeFolderID]
        : nil;
    NSMutableSet<NSString *> *matchedBundles = [NSMutableSet new];
    for (NSRunningApplication *app in apps) {
        pid_t pid = app.processIdentifier;
        if (pid > 0) {
            NSNumber *pidKey = @(pid);
            if ([self.handledTerminatedPIDs containsObject:pidKey]) continue;
            [self.handledTerminatedPIDs addObject:pidKey];
            [self.handledLaunchPIDs removeObject:pidKey];
            [self.terminatingPIDs addObject:pidKey];
        }
        sd_forget_service_menu(app.bundleIdentifier, pid);
        for (SDFolder *folder in self.store.folders) {
            if (folder.surface == SDFolderSurfaceDock) continue;
            if ([self folder:folder containsApp:app]) {
                matchedMenuBar = YES;
                if (app.bundleIdentifier.length) [matchedBundles addObject:app.bundleIdentifier];
                break;
            }
        }
        if (active && !hitActivePopup) {
            if ([self folder:active containsApp:app]) {
                hitActivePopup = YES;
            } else {
                for (SDFolderTileButton *tile in self.tiles) {
                    if ((pid > 0 && tile.itemPID == pid) ||
                        (app.bundleIdentifier.length && [tile.itemBundleID isEqual:app.bundleIdentifier])) {
                        hitActivePopup = YES;
                        break;
                    }
                }
            }
        }
    }
    if (matchedMenuBar) {
        [self syncMenuBarItems];
        [self syncMenuBarDragTap];
        NSSet *liveIDs = [self liveBundleIDs];
        [self observeStatusItems:liveIDs];
        for (NSString *bid in matchedBundles) {
            if ([liveIDs containsObject:bid]) [self statusIconChanged:bid];
        }
    }
    if (hitActivePopup && active) {
        if (![self visibleMenuBarItemsForFolder:active].count) [self closePopup];
        else [self renderPopup];
    }
}

- (void)handleAppsLaunched:(NSArray<NSRunningApplication *> *)apps {
    if (!apps.count) return;
    if (self.handledLaunchPIDs.count > 256) [self.handledLaunchPIDs removeAllObjects];
    BOOL matchedMenuBar = NO;
    BOOL hitActivePopup = NO;
    SDFolder *active = (self.popup.visible && !self.activeFromDock && !self.trackingService)
        ? [self.store folderWithID:self.activeFolderID]
        : nil;
    for (NSRunningApplication *app in apps) {
        pid_t pid = app.processIdentifier;
        if (pid > 0) {
            NSNumber *pidKey = @(pid);
            if ([self.handledLaunchPIDs containsObject:pidKey]) continue;
            [self.handledLaunchPIDs addObject:pidKey];
            [self.terminatingPIDs removeObject:pidKey];
            [self.handledTerminatedPIDs removeObject:pidKey];
        }
        for (SDFolder *folder in self.store.folders) {
            if (folder.surface == SDFolderSurfaceDock) continue;
            if ([self folder:folder containsApp:app]) {
                matchedMenuBar = YES;
            }
        }
        if (active && [self folder:active containsApp:app]) hitActivePopup = YES;
    }
    if (!matchedMenuBar) return;
    // Hydrate disk icon cache before building the status item so relaunched apps never flash a static .app icon.
    [self syncHiddenMenuBarBundles];
    [self syncMenuBarItems];
    [self syncMenuBarDragTap];
    if (hitActivePopup) [self renderPopup];
}

- (void)onServiceTerminated:(NSNotification *)note {
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    if (app) [self handleAppsTerminated:@[app]];
}

- (void)onAppLaunched:(NSNotification *)note {
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    if (app) [self handleAppsLaunched:@[app]];
}

- (void)shutdown {
    [self restoreDockAutoHideIfNeeded];
    self.syncToken++;
    [self.pendingIcons removeAllObjects];
    if (self.scheduledCapture) dispatch_block_cancel(self.scheduledCapture);
    self.scheduledCapture = nil;
    self.revealPending = NO;
    [self observeStatusItems:[NSSet set]];
    [self.requestedHelpers removeAllObjects];
    [self closePopup];
    sd_menubar_set_folder_hover_handler(nil);
    self.hoveredStatusFolderID = nil;
    [self.badgeTimer invalidate];
    self.badgeTimer = nil;
    for (NSStatusItem *si in self.statusItems.allValues) {
        [NSStatusBar.systemStatusBar removeStatusItem:si];
    }
    [self.statusItems removeAllObjects];
    [NSDistributedNotificationCenter.defaultCenter removeObserver:self];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
    if (self.observingRunningApps) {
        [NSWorkspace.sharedWorkspace removeObserver:self
                                         forKeyPath:@"runningApplications"
                                            context:kSDFoldersRunningAppsContext];
        self.observingRunningApps = NO;
    }
    [self stopMenuBarDragTap];
    [self.managerWindow orderOut:nil];
    self.managerWindow = nil;
    sd_menubar_restore_all();
}

- (void)commitFolderChange:(SDFolder *)folder closeIfEmpty:(BOOL)closeIfEmpty animatePath:(NSString *)animatePath {
    if (!folder) return;
    if (animatePath.length) self.recentlyAddedPath = animatePath;
    [self.store save];
    if (folder.surface != SDFolderSurfaceMenuBar) {
        [self regenerateHelper:folder];
    }
    [self syncMenuBarItems];
    [self syncHiddenMenuBarBundles];
    [self syncBadgeTimer];
    [self syncMenuBarDragTap];
    if ([self.activeFolderID isEqual:folder.folderID] && self.popup.visible) {
        BOOL empty = (folder.surface != SDFolderSurfaceDock && !self.activeFromDock)
            ? ![self visibleMenuBarItemsForFolder:folder].count
            : !folder.items.count;
        if (closeIfEmpty && empty) [self closePopup];
        else [self renderPopup];
    }
    if (self.managerWindow.visible || self.embeddedScroll.window.visible) [self reloadManager];
}

- (void)syncAll {
    [self syncMenuBarItems];
    [self syncDockHelpers];
    [self syncHiddenMenuBarBundles];
    [self syncBadgeTimer];
    [self syncMenuBarDragTap];
    if (self.managerWindow.visible || self.embeddedScroll.window.visible) [self reloadManager];
}

- (NSImage *)statusImageForBundle:(NSString *)bid path:(NSString *)path {
    NSImage *image = self.iconCache[bid];
    if (image || !path.length) return image;
    // Keep template fallbacks separate: only a real capture satisfies warm-up.
    if (!self.templates[path]) self.templates[path] = sd_bundle_tray_template_icon(path) ?: NSNull.null;
    id fallback = self.templates[path];
    return fallback == NSNull.null ? nil : fallback;
}

- (NSDictionary *)previewIconsForFolder:(SDFolder *)folder {
    if (!folder.useLiveIcons || folder.surface == SDFolderSurfaceDock) return @{};
    NSArray<SDFolderItem *> *visible = [self visibleMenuBarItemsForFolder:folder];
    NSMutableDictionary *images = [NSMutableDictionary new];
    for (NSUInteger i = 0; i < MIN(4, visible.count); i++) {
        SDFolderItem *item = visible[i];
        if (item.bundleID.length) images[item.bundleID] = [self statusImageForBundle:item.bundleID path:item.path];
    }
    return images;
}

- (NSSet *)liveBundleIDs {
    NSMutableSet *ids = [NSMutableSet new];
    for (SDFolder *folder in self.store.folders) {
        if (folder.surface == SDFolderSurfaceDock || !folder.useLiveIcons) continue;
        for (SDFolderItem *item in [self visibleMenuBarItemsForFolder:folder]) {
            if (item.bundleID.length) [ids addObject:item.bundleID];
        }
    }
    return ids;
}

- (void)observeStatusItems:(NSSet *)ids {
    NSUInteger generation = ++self.observationGeneration;
    self.observations = nil;
    if (!ids.count || !AXIsProcessTrusted()) return;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableArray *watches = [NSMutableArray new];
        for (NSString *bid in ids) {
            SDStatusIconObservation *watch = [SDStatusIconObservation observeBundle:bid changed:^{
                [weakSelf statusIconChanged:bid];
            }];
            if (watch) [watches addObject:watch];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != weakSelf.observationGeneration) return;
            weakSelf.observations = watches;
            for (SDStatusIconObservation *watch in watches) [watch start];
        });
    });
}

- (void)originalsRevealed:(NSNotification *)note {
    // Assessment mode may suppress AX access entirely until the user reveals originals.
    NSMutableSet *ids = [[self.store hiddenMenuBarBundleIDs] mutableCopy];
    if (note.object) [ids intersectSet:[NSSet setWithObject:note.object]];
    [ids intersectSet:[self liveBundleIDs]];
    if (!ids.count) return;
    [self.pendingIcons unionSet:ids];
    if (self.revealPending) return;
    self.revealPending = YES;
    if (self.scheduledCapture) dispatch_block_cancel(self.scheduledCapture);
    self.scheduledCapture = nil;
    [self scheduleIconChanges];
}

- (void)serviceActivated:(NSNotification *)note {
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    [self statusIconChanged:app.bundleIdentifier];
}

- (void)iconsAfterWake:(NSNotification *)note {
    (void)note;
    [self syncMenuBarItems];
    NSSet *ids = [self liveBundleIDs];
    [self observeStatusItems:ids];
    for (NSString *bid in ids) [self statusIconChanged:bid];
}

- (void)statusIconChanged:(NSString *)bid {
    if (!bid.length || ![[self liveBundleIDs] containsObject:bid]) return;
    [self.pendingIcons addObject:bid];
    [self scheduleIconChanges];
}

- (void)scheduleIconChanges {
    if (!self.pendingIcons.count || self.iconBatchActive || self.scheduledCapture) return;
    // The clock releases the hiding assertion for at least 500 ms. Leave time
    // for the capture adapter to verify the position twice before it closes.
    int64_t delay = self.revealPending ? 100 : 350;
    __weak typeof(self) weakSelf = self;
    self.scheduledCapture = dispatch_block_create(0, ^{
        SDFoldersCoordinator *owner = weakSelf;
        owner.scheduledCapture = nil;
        owner.revealPending = NO;
        [owner.pendingIcons intersectSet:[owner liveBundleIDs]];
        NSSet *ids = owner.pendingIcons.copy;
        [owner.pendingIcons removeAllObjects];
        if (!ids.count) return;
        owner.iconBatchActive = YES;
        NSUInteger token = owner.syncToken;
        [owner loadIcons:ids completion:^(NSDictionary *icons, NSDictionary *badges) {
            owner.iconBatchActive = NO;
            if (token == owner.syncToken) [owner applyIcons:icons badges:badges];
            [owner scheduleIconChanges];
        }];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay*NSEC_PER_MSEC), dispatch_get_main_queue(), self.scheduledCapture);
}

- (void)refreshLiveFolderIconsForID:(NSString *)fid {
    if (!fid.length) return;
    SDFolder *folder = [self.store folderWithID:fid];
    if (!folder || !folder.useLiveIcons) return;
    NSArray<SDFolderItem *> *visible = [self visibleMenuBarItemsForFolder:folder];
    for (NSUInteger i = 0; i < MIN(4, visible.count); i++) {
        [self statusIconChanged:visible[i].bundleID];
    }
}

- (void)syncStatusHoverMonitor {
    BOOL needHover = NO;
    for (NSString *fid in self.statusItems) {
        SDFolder *f = [self.store folderWithID:fid];
        if (f && f.useLiveIcons && f.items.count) { needHover = YES; break; }
    }
    self.hoveredStatusFolderID = nil;
    if (!needHover) {
        sd_menubar_set_folder_hover_handler(nil);
        return;
    }
    __weak typeof(self) weakSelf = self;
    sd_menubar_set_folder_hover_handler(^BOOL(NSPoint loc, BOOL inStrip, BOOL dragging) {
        SDFoldersCoordinator *coord = weakSelf;
        if (!coord) return NO;
        if (inStrip) {
            for (NSString *fid in coord.statusItems) {
                NSWindow *window = coord.statusItems[fid].button.window;
                if (!window.visible || !NSPointInRect(loc, window.frame)) continue;
                if (!dragging && ![fid isEqual:coord.hoveredStatusFolderID]) {
                    coord.hoveredStatusFolderID = fid;
                    [coord refreshLiveFolderIconsForID:fid];
                }
                return YES;
            }
        }
        if (coord.hoveredStatusFolderID) coord.hoveredStatusFolderID = nil;
        return NO;
    });
}

- (void)syncMenuBarItems {
    NSMutableSet *keep = [NSMutableSet new];
    for (SDFolder *f in self.store.folders) {
        if (f.surface != SDFolderSurfaceMenuBar && f.surface != SDFolderSurfaceBoth) continue;
        NSArray<SDFolderItem *> *visible = [self visibleMenuBarItemsForFolder:f];
        // Don't clutter the menu bar with a folder that has no running apps.
        if (!visible.count) continue;
        [keep addObject:f.folderID];
        NSStatusItem *si = self.statusItems[f.folderID];
        if (!si) {
            si = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
            si.autosaveName = [NSString stringWithFormat:@"SignalDeck.Folder.%@", f.folderID];
            si.button.target = self;
            si.button.action = @selector(onStatusItemClick:);
            [si.button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
            si.button.identifier = f.folderID;
            SDFolderStatusDropView *drop = [[SDFolderStatusDropView alloc] initWithFrame:si.button.bounds];
            drop.folderID = f.folderID;
            drop.targetButton = si.button;
            __weak typeof(self) weakSelf = self;
            NSString *fid = f.folderID;
            drop.onEnter = ^{
                [weakSelf refreshLiveFolderIconsForID:fid];
            };
            drop.onDropURLs = ^BOOL(NSString *fid, NSArray<NSURL *> *urls) {
                SDFolder *target = [weakSelf.store folderWithID:fid];
                if (!target) return NO;
                BOOL added = NO;
                for (NSURL *url in urls) {
                    NSBundle *b = [NSBundle bundleWithURL:url];
                    NSString *bid = b.bundleIdentifier ?: @"";
                    NSString *name = [url.lastPathComponent stringByDeletingPathExtension];
                    if ([target addItem:[[SDFolderItem alloc] initWithPath:url.path bundleID:bid name:name]]) added = YES;
                }
                if (added) {
                    [weakSelf commitFolderChange:target closeIfEmpty:NO animatePath:urls.lastObject.path];
                }
                return added;
            };
            drop.onDropFolderItem = ^BOOL(NSString *dstFID, NSDictionary *info) {
                return [weakSelf transfer:info to:dstFID];
            };
            [si.button addSubview:drop];
            self.statusItems[f.folderID] = si;
        }
        NSImage *img = sd_folder_preview_items(visible, 20, [self previewIconsForFolder:f]);
        img.template = NO;
        si.button.image = img;
        si.button.imagePosition = NSImageOnly;
        si.button.toolTip = f.name;
        for (NSView *sub in si.button.subviews) {
            if ([sub isKindOfClass:SDFolderStatusDropView.class]) sub.frame = si.button.bounds;
        }
    }
    for (NSString *fid in self.statusItems.allKeys.copy) {
        if (![keep containsObject:fid]) {
            [NSStatusBar.systemStatusBar removeStatusItem:self.statusItems[fid]];
            [self.statusItems removeObjectForKey:fid];
        }
    }
    [self syncStatusHoverMonitor];
}

- (BOOL)transfer:(NSDictionary *)info to:(NSString *)fid {
    if (![SDFolderStore isValidFolderID:info[@"folderID"]]) return NO;
    SDFolder *src=[self.store folderWithID:info[@"folderID"]];
    SDFolder *dst=[self.store folderWithID:fid];
    NSString *key=info[@"path"];
    if (![key isKindOfClass:NSString.class] || !key.length) key=info[@"bundleID"];
    if (![key isKindOfClass:NSString.class] || ![self.store transferItem:key from:src to:dst]) return NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self syncAll];
        BOOL srcEmpty = (src.surface != SDFolderSurfaceDock && !self.activeFromDock)
            ? ![self visibleMenuBarItemsForFolder:src].count
            : !src.items.count;
        if (srcEmpty && [self.activeFolderID isEqual:src.folderID]) [self closePopup];
        else if (self.popup.visible) [self renderPopup];
    });
    return YES;
}

- (void)syncDockHelpers {
    for (SDFolder *folder in self.store.folders) [self regenerateHelper:folder];
}

- (void)cacheLiveIcons:(NSDictionary<NSString *, NSImage *> *)icons {
    if (!icons.count) return;
    [self.iconCache addEntriesFromDictionary:icons];
    NSURL *cacheDir = sd_default_icon_cache_directory();
    NSDictionary<NSString *, NSImage *> *snap = icons.copy;
    dispatch_async(self.helperQueue, ^{
        for (NSString *bid in snap) {
            sd_save_cached_menubar_icon(bid, snap[bid], cacheDir);
        }
    });
}

- (void)syncHiddenMenuBarBundles {
    NSUInteger token=++self.syncToken;
    NSSet *hidden=[self.store hiddenMenuBarBundleIDs];
    BOOL anyHideOriginals = hidden.count > 0;
    if (!anyHideOriginals) {
        for (SDFolder *folder in self.store.folders) {
            if (folder.surface != SDFolderSurfaceDock && folder.hideOriginals) {
                anyHideOriginals = YES;
                break;
            }
        }
    }
    sd_menubar_set_has_hiding_folder(anyHideOriginals);
    [self.templates removeAllObjects];
    NSSet *ids = [self liveBundleIDs];
    for (NSString *key in self.iconCache.allKeys) if (![ids containsObject:key]) [self.iconCache removeObjectForKey:key];
    // Hydrate from disk cache immediately so restarts never flash plain .app icons.
    NSMutableSet *missingFromMem = [ids mutableCopy];
    [missingFromMem minusSet:[NSSet setWithArray:self.iconCache.allKeys]];
    if (missingFromMem.count) {
        NSDictionary *diskIcons = sd_load_cached_menubar_icons(missingFromMem, sd_default_icon_cache_directory());
        if (diskIcons.count) {
            [self.iconCache addEntriesFromDictionary:diskIcons];
            [self syncMenuBarItems];
        }
    }
    __weak typeof(self) weakSelf=self;
    sd_prepare_service_menus(ids, ^{ [weakSelf closePopup]; });
    NSMutableSet *missing = [ids mutableCopy];
    [missing minusSet:[NSSet setWithArray:self.iconCache.allKeys]];
    if (!hidden.count) {
        sd_menubar_clear_folder_bundles();
    } else if (!missing.count || sd_spacer_collapsed()) {
        // Cache misses must never lift an existing hiding assertion.
        sd_menubar_apply_hidden_bundles(hidden);
    }
    // Give newly launched processes a chance to publish their status items.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 450*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (token == self.syncToken) [self observeStatusItems:ids];
    });
    [self warmIcons:ids beforeHiding:hidden token:token attempts:3];
}

- (void)warmIcons:(NSSet *)ids beforeHiding:(NSSet *)hidden token:(NSUInteger)token attempts:(NSUInteger)attempts {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,450*NSEC_PER_MSEC),dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        sd_menubar_icons(ids, ^(NSDictionary *icons) {
            dispatch_async(dispatch_get_main_queue(), ^{
                // Preserve late captures only for active services with no newer image.
                if (token != self.syncToken) {
                    NSSet *current = [self liveBundleIDs];
                    NSMutableDictionary *missing = [NSMutableDictionary new];
                    for (NSString *bid in icons)
                        if ([current containsObject:bid] && !self.iconCache[bid]) missing[bid] = icons[bid];
                    if (missing.count) [self applyIcons:missing badges:nil];
                    return;
                }
                if (icons.count) [self applyIcons:icons badges:nil];
                NSMutableSet *missing=[ids mutableCopy];
                [missing minusSet:[NSSet setWithArray:self.iconCache.allKeys]];
                if (missing.count && attempts>1 && CGPreflightScreenCaptureAccess())
                    [self warmIcons:missing beforeHiding:hidden token:token attempts:attempts-1];
                else if (hidden.count) sd_menubar_apply_hidden_bundles(hidden);
            });
        });
    });
}

void sd_folder_animate_hover(NSStatusBarButton *btn, BOOL active) {
    if (!btn) return;
    btn.wantsLayer = YES;
    btn.highlighted = active;
    CALayer *layer = btn.layer;
    NSRect b = btn.bounds;
    layer.anchorPoint = CGPointMake(0.5, 0.5);
    layer.position = CGPointMake(NSMidX(b), NSMidY(b));
    [CATransaction begin];
    [CATransaction setAnimationDuration:0.16];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
    layer.transform = active ? CATransform3DMakeScale(1.18, 1.18, 1.0) : CATransform3DIdentity;
    [CATransaction commit];
}

void sd_folder_animate_absorb(NSStatusBarButton *btn) {
    if (!btn) return;
    btn.wantsLayer = YES;
    btn.highlighted = NO;
    CALayer *layer = btn.layer;
    NSRect b = btn.bounds;
    layer.anchorPoint = CGPointMake(0.5, 0.5);
    layer.position = CGPointMake(NSMidX(b), NSMidY(b));
    layer.transform = CATransform3DIdentity;
    CAKeyframeAnimation *pop = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    pop.values = @[@1.18, @0.84, @1.10, @0.97, @1.0];
    pop.keyTimes = @[@0.0, @0.28, @0.58, @0.80, @1.0];
    pop.duration = 0.42;
    pop.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [layer addAnimation:pop forKey:@"sdFolderAbsorb"];
}

- (void)stopMenuBarDragTap {
    if (self.dockDragSpringBlock) { dispatch_block_cancel(self.dockDragSpringBlock); self.dockDragSpringBlock = nil; }
    if (self.cmdDragHoverButton) { sd_folder_animate_hover(self.cmdDragHoverButton, NO); self.cmdDragHoverButton = nil; }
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

static NSString *folderIDAtAppKitPoint(SDFoldersCoordinator *coord, NSPoint pt, NSStatusBarButton **outBtn) {
    NSMutableDictionary<NSString *, NSValue *> *frames = [NSMutableDictionary dictionaryWithCapacity:coord.statusItems.count];
    for (NSString *fid in coord.statusItems) {
        NSStatusItem *si = coord.statusItems[fid];
        if (!si.button.window) continue;
        frames[fid] = [NSValue valueWithRect:si.button.window.frame];
    }
    NSString *hit = sd_folder_id_at_point(frames, pt);
    if (hit && outBtn) *outBtn = coord.statusItems[hit].button;
    return hit;
}

BOOL sd_popup_should_dismiss_on_mouse_down(NSPoint mousePt,
                                           NSRect popupFrame,
                                           BOOL activeFromDock,
                                           BOOL inDockStrip,
                                           BOOL isRightClick) {
    if (!NSIsEmptyRect(popupFrame) && NSPointInRect(mousePt, popupFrame)) return NO;
    // Keep Dock folder popup open when user left-clicks in Dock strip so they can drag
    // an app from Dock straight into the open popup (plain clicks dismiss on mouseUp).
    if (!isRightClick && activeFromDock && inDockStrip) return NO;
    return YES;
}

NSString *sd_dock_folder_drop_target(NSPoint dropPt,
                                     NSDictionary<NSString *, NSValue *> *liveRects,
                                     NSDictionary<NSString *, NSValue *> *initialRects,
                                     NSString *activePopupFolderID,
                                     NSRect activePopupFrame,
                                     NSString *recentHoverFID,
                                     NSTimeInterval recentHoverAge) {
    if (activePopupFolderID.length && !NSIsEmptyRect(activePopupFrame) &&
        NSPointInRect(dropPt, NSInsetRect(activePopupFrame, -8, -8))) {
        return activePopupFolderID;
    }
    for (NSString *fid in liveRects) {
        NSRect r = liveRects[fid].rectValue;
        if (!NSIsEmptyRect(r) && NSPointInRect(dropPt, NSInsetRect(r, -8, -8))) {
            return fid;
        }
    }
    // Dock.app slides the folder tile sideways by ~60pt the moment a dragged Dock icon
    // approaches it; checking the initial pre-drag tile rect defeats that dodge.
    for (NSString *fid in initialRects) {
        NSRect r = initialRects[fid].rectValue;
        if (!NSIsEmptyRect(r) && NSPointInRect(dropPt, NSInsetRect(r, -4, -6))) {
            return fid;
        }
    }
    if (recentHoverFID.length && recentHoverAge >= 0 && recentHoverAge <= 0.35) {
        NSValue *v = liveRects[recentHoverFID] ?: initialRects[recentHoverFID];
        if (v) {
            NSRect r = v.rectValue;
            if (!NSIsEmptyRect(r) && NSPointInRect(dropPt, NSInsetRect(r, -38, -28))) {
                return recentHoverFID;
            }
        }
    }
    return nil;
}

NSString *sd_dock_folder_drop_target_with_hover(NSPoint dropPt,
                                                NSDictionary<NSString *, NSValue *> *folderRects,
                                                NSString *activePopupFolderID,
                                                NSRect activePopupFrame,
                                                NSString *recentHoverFID,
                                                NSTimeInterval recentHoverAge) {
    return sd_dock_folder_drop_target(dropPt, folderRects, nil, activePopupFolderID, activePopupFrame, recentHoverFID, recentHoverAge);
}

NSString *sd_dock_folder_drop_target_id(NSPoint dropPt,
                                         NSDictionary<NSString *, NSValue *> *folderRects,
                                         NSString *activePopupFolderID,
                                         NSRect activePopupFrame) {
    return sd_dock_folder_drop_target(dropPt, folderRects, nil, activePopupFolderID, activePopupFrame, nil, 0);
}

static void cancelDockSpringLoad(SDFoldersCoordinator *coord) {
    if (coord.dockDragSpringBlock) {
        dispatch_block_cancel(coord.dockDragSpringBlock);
        coord.dockDragSpringBlock = nil;
    }
}

static void refreshDockDragFolderRects(SDFoldersCoordinator *coord, NSUInteger token) {
    if (!coord) return;
    coord.dockDragRectsUpdatedAt = NSProcessInfo.processInfo.systemUptime;
    NSMutableArray<NSString *> *dockFolderIDs = [NSMutableArray new];
    for (SDFolder *f in coord.store.folders) {
        if (f.surface != SDFolderSurfaceMenuBar) [dockFolderIDs addObject:f.folderID];
    }
    if (!dockFolderIDs.count) return;
    NSURL *helpersDir = [SDFolderStore defaultHelpersDirectory];
    __weak SDFoldersCoordinator *weakCoord = coord;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableDictionary<NSString *, NSValue *> *rects = [NSMutableDictionary new];
        for (NSString *fid in dockFolderIDs) {
            NSRect r = sd_dock_tile_frame_for_folder(fid, helpersDir);
            if (!NSIsEmptyRect(r)) rects[fid] = [NSValue valueWithRect:r];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            SDFoldersCoordinator *c = weakCoord;
            if (!c || c.dockDragToken != token || !c.dockDragActive) return;
            c.dockDragFolderRects = rects;
        });
    });
}

static void completeDockDragDrop(SDFoldersCoordinator *coord,
                                 NSUInteger token,
                                 NSPoint dropPt,
                                 NSString *appPath,
                                 NSString *recentHoverFID,
                                 NSTimeInterval recentHoverAge) {
    if (!coord || !appPath.length || coord.dockDragToken != token) return;
    NSURL *helpersDir = [SDFolderStore defaultHelpersDirectory];
    if ([appPath hasPrefix:helpersDir.path]) return;
    NSMutableArray<NSString *> *dockFolderIDs = [NSMutableArray new];
    for (SDFolder *f in coord.store.folders) {
        if (f.surface != SDFolderSurfaceMenuBar) [dockFolderIDs addObject:f.folderID];
    }
    if (!dockFolderIDs.count) return;
    NSDictionary<NSString *, NSValue *> *cachedRects = coord.dockDragFolderRects;
    NSDictionary<NSString *, NSValue *> *initialRects = coord.dockDragInitialFolderRects;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableDictionary<NSString *, NSValue *> *rects = [NSMutableDictionary new];
        for (NSString *fid in dockFolderIDs) {
            NSRect r = sd_dock_tile_frame_for_folder(fid, helpersDir);
            if (!NSIsEmptyRect(r)) rects[fid] = [NSValue valueWithRect:r];
            else if (cachedRects[fid]) rects[fid] = cachedRects[fid];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *activeFID = (coord.popup.visible && coord.activeFromDock) ? coord.activeFolderID : nil;
            NSRect activeFrame = (coord.popup.visible && coord.activeFromDock) ? coord.popup.frame : NSZeroRect;
            NSString *targetFID = sd_dock_folder_drop_target(dropPt, rects, initialRects, activeFID, activeFrame, recentHoverFID, recentHoverAge);
            sd_logf("dock-drag", "completeDockDragDrop path=%s drop=(%.0f,%.0f) rects=%lu init=%lu active=%s target=%s hover=%s age=%.2f",
                    appPath.UTF8String, dropPt.x, dropPt.y, (unsigned long)rects.count, (unsigned long)initialRects.count,
                    activeFID.UTF8String ?: "", targetFID.UTF8String ?: "",
                    recentHoverFID.UTF8String ?: "", recentHoverAge);
            if (!targetFID.length) return;
            SDFolder *target = [coord.store folderWithID:targetFID];
            if (!target) return;
            NSString *bid = bundleIDForPath(appPath);
            NSString *rawName = [NSFileManager.defaultManager displayNameAtPath:appPath] ?: appPath.lastPathComponent;
            NSString *name = sd_folder_display_name(rawName);
            SDFolderItem *item = [[SDFolderItem alloc] initWithPath:appPath bundleID:bid name:name];
            BOOL added = [target addItem:item];
            sd_logf("dock-drag", "completeDockDragDrop added=%d unpin=%s", added, appPath.UTF8String);
            // Always remove moved app from Dock (prefer zero-blink native AX, fallback to CFPreferences).
            sd_dock_unpin_app_without_blink(appPath);
            if (added) {
                [coord commitFolderChange:target closeIfEmpty:NO animatePath:appPath];
            }
            // Keep/open the folder popup right above its Dock icon so the user sees the
            // app land with animation and Dock auto-hide stays suspended across refresh.
            if (!coord.popup.visible || ![coord.activeFolderID isEqual:targetFID]) {
                NSValue *anchorVal = rects[targetFID] ?: initialRects[targetFID];
                NSRect anchor = anchorVal ? anchorVal.rectValue : NSZeroRect;
                coord.recentlyAddedPath = appPath;
                [coord openPopupForFolderID:targetFID anchorRect:anchor fromDock:YES];
            }
        });
    });
}

static CGEventRef menuBarDragTapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *userInfo) {
    (void)proxy;
    SDFoldersCoordinator *coord = (__bridge SDFoldersCoordinator *)userInfo;
    if (!coord) return event;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (coord.menuDragTap) CGEventTapEnable(coord.menuDragTap, true);
        return event;
    }
    CGPoint cgPt = CGEventGetLocation(event);
    CGEventFlags flags = CGEventGetFlags(event);
    CGFloat primaryH = NSScreen.screens.firstObject ? NSScreen.screens.firstObject.frame.size.height : 0;
    NSPoint appKitPt = NSMakePoint(cgPt.x, primaryH - cgPt.y);

    // Track drags starting inside the macOS Dock (plain or Cmd-held) so apps like T3 Code (Beta)
    // can be dragged straight from Dock into an open folder popup OR onto its Dock icon.
    if (type == kCGEventLeftMouseDown && cgPt.y > 40.0) {
        BOOL inDock = NO;
        for (NSScreen *sc in NSScreen.screens) {
            if (NSPointInRect(appKitPt, sc.frame)) {
                inDock = sd_dock_hit_strip(appKitPt, sc.frame, sc.visibleFrame);
                break;
            }
        }
        if (!inDock) return event;
        NSMutableArray<NSString *> *dockFolderIDs = [NSMutableArray new];
        for (SDFolder *f in coord.store.folders) {
            if (f.surface != SDFolderSurfaceMenuBar) [dockFolderIDs addObject:f.folderID];
        }
        if (!dockFolderIDs.count) return event;
        cancelDockSpringLoad(coord);
        NSUInteger token = ++coord.dockDragToken;
        coord.dockDragActive = YES;
        coord.dockDragMoved = NO;
        coord.dockDragIsFolderHelper = NO;
        coord.dockDragStart = appKitPt;
        coord.dockDragPath = nil;
        coord.dockDragLookupDone = NO;
        coord.dockDragWaitingDrop = NO;
        coord.dockDragInitialFolderRects = nil;
        coord.dockDragFolderRects = nil;
        coord.dockDragRectsUpdatedAt = 0;
        coord.dockDragHoverFID = nil;
        coord.dockDragHoverTime = 0;
        NSURL *helpersDir = [SDFolderStore defaultHelpersDirectory];
        __weak SDFoldersCoordinator *weakCoord = coord;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *foundPath = nil;
            // Capture un-shifted folder tile rects at mouseDown BEFORE Dock.app starts dodging.
            NSMutableDictionary<NSString *, NSValue *> *initialRects = [NSMutableDictionary new];
            for (NSString *fid in dockFolderIDs) {
                NSRect r = sd_dock_tile_frame_for_folder(fid, helpersDir);
                if (!NSIsEmptyRect(r)) initialRects[fid] = [NSValue valueWithRect:r];
            }
            NSRunningApplication *dockApp = nil;
            for (NSRunningApplication *a in NSWorkspace.sharedWorkspace.runningApplications) {
                if ([a.bundleIdentifier isEqual:@"com.apple.dock"]) { dockApp = a; break; }
            }
            if (dockApp) {
                AXUIElementRef dockAX = AXUIElementCreateApplication(dockApp.processIdentifier);
                if (dockAX) {
                    AXUIElementSetMessagingTimeout(dockAX, 0.25f);
                    AXUIElementRef hit = NULL;
                    AXError hitErr = AXUIElementCopyElementAtPosition(dockAX, (float)cgPt.x, (float)cgPt.y, &hit);
                    if (hitErr == kAXErrorSuccess && hit) {
                        CFTypeRef subRef = NULL, urlRef = NULL;
                        BOOL isAppItem = NO;
                        NSString *subStr = @"";
                        if (AXUIElementCopyAttributeValue(hit, kAXSubroleAttribute, &subRef) == kAXErrorSuccess && subRef) {
                            subStr = [(__bridge NSString *)subRef copy];
                            isAppItem = [subStr isEqualToString:@"AXApplicationDockItem"];
                            CFRelease(subRef);
                        }
                        if (isAppItem && AXUIElementCopyAttributeValue(hit, kAXURLAttribute, &urlRef) == kAXErrorSuccess && urlRef) {
                            id val = (__bridge id)urlRef;
                            NSURL *u = [val isKindOfClass:NSURL.class] ? val : ([val isKindOfClass:NSString.class] ? [NSURL URLWithString:val] : nil);
                            if (u.isFileURL && [u.path.pathExtension.lowercaseString isEqualToString:@"app"]) {
                                foundPath = [u.path copy];
                            }
                            CFRelease(urlRef);
                        }
                        sd_logf("dock-drag", "mouseDown AX hit cg=(%.0f,%.0f) sub=%s path=%s initRects=%lu",
                                cgPt.x, cgPt.y, subStr.UTF8String, foundPath.UTF8String ?: "", (unsigned long)initialRects.count);
                        CFRelease(hit);
                    } else {
                        sd_logf("dock-drag", "mouseDown AX fail cg=(%.0f,%.0f) err=%d", cgPt.x, cgPt.y, (int)hitErr);
                    }
                    CFRelease(dockAX);
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                SDFoldersCoordinator *c = weakCoord;
                if (!c || c.dockDragToken != token) return;
                c.dockDragInitialFolderRects = initialRects;
                if (!c.dockDragFolderRects.count) c.dockDragFolderRects = initialRects;
                c.dockDragIsFolderHelper = (foundPath.length > 0 && [foundPath hasPrefix:helpersDir.path]);
                c.dockDragPath = foundPath;
                if (foundPath.length && !c.dockDragIsFolderHelper) {
                    c.lastDockDragPath = foundPath;
                    c.lastDockDragAt = NSProcessInfo.processInfo.systemUptime;
                }
                c.dockDragLookupDone = YES;
                if (c.dockDragWaitingDrop && foundPath.length && !c.dockDragIsFolderHelper) {
                    NSPoint dropPt = c.dockDragDropPt;
                    NSString *hoverFID = c.dockDragHoverFID;
                    NSTimeInterval hoverAge = hoverFID.length ? (NSProcessInfo.processInfo.systemUptime - c.dockDragHoverTime) : 999.0;
                    c.dockDragWaitingDrop = NO;
                    completeDockDragDrop(c, token, dropPt, foundPath, hoverFID, hoverAge);
                }
            });
        });
        return event;
    }

    if (coord.dockDragActive && type == kCGEventLeftMouseDragged) {
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (!coord.dockDragMoved && hypot(appKitPt.x - coord.dockDragStart.x, appKitPt.y - coord.dockDragStart.y) >= 12.0) {
            coord.dockDragMoved = YES;
            refreshDockDragFolderRects(coord, coord.dockDragToken);
        } else if (coord.dockDragMoved && now - coord.dockDragRectsUpdatedAt >= 0.20) {
            refreshDockDragFolderRects(coord, coord.dockDragToken);
        }
        if (coord.dockDragMoved && !coord.dockDragIsFolderHelper &&
            (coord.dockDragFolderRects.count || coord.dockDragInitialFolderRects.count)) {
            NSString *hoverFID = sd_dock_folder_drop_target(appKitPt, coord.dockDragFolderRects, coord.dockDragInitialFolderRects,
                                                             nil, NSZeroRect, nil, 0);
            if (hoverFID.length) {
                BOOL switched = ![coord.dockDragHoverFID isEqual:hoverFID];
                coord.dockDragHoverFID = hoverFID;
                coord.dockDragHoverTime = now;
                // Spring-load: hovering a dragged Dock app over a closed folder (live or pre-dodge
                // initial rect) for 0.25s opens the folder popup right above the Dock.
                if ((switched || !coord.dockDragSpringBlock) &&
                    (!coord.popup.visible || ![coord.activeFolderID isEqual:hoverFID])) {
                    cancelDockSpringLoad(coord);
                    NSUInteger token = coord.dockDragToken;
                    NSString *targetFID = [hoverFID copy];
                    __weak SDFoldersCoordinator *weakCoord = coord;
                    dispatch_block_t spring = dispatch_block_create(0, ^{
                        SDFoldersCoordinator *c = weakCoord;
                        if (!c || !c.dockDragActive || c.dockDragToken != token || c.dockDragIsFolderHelper) return;
                        c.dockDragSpringBlock = nil;
                        if (![c.dockDragHoverFID isEqual:targetFID]) return;
                        NSValue *rv = c.dockDragFolderRects[targetFID] ?: c.dockDragInitialFolderRects[targetFID];
                        NSRect anchor = rv ? rv.rectValue : NSZeroRect;
                        sd_logf("dock-drag", "springLoad open fid=%s anchor=(%.0f,%.0f,%.0f,%.0f)",
                                targetFID.UTF8String, anchor.origin.x, anchor.origin.y, anchor.size.width, anchor.size.height);
                        [c openPopupForFolderID:targetFID anchorRect:anchor fromDock:YES];
                    });
                    coord.dockDragSpringBlock = spring;
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)),
                                   dispatch_get_main_queue(), spring);
                }
            } else if (!coord.popup.visible || !NSPointInRect(appKitPt, coord.popup.frame)) {
                cancelDockSpringLoad(coord);
            }
        }
        return event;
    }

    if (coord.dockDragActive && type == kCGEventLeftMouseUp) {
        cancelDockSpringLoad(coord);
        BOOL wasMoved = coord.dockDragMoved;
        BOOL isHelper = coord.dockDragIsFolderHelper;
        NSUInteger token = coord.dockDragToken;
        NSString *path = coord.dockDragPath;
        BOOL done = coord.dockDragLookupDone;
        NSString *hoverFID = coord.dockDragHoverFID;
        NSTimeInterval hoverAge = hoverFID.length ? (NSProcessInfo.processInfo.systemUptime - coord.dockDragHoverTime) : 999.0;
        coord.dockDragActive = NO;
        coord.dockDragMoved = NO;
        sd_logf("dock-drag", "mouseUp moved=%d helper=%d done=%d path=%s hover=%s pt=(%.0f,%.0f)",
                wasMoved, isHelper, done, path.UTF8String ?: "", hoverFID.UTF8String ?: "", appKitPt.x, appKitPt.y);
        if (wasMoved) {
            if (!isHelper) {
                if (done && path.length) {
                    completeDockDragDrop(coord, token, appKitPt, path, hoverFID, hoverAge);
                } else if (!done) {
                    coord.dockDragWaitingDrop = YES;
                    coord.dockDragDropPt = appKitPt;
                }
            }
        } else if (coord.popup.visible && coord.activeFromDock) {
            // Plain click in Dock while a Dock folder popup was held open: dismiss unless
            // the click hit our own folder icon (which toggles via onDockFolderClicked:).
            BOOL hitOwnFolder = isHelper ||
                (!NSIsEmptyRect(coord.activeAnchorRect) && NSPointInRect(appKitPt, NSInsetRect(coord.activeAnchorRect, -6, -6)));
            if (!hitOwnFolder) {
                [coord closePopup];
            }
        }
        return event;
    }

    if (type == kCGEventLeftMouseDown) {
        if (!(flags & kCGEventFlagMaskCommand)) return event;
        if (cgPt.y > 40.0 || !coord.statusItems.count) return event;
        NSUInteger token = [coord.cmdDragState beginAtPoint:cgPt];
        __weak SDFoldersCoordinator *weakCoord = coord;
        // All AX IPC and icon pre-capture run strictly off the CGEventTap callback.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            AXUIElementRef sys = AXUIElementCreateSystemWide();
            AXUIElementSetMessagingTimeout(sys, 0.25f);
            AXUIElementRef hit = NULL;
            AXError err = AXUIElementCopyElementAtPosition(sys, (float)cgPt.x, (float)cgPt.y, &hit);
            CFRelease(sys);
            SDFoldersCoordinator *c = weakCoord;
            if (!c) { if (hit) CFRelease(hit); return; }
            if (err != kAXErrorSuccess || !hit) {
                [c.cmdDragState cancelToken:token];
                return;
            }
            pid_t ownerPID = 0;
            AXUIElementGetPid(hit, &ownerPID);
            CFRelease(hit);
            if (ownerPID <= 0 || ownerPID == getpid()) {
                [c.cmdDragState cancelToken:token];
                return;
            }
            NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:ownerPID];
            NSString *bid = app.bundleIdentifier ?: @"";
            NSSet *skip = [NSSet setWithArray:@[@"com.apple.MenuBarAgent", @"com.apple.TextInputMenuAgent", @"com.apple.controlcenter", @"local.signaldeck.app"]];
            if (!bid.length || [skip containsObject:bid]) {
                [c.cmdDragState cancelToken:token];
                return;
            }
            NSString *name = app.localizedName ?: bid;
            NSString *path = app.bundleURL.path ?: @"";
            // Pre-capture the live icon in the background before completing resolve if uncached.
            if (!c.iconCache[bid] && CGPreflightScreenCaptureAccess()) {
                sd_menubar_icons([NSSet setWithObject:bid], ^(NSDictionary *icons) {
                    if (icons.count) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [c.iconCache addEntriesFromDictionary:icons];
                        });
                    }
                });
            }
            [c.cmdDragState resolveToken:token bundleID:bid name:name path:path];
        });
        return event;
    }

    if (!coord.cmdDragState.active) return event;

    if (type == kCGEventLeftMouseDragged) {
        NSStatusBarButton *hoverBtn = nil;
        folderIDAtAppKitPoint(coord, appKitPt, &hoverBtn);
        if (coord.cmdDragHoverButton != hoverBtn) {
            NSStatusBarButton *old = coord.cmdDragHoverButton;
            coord.cmdDragHoverButton = hoverBtn;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (old) sd_folder_animate_hover(old, NO);
                if (hoverBtn) sd_folder_animate_hover(hoverBtn, YES);
            });
        }
        return event;
    }

    if (type == kCGEventLeftMouseUp) {
        NSStatusBarButton *old = coord.cmdDragHoverButton;
        coord.cmdDragHoverButton = nil;
        NSString *targetFID = folderIDAtAppKitPoint(coord, appKitPt, NULL);
        BOOL accepted = [coord.cmdDragState endAtPoint:cgPt targetFolderID:targetFID];
        if (!accepted && old) {
            dispatch_async(dispatch_get_main_queue(), ^{
                sd_folder_animate_hover(old, NO);
            });
        }
    }
    return event;
}

- (void)syncMenuBarDragTap {
    BOOL hasDockFolders = NO;
    for (SDFolder *f in self.store.folders) {
        if (f.surface == SDFolderSurfaceDock || f.surface == SDFolderSurfaceBoth) { hasDockFolders = YES; break; }
    }
    if (!AXIsProcessTrusted() || (!self.statusItems.count && !hasDockFolders)) {
        [self stopMenuBarDragTap];
        return;
    }
    if (!self.cmdDragState) {
        self.cmdDragState = [SDCmdDragState new];
        __weak typeof(self) weakSelf = self;
        self.cmdDragState.onDrop = ^(NSString *targetFID, NSString *bid, NSString *name, NSString *path) {
            dispatch_async(dispatch_get_main_queue(), ^{
                SDFoldersCoordinator *coord = weakSelf;
                if (!coord) return;
                SDFolder *folder = [coord.store folderWithID:targetFID];
                NSStatusItem *si = coord.statusItems[targetFID];
                if (!folder) {
                    if (si.button) sd_folder_animate_hover(si.button, NO);
                    return;
                }
                if ([folder addItem:[[SDFolderItem alloc] initWithPath:(path ?: @"") bundleID:bid name:(name ?: bid)]]) {
                    [coord.store save];
                    [coord regenerateHelper:folder];
                    if (si.button) sd_folder_animate_absorb(si.button);
                    [coord syncMenuBarItems];
                    [coord syncDockHelpers];
                    [coord observeStatusItems:[coord liveBundleIDs]];
                    NSSet *hidden = [coord.store hiddenMenuBarBundleIDs];
                    NSUInteger token = ++coord.syncToken;
                    if (folder.useLiveIcons && !coord.iconCache[bid] && CGPreflightScreenCaptureAccess()) {
                        [coord warmIcons:[NSSet setWithObject:bid] beforeHiding:hidden token:token attempts:3];
                    } else if (hidden.count) {
                        sd_menubar_apply_hidden_bundles(hidden);
                    }
                    if (coord.managerWindow.visible || coord.embeddedScroll.window.visible) [coord reloadManager];
                } else {
                    NSSet *hidden = [coord.store hiddenMenuBarBundleIDs];
                    if (hidden.count) {
                        ++coord.syncToken;
                        sd_menubar_apply_hidden_bundles(hidden);
                    }
                    if (si.button) sd_folder_animate_hover(si.button, NO);
                }
            });
        };
    }
    if (self.menuDragTap) return;
    CGEventMask mask = CGEventMaskBit(kCGEventLeftMouseDown) |
                       CGEventMaskBit(kCGEventLeftMouseDragged) |
                       CGEventMaskBit(kCGEventLeftMouseUp);
    CFMachPortRef tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionListenOnly,
                                         mask, menuBarDragTapCallback, (__bridge void *)self);
    if (!tap) return;
    CFRunLoopSourceRef src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), src, kCFRunLoopCommonModes);
    CGEventTapEnable(tap, true);
    self.menuDragTap = tap;
    self.menuDragSource = src;
}

- (void)syncBadgeTimer {
    BOOL need = self.tiles.count > 0;
    for (SDFolder *f in self.store.folders) {
        if (f.surface == SDFolderSurfaceDock || f.surface == SDFolderSurfaceBoth) { need = YES; break; }
    }
    if (need && !self.badgeTimer) {
        __weak typeof(self) weakSelf = self;
        self.badgeTimer = [NSTimer scheduledTimerWithTimeInterval:2.5 repeats:YES block:^(__unused NSTimer *t) {
            [weakSelf refreshDockBadges];
        }];
    } else if (!need && self.badgeTimer) {
        [self.badgeTimer invalidate];
        self.badgeTimer = nil;
    }
}

- (void)refreshDockBadges {
    if (self.badgeRefreshing) return;
    self.badgeRefreshing = YES;
    NSArray<SDFolder *> *snapshot = self.store.folders.copy;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary<NSString *, NSString *> *badges = sd_dock_badge_labels();
        dispatch_async(dispatch_get_main_queue(), ^{
            SDFoldersCoordinator *owner = weakSelf;
            if (!owner) return;
            owner.badgeRefreshing = NO;
            for (SDFolderTileButton *tile in owner.tiles)
                [tile updateBadge:badges[tile.itemPath] ?: badges[tile.accessibilityLabel] ?: badges[tile.toolTip]];
            if (!owner.lastDockBadges) owner.lastDockBadges = [NSMutableDictionary new];
            for (SDFolder *f in snapshot) {
                if (f.surface == SDFolderSurfaceDock || f.surface == SDFolderSurfaceBoth) {
                    NSString *label = sd_folder_aggregate_badge(f, badges);
                    if (sd_dock_badge_changed(f.folderID, label, owner.lastDockBadges)) {
                        sd_dock_folder_send_badge(f.folderID, label);
                    }
                }
            }
        });
    });
}

- (void)regenerateHelper:(SDFolder *)folder {
    if (!folder || folder.surface==SDFolderSurfaceMenuBar) return;
    NSString *fid=folder.folderID;
    NSDictionary *state=folder.toDictionary;
    if ([self.requestedHelpers[fid] isEqual:state]) return;
    BOOL wasAlreadySynced = (self.requestedHelpers[fid] != nil);
    self.requestedHelpers[fid]=state;
    SDFolder *snapshot=folder.copy;
    NSString *bin=helperBinaryPath(), *host=NSBundle.mainBundle.bundlePath;
    NSURL *dir=[SDFolderStore defaultHelpersDirectory];
    dispatch_async(self.helperQueue, ^{ @autoreleasepool {
        // Fast path: bundle already exists at current name with NSDockTilePlugIn installed.
        // Update live-icon.png and notify the out-of-process Dock tile plugin (<20ms, no Dock restart).
        if (wasAlreadySynced && sd_dock_folder_has_live_plugin(snapshot, dir) &&
            sd_dock_folder_write_live_icon(snapshot, dir)) {
            return;
        }
        NSError *error=nil;
        NSURL *url=sd_dock_folder_write_bundle(snapshot,dir,bin,host,&error);
        BOOL hasPlugin = sd_dock_folder_has_live_plugin(snapshot, dir);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.requestedHelpers[fid]!=state) return;
            if (!url) {
                [self.requestedHelpers removeObjectForKey:fid];
                NSLog(@"SignalDeck: folder update failed (%ld)",(long)error.code);
                return;
            }
            sd_dock_update_pin(fid,url,snapshot.name);
            sd_dock_folder_launch(fid,dir);
            sd_dock_folder_send_reload_icon(fid);
            // Only fall back to iconcache restart if NSDockTilePlugIn wasn't bundled.
            if (wasAlreadySynced && !hasPlugin) sd_dock_refresh_icon_cache();
        });
    }});
}

- (void)onStatusItemClick:(NSStatusBarButton *)sender {
    NSString *fid = sender.identifier;
    if (!fid.length) return;
    NSEvent *ev = NSApp.currentEvent;
    BOOL rightClick = ev && (ev.type == NSEventTypeRightMouseUp || ev.type == NSEventTypeRightMouseDown ||
                             (ev.modifierFlags & NSEventModifierFlagControl));
    if (rightClick) {
        [self closePopup];
        SDFolder *f = [self.store folderWithID:fid];
        if (!f) return;
        NSMenu *ctx = [[NSMenu alloc] initWithTitle:f.name];
        NSMenuItem *open = [[NSMenuItem alloc] initWithTitle:@"Open Folder" action:@selector(onStatusMenuOpen:) keyEquivalent:@""];
        open.target = self; open.representedObject = fid;
        [ctx addItem:open];
        NSMenuItem *manage = [[NSMenuItem alloc] initWithTitle:@"Manage Folders…" action:@selector(onStatusMenuManage:) keyEquivalent:@""];
        manage.target = self;
        [ctx addItem:manage];
        if (sd_menubar_hider_supported()) {
            NSMenuItem *hide = [[NSMenuItem alloc] initWithTitle:@"Hide Originals" action:@selector(onStatusMenuToggleHide:) keyEquivalent:@""];
            hide.target = self; hide.representedObject = fid;
            hide.state = f.hideOriginals ? NSControlStateValueOn : NSControlStateValueOff;
            [ctx addItem:hide];
        }
        [ctx addItem:NSMenuItem.separatorItem];
        NSMenuItem *del = [[NSMenuItem alloc] initWithTitle:@"Delete Folder" action:@selector(onStatusMenuDelete:) keyEquivalent:@""];
        del.target = self; del.representedObject = fid;
        [ctx addItem:del];
        [NSMenu popUpContextMenu:ctx withEvent:ev forView:sender];
        return;
    }
    if (self.popup.visible && [self.activeFolderID isEqual:fid]) {
        [self closePopup];
        return;
    }
    NSRect winFrame = [sender convertRect:sender.bounds toView:nil];
    NSRect screenFrame = sender.window ? [sender.window convertRectToScreen:winFrame] : NSZeroRect;
    [self openPopupForFolderID:fid anchorRect:screenFrame fromDock:NO];
}

- (void)onStatusMenuOpen:(NSMenuItem *)sender {
    NSString *fid = sender.representedObject;
    NSStatusItem *si = self.statusItems[fid];
    NSRect sr = si.button.window ? [si.button.window convertRectToScreen:[si.button convertRect:si.button.bounds toView:nil]] : NSZeroRect;
    [self openPopupForFolderID:fid anchorRect:sr fromDock:NO];
}

- (void)onStatusMenuManage:(id)sender { (void)sender; [self openManagerOrTab]; }

- (void)onStatusMenuToggleHide:(NSMenuItem *)sender {
    SDFolder *f = [self.store folderWithID:sender.representedObject];
    if (!f) return;
    f.hideOriginals = !f.hideOriginals;
    [self.store save];
    [self syncHiddenMenuBarBundles];
    if (self.managerWindow.visible || self.embeddedScroll.window.visible) [self reloadManager];
}

- (void)confirmAndDeleteFolderID:(NSString *)fid {
    SDFolder *f = [self.store folderWithID:fid];
    if (!f) return;
    [self closePopup];
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = [NSString stringWithFormat:@"Delete “%@”?", f.name];
    alert.informativeText = (f.surface == SDFolderSurfaceDock)
        ? @"Removes the folder and its Dock helper. Apps themselves are not deleted."
        : @"Removes the folder and restores any hidden menu bar icons. Apps themselves are not deleted.";
    NSButton *delBtn = [alert addButtonWithTitle:@"Delete"];
    delBtn.hasDestructiveAction = YES;
    NSButton *cancelBtn = [alert addButtonWithTitle:@"Cancel"];
    cancelBtn.keyEquivalent = @"\r";
    delBtn.keyEquivalent = @"";
    [NSApp activateIgnoringOtherApps:YES];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    NSUInteger index=[self.store.folders indexOfObjectIdenticalTo:f];
    if (index==NSNotFound || ![self.store deleteFolderWithID:fid]) return;
    if (![self.store save]) {
        [self.store.folders insertObject:f atIndex:index];
        NSBeep();
        return;
    }
    [self.requestedHelpers removeObjectForKey:fid];
    [self.lastDockBadges removeObjectForKey:fid];
    if (f.surface!=SDFolderSurfaceMenuBar) {
        sd_dock_update_pin(fid,nil,nil);
        dispatch_async(self.helperQueue, ^{
            sd_dock_folder_remove_bundle(fid,[SDFolderStore defaultHelpersDirectory]);
        });
    }
    [self syncAll];
}

- (void)onStatusMenuDelete:(NSMenuItem *)sender {
    [self confirmAndDeleteFolderID:sender.representedObject];
}

- (void)onDockFolderClicked:(NSNotification *)note {
    NSString *fid = note.userInfo[@"id"];
    if (!fid.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.popup.visible && [self.activeFolderID isEqual:fid]) {
            [self closePopup];
            return;
        }
        // Resolve the Dock tile frame from SignalDeck itself (which holds Accessibility),
        // because SDFolderHelper is a separate helper binary without TCC trust.
        NSRect anchor = sd_dock_tile_frame_for_folder(fid, [SDFolderStore defaultHelpersDirectory]);
        if (NSIsEmptyRect(anchor)) {
            anchor = NSMakeRect([note.userInfo[@"x"] doubleValue],
                                [note.userInfo[@"y"] doubleValue],
                                [note.userInfo[@"w"] doubleValue],
                                [note.userInfo[@"h"] doubleValue]);
        }
        [self openPopupForFolderID:fid anchorRect:anchor fromDock:YES];
    });
}

- (void)onDockFolderDropped:(NSNotification *)note {
    NSString *fid = note.userInfo[@"id"];
    NSArray *paths = note.userInfo[@"paths"];
    sd_logf("dock-drag", "onDockFolderDropped fid=%s paths=%lu", fid.UTF8String ?: "", (unsigned long)paths.count);
    if (!fid.length || !paths.count) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        SDFolder *folder = [self.store folderWithID:fid];
        if (!folder) return;
        BOOL changed = NO;
        BOOL unpinnedFromDock = NO;
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        NSString *candPath = self.dockDragPath.length ? self.dockDragPath : self.lastDockDragPath;
        NSString *recentDockPath = (candPath.length && (self.dockDragActive || now - self.lastDockDragAt <= 15.0))
            ? [candPath stringByStandardizingPath]
            : nil;
        for (NSString *path in paths) {
            if (![path isKindOfClass:NSString.class] || !path.isAbsolutePath) continue;
            NSString *rawName = [NSFileManager.defaultManager displayNameAtPath:path] ?: path.lastPathComponent;
            NSString *name = sd_folder_display_name(rawName);
            SDFolderItem *item = [[SDFolderItem alloc] initWithPath:path bundleID:bundleIDForPath(path) name:name];
            if ([folder addItem:item]) changed = YES;
            if (recentDockPath.length && [[path stringByStandardizingPath] isEqualToString:recentDockPath]) {
                sd_dock_unpin_app_without_blink(path);
                unpinnedFromDock = YES;
            }
        }
        if (changed) {
            [self commitFolderChange:folder closeIfEmpty:NO animatePath:paths.lastObject];
        }
        if (changed || unpinnedFromDock) {
            if (!self.popup.visible || ![self.activeFolderID isEqual:fid]) {
                NSRect anchor = sd_dock_tile_frame_for_folder(fid, [SDFolderStore defaultHelpersDirectory]);
                self.recentlyAddedPath = paths.lastObject;
                [self openPopupForFolderID:fid anchorRect:anchor fromDock:YES];
            }
        }
    });
}

- (void)stopPopupIcons {
    if (self.tiles.count) {
        self.tiles = nil;
        [self syncBadgeTimer];
    }
    self.refreshingIcons = NO;
}

- (void)refreshPopupIcons {
    if (self.trackingService || !self.tiles.count || self.refreshingIcons || !self.popup.visible) return;
    SDFolder *active = [self.store folderWithID:self.activeFolderID];
    BOOL isMenuBarSurface = active && active.surface != SDFolderSurfaceDock && !self.activeFromDock;
    if (isMenuBarSurface && !active.useLiveIcons) return;
    self.refreshingIcons = YES;
    NSMutableSet *ids = [NSMutableSet set];
    for (SDFolderTileButton *tile in self.tiles)
        if (tile.itemBundleID.length) [ids addObject:tile.itemBundleID];
    __weak typeof(self) weakSelf = self;
    __weak NSView *root = self.popup.contentView;
    [self loadIcons:ids completion:^(NSDictionary *icons, NSDictionary *badges) {
        SDFoldersCoordinator *owner = weakSelf;
        if (!root || root != owner.popup.contentView) return;
        owner.refreshingIcons = NO;
        [owner applyIcons:icons badges:badges];
    }];
}

- (void)applyIcons:(NSDictionary *)icons badges:(NSDictionary *)badges {
    if (icons.count) {
        [self cacheLiveIcons:icons];
        for (SDFolder *folder in self.store.folders) {
            NSStatusBarButton *button = self.statusItems[folder.folderID].button;
            if (!button || !folder.useLiveIcons) continue;
            NSArray<SDFolderItem *> *visible = [self visibleMenuBarItemsForFolder:folder];
            for (NSUInteger i = 0; i < MIN(4, visible.count); i++) {
                if (!icons[visible[i].bundleID]) continue;
                button.image = sd_folder_preview_items(visible, 20, [self previewIconsForFolder:folder]);
                break;
            }
        }
    }
    SDFolder *active = [self.store folderWithID:self.activeFolderID];
    if (!active.useLiveIcons || !self.popup.visible || self.trackingService) return;
    for (SDFolderTileButton *tile in self.tiles) {
        NSRunningApplication *app = tile.itemBundleID.length ?
            [NSRunningApplication runningApplicationsWithBundleIdentifier:tile.itemBundleID].firstObject : nil;
        tile.runningDot.hidden = !app;
        NSImage *live = [self statusImageForBundle:tile.itemBundleID path:tile.itemPath];
        if (live) {
            live = [live copy];
            live.size = NSMakeSize(22, 22);
            tile.imageScaling = NSImageScaleNone;
        } else {
            tile.imageScaling = NSImageScaleProportionallyUpOrDown;
        }
        tile.contentTintColor = (live && live.isTemplate) ? NSColor.labelColor : nil;
        tile.image = live ?: app.icon ?: tile.appIcon;
        if (badges) [tile updateBadge:badges[tile.itemPath] ?: badges[tile.accessibilityLabel] ?: badges[tile.toolTip]];
    }
}

- (void)loadIcons:(NSSet *)ids completion:(void (^)(NSDictionary *, NSDictionary *))completion {
    BOOL needsBadges = !self.trackingService && self.popup.visible && self.tiles.count;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSDictionary *badges = needsBadges ? sd_dock_badge_labels() : nil;
        sd_menubar_icons(ids, ^(NSDictionary *icons) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(icons,badges); });
        });
    });
}

- (void)closePopup {
    sd_dock_preview_hide_soon();
    [self stopPopupIcons];
    if (self.dismissMonitor) {
        [NSEvent removeMonitor:self.dismissMonitor];
        self.dismissMonitor = nil;
    }
    if (self.localDismissMonitor) {
        [NSEvent removeMonitor:self.localDismissMonitor];
        self.localDismissMonitor = nil;
    }
    if (self.keyMonitor) {
        [NSEvent removeMonitor:self.keyMonitor];
        self.keyMonitor = nil;
    }
    [self.popup orderOut:nil];
    self.popup.contentView = nil;
    self.activeFolderID = nil;
    [self restoreDockAutoHideIfNeeded];
}

- (NSScreen *)screenForAnchorRect:(NSRect)anchor {
    NSPoint target = NSIsEmptyRect(anchor) ? NSEvent.mouseLocation : NSMakePoint(NSMidX(anchor), NSMidY(anchor));
    for (NSScreen *sc in NSScreen.screens) {
        if (NSPointInRect(target, sc.frame)) return sc;
    }
    // If the Dock tile is slightly below the bottom edge (auto-hide), match by X span.
    for (NSScreen *sc in NSScreen.screens) {
        if (target.x >= NSMinX(sc.frame) && target.x <= NSMaxX(sc.frame)) return sc;
    }
    return NSScreen.mainScreen ?: NSScreen.screens.firstObject;
}

- (void)openPopupForFolderID:(NSString *)folderID anchorRect:(NSRect)anchorRect fromDock:(BOOL)fromDock {
    SDFolder *folder = [self.store folderWithID:folderID];
    if (!folder) return;
    self.activeFolderID = folderID;
    self.activePage = 0;
    self.activeAnchorRect = anchorRect;
    self.activeFromDock = fromDock;
    if (fromDock) [self suspendDockAutoHideIfNeeded];
    else [self restoreDockAutoHideIfNeeded];
    [self renderPopup];
}

- (void)renderPopup {
    SDFolder *folder = [self.store folderWithID:self.activeFolderID];
    if (!folder) { [self closePopup]; return; }

    [self stopPopupIcons];
    NSMutableArray *tiles = [NSMutableArray new];
    BOOL isMenuBarSurface = (folder.surface != SDFolderSurfaceDock && !self.activeFromDock);
    NSArray<SDFolderItem *> *sourceItems = isMenuBarSurface ? [self visibleMenuBarItemsForFolder:folder] : folder.items;
    // Expand menu bar items with multiple running instances (e.g. Claude + Claude-work)
    // into one tile per process so each instance can be clicked/managed individually.
    NSMutableArray<NSDictionary *> *displayEntries = [NSMutableArray new];
    for (SDFolderItem *item in sourceItems) {
        NSString *baseDisplay = sd_folder_display_name(item.name);
        if (isMenuBarSurface && item.bundleID.length) {
            NSArray<NSRunningApplication *> *apps = [self runningInstancesForBundleID:item.bundleID];
            if (apps.count > 1) {
                for (NSUInteger idx = 0; idx < apps.count; idx++) {
                    pid_t pid = apps[idx].processIdentifier;
                    NSString *label = sd_instance_label_for_pid(pid, baseDisplay, idx, apps.count);
                    [displayEntries addObject:@{ @"item": item, @"pid": @(pid), @"display": label }];
                }
                continue;
            }
            if (apps.count == 1) {
                [displayEntries addObject:@{ @"item": item, @"pid": @(apps[0].processIdentifier), @"display": baseDisplay }];
                continue;
            }
        }
        [displayEntries addObject:@{ @"item": item, @"pid": @0, @"display": baseDisplay }];
    }

    // Balance columns like Apple Launchpad/Stacks (avoid orphan 4+1 row for 5 items).
    const NSUInteger maxCols = 4, maxRows = 3, perPage = maxCols * maxRows;
    NSUInteger totalEntries = displayEntries.count;
    NSUInteger pageCount = MAX(1, (totalEntries + perPage - 1) / perPage);
    if (self.activePage >= pageCount) self.activePage = pageCount - 1;
    NSUInteger itemsOnPage = totalEntries ? MIN(perPage, totalEntries - self.activePage * perPage) : 0;
    NSUInteger cols;
    if (pageCount > 1 || itemsOnPage >= 7) cols = 4;
    else if (itemsOnPage == 5 || itemsOnPage == 6) cols = 3;
    else if (itemsOnPage == 4) cols = 4;
    else cols = MAX(2, itemsOnPage ? itemsOnPage : 3);
    NSUInteger visRows = itemsOnPage ? MAX(1, (itemsOnPage + cols - 1) / cols) : 1;

    BOOL useLive = isMenuBarSurface && folder.useLiveIcons;
    CGFloat cellW = useLive ? 86 : 94, cellH = useLive ? 58 : 94;
    CGFloat pad = useLive ? 10 : 16, headerH = useLive ? 32 : 40, footerH = (pageCount > 1 ? 26 : (useLive ? 8 : 14));
    CGFloat w = pad * 2 + cols * cellW;
    CGFloat h = headerH + visRows * cellH + footerH;

    if (!self.popup) {
        self.popup = [[SDFolderPopupPanel alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
                                                           styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                             backing:NSBackingStoreBuffered
                                                               defer:NO];
        self.popup.opaque = NO;
        self.popup.backgroundColor = NSColor.clearColor;
        self.popup.hidesOnDeactivate = NO;
        self.popup.floatingPanel = YES;
        self.popup.hasShadow = YES;
        self.popup.level = NSPopUpMenuWindowLevel;
        self.popup.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle;
    }
    // Always follow macOS system appearance (Light/Dark Auto) on folder popups.
    self.popup.appearance = nil;

    NSView *container = nil;
    SDFolderDropView *root = nil;
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
        glass.cornerRadius = 20;
        // Clip NSGlassEffectView's internal shadow to the continuous rounded shape so
        // the window backing rect never chops square gray triangles in the 4 corners;
        // WindowServer (hasShadow = YES) renders the clean rounded outer shadow.
        glass.wantsLayer = YES;
        glass.layer.cornerRadius = 20;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        glass.layer.masksToBounds = YES;
        root = [[SDFolderDropView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
        root.wantsLayer = YES;
        root.layer.backgroundColor = NSColor.clearColor.CGColor;
        root.layer.borderWidth = 0;
        root.layer.cornerRadius = 20;
        root.layer.cornerCurve = kCACornerCurveContinuous;
        root.layer.masksToBounds = YES;
        glass.contentView = root;
        container = glass;
    } else {
        SDPopupBackdrop *backdrop = [[SDPopupBackdrop alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
        root = [[SDFolderDropView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
        root.wantsLayer = YES;
        root.layer.cornerRadius = 13;
        root.layer.masksToBounds = YES;
        [backdrop addSubview:root];
        container = backdrop;
    }
    __weak typeof(self) weakDropSelf = self;
    NSString *dropFolderID = folder.folderID;
    root.folderID = dropFolderID;
    root.onDropFolderItem = ^BOOL(NSDictionary *info) {
        return [weakDropSelf transfer:info to:dropFolderID];
    };
    BOOL canReorderSamePage = (pageCount == 1 && totalEntries == folder.items.count && folder.items.count > 1);
    if (canReorderSamePage) {
        root.onReorderHover = ^(NSDictionary *info, NSPoint localPoint) {
            SDFolder *target = [weakDropSelf.store folderWithID:dropFolderID];
            if (!target || !weakDropSelf.activeTileCells.count) return;
            NSString *path = info[@"path"];
            NSString *bid = info[@"bundleID"];
            NSString *key = path.length ? path : bid;
            if (!key.length) return;
            NSUInteger fromIdx = [weakDropSelf.activeTileKeys indexOfObject:key];
            if (fromIdx == NSNotFound) return;
            NSUInteger toIdx = sd_folder_reorder_target_index(localPoint, weakDropSelf.activeTileFrames);
            if (toIdx == NSNotFound || toIdx == fromIdx || toIdx >= target.items.count) return;
            if (!weakDropSelf.reorderSnapshot) {
                weakDropSelf.reorderSnapshot = [target.items copy];
            }
            if (![target moveItemFromIndex:fromIdx toIndex:toIdx]) return;
            NSView *movedCell = weakDropSelf.activeTileCells[fromIdx];
            NSString *movedKey = weakDropSelf.activeTileKeys[fromIdx];
            [weakDropSelf.activeTileCells removeObjectAtIndex:fromIdx];
            [weakDropSelf.activeTileKeys removeObjectAtIndex:fromIdx];
            [weakDropSelf.activeTileCells insertObject:movedCell atIndex:toIdx];
            [weakDropSelf.activeTileKeys insertObject:movedKey atIndex:toIdx];
            [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
                ctx.duration = sd_ui_motion() ? 0.22 : 0.0;
                ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
                for (NSUInteger idx = 0; idx < weakDropSelf.activeTileCells.count && idx < weakDropSelf.activeTileFrames.count; idx++) {
                    NSView *c = weakDropSelf.activeTileCells[idx];
                    NSRect dest = weakDropSelf.activeTileFrames[idx].rectValue;
                    c.animator.frame = dest;
                    if (sd_ui_motion() && c != movedCell) {
                        c.wantsLayer = YES;
                        c.layer.anchorPoint = CGPointMake(0.5, 0.5);
                        c.layer.position = CGPointMake(NSMidX(dest), NSMidY(dest));
                        CABasicAnimation *nudge = [CABasicAnimation animationWithKeyPath:@"transform"];
                        nudge.fromValue = [NSValue valueWithCATransform3D:CATransform3DMakeScale(0.95, 0.95, 1.0)];
                        nudge.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
                        nudge.duration = 0.20;
                        nudge.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
                        [c.layer addAnimation:nudge forKey:@"neighborSettle"];
                    }
                }
            }];
        };
        root.onReorderDrop = ^BOOL(NSDictionary *info, NSPoint localPoint) {
            (void)localPoint;
            SDFolder *target = [weakDropSelf.store folderWithID:dropFolderID];
            if (!target) return NO;
            weakDropSelf.reorderSnapshot = nil;
            NSString *droppedPath = info[@"path"];
            NSString *animKey = droppedPath.length ? droppedPath : info[@"bundleID"];
            [weakDropSelf commitFolderChange:target closeIfEmpty:NO animatePath:animKey];
            return YES;
        };
        root.onReorderCancel = ^{
            if (weakDropSelf.dragOutCompleted) {
                weakDropSelf.dragOutCompleted = NO;
                weakDropSelf.reorderSnapshot = nil;
                return;
            }
            if (!weakDropSelf.reorderSnapshot) {
                for (NSView *c in weakDropSelf.activeTileCells) {
                    if (sd_ui_motion()) {
                        CABasicAnimation *unsqueeze = [CABasicAnimation animationWithKeyPath:@"transform"];
                        unsqueeze.fromValue = [NSValue valueWithCATransform3D:c.layer.transform];
                        unsqueeze.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
                        unsqueeze.duration = 0.18;
                        unsqueeze.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
                        [c.layer addAnimation:unsqueeze forKey:@"releaseUnsqueeze"];
                    }
                    c.layer.transform = CATransform3DIdentity;
                }
                return;
            }
            SDFolder *target = [weakDropSelf.store folderWithID:dropFolderID];
            if (target) target.items = [weakDropSelf.reorderSnapshot mutableCopy];
            weakDropSelf.reorderSnapshot = nil;
            if ([weakDropSelf.activeFolderID isEqual:dropFolderID] && weakDropSelf.popup.visible) {
                [weakDropSelf renderPopup];
            }
        };
    }
    root.onDropURLsWithSource = ^BOOL(NSArray<NSURL *> *urls, BOOL fromFinder) {
        SDFolder *target = [weakDropSelf.store folderWithID:dropFolderID];
        if (!target) return NO;
        BOOL added = NO;
        BOOL isMenuBar = (target.surface == SDFolderSurfaceMenuBar);
        NSMutableArray<NSString *> *pathsToUnpin = [NSMutableArray new];
        for (NSURL *url in urls) {
            NSBundle *b = [NSBundle bundleWithURL:url];
            NSString *bid = b.bundleIdentifier ?: @"";
            NSString *name = [url.lastPathComponent stringByDeletingPathExtension];
            BOOL didAdd = [target addItem:[[SDFolderItem alloc] initWithPath:url.path bundleID:bid name:name]];
            if (didAdd) {
                weakDropSelf.recentlyAddedPath = url.path;
                added = YES;
            }
            BOOL present = didAdd;
            if (!present) {
                NSString *normDrop = [url.path stringByStandardizingPath];
                for (SDFolderItem *existing in target.items) {
                    if ([[existing.path stringByStandardizingPath] isEqualToString:normDrop]) {
                        present = YES;
                        break;
                    }
                }
            }
            if (sd_dock_should_unpin_after_url_drop(fromFinder, isMenuBar, url.path, present)) {
                [pathsToUnpin addObject:url.path];
            }
        }
        if (added) {
            [weakDropSelf commitFolderChange:target closeIfEmpty:NO animatePath:urls.lastObject.path];
        }
        for (NSString *p in pathsToUnpin) {
            sd_dock_unpin_app_without_blink(p);
        }
        return added || pathsToUnpin.count > 0;
    };

    // Header: centered title + subtle trailing action button (gear on Menu Bar, + on Dock).
    // Use dynamic AppKit system colors (never frozen colorWithAlphaComponent/CGColor).
    NSTextField *title = [NSTextField labelWithString:folder.name];
    title.font = [NSFont systemFontOfSize:(isMenuBarSurface ? 13 : 14) weight:NSFontWeightSemibold];
    title.textColor = NSColor.labelColor;
    title.alignment = NSTextAlignmentCenter;
    title.frame = NSMakeRect(pad + 26, h - (isMenuBarSurface ? 25 : 29), w - pad * 2 - 52, 18);
    [root addSubview:title];

    NSString *actionSym = isMenuBarSurface ? @"gearshape" : @"plus";
    SEL actionSel = isMenuBarSurface ? @selector(onOpenManagerFromPopup:) : @selector(onAddItemsToActive:);
    NSImage *hdrImg = [NSImage imageWithSystemSymbolName:actionSym accessibilityDescription:(isMenuBarSurface ? @"Manage Folders" : @"Add")];
    if (isMenuBarSurface) {
        hdrImg = [hdrImg imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightMedium]];
    }
    NSButton *hdrBtn = [NSButton buttonWithImage:hdrImg
                                          target:self
                                          action:actionSel];
    hdrBtn.bordered = NO;
    hdrBtn.contentTintColor = NSColor.secondaryLabelColor;
    hdrBtn.frame = NSMakeRect(w - pad - 22, h - (isMenuBarSurface ? 27 : 30), 22, 22);
    [root addSubview:hdrBtn];

    // Background context menu for quick add/manage.
    NSMenu *bgMenu = [NSMenu new];
    NSMenuItem *bgAdd = [[NSMenuItem alloc] initWithTitle:(isMenuBarSurface ? @"Add Menu Bar App…" : @"Add Apps or Files…")
                                                   action:@selector(onAddItemsToActive:)
                                            keyEquivalent:@""];
    bgAdd.target = self;
    [bgMenu addItem:bgAdd];
    NSMenuItem *bgMgr = [[NSMenuItem alloc] initWithTitle:@"Manage Folders…" action:@selector(onOpenManagerFromPopup:) keyEquivalent:@""];
    bgMgr.target = self;
    [bgMenu addItem:bgMgr];
    root.menu = bgMenu;

    if (!displayEntries.count) {
        NSString *emptyText = (isMenuBarSurface && folder.items.count > 0)
            ? @"No running apps in this folder"
            : @"Click + to add apps or files";
        NSTextField *empty = [NSTextField labelWithString:emptyText];
        empty.textColor = NSColor.secondaryLabelColor;
        empty.alignment = NSTextAlignmentCenter;
        empty.frame = NSMakeRect(pad, footerH + 34, w - pad * 2, 20);
        [root addSubview:empty];
    } else {
        self.activeTileCells = [NSMutableArray new];
        self.activeTileFrames = [NSMutableArray new];
        self.activeTileKeys = [NSMutableArray new];
        NSDictionary *badges = isMenuBarSurface ? @{} : sd_dock_badge_labels();
        NSUInteger start = self.activePage * perPage;
        for (NSUInteger i = 0; i < itemsOnPage; i++) {
            NSDictionary *entry = displayEntries[start + i];
            SDFolderItem *item = entry[@"item"];
            pid_t entryPID = [entry[@"pid"] intValue];
            NSUInteger col = i % cols, row = i / cols;
            NSUInteger itemsInRow = (row == visRows - 1) ? (itemsOnPage - row * cols) : cols;
            CGFloat rowWidth = itemsInRow * cellW;
            CGFloat rowStartX = round((w - rowWidth) / 2.0);
            CGFloat x = (itemsInRow < cols) ? (rowStartX + col * cellW) : (pad + col * cellW);
            CGFloat y = h - headerH - (row + 1) * cellH;
            NSString *display = entry[@"display"];

            NSView *cell = [[NSView alloc] initWithFrame:NSMakeRect(x, y, cellW, cellH)];
            CGFloat btnH = useLive ? 34 : 60;
            CGFloat btnY = useLive ? 20 : 26;
            SDFolderTileButton *btn = [[SDFolderTileButton alloc] initWithFrame:NSMakeRect(6, btnY, cellW - 12, btnH)];
            btn.bordered = NO;
            btn.title = @"";
            btn.imagePosition = NSImageOnly;
            btn.imageScaling = NSImageScaleProportionallyUpOrDown;
            btn.image = item.path.length ? sd_ui_icon_for_path_size(item.path, @"app", 112) : [NSImage imageWithSystemSymbolName:@"app" accessibilityDescription:nil];
            btn.itemPath = item.path;
            btn.itemBundleID = item.bundleID;
            btn.folderID = folder.folderID;
            btn.itemPID = entryPID;
            btn.target = self;
            btn.action = @selector(onTileClick:);
            btn.isDockTile = !isMenuBarSurface;
            btn.toolTip = (!isMenuBarSurface && display.length > 13) ? display : nil;
            [btn setAccessibilityLabel:display];
            if (!isMenuBarSurface && entryPID > 0) {
                btn.hoverAction = ^(SDFolderTileButton *tile, BOOL hovered) {
                    if (hovered && tile.window && tile.itemPID > 0) {
                        NSRect inWin = [tile convertRect:tile.bounds toView:nil];
                        NSRect onScreen = [tile.window convertRectToScreen:inWin];
                        sd_dock_preview_show_for_pid(tile.itemPID, onScreen);
                    } else {
                        sd_dock_preview_hide_soon();
                    }
                };
            }
            if (isMenuBarSurface && item.bundleID.length) {
                __weak typeof(self) weakSelf = self;
                btn.serviceMenuAction = ^BOOL(NSButton *tile) {
                    return [weakSelf showServiceMenu:(SDFolderTileButton *)tile];
                };
            }
            {
                __weak typeof(self) weakSelf = self;
                btn.dragStartAction = ^(SDFolderTileButton *tile) {
                    weakSelf.dragOutCompleted = NO;
                    if (!sd_ui_motion()) return;
                    NSView *liftedCell = tile.superview;
                    NSUInteger liftedIdx = [weakSelf.activeTileCells indexOfObject:liftedCell];
                    NSUInteger total = weakSelf.activeTileCells.count;
                    if (liftedIdx == NSNotFound || total <= 1) return;
                    // Tactile Apple squeeze: sibling tiles softly contract inward when one is lifted.
                    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
                        ctx.duration = 0.20;
                        ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
                        for (NSUInteger idx = 0; idx < total; idx++) {
                            NSView *c = weakSelf.activeTileCells[idx];
                            if (c == liftedCell) continue;
                            c.wantsLayer = YES;
                            c.layer.anchorPoint = CGPointMake(0.5, 0.5);
                            c.layer.position = CGPointMake(NSMidX(c.frame), NSMidY(c.frame));
                            CABasicAnimation *squeeze = [CABasicAnimation animationWithKeyPath:@"transform"];
                            squeeze.fromValue = [NSValue valueWithCATransform3D:c.layer.transform];
                            squeeze.toValue = [NSValue valueWithCATransform3D:CATransform3DMakeScale(0.93, 0.93, 1.0)];
                            squeeze.duration = 0.18;
                            squeeze.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
                            [c.layer addAnimation:squeeze forKey:@"grabSqueeze"];
                            c.layer.transform = CATransform3DMakeScale(0.93, 0.93, 1.0);
                        }
                    }];
                };
                btn.dragOutAction = ^(SDFolderTileButton *tile, NSPoint screenPoint) {
                    (void)screenPoint;
                    weakSelf.dragOutCompleted = YES;
                    weakSelf.reorderSnapshot = nil;
                    NSString *fid = tile.folderID;
                    NSString *key = tile.itemPath.length ? tile.itemPath : tile.itemBundleID;
                    if (!fid.length || !key.length) return;
                    // Defer tearing down the popup until AppKit finishes ending the drag session.
                    dispatch_async(dispatch_get_main_queue(), ^{
                        SDFolder *target = [weakSelf.store folderWithID:fid];
                        if (!target || ![target removeItemAtPath:key]) return;
                        [weakSelf commitFolderChange:target closeIfEmpty:YES animatePath:nil];
                    });
                };
            }
            NSMenu *ctx = [NSMenu new];
            NSMenuItem *open = [[NSMenuItem alloc] initWithTitle:@"Open" action:@selector(onTileMenuOpen:) keyEquivalent:@""];
            open.target = self; open.representedObject = @{ @"folderID": folder.folderID, @"path": item.path ?: @"", @"bundleID": item.bundleID ?: @"", @"pid": @(entryPID) };
            NSMenuItem *show = [[NSMenuItem alloc] initWithTitle:@"Show in Finder" action:@selector(onTileShowInFinder:) keyEquivalent:@""];
            show.target = self; show.representedObject = item.path;
            NSMenuItem *rem = [[NSMenuItem alloc] initWithTitle:@"Remove from Folder" action:@selector(onTileRemove:) keyEquivalent:@""];
            rem.target = self; rem.representedObject = item.path.length ? item.path : item.bundleID;
            [ctx addItem:open];
            [ctx addItem:show];
            [ctx addItem:NSMenuItem.separatorItem];
            [ctx addItem:rem];
            btn.menu = ctx;
            [cell addSubview:btn];

            btn.appIcon = btn.image;
            if (isMenuBarSurface) {
                NSImage *live = useLive ? [self statusImageForBundle:item.bundleID path:item.path] : nil;
                if (live) {
                    live = [live copy];
                    live.size = NSMakeSize(22, 22);
                    btn.imageScaling = NSImageScaleNone;
                    btn.contentTintColor = live.isTemplate ? NSColor.labelColor : nil;
                    btn.image = live;
                }
            }
            [tiles addObject:btn];
            [btn updateBadge:badges[item.path] ?: badges[item.name] ?: badges[display]];

            NSTextField *lbl = [NSTextField labelWithString:display];
            lbl.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
            lbl.textColor = NSColor.labelColor;
            lbl.alignment = NSTextAlignmentCenter;
            lbl.lineBreakMode = NSLineBreakByTruncatingTail;
            lbl.frame = NSMakeRect(2, isMenuBarSurface ? 4 : 10, cellW - 4, 15);
            [cell addSubview:lbl];

            if (!isMenuBarSurface && item.bundleID.length) {
                SDRunningDotView *dot = [[SDRunningDotView alloc] initWithFrame:NSMakeRect(round(cellW / 2.0 - 2), 2, 4, 4)];
                dot.hidden = !isAppRunning(item);
                btn.runningDot = dot;
                [cell addSubview:dot];
            }
            if (sd_ui_motion() && self.recentlyAddedPath.length &&
                ([item.path isEqual:self.recentlyAddedPath] || [item.bundleID isEqual:self.recentlyAddedPath])) {
                cell.wantsLayer = YES;
                cell.layer.anchorPoint = CGPointMake(0.5, 0.5);
                cell.layer.position = CGPointMake(NSMidX(cell.frame), NSMidY(cell.frame));
                CABasicAnimation *pop = [CABasicAnimation animationWithKeyPath:@"transform"];
                pop.fromValue = [NSValue valueWithCATransform3D:CATransform3DMakeScale(1.18, 1.18, 1.0)];
                pop.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
                pop.duration = 0.24;
                pop.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
                [cell.layer addAnimation:pop forKey:@"dropIn"];
                cell.alphaValue = 0.25;
                [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
                    ctx.duration = 0.20;
                    cell.animator.alphaValue = 1.0;
                }];
                self.recentlyAddedPath = nil;
            }
            [root addSubview:cell];
            [self.activeTileCells addObject:cell];
            [self.activeTileFrames addObject:[NSValue valueWithRect:cell.frame]];
            [self.activeTileKeys addObject:(item.path.length ? item.path : (item.bundleID ?: @""))];
        }
    }

    if (pageCount > 1) {
        CGFloat dotW = 14, totalW = pageCount * dotW;
        CGFloat sx = (w - totalW) / 2.0;
        for (NSUInteger p = 0; p < pageCount; p++) {
            NSButton *dot = [NSButton buttonWithTitle:(p == self.activePage ? @"●" : @"○") target:self action:@selector(onPageClick:)];
            dot.bordered = NO;
            dot.tag = (NSInteger)p;
            dot.font = [NSFont systemFontOfSize:9];
            dot.frame = NSMakeRect(sx + p * dotW, 6, dotW, 14);
            [root addSubview:dot];
        }
    }

    self.popup.contentView = container;
    NSScreen *screen = [self screenForAnchorRect:self.activeAnchorRect];
    NSRect sf = screen ? screen.frame : NSMakeRect(0, 0, 1440, 900);
    NSRect vf = screen ? screen.visibleFrame : sf;
    NSPoint origin;
    if (self.activeFromDock && !NSIsEmptyRect(self.activeAnchorRect)) {
        NSRect anchor = self.activeAnchorRect;
        // If Dock auto-hide slid the icon slightly below the screen bottom, anchor right at the bottom edge.
        if (NSMaxY(anchor) < NSMinY(sf) + 4) {
            anchor.origin.y = NSMinY(sf) - anchor.size.height + 64;
        }
        origin = sd_dock_popup_origin(anchor, NSMakeSize(w, h), sf, vf);
    } else if (!NSIsEmptyRect(self.activeAnchorRect)) {
        origin = NSMakePoint(round(NSMidX(self.activeAnchorRect) - w / 2.0), round(NSMinY(self.activeAnchorRect) - h - 6));
    } else {
        origin = NSMakePoint(round(NSMidX(vf) - w / 2.0), round(NSMidY(vf) - h / 2.0));
    }
    origin.x = MAX(NSMinX(vf) + 8, MIN(origin.x, NSMaxX(vf) - w - 8));
    origin.y = MAX(NSMinY(vf) + 6, MIN(origin.y, NSMaxY(vf) - h - 8));
    [self.popup setFrame:NSMakeRect(origin.x, origin.y, w, h) display:YES];
    [self.popup invalidateShadow];
    [self.popup orderFrontRegardless];
    [self.popup makeKeyWindow];
    if (isMenuBarSurface && tiles.count) {
        self.tiles = tiles;
        [self syncBadgeTimer];
        [self refreshPopupIcons];
    }

    if (!self.dismissMonitor) {
        __weak typeof(self) weakSelf = self;
        NSEventMask mask = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown;
        self.dismissMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:mask handler:^(NSEvent *e) {
            if (weakSelf.trackingService || !weakSelf.popup.visible) return;
            NSPoint mousePt = NSEvent.mouseLocation;
            BOOL inDock = NO;
            for (NSScreen *sc in NSScreen.screens) {
                if (NSPointInRect(mousePt, sc.frame)) {
                    inDock = sd_dock_hit_strip(mousePt, sc.frame, sc.visibleFrame);
                    break;
                }
            }
            BOOL isRight = (e.type == NSEventTypeRightMouseDown);
            BOOL shouldDismiss = sd_popup_should_dismiss_on_mouse_down(mousePt, weakSelf.popup.frame, weakSelf.activeFromDock, inDock, isRight);
            sd_logf("dock-drag", "dismissMonitor pt=(%.0f,%.0f) inDock=%d fromDock=%d right=%d dismiss=%d",
                    mousePt.x, mousePt.y, inDock, weakSelf.activeFromDock, isRight, shouldDismiss);
            if (!shouldDismiss) {
                return;
            }
            [weakSelf closePopup];
        }];
    }
    if (!self.localDismissMonitor) {
        __weak typeof(self) weakSelf = self;
        NSEventMask mask = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown;
        self.localDismissMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^NSEvent *(NSEvent *e) {
            if (!weakSelf.popup.visible || weakSelf.trackingService) return e;
            if (e.window == weakSelf.popup) return e;
            if (NSPointInRect(NSEvent.mouseLocation, weakSelf.popup.frame)) return e;
            NSStatusItem *si = weakSelf.activeFolderID ? weakSelf.statusItems[weakSelf.activeFolderID] : nil;
            if (si && e.window == si.button.window) return e;
            [weakSelf closePopup];
            return e;
        }];
    }
    if (!self.keyMonitor) {
        __weak typeof(self) weakSelf = self;
        self.keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
            if (e.keyCode == 53 && weakSelf.popup.visible) { [weakSelf closePopup]; return nil; }
            return e;
        }];
    }
}

- (void)onPageClick:(NSButton *)sender {
    self.activePage = (NSUInteger)sender.tag;
    [self renderPopup];
}

- (void)captureAndCollapseAfterActionForBundle:(NSString *)bid collapse:(BOOL)collapse {
    if (!bid.length || ![[self liveBundleIDs] containsObject:bid]) {
        if (collapse) sd_spacer_collapse();
        return;
    }
    __block BOOL done = NO;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        SDFoldersCoordinator *owner = weakSelf;
        if (!owner) {
            if (!done) { done = YES; if (collapse) sd_spacer_collapse(); }
            return;
        }
        [owner loadIcons:[NSSet setWithObject:bid] completion:^(NSDictionary *icons, NSDictionary *badges) {
            if (icons.count) [owner applyIcons:icons badges:badges];
            if (!done) {
                done = YES;
                if (collapse) sd_spacer_collapse();
            }
        }];
    });
    if (collapse) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 800 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (!done) {
                done = YES;
                sd_spacer_collapse();
            }
        });
    }
}

- (void)recollapseAfterNativeMenu:(NSString *)bid pid:(pid_t)pid collapseWhenDone:(BOOL)collapse checksLeft:(int)checks {
    if (checks <= 0) {
        if (collapse) sd_spacer_collapse();
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        BOOL stillOpen = sd_service_menu_is_open_for_pid(bid, pid);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!stillOpen) {
                [weakSelf captureAndCollapseAfterActionForBundle:bid collapse:collapse];
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                [weakSelf recollapseAfterNativeMenu:bid pid:pid collapseWhenDone:collapse checksLeft:checks - 1];
            });
        });
    });
}

- (BOOL)showServiceMenu:(SDFolderTileButton *)tile {
    if (![self.activeFolderID isEqual:tile.folderID] || self.trackingService) return NO;
    self.trackingService = YES;
    pid_t pid = tile.itemPID;
    NSString *bid = tile.itemBundleID;
    // Always read live menu state so checkmarks (e.g. Pause Flow) and dynamic labels never go stale.
    sd_forget_service_menu(bid, pid);
    BOOL restore = sd_spacer_collapsed();
    if (restore) sd_menubar_reveal_only(bid);
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (restore ? 520 : 120) * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (tile.window != self.popup || !self.popup.visible) {
            self.trackingService = NO;
            if (restore) sd_spacer_collapse();
            return;
        }
        void (^afterCommand)(void) = ^{
            SDFoldersCoordinator *s = weakSelf;
            if (!s) return;
            sd_forget_service_menu(bid, pid);
            [s closePopup];
            [s refreshIconAfterMenuCommandForBundle:bid];
        };
        sd_service_menu_fetch_async(bid, pid, YES, afterCommand, ^(SDServiceMenuOutcome outcome, NSMenu *menu) {
            SDFoldersCoordinator *strongSelf = weakSelf;
            if (!strongSelf) {
                if (restore && outcome != SDServiceMenuOutcomeKeepNative) sd_spacer_collapse();
                return;
            }
            if (outcome == SDServiceMenuOutcomeKeepNative) {
                // Native menu is already open at the app's status item: keep it there
                // and recapture its live icon + re-hide once the user closes it.
                strongSelf.trackingService = NO;
                [strongSelf closePopup];
                [strongSelf recollapseAfterNativeMenu:bid pid:pid collapseWhenDone:restore checksLeft:100];
                return;
            }
            if (restore) sd_spacer_collapse();
            // Let AppKit finish dispatching any dismissal before starting another tracking loop.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                if (strongSelf.popup.visible && tile.window == strongSelf.popup)
                    [(menu ?: tile.menu) popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMidX(tile.bounds), NSMidY(tile.bounds)) inView:tile];
                strongSelf.trackingService = NO;
            });
        });
    });
    return YES;
}

- (void)activateStatusItem:(NSString *)bid pid:(pid_t)pid {
    sd_forget_service_menu(bid, pid);
    __weak typeof(self) weakSelf = self;
    if (!sd_spacer_collapsed()) {
        sd_menubar_open_item(bid, pid);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [weakSelf recollapseAfterNativeMenu:bid pid:pid collapseWhenDone:NO checksLeft:100];
        });
        return;
    }
    sd_menubar_reveal_only(bid);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 260 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        sd_menubar_open_item(bid, pid);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [weakSelf recollapseAfterNativeMenu:bid pid:pid collapseWhenDone:YES checksLeft:100];
        });
    });
}

- (void)refreshIconAfterMenuCommandForBundle:(NSString *)bid {
    if (!bid.length || ![[self liveBundleIDs] containsObject:bid]) return;
    if (sd_spacer_collapsed()) {
        sd_menubar_reveal_only(bid);
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 260 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [weakSelf captureAndCollapseAfterActionForBundle:bid collapse:YES];
        });
        return;
    }
    [self captureAndCollapseAfterActionForBundle:bid collapse:NO];
}

- (void)onTileClick:(SDFolderTileButton *)sender {
    SDFolder *folder = [self.store folderWithID:sender.folderID];
    NSString *path = sender.itemPath;
    NSString *bid = sender.itemBundleID;
    pid_t pid = sender.itemPID;
    BOOL isMenuBarFolder = (folder && folder.surface != SDFolderSurfaceDock && !self.activeFromDock);
    [self closePopup];
    if (isMenuBarFolder && bid.length) {
        [self activateStatusItem:bid pid:pid];
        return;
    }
    if (path.length) {
        [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:path]];
    } else if (bid.length) {
        sd_menubar_open_item(bid, 0);
    }
}

- (void)onOpenManagerFromPopup:(id)sender {
    (void)sender;
    [self closePopup];
    [self openManagerOrTab];
}

- (void)onTileMenuOpen:(NSMenuItem *)sender {
    NSDictionary *d = sender.representedObject;
    SDFolder *folder = [self.store folderWithID:d[@"folderID"]];
    NSString *path = d[@"path"];
    NSString *bid = d[@"bundleID"];
    BOOL isMenuBarFolder = (folder && folder.surface != SDFolderSurfaceDock && !self.activeFromDock);
    [self closePopup];
    if (isMenuBarFolder && bid.length) {
        [self activateStatusItem:bid pid:[d[@"pid"] intValue]];
        return;
    }
    if (path.length) [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:path]];
    else if (bid.length) sd_menubar_open_item(bid, 0);
}

- (void)onTileShowInFinder:(NSMenuItem *)sender {
    NSString *path = sender.representedObject;
    if (path.length) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:path]]];
}

- (void)onTileRemove:(NSMenuItem *)sender {
    SDFolder *folder = [self.store folderWithID:self.activeFolderID];
    if (!folder) return;
    if ([folder removeItemAtPath:sender.representedObject]) {
        [self commitFolderChange:folder closeIfEmpty:YES animatePath:nil];
    }
}

- (void)onAddItemsToActive:(id)sender {
    NSString *fid = self.activeFolderID;
    if (!fid.length) return;
    SDFolder *f = [self.store folderWithID:fid];
    if (!f) return;
    NSView *anchor = [sender isKindOfClass:NSView.class] ? (NSView *)sender : self.popup.contentView;
    if (f.surface != SDFolderSurfaceDock && !self.activeFromDock) {
        // Delay one runloop tick when launched from a context menu item so the second menu opens cleanly.
        dispatch_async(dispatch_get_main_queue(), ^{
            SDFolder *cur = [self.store folderWithID:fid];
            if (cur) [self showMenuBarAppPickerForFolder:cur anchoredTo:anchor];
        });
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        SDFolder *cur = [self.store folderWithID:fid];
        if (cur) [self showDockAddMenuForFolder:cur anchoredTo:anchor];
    });
}

- (void)onPickDockItem:(NSMenuItem *)sender {
    NSDictionary *info = sender.representedObject;
    NSString *fid = info[@"folderID"];
    NSString *path = info[@"path"];
    NSString *name = info[@"name"];
    if (!fid.length || !path.length) return;
    SDFolder *folder = [self.store folderWithID:fid];
    if (!folder) return;
    SDFolderItem *item = [[SDFolderItem alloc] initWithPath:path bundleID:bundleIDForPath(path) name:name ?: path.lastPathComponent];
    if ([folder addItem:item]) {
        [self commitFolderChange:folder closeIfEmpty:NO animatePath:path];
    }
}

- (void)onChooseDockPanelMode:(NSMenuItem *)sender {
    NSDictionary *info = sender.representedObject;
    NSString *fid = info[@"folderID"];
    NSInteger mode = [info[@"mode"] integerValue];
    [self addItemsViaPanelToFolderID:fid mode:mode];
}

- (void)addItemsViaPanelToFolderID:(NSString *)folderID {
    // Default strictly to applications so pressing Open/Enter never adds /Applications itself.
    [self addItemsViaPanelToFolderID:folderID mode:0];
}

- (void)addItemsViaPanelToFolderID:(NSString *)folderID mode:(NSInteger)mode {
    SDFolder *folder = [self.store folderWithID:folderID];
    if (!folder) return;
    BOOL reopen = self.popup.visible && [self.activeFolderID isEqual:folderID];
    BOOL fromDock = self.activeFromDock;
    NSRect anchor = self.activeAnchorRect;
    // Close the non-activating popup and activate the app so the remote XPC NSOpenPanel
    // receives key focus and mouse clicks reliably.
    [self closePopup];
    if (@available(macOS 14.0, *)) {
        [NSApp activate];
    } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [NSApp activateIgnoringOtherApps:YES];
#pragma clang diagnostic pop
    }
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowsMultipleSelection = YES;
    panel.treatsFilePackagesAsDirectories = NO;
    panel.level = NSModalPanelWindowLevel;
    if (mode == 2) {
        // Folder mode
        panel.canChooseDirectories = YES;
        panel.canChooseFiles = NO;
        panel.prompt = @"Add Folder";
        panel.directoryURL = [NSURL fileURLWithPath:NSHomeDirectory()];
    } else if (mode == 1) {
        // File mode
        panel.canChooseDirectories = NO;
        panel.canChooseFiles = YES;
        panel.prompt = @"Add File";
        panel.directoryURL = [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Desktop"]];
    } else {
        // App mode (strictly .app bundles / applications)
        panel.canChooseDirectories = NO;
        panel.canChooseFiles = YES;
        panel.allowedContentTypes = @[UTTypeApplicationBundle, UTTypeApplication];
        panel.prompt = @"Add App";
        panel.directoryURL = [NSURL fileURLWithPath:@"/Applications"];
    }
    [panel makeKeyAndOrderFront:nil];
    if ([panel runModal] != NSModalResponseOK) return;
    BOOL changed = NO;
    for (NSURL *url in panel.URLs) {
        NSString *name = [NSFileManager.defaultManager displayNameAtPath:url.path] ?: url.lastPathComponent;
        if ([name.lowercaseString hasSuffix:@".app"] && name.length > 4) name = [name substringToIndex:name.length - 4];
        SDFolderItem *item = [[SDFolderItem alloc] initWithPath:url.path bundleID:bundleIDForPath(url.path) name:name];
        if ([folder addItem:item]) changed = YES;
    }
    if (changed) {
        [self.store save];
        [self regenerateHelper:folder];
        [self syncAll];
        if (self.popup.visible && [self.activeFolderID isEqual:folderID]) {
            [self renderPopup];
        } else if (reopen && !self.popup.visible) {
            [self openPopupForFolderID:folderID anchorRect:anchor fromDock:fromDock];
        }
    }
}


@end


static SDFoldersCoordinator *coord(void) {
    if (!g_coord) g_coord = [SDFoldersCoordinator new];
    return g_coord;
}

void sd_folders_start(void) { [coord() start]; }
void sd_folders_shutdown(void) { [g_coord shutdown]; g_coord = nil; }
void sd_folders_open_manager(void) { [coord() openManagerOrTab]; }
void sd_folders_set_open_handler(void (^handler)(void)) { coord().openHandler = handler; }
NSView *sd_folders_embedded_view(NSRect frame) { return [coord() embeddedManagerViewWithFrame:frame]; }
void sd_folders_reload_embedded(void) { [coord() reloadManager]; }
BOOL sd_folders_point_in_status_item(NSPoint screenPoint) {
    if (!g_coord) return NO;
    for (NSStatusItem *si in g_coord.statusItems.allValues) {
        if (si.button.window && NSPointInRect(screenPoint, si.button.window.frame)) return YES;
    }
    return NO;
}
void sd_folders_open_popup(NSString *folderID, NSRect anchorRect, BOOL fromDock) {
    [coord() openPopupForFolderID:folderID anchorRect:anchorRect fromDock:fromDock];
}
