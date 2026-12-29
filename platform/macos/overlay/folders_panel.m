#import "folders_panel_internal.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *const kClickedNotification = @"local.signaldeck.folder.clicked";
static NSString *const kDroppedNotification = @"local.signaldeck.folder.dropped";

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

@implementation SDFoldersCoordinator

- (instancetype)init {
    if ((self = [super init])) {
        _store = [[SDFolderStore alloc] initWithFileURL:[SDFolderStore defaultFileURL]];
        _statusItems = [NSMutableDictionary new];
        _iconCache = [NSMutableDictionary new];
    }
    return self;
}

- (void)start {
    [self.store load];
    NSDistributedNotificationCenter *dnc = NSDistributedNotificationCenter.defaultCenter;
    [dnc addObserver:self selector:@selector(onDockFolderClicked:) name:kClickedNotification object:nil];
    [dnc addObserver:self selector:@selector(onDockFolderDropped:) name:kDroppedNotification object:nil];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self
                                                       selector:@selector(onAppLaunched:)
                                                           name:NSWorkspaceDidLaunchApplicationNotification
                                                         object:nil];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(onServiceTerminated:)
        name:NSWorkspaceDidTerminateApplicationNotification object:nil];
    [self syncAll];
    // Signal any folder helper that queued a click/drop while SignalDeck was launching.
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"local.signaldeck.host.ready"
                                                                  object:nil
                                                                userInfo:nil
                                                      deliverImmediately:YES];
}

- (void)onServiceTerminated:(NSNotification *)note {
    NSRunningApplication *app=note.userInfo[NSWorkspaceApplicationKey];
    sd_forget_service_menu(app.bundleIdentifier,app.processIdentifier);
}

- (void)onAppLaunched:(NSNotification *)note {
    NSRunningApplication *app=note.userInfo[NSWorkspaceApplicationKey];
    NSString *bid = app.bundleIdentifier;
    // Clear cached badge when a folder helper restarts so the next poll resends its badge.
    if ([bid hasPrefix:@"local.signaldeck.folder."]) {
        NSString *fid = [bid substringFromIndex:[@"local.signaldeck.folder." length]];
        [self.lastDockBadges removeObjectForKey:fid];
        [self refreshDockBadges];
        return;
    }
    for (SDFolder *folder in self.store.folders) {
        if (folder.surface==SDFolderSurfaceDock) continue;
        for (SDFolderItem *item in folder.items) {
            if ([bid isEqual:item.bundleID]) {
                [self syncHiddenMenuBarBundles];
                return;
            }
        }
    }
}

- (BOOL)moveFolderItem:(NSDictionary *)info toFolderID:(NSString *)dstFID {
    NSString *srcFID = info[@"folderID"];
    NSString *path = info[@"path"];
    NSString *bid = info[@"bundleID"];
    NSString *name = info[@"name"];
    if (![self.store moveItemWithPath:(path ?: @"") bundleID:(bid ?: @"") name:(name ?: @"") fromFolderID:srcFID toFolderID:dstFID]) {
        return NO;
    }
    if (![self.store save]) {
        // Roll back the in-memory move if persistence failed.
        [self.store moveItemWithPath:(path ?: @"") bundleID:(bid ?: @"") name:(name ?: @"") fromFolderID:dstFID toFolderID:srcFID];
        return NO;
    }
    SDFolder *src = [self.store folderWithID:srcFID];
    SDFolder *dst = [self.store folderWithID:dstFID];
    if (src) [self regenerateHelper:src];
    if (dst) [self regenerateHelper:dst];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self syncMenuBarItems];
        [self syncDockHelpers];
        NSSet *hidden = [self.store hiddenMenuBarBundleIDs];
        if (hidden.count) sd_menubar_apply_hidden_bundles(hidden);
        else sd_menubar_restore_all();
        if (src && !src.items.count && [self.activeFolderID isEqual:src.folderID]) [self closePopup];
        else if (self.popup.visible) [self renderPopup];
        if (self.managerWindow.visible || self.embeddedScroll.window.visible) [self reloadManager];
    });
    return YES;
}

- (void)shutdown {
    self.syncToken++;
    [self closePopup];
    [self.badgeTimer invalidate];
    self.badgeTimer = nil;
    for (NSStatusItem *si in self.statusItems.allValues) {
        [NSStatusBar.systemStatusBar removeStatusItem:si];
    }
    [self.statusItems removeAllObjects];
    [NSDistributedNotificationCenter.defaultCenter removeObserver:self];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
    [self stopMenuBarDragTap];
    [self.managerWindow orderOut:nil];
    self.managerWindow = nil;
    sd_menubar_restore_all();
}

- (void)syncAll {
    [self syncMenuBarItems];
    [self syncDockHelpers];
    [self syncHiddenMenuBarBundles];
    [self syncBadgeTimer];
    [self syncMenuBarDragTap];
    if (self.managerWindow.visible || self.embeddedScroll.window.visible) [self reloadManager];
}

- (void)syncMenuBarItems {
    NSMutableSet *keep = [NSMutableSet new];
    for (SDFolder *f in self.store.folders) {
        if (f.surface != SDFolderSurfaceMenuBar && f.surface != SDFolderSurfaceBoth) continue;
        // Don't clutter the menu bar with an empty folder.
        if (!f.items.count) continue;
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
                    [weakSelf.store save];
                    [weakSelf regenerateHelper:target];
                    [weakSelf syncAll];
                }
                return added;
            };
            drop.onDropFolderItem = ^BOOL(NSString *dstFID, NSDictionary *info) {
                return [weakSelf moveFolderItem:info toFolderID:dstFID];
            };
            [si.button addSubview:drop];
            self.statusItems[f.folderID] = si;
        }
        NSImage *img = sd_folder_preview(f, 20, f.useLiveIcons ? self.iconCache.copy : @{});
        img.template = NO;
        si.button.image = img;
        si.button.imagePosition = NSImageOnly;
        si.button.toolTip = f.name;
    }
    for (NSString *fid in self.statusItems.allKeys.copy) {
        if (![keep containsObject:fid]) {
            [NSStatusBar.systemStatusBar removeStatusItem:self.statusItems[fid]];
            [self.statusItems removeObjectForKey:fid];
        }
    }
}

- (void)syncDockHelpers {
    static NSMutableSet<NSString *> *refreshedThisLaunch;
    if (!refreshedThisLaunch) refreshedThisLaunch = [NSMutableSet new];
    NSURL *dir = [SDFolderStore defaultHelpersDirectory];
    NSString *bin = helperBinaryPath();
    BOOL hasBin = [NSFileManager.defaultManager fileExistsAtPath:bin];
    for (SDFolder *f in self.store.folders) {
        if (f.surface != SDFolderSurfaceDock && f.surface != SDFolderSurfaceBoth) continue;
        if (hasBin) {
            NSURL *bundleURL = sd_dock_folder_find_bundle(f.folderID, dir);
            BOOL needsMigration = bundleURL && ![bundleURL.lastPathComponent isEqual:[f.folderID stringByAppendingString:@".app"]];
            if (!bundleURL || needsMigration || ![refreshedThisLaunch containsObject:f.folderID]) {
                sd_dock_folder_write_bundle(f, dir, bin, NSBundle.mainBundle.bundlePath, nil);
                [refreshedThisLaunch addObject:f.folderID];
            }
            sd_dock_folder_launch(f.folderID, dir);
        }
    }
    if (!self.store.lastLoadCorrupted) {
        sd_dock_sync_persistent_apps(self.store.folders, dir);
    }
}

- (void)cacheLiveIcons:(NSDictionary<NSString *, NSImage *> *)icons {
    if (!icons.count) return;
    [self.iconCache addEntriesFromDictionary:icons];
    NSURL *cacheDir = sd_default_icon_cache_directory();
    NSDictionary<NSString *, NSImage *> *snap = icons.copy;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        for (NSString *bid in snap) {
            sd_save_cached_menubar_icon(bid, snap[bid], cacheDir);
        }
    });
}

- (void)syncHiddenMenuBarBundles {
    NSUInteger token=++self.syncToken;
    NSSet *hidden=[self.store hiddenMenuBarBundleIDs];
    NSMutableSet *ids=[NSMutableSet new];
    for (SDFolder *folder in self.store.folders) if (folder.surface!=SDFolderSurfaceDock && folder.useLiveIcons)
        for (SDFolderItem *item in folder.items) if (item.bundleID.length) [ids addObject:item.bundleID];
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
        sd_menubar_restore_all();
    } else if (missing.count && sd_spacer_collapsed() && CGPreflightScreenCaptureAccess()) {
        // Briefly reveal so newly-requested Live icons can be captured before re-hiding.
        sd_spacer_reveal();
    }
    [self warmIcons:ids beforeHiding:hidden token:token attempts:3];
}

- (void)warmIcons:(NSSet *)ids beforeHiding:(NSSet *)hidden token:(NSUInteger)token attempts:(NSUInteger)attempts {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,450*NSEC_PER_MSEC),dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        sd_menubar_icons(ids, ^(NSDictionary *icons) {
            dispatch_async(dispatch_get_main_queue(), ^{
                // Always keep fresh valid captures even if syncToken advanced (never throw away good icons).
                BOOL gotNew = icons.count > 0;
                if (gotNew) {
                    [self cacheLiveIcons:icons];
                    [self syncMenuBarItems];
                    if (self.popup.visible && self.activeFolderID) {
                        SDFolder *active = [self.store folderWithID:self.activeFolderID];
                        if (active && active.surface != SDFolderSurfaceDock && !self.activeFromDock && active.useLiveIcons)
                            [self renderPopup];
                    }
                }
                if (token!=self.syncToken) return;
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

    CGFloat primaryH = NSScreen.screens.firstObject.frame.size.height;
    NSPoint appKitPt = NSMakePoint(cgPt.x, primaryH - cgPt.y);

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
    if (!AXIsProcessTrusted() || !self.statusItems.count) {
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
                    NSSet *hidden = [coord.store hiddenMenuBarBundleIDs];
                    if (folder.useLiveIcons && !coord.iconCache[bid] && CGPreflightScreenCaptureAccess()) {
                        NSUInteger token = ++coord.syncToken;
                        if (sd_spacer_collapsed()) sd_menubar_reveal_only(bid);
                        [coord warmIcons:[NSSet setWithObject:bid] beforeHiding:hidden token:token attempts:3];
                    } else if (hidden.count) {
                        sd_menubar_apply_hidden_bundles(hidden);
                    }
                    if (coord.managerWindow.visible || coord.embeddedScroll.window.visible) [coord reloadManager];
                } else if (si.button) {
                    sd_folder_animate_hover(si.button, NO);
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
    BOOL need = NO;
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
    if (!folder || (folder.surface != SDFolderSurfaceDock && folder.surface != SDFolderSurfaceBoth)) return;
    NSString *bin = helperBinaryPath();
    if (![NSFileManager.defaultManager fileExistsAtPath:bin]) return;
    NSURL *dir = [SDFolderStore defaultHelpersDirectory];
    NSString *hostPath = NSBundle.mainBundle.bundlePath;
    // Snapshot folder fields so background codesign/LSRegisterURL never blocks the main thread.
    SDFolder *snap = [[SDFolder alloc] initWithID:folder.folderID name:folder.name surface:folder.surface];
    snap.style = folder.style;
    for (SDFolderItem *it in folder.items.copy) [snap addItem:it];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        if (sd_dock_folder_write_bundle(snap, dir, bin, hostPath, nil)) {
            sd_dock_refresh_icon_cache();
        }
    });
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
    sd_dock_folder_remove_bundle(fid, [SDFolderStore defaultHelpersDirectory]);
    [self.store deleteFolderWithID:fid];
    [self.store save];
    sd_dock_sync_persistent_apps(self.store.folders, [SDFolderStore defaultHelpersDirectory]);
    [self syncAll];
    // Signal any folder helper that queued a click/drop while SignalDeck was launching.
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"local.signaldeck.host.ready"
                                                                  object:nil
                                                                userInfo:nil
                                                      deliverImmediately:YES];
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
    if (!fid.length || !paths.count) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        SDFolder *folder = [self.store folderWithID:fid];
        if (!folder) return;
        BOOL changed = NO;
        for (NSString *path in paths) {
            if (![path isKindOfClass:NSString.class] || !path.isAbsolutePath) continue;
            NSString *name = [NSFileManager.defaultManager displayNameAtPath:path] ?: path.lastPathComponent;
            SDFolderItem *item = [[SDFolderItem alloc] initWithPath:path bundleID:bundleIDForPath(path) name:name];
            if ([folder addItem:item]) changed = YES;
        }
        if (changed) {
            [self.store save];
            [self regenerateHelper:folder];
            [self syncAll];
            if (self.popup.visible && [self.activeFolderID isEqual:fid]) {
                [self renderPopup];
            }
        }
    });
}

- (void)stopPopupIcons {
    [self.iconTimer invalidate];
    self.iconTimer = nil;
    self.tiles = nil;
    self.refreshingIcons = NO;
}

- (void)refreshPopupIcons {
    if (self.trackingService || !self.tiles.count || self.refreshingIcons || !self.popup.visible) return;
    SDFolder *active = [self.store folderWithID:self.activeFolderID];
    BOOL isMenuBarSurface = active && active.surface != SDFolderSurfaceDock && !self.activeFromDock;
    if (isMenuBarSurface && !active.useLiveIcons) return;
    if (isMenuBarSurface && sd_spacer_collapsed()) {
        BOOL allCached = YES;
        for (SDFolderTileButton *tile in self.tiles) {
            if (tile.itemBundleID.length && !self.iconCache[tile.itemBundleID]) { allCached = NO; break; }
        }
        if (allCached) {
            // Still refresh running dots without re-capturing hidden icons via ScreenCaptureKit.
            for (SDFolderTileButton *tile in self.tiles) {
                NSRunningApplication *app = tile.itemBundleID.length ?
                    [NSRunningApplication runningApplicationsWithBundleIdentifier:tile.itemBundleID].firstObject : nil;
                tile.runningDot.hidden = !app;
            }
            return;
        }
    }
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
        if (icons.count) {
            [owner cacheLiveIcons:icons];
            if (owner.statusItems.count) [owner syncMenuBarItems];
        }
        for (SDFolderTileButton *tile in owner.tiles) {
            NSRunningApplication *app = tile.itemBundleID.length ?
                [NSRunningApplication runningApplicationsWithBundleIdentifier:tile.itemBundleID].firstObject : nil;
            tile.runningDot.hidden = !app;
            NSImage *live = owner.iconCache[tile.itemBundleID];
            if (live) {
                live = [live copy];
                live.size = NSMakeSize(22, 22);
                tile.imageScaling = NSImageScaleNone;
            } else {
                tile.imageScaling = NSImageScaleProportionallyUpOrDown;
            }
            tile.contentTintColor = (live && live.isTemplate) ? NSColor.labelColor : nil;
            tile.image = live ?: app.icon ?: tile.appIcon;
            [tile updateBadge:badges[tile.itemPath] ?: badges[tile.accessibilityLabel] ?: badges[tile.toolTip]];
        }
    }];
}

- (void)loadIcons:(NSSet *)ids completion:(void (^)(NSDictionary *, NSDictionary *))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSDictionary *badges = sd_dock_badge_labels();
        sd_menubar_icons(ids, ^(NSDictionary *icons) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(icons,badges); });
        });
    });
}

- (void)closePopup {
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
    [self renderPopup];
}

- (void)renderPopup {
    SDFolder *folder = [self.store folderWithID:self.activeFolderID];
    if (!folder) { [self closePopup]; return; }

    [self stopPopupIcons];
    NSMutableArray *tiles = [NSMutableArray new];
    BOOL isMenuBarSurface = (folder.surface != SDFolderSurfaceDock && !self.activeFromDock);
    // Expand menu bar items with multiple running instances (e.g. Claude + Claude-work)
    // into one tile per process so each instance can be clicked/managed individually.
    NSMutableArray<NSDictionary *> *displayEntries = [NSMutableArray new];
    for (SDFolderItem *item in folder.items) {
        NSString *baseDisplay = sd_folder_display_name(item.name);
        if (isMenuBarSurface && item.bundleID.length) {
            NSArray<NSRunningApplication *> *apps = sd_menubar_instances_for_bundle(item.bundleID);
            if (apps.count > 1) {
                for (NSUInteger idx = 0; idx < apps.count; idx++) {
                    pid_t pid = apps[idx].processIdentifier;
                    NSString *label = sd_instance_label_for_pid(pid, baseDisplay, idx, apps.count);
                    [displayEntries addObject:@{ @"item": item, @"pid": @(pid), @"display": label }];
                }
                continue;
            }
        }
        [displayEntries addObject:@{ @"item": item, @"pid": @0, @"display": baseDisplay }];
    }

    // Hug actual item count when < 4 items (matches Dockie's balanced popup card).
    const NSUInteger maxCols = 4, maxRows = 3, perPage = maxCols * maxRows;
    NSUInteger totalEntries = displayEntries.count;
    NSUInteger pageCount = MAX(1, (totalEntries + perPage - 1) / perPage);
    if (self.activePage >= pageCount) self.activePage = pageCount - 1;
    NSUInteger itemsOnPage = totalEntries ? MIN(perPage, totalEntries - self.activePage * perPage) : 0;
    NSUInteger cols = (pageCount > 1 || itemsOnPage >= 4) ? 4 : MAX(2, itemsOnPage ? itemsOnPage : 3);
    NSUInteger visRows = itemsOnPage ? MAX(1, (itemsOnPage + cols - 1) / cols) : 1;

    BOOL useLive = isMenuBarSurface && folder.useLiveIcons;
    CGFloat cellW = useLive ? 86 : 92, cellH = useLive ? 58 : 92;
    CGFloat pad = useLive ? 10 : 14, headerH = useLive ? 32 : 38, footerH = (pageCount > 1 ? 26 : (useLive ? 8 : 12));
    CGFloat w = pad * 2 + cols * cellW;
    CGFloat h = headerH + visRows * cellH + footerH;

    if (!self.popup) {
        self.popup = [[SDFolderPopupPanel alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
                                                           styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                             backing:NSBackingStoreBuffered
                                                               defer:NO];
        self.popup.opaque = NO;
        self.popup.backgroundColor = NSColor.clearColor;
        self.popup.hasShadow = YES;
        self.popup.level = NSPopUpMenuWindowLevel;
        self.popup.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle;
    }

    NSView *container = nil;
    SDFolderDropView *root = nil;
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
        glass.cornerRadius = 20;
        root = [[SDFolderDropView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
        // Light frosted scrim keeps text/glyphs crisp over high-contrast split backgrounds.
        root.wantsLayer = YES;
        [root.effectiveAppearance performAsCurrentDrawingAppearance:^{
            root.layer.backgroundColor = [NSColor.windowBackgroundColor colorWithAlphaComponent:0.55].CGColor;
        }];
        root.layer.cornerRadius = 20;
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
        return [weakDropSelf moveFolderItem:info toFolderID:dropFolderID];
    };
    root.onDropURLs = ^BOOL(NSArray<NSURL *> *urls) {
        SDFolder *target = [weakDropSelf.store folderWithID:dropFolderID];
        if (!target) return NO;
        BOOL added = NO;
        for (NSURL *url in urls) {
            NSBundle *b = [NSBundle bundleWithURL:url];
            NSString *bid = b.bundleIdentifier ?: @"";
            NSString *name = [url.lastPathComponent stringByDeletingPathExtension];
            if ([target addItem:[[SDFolderItem alloc] initWithPath:url.path bundleID:bid name:name]]) {
                added = YES;
            }
        }
        if (added) {
            [weakDropSelf.store save];
            [weakDropSelf regenerateHelper:target];
            [weakDropSelf syncAll];
            if ([weakDropSelf.activeFolderID isEqual:dropFolderID] && weakDropSelf.popup.visible) {
                [weakDropSelf renderPopup];
            }
        }
        return added;
    };

    // Header: centered title + subtle trailing action button (gear on Menu Bar, + on Dock).
    NSTextField *title = [NSTextField labelWithString:folder.name];
    title.font = [NSFont systemFontOfSize:(isMenuBarSurface ? 13 : 14) weight:NSFontWeightSemibold];
    title.textColor = [NSColor.labelColor colorWithAlphaComponent:0.88];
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
    hdrBtn.contentTintColor = [NSColor.labelColor colorWithAlphaComponent:0.55];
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

    if (!folder.items.count) {
        NSTextField *empty = [NSTextField labelWithString:@"Click + to add apps or files"];
        empty.textColor = NSColor.secondaryLabelColor;
        empty.alignment = NSTextAlignmentCenter;
        empty.frame = NSMakeRect(pad, footerH + 34, w - pad * 2, 20);
        [root addSubview:empty];
    } else {
        NSDictionary *badges = isMenuBarSurface ? @{} : sd_dock_badge_labels();
        NSUInteger start = self.activePage * perPage;
        for (NSUInteger i = 0; i < itemsOnPage; i++) {
            NSDictionary *entry = displayEntries[start + i];
            SDFolderItem *item = entry[@"item"];
            pid_t entryPID = [entry[@"pid"] intValue];
            NSUInteger col = i % cols, row = i / cols;
            CGFloat x = itemsOnPage == 1 ? (w - cellW) / 2 : pad + col * cellW;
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
            if (isMenuBarSurface && item.bundleID.length) {
                __weak typeof(self) weakSelf = self;
                btn.serviceMenuAction = ^BOOL(NSButton *tile) {
                    return [weakSelf showServiceMenu:(SDFolderTileButton *)tile];
                };
            }
            {
                __weak typeof(self) weakSelf = self;
                btn.dragOutAction = ^(SDFolderTileButton *tile, NSPoint screenPoint) {
                    (void)screenPoint;
                    NSString *fid = tile.folderID;
                    NSString *key = tile.itemPath.length ? tile.itemPath : tile.itemBundleID;
                    if (!fid.length || !key.length) return;
                    // Defer tearing down the popup until AppKit finishes ending the drag session.
                    dispatch_async(dispatch_get_main_queue(), ^{
                        SDFolder *target = [weakSelf.store folderWithID:fid];
                        if (!target || ![target removeItemAtPath:key]) return;
                        [weakSelf.store save];
                        [weakSelf regenerateHelper:target];
                        [weakSelf syncAll];
                        if (!target.items.count) [weakSelf closePopup];
                        else if ([weakSelf.activeFolderID isEqual:target.folderID] && weakSelf.popup.visible) [weakSelf renderPopup];
                    });
                };
            }
            NSMenu *ctx = [NSMenu new];
            NSMenuItem *open = [[NSMenuItem alloc] initWithTitle:@"Open" action:@selector(onTileMenuOpen:) keyEquivalent:@""];
            open.target = self; open.representedObject = @{ @"folderID": folder.folderID, @"path": item.path ?: @"", @"bundleID": item.bundleID ?: @"" };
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
                NSImage *live = useLive ? self.iconCache[item.bundleID] : nil;
                if (!live && useLive) live = sd_bundle_tray_template_icon(item.path);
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
            lbl.alignment = NSTextAlignmentCenter;
            lbl.lineBreakMode = NSLineBreakByTruncatingTail;
            lbl.frame = NSMakeRect(2, isMenuBarSurface ? 4 : 10, cellW - 4, 15);
            [cell addSubview:lbl];

            if (!isMenuBarSurface && item.bundleID.length) {
                NSView *dot = [[NSView alloc] initWithFrame:NSMakeRect(cellW / 2 - 2, 2, 4, 4)];
                dot.wantsLayer = YES;
                dot.layer.backgroundColor = [NSColor.labelColor colorWithAlphaComponent:0.55].CGColor;
                dot.layer.cornerRadius = 2;
                dot.hidden = !isAppRunning(item);
                btn.runningDot = dot;
                [cell addSubview:dot];
            }
            [root addSubview:cell];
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
    origin.y = MAX(NSMinY(vf) + 8, MIN(origin.y, NSMaxY(vf) - h - 8));
    [self.popup setFrame:NSMakeRect(origin.x, origin.y, w, h) display:YES];
    [self.popup invalidateShadow];
    [self.popup orderFrontRegardless];
    [self.popup makeKeyWindow];
    if (isMenuBarSurface && tiles.count) {
        self.tiles = tiles;
        __weak typeof(self) weakSelf = self;
        self.iconTimer = [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *timer) {
            [weakSelf refreshPopupIcons];
        }];
        [self refreshPopupIcons];
    }

    if (!self.dismissMonitor) {
        __weak typeof(self) weakSelf = self;
        NSEventMask mask = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown;
        self.dismissMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:mask handler:^(__unused NSEvent *e) {
            // Never dismiss on clicks or right-clicks inside the popup itself.
            if (weakSelf.trackingService) return;
            if (weakSelf.popup.visible && NSPointInRect(NSEvent.mouseLocation, weakSelf.popup.frame)) return;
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

- (void)recollapseAfterNativeMenu:(NSString *)bid pid:(pid_t)pid checksLeft:(int)checks {
    if (checks <= 0 || !sd_service_menu_is_open_for_pid(bid, pid)) {
        sd_spacer_collapse();
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [weakSelf recollapseAfterNativeMenu:bid pid:pid checksLeft:checks - 1];
    });
}

- (BOOL)showServiceMenu:(SDFolderTileButton *)tile {
    if (![self.activeFolderID isEqual:tile.folderID] || self.trackingService) return NO;
    self.trackingService=YES;
    pid_t pid = tile.itemPID;
    NSMenu *cached=sd_cached_service_menu_for_pid(tile.itemBundleID, pid);
    if (cached) {
        [cached popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMidX(tile.bounds),NSMidY(tile.bounds)) inView:tile];
        self.trackingService=NO;
        return YES;
    }
    BOOL restore=sd_spacer_collapsed();
    NSString *bid=tile.itemBundleID;
    if (restore) sd_menubar_reveal_only(bid);
    __weak typeof(self) weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(restore?520:120)*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if (tile.window!=self.popup || !self.popup.visible) {
            self.trackingService=NO;
            if (restore) sd_spacer_collapse();
            return;
        }
        BOOL openedNative = NO;
        NSMenu *menu = sd_service_menu_or_native_for_pid(bid, pid, &openedNative, ^{ [weakSelf closePopup]; });
        if (openedNative) {
            // Native menu is already open at the app's status item: don't teleport it.
            self.trackingService = NO;
            [weakSelf closePopup];
            if (restore) [weakSelf recollapseAfterNativeMenu:bid pid:pid checksLeft:100];
            return;
        }
        if (restore) sd_spacer_collapse();
        // Let AppKit finish dispatching the source menu's dismissal before
        // beginning another tracking loop in the folder.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,120*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            if (self.popup.visible && tile.window==self.popup)
                [(menu ?: tile.menu) popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMidX(tile.bounds),NSMidY(tile.bounds)) inView:tile];
            self.trackingService=NO;
        });
    });
    return YES;
}

- (void)activateStatusItem:(NSString *)bid pid:(pid_t)pid {
    if (!sd_spacer_collapsed()) { sd_menubar_open_item(bid, pid); return; }
    sd_menubar_reveal_only(bid);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,220*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        sd_menubar_open_item(bid, pid);
        sd_spacer_collapse();
    });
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
        [self activateStatusItem:bid pid:0];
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
        [self.store save];
        [self regenerateHelper:folder];
        [self syncAll];
        [self renderPopup];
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

- (NSArray<NSDictionary<NSString *, NSString *> *> *)installedAppsExcluding:(SDFolder *)folder {
    NSMutableSet<NSString *> *existing = [NSMutableSet new];
    for (SDFolderItem *it in folder.items) {
        if (it.path.length) [existing addObject:it.path];
    }
    NSMutableDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *byPath = [NSMutableDictionary new];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray<NSString *> *roots = @[@"/Applications", @"/System/Applications", [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]];
    for (NSString *root in roots) {
        NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:root error:nil];
        for (NSString *entry in entries) {
            if (![entry.pathExtension.lowercaseString isEqual:@"app"]) continue;
            NSString *full = [root stringByAppendingPathComponent:entry];
            if ([existing containsObject:full] || byPath[full]) continue;
            NSString *name = [fm displayNameAtPath:full];
            if (!name.length) name = [entry stringByDeletingPathExtension];
            if ([name.lowercaseString hasSuffix:@".app"] && name.length > 4) name = [name substringToIndex:name.length - 4];
            byPath[full] = @{ @"path": full, @"name": name };
        }
    }
    return [byPath.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
    }];
}

- (void)showDockAddMenuForFolder:(SDFolder *)folder anchoredTo:(NSView *)anchor {
    NSMenu *menu = [NSMenu new];
    NSMenuItem *appsHeader = [[NSMenuItem alloc] initWithTitle:@"Applications" action:NULL keyEquivalent:@""];
    NSMenu *appsSub = [NSMenu new];
    NSArray<NSDictionary<NSString *, NSString *> *> *apps = [self installedAppsExcluding:folder];
    if (apps.count) {
        for (NSDictionary<NSString *, NSString *> *app in apps) {
            NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:app[@"name"] action:@selector(onPickDockItem:) keyEquivalent:@""];
            mi.target = self;
            mi.representedObject = @{ @"folderID": folder.folderID, @"path": app[@"path"], @"name": app[@"name"] };
            NSImage *icon = sd_ui_icon_for_path_size(app[@"path"], @"app", 18);
            if (icon) { icon = [icon copy]; icon.size = NSMakeSize(18, 18); mi.image = icon; }
            [appsSub addItem:mi];
        }
    } else {
        NSMenuItem *empty = [[NSMenuItem alloc] initWithTitle:@"All installed apps already added" action:NULL keyEquivalent:@""];
        empty.enabled = NO;
        [appsSub addItem:empty];
    }
    appsHeader.submenu = appsSub;
    [menu addItem:appsHeader];
    [menu addItem:NSMenuItem.separatorItem];

    NSArray<NSArray *> *choices = @[
        @[@"Choose App…", @0, @"app"],
        @[@"Choose File…", @1, @"doc"],
        @[@"Choose Folder…", @2, @"folder"],
    ];
    for (NSArray *c in choices) {
        NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:c[0] action:@selector(onChooseDockPanelMode:) keyEquivalent:@""];
        mi.target = self;
        mi.representedObject = @{ @"folderID": folder.folderID, @"mode": c[1] };
        mi.image = [NSImage imageWithSystemSymbolName:c[2] accessibilityDescription:nil];
        [menu addItem:mi];
    }
    if (anchor && anchor.window) {
        [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(anchor.bounds) + 4) inView:anchor];
    } else {
        [menu popUpMenuPositioningItem:nil atLocation:NSEvent.mouseLocation inView:nil];
    }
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
        [self.store save];
        [self regenerateHelper:folder];
        [self syncAll];
        if (self.popup.visible && [self.activeFolderID isEqual:fid]) [self renderPopup];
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
        } else {
            [self openPopupForFolderID:folderID anchorRect:self.activeAnchorRect fromDock:YES];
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
