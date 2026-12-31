#import "folders_panel_internal.h"
#import "folder_events.h"
#include "../log.h"
#import <dlfcn.h>

// Dock folders: helper apps, badges, auto-hide, and drops coming from the Dock.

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

BOOL sd_dock_strip_contains(NSPoint point) {
    for (NSScreen *screen in NSScreen.screens)
        if (NSPointInRect(point, screen.frame)) return sd_dock_hit_strip(point, screen.frame, screen.visibleFrame);
    return NO;
}

static id dockItemAttribute(AXUIElementRef item, CFStringRef name) {
    CFTypeRef value = NULL;
    return AXUIElementCopyAttributeValue(item, name, &value) == kAXErrorSuccess ? (__bridge_transfer id)value : nil;
}

@implementation SDLiveDock
- (NSString *)appPathAtPoint:(CGPoint)point {
    NSRunningApplication *dockApp = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.dock"].firstObject;
    AXUIElementRef dock = dockApp ? AXUIElementCreateApplication(dockApp.processIdentifier) : NULL;
    if (!dock) return nil;
    AXUIElementSetMessagingTimeout(dock, 0.25f);
    AXUIElementRef hit = NULL;
    AXError err = AXUIElementCopyElementAtPosition(dock, (float)point.x, (float)point.y, &hit);
    CFRelease(dock);
    NSString *path = nil;
    if (err == kAXErrorSuccess && hit && [dockItemAttribute(hit, kAXSubroleAttribute) isEqual:@"AXApplicationDockItem"]) {
        id value = dockItemAttribute(hit, kAXURLAttribute);
        NSURL *url = [value isKindOfClass:NSString.class] ? [NSURL URLWithString:value] : [value isKindOfClass:NSURL.class] ? value : nil;
        if (url.isFileURL && [url.path.pathExtension.lowercaseString isEqual:@"app"]) path = url.path;
    }
    if (hit) CFRelease(hit);
    sd_logf("dock-drag", "press cg=(%.0f,%.0f) err=%d path=%s", point.x, point.y, (int)err, path.UTF8String ?: "");
    return path;
}
- (BOOL)isFolderTile:(NSString *)path { return [path hasPrefix:[SDFolderStore defaultHelpersDirectory].path]; }
- (SDFolderRects *)tileFramesForFolders:(NSArray<NSString *> *)folderIDs {
    NSURL *helpers = [SDFolderStore defaultHelpersDirectory];
    NSMutableDictionary<NSString *, NSValue *> *frames = [NSMutableDictionary new];
    for (NSString *fid in folderIDs) {
        NSRect frame = sd_dock_tile_frame_for_folder(fid, helpers);
        if (!NSIsEmptyRect(frame)) frames[fid] = [NSValue valueWithRect:frame];
    }
    return frames;
}
@end

@implementation SDFoldersCoordinator (DockSync)

- (NSArray<NSString *> *)dockFolderIDs {
    NSMutableArray<NSString *> *ids = [NSMutableArray new];
    for (SDFolder *f in self.store.folders) if (f.surface != SDFolderSurfaceMenuBar) [ids addObject:f.folderID];
    return ids;
}

- (void)syncDockHelpers {
    for (SDFolder *folder in self.store.folders) [self regenerateHelper:folder];
}

- (void)regenerateHelper:(SDFolder *)folder {
    if (!folder || folder.surface==SDFolderSurfaceMenuBar) return;
    NSString *fid=folder.folderID;
    NSDictionary *state=folder.toDictionary;
    if ([self.requestedHelpers[fid] isEqual:state]) return;
    BOOL wasAlreadySynced = (self.requestedHelpers[fid] != nil);
    self.requestedHelpers[fid]=state;
    SDFolder *snapshot=folder.copy;
    NSString *host=NSBundle.mainBundle.bundlePath, *bin=[host stringByAppendingPathComponent:@"Contents/MacOS/sd-folder-helper"];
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

- (void)syncBadgeTimer {
    BOOL need = self.tiles.count > 0 || [self dockFolderIDs].count > 0;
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
            for (SDFolderTileButton *tile in owner.tiles) [tile updateBadge:sd_folder_tile_badge(tile, badges)];
            if (!owner.lastDockBadges) owner.lastDockBadges = [NSMutableDictionary new];
            for (SDFolder *f in snapshot) {
                if (f.surface == SDFolderSurfaceMenuBar) continue;
                NSString *label = sd_folder_aggregate_badge(f, badges);
                if (sd_dock_badge_changed(f.folderID, label, owner.lastDockBadges)) sd_dock_folder_send_badge(f.folderID, label);
            }
        });
    });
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

- (void)restoreDockAutoHideIfNeeded {
    if (!self.suspendedDockAutoHide) return;
    self.suspendedDockAutoHide = NO;
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"local.signaldeck.app"]) return;
    SDCoreDockSetAutoHideFn setFn = sd_core_dock_set_autohide();
    sd_logf("dock-drag", "restoreDockAutoHide setFn=%d", setFn != NULL);
    if (setFn) setFn(true);
}

- (void)onHostWillTerminate:(NSNotification *)note {
    (void)note;
    [self restoreDockAutoHideIfNeeded];
}

- (void)onDockFolderClicked:(NSNotification *)note {
    NSString *fid = note.userInfo[@"id"];
    if (!fid.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([[self shownFolderID] isEqual:fid]) {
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
        BOOL changed = NO, unpinned = NO;
        NSString *dragged = [[self.dockDrag recentAppPath] stringByStandardizingPath];
        for (NSString *path in paths) {
            if (![path isKindOfClass:NSString.class] || !path.isAbsolutePath) continue;
            if ([folder addItem:sd_folder_item(path, nil)]) changed = YES;
            if (dragged.length && [[path stringByStandardizingPath] isEqualToString:dragged]) {
                sd_dock_unpin_app_without_blink(path);
                unpinned = YES;
            }
        }
        if (changed) [self commitFolderChange:folder closeIfEmpty:NO animatePath:paths.lastObject];
        if ((changed || unpinned) && ![[self shownFolderID] isEqual:fid]) {
            self.recentlyAddedPath = paths.lastObject;
            [self openFolder:fid aboveTile:sd_dock_tile_frame_for_folder(fid, [SDFolderStore defaultHelpersDirectory])];
        }
    });
}

#pragma mark SDDockDragHost

- (NSString *)shownFolderID { return self.popup.visible ? self.activeFolderID : nil; }
- (BOOL)shownFromDock { return self.activeFromDock; }
- (NSRect)shownPopupFrame { return self.popup.visible ? self.popup.frame : NSZeroRect; }

- (void)openFolder:(NSString *)folderID aboveTile:(NSRect)tile {
    [self openPopupForFolderID:folderID anchorRect:tile fromDock:YES];
}

- (void)dropApp:(NSString *)path intoFolder:(NSString *)folderID aboveTile:(NSRect)tile {
    SDFolder *folder = [self.store folderWithID:folderID];
    if (!folder) return;
    BOOL added = [folder addItem:sd_folder_item(path, nil)];
    // The app moves: it leaves the Dock even when the folder already had it.
    sd_dock_unpin_app_without_blink(path);
    if (added) [self commitFolderChange:folder closeIfEmpty:NO animatePath:path];
    // Show the app landing, which also keeps Dock auto-hide suspended across the refresh.
    if ([[self shownFolderID] isEqual:folderID]) return;
    self.recentlyAddedPath = path;
    [self openFolder:folderID aboveTile:tile];
}

- (void)dockClickedAt:(NSPoint)point onFolderTile:(BOOL)onFolderTile {
    if (![self shownFolderID] || !self.activeFromDock) return;
    // A click on the folder's own icon toggles it through onDockFolderClicked:.
    BOOL ownIcon = !NSIsEmptyRect(self.activeAnchorRect) && NSPointInRect(point, NSInsetRect(self.activeAnchorRect, -6, -6));
    if (!onFolderTile && !ownIcon) [self closePopup];
}

@end
