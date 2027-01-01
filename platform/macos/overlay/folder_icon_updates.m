#import "folders_panel_internal.h"

// Shows live icons in folders, and hides originals once their icons are known.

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

@implementation SDMenuBarIconSource {
    NSUInteger _watch;
    NSArray<SDStatusIconObservation *> *_observations;
    dispatch_queue_t _disk;
}

- (instancetype)init {
    if ((self = [super init])) _disk = dispatch_queue_create("local.signaldeck.icon-cache", DISPATCH_QUEUE_SERIAL);
    return self;
}

- (BOOL)canCapture { return CGPreflightScreenCaptureAccess(); }

- (void)capture:(NSSet<NSString *> *)ids badges:(BOOL)badges done:(void (^)(SDIcons *, SDBadges *))done {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        SDBadges *labels = badges ? sd_dock_badge_labels() : nil;
        sd_menubar_icons(ids, ^(NSDictionary *icons) {
            dispatch_async(dispatch_get_main_queue(), ^{ done(icons, labels); });
        });
    });
}

- (void)watch:(NSSet<NSString *> *)ids changed:(void (^)(NSString *))changed {
    NSUInteger watch = ++_watch;
    _observations = nil;
    if (!ids.count || !AXIsProcessTrusted()) return;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableArray<SDStatusIconObservation *> *observations = [NSMutableArray new];
        for (NSString *bid in ids) {
            SDStatusIconObservation *observation = [SDStatusIconObservation observeBundle:bid changed:^{ changed(bid); }];
            if (observation) [observations addObject:observation];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf start:observations watch:watch]; });
    });
}

- (void)start:(NSArray<SDStatusIconObservation *> *)observations watch:(NSUInteger)watch {
    if (watch != _watch) return;
    _observations = observations;
    for (SDStatusIconObservation *observation in observations) [observation start];
}

- (NSImage *)templateForApp:(NSString *)path { return sd_bundle_tray_template_icon(path); }
- (SDIcons *)savedIcons:(NSSet<NSString *> *)ids { return sd_load_cached_menubar_icons(ids, sd_default_icon_cache_directory()); }

- (void)saveIcons:(SDIcons *)icons {
    NSURL *directory = sd_default_icon_cache_directory();
    SDIcons *snap = icons.copy;
    dispatch_async(_disk, ^{ for (NSString *bid in snap) sd_save_cached_menubar_icon(bid, snap[bid], directory); });
}

@end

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

- (NSDictionary *)previewIconsForFolder:(SDFolder *)folder {
    if (!folder.useLiveIcons || folder.surface == SDFolderSurfaceDock) return @{};
    NSArray<SDFolderItem *> *visible = [self visibleMenuBarItemsForFolder:folder];
    NSMutableDictionary *images = [NSMutableDictionary new];
    for (NSUInteger i = 0; i < MIN(4, visible.count); i++) {
        SDFolderItem *item = visible[i];
        if (item.bundleID.length) images[item.bundleID] = [self.icons iconForBundle:item.bundleID appPath:item.path];
    }
    return images;
}

- (void)originalsRevealed:(NSNotification *)note {
    // Assessment mode may suppress AX access entirely until the user reveals originals.
    NSMutableSet *ids = [[self.store hiddenMenuBarBundleIDs] mutableCopy];
    if (note.object) [ids intersectSet:[NSSet setWithObject:note.object]];
    [ids intersectSet:[self liveBundleIDs]];
    [self.icons revealed:ids];
}

- (void)serviceActivated:(NSNotification *)note {
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    [self.icons changed:app.bundleIdentifier];
}

- (void)iconsAfterWake:(NSNotification *)note {
    (void)note;
    [self syncMenuBarItems];
    NSSet *ids = [self liveBundleIDs];
    [self.icons watch:ids];
    for (NSString *bid in ids) [self.icons changed:bid];
}

- (void)refreshLiveFolderIconsForID:(NSString *)fid {
    SDFolder *folder = [self.store folderWithID:fid];
    if (!folder.useLiveIcons) return;
    NSArray<SDFolderItem *> *visible = [self visibleMenuBarItemsForFolder:folder];
    for (NSUInteger i = 0; i < MIN(4, visible.count); i++) [self.icons changed:visible[i].bundleID];
}

- (void)syncHiddenMenuBarBundles {
    NSSet *hidden = [self.store hiddenMenuBarBundleIDs], *ids = [self liveBundleIDs];
    BOOL anyHideOriginals = hidden.count > 0;
    for (SDFolder *folder in self.store.folders)
        if (folder.surface != SDFolderSurfaceDock && folder.hideOriginals) anyHideOriginals = YES;
    sd_menubar_set_has_hiding_folder(anyHideOriginals);
    // Icons from disk show at once, so a restart never flashes plain .app icons.
    if ([self.icons keepOnly:ids]) [self syncMenuBarItems];
    __weak typeof(self) weakSelf = self;
    sd_prepare_service_menus(ids, ^{ [weakSelf closePopup]; });
    if (!hidden.count) {
        sd_menubar_clear_folder_bundles();
    } else if ([self.icons hasCaptured:ids] || sd_spacer_collapsed()) {
        // Cache misses must never lift an existing hiding assertion.
        sd_menubar_apply_hidden_bundles(hidden);
    }
    [self.icons follow:ids ready:^{ if (hidden.count) sd_menubar_apply_hidden_bundles(hidden); }];
}

#pragma mark SDLiveIconsHost

- (BOOL)showsBadges { return !self.trackingService && self.popup.visible && self.tiles.count; }

- (void)showIcons:(SDIcons *)icons badges:(SDBadges *)badges {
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
    SDFolder *active = [self.store folderWithID:self.activeFolderID];
    if (!active.useLiveIcons || !self.popup.visible || self.trackingService) return;
    for (SDFolderTileButton *tile in self.tiles) {
        NSRunningApplication *app = tile.itemBundleID.length ?
            [NSRunningApplication runningApplicationsWithBundleIdentifier:tile.itemBundleID].firstObject : nil;
        tile.runningDot.hidden = !app;
        sd_folder_tile_set_icon(tile, [self.icons iconForBundle:tile.itemBundleID appPath:tile.itemPath], app.icon ?: tile.appIcon);
        if (badges) [tile updateBadge:sd_folder_tile_badge(tile, badges)];
    }
}

@end
