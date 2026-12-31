#import "folders_panel_internal.h"

// Live status icons: capture, cache, and hiding originals once their icons are known.

void sd_folder_tile_set_icon(SDFolderTileButton *tile, NSImage *live, NSImage *fallback) {
    NSImage *icon = [live copy];
    icon.size = NSMakeSize(22, 22);
    tile.imageScaling = icon ? NSImageScaleNone : NSImageScaleProportionallyUpOrDown;
    tile.contentTintColor = icon.isTemplate ? NSColor.labelColor : nil;
    tile.image = icon ?: fallback;
}

NSString *sd_folder_tile_badge(SDFolderTileButton *tile, NSDictionary<NSString *, NSString *> *badges) {
    return badges[tile.itemPath] ?: badges[tile.accessibilityLabel] ?: badges[tile.toolTip];
}

@implementation SDFoldersCoordinator (LiveIcons)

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

- (void)loadIcons:(NSSet *)ids completion:(void (^)(NSDictionary *, NSDictionary *))completion {
    BOOL needsBadges = !self.trackingService && self.popup.visible && self.tiles.count;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSDictionary *badges = needsBadges ? sd_dock_badge_labels() : nil;
        sd_menubar_icons(ids, ^(NSDictionary *icons) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(icons,badges); });
        });
    });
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
        sd_folder_tile_set_icon(tile, [self statusImageForBundle:tile.itemBundleID path:tile.itemPath], app.icon ?: tile.appIcon);
        if (badges) [tile updateBadge:sd_folder_tile_badge(tile, badges)];
    }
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

@end
