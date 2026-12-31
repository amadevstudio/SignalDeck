#import "folders_panel_internal.h"

// Which apps are running, and what that changes in menu bar folders.

static void *kRunningAppsContext = &kRunningAppsContext;

static NSArray<NSRunningApplication *> *runningApps(id value) {
    if (![value isKindOfClass:NSArray.class]) return @[];
    return [value filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id app, NSDictionary *bindings) {
        (void)bindings;
        return [app isKindOfClass:NSRunningApplication.class];
    }]];
}

static NSArray<NSRunningApplication *> *appsWithoutProcessIn(NSArray<NSRunningApplication *> *apps, NSArray<NSRunningApplication *> *others) {
    NSMutableSet<NSNumber *> *pids = [NSMutableSet setWithCapacity:others.count];
    for (NSRunningApplication *app in others) [pids addObject:@(app.processIdentifier)];
    NSMutableArray<NSRunningApplication *> *rest = [NSMutableArray new];
    for (NSRunningApplication *app in apps) if (![pids containsObject:@(app.processIdentifier)]) [rest addObject:app];
    return rest;
}

@implementation SDFoldersCoordinator (RunningApps)

- (void)observeRunningApps {
    if (self.observingRunningApps) return;
    self.observingRunningApps = YES;
    [NSWorkspace.sharedWorkspace addObserver:self forKeyPath:@"runningApplications"
                                     options:NSKeyValueObservingOptionNew | NSKeyValueObservingOptionOld context:kRunningAppsContext];
}

- (void)stopObservingRunningApps {
    if (!self.observingRunningApps) return;
    self.observingRunningApps = NO;
    [NSWorkspace.sharedWorkspace removeObserver:self forKeyPath:@"runningApplications" context:kRunningAppsContext];
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    if (context != kRunningAppsContext) {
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
    NSArray *before = runningApps(change[NSKeyValueChangeOldKey]), *after = runningApps(change[NSKeyValueChangeNewKey]);
    NSArray *removed = appsWithoutProcessIn(before, after), *added = appsWithoutProcessIn(after, before);
    if (removed.count) [self handleAppsTerminated:removed];
    if (added.count) [self handleAppsLaunched:added];
}

- (void)onServiceTerminated:(NSNotification *)note {
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    if (app) [self handleAppsTerminated:@[app]];
}

- (void)onAppLaunched:(NSNotification *)note {
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    if (app) [self handleAppsLaunched:@[app]];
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

@end
