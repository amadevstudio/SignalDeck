#import "folders_panel_internal.h"
#include "../log.h"

// The floating grid of a folder: contents, drops, reordering and dismissal.
// Geometry rules are in folder_rules.m, the views themselves in folder_popup.m.

@interface SDFolderPopupEntry : NSObject
@property(nonatomic, strong) SDFolderItem *item;
@property(nonatomic) pid_t pid; // 0 unless a menu bar app is running
@property(nonatomic, copy) NSString *title;
@end
@implementation SDFolderPopupEntry
@end

@interface SDRunningDotView : NSView
@end
@implementation SDRunningDotView
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [[NSColor.labelColor colorWithAlphaComponent:0.55] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:self.bounds] fill];
}
@end

static BOOL isAppRunning(SDFolderItem *item) {
    if (!item.bundleID.length) return NO;
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if ([app.bundleIdentifier isEqual:item.bundleID]) return YES;
    }
    return NO;
}

NSMenuItem *sd_folder_menu_add(NSMenu *menu, NSString *title, SEL action, id target, id object) {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    item.target = target;
    item.representedObject = object;
    [menu addItem:item];
    return item;
}

static NSString *reorderKey(NSDictionary *info) {
    NSString *path = info[@"path"];
    return path.length ? path : info[@"bundleID"];
}

static CAMediaTimingFunction *settleCurve(void) { return [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0]; }

static void scaleAroundCentre(NSView *view, NSRect frame) {
    view.wantsLayer = YES;
    view.layer.anchorPoint = CGPointMake(0.5, 0.5);
    view.layer.position = CGPointMake(NSMidX(frame), NSMidY(frame));
}

static void animateScale(NSView *view, CATransform3D from, CATransform3D to, CFTimeInterval duration, NSString *key) {
    CABasicAnimation *scale = [CABasicAnimation animationWithKeyPath:@"transform"];
    scale.fromValue = [NSValue valueWithCATransform3D:from];
    scale.toValue = [NSValue valueWithCATransform3D:to];
    scale.duration = duration;
    scale.timingFunction = settleCurve();
    [view.layer addAnimation:scale forKey:key];
}

static void animateLanding(NSView *cell) {
    scaleAroundCentre(cell, cell.frame);
    animateScale(cell, CATransform3DMakeScale(1.18, 1.18, 1.0), CATransform3DIdentity, 0.24, @"dropIn");
    cell.alphaValue = 0.25;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.20;
        cell.animator.alphaValue = 1.0;
    }];
}

static SDFolderPopupPanel *makePopup(NSSize size) {
    SDFolderPopupPanel *popup = [[SDFolderPopupPanel alloc] initWithContentRect:(NSRect){NSZeroPoint, size}
                                                                      styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                                        backing:NSBackingStoreBuffered
                                                                          defer:NO];
    popup.opaque = NO;
    popup.backgroundColor = NSColor.clearColor;
    popup.hidesOnDeactivate = NO;
    popup.floatingPanel = YES;
    popup.hasShadow = YES;
    popup.level = NSPopUpMenuWindowLevel;
    popup.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle;
    return popup;
}

static NSView *popupBackground(NSSize size, SDFolderDropView **outRoot) {
    NSRect bounds = {NSZeroPoint, size};
    SDFolderDropView *root = *outRoot = [[SDFolderDropView alloc] initWithFrame:bounds];
    root.wantsLayer = YES;
    root.layer.masksToBounds = YES;
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:bounds];
        glass.cornerRadius = 20;
        // Clip NSGlassEffectView's internal shadow to the continuous rounded shape so
        // the window backing rect never chops square gray triangles in the 4 corners;
        // WindowServer (hasShadow = YES) renders the clean rounded outer shadow.
        glass.wantsLayer = YES;
        glass.layer.cornerRadius = root.layer.cornerRadius = 20;
        glass.layer.cornerCurve = root.layer.cornerCurve = kCACornerCurveContinuous;
        glass.layer.masksToBounds = YES;
        root.layer.backgroundColor = NSColor.clearColor.CGColor;
        glass.contentView = root;
        return glass;
    }
    SDPopupBackdrop *backdrop = [[SDPopupBackdrop alloc] initWithFrame:bounds];
    root.layer.cornerRadius = 13;
    [backdrop addSubview:root];
    return backdrop;
}

@implementation SDFoldersCoordinator (PopupView)

- (BOOL)showsMenuBarItemsOf:(SDFolder *)folder {
    return folder && folder.surface != SDFolderSurfaceDock && !self.activeFromDock;
}

- (NSArray<SDFolderItem *> *)shownItemsOfFolder:(SDFolder *)folder {
    return [self showsMenuBarItemsOf:folder] ? [self visibleMenuBarItemsForFolder:folder] : folder.items;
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

- (void)closePopup {
    sd_dock_preview_hide_soon();
    [self stopPopupIcons];
    for (id monitor in self.popupMonitors) [NSEvent removeMonitor:monitor];
    self.popupMonitors = nil;
    [self.popup orderOut:nil];
    self.popup.contentView = nil;
    self.activeFolderID = nil;
    [self restoreDockAutoHideIfNeeded];
}

- (void)renderPopup {
    SDFolder *folder = [self.store folderWithID:self.activeFolderID];
    if (!folder) { [self closePopup]; return; }
    [self stopPopupIcons];
    BOOL menuBar = [self showsMenuBarItemsOf:folder];
    NSArray<SDFolderPopupEntry *> *entries = [self popupEntriesForFolder:folder];
    SDFolderPopupLayout layout = sd_folder_popup_layout(entries.count, self.activePage, menuBar && folder.useLiveIcons);
    self.activePage = layout.page;

    SDFolderDropView *root = nil;
    NSView *container = popupBackground(layout.size, &root);
    [self acceptDropsIn:root forFolder:folder];
    if (layout.pageCount == 1 && entries.count == folder.items.count && folder.items.count > 1) [self allowReorderingIn:root];
    [self addHeaderTo:root forFolder:folder layout:layout];
    NSArray<SDFolderTileButton *> *tiles = [self addTilesTo:root entries:entries folder:folder layout:layout];
    [self addPageDotsTo:root layout:layout];
    [self presentPopup:container size:layout.size];
    if (menuBar && tiles.count) {
        self.tiles = tiles;
        [self syncBadgeTimer];
        [self refreshPopupIcons];
    }
    [self installPopupMonitors];
}

// One entry per item, or one per process for a menu bar app running several times
// (e.g. Claude + Claude-work) so each instance can be clicked and managed on its own.
- (NSArray<SDFolderPopupEntry *> *)popupEntriesForFolder:(SDFolder *)folder {
    BOOL menuBar = [self showsMenuBarItemsOf:folder];
    NSMutableArray<SDFolderPopupEntry *> *entries = [NSMutableArray new];
    for (SDFolderItem *item in [self shownItemsOfFolder:folder]) {
        NSString *title = sd_folder_display_name(item.name);
        NSArray<NSRunningApplication *> *apps = menuBar ? [self runningInstancesForBundleID:item.bundleID] : @[];
        for (NSUInteger i = 0; i < MAX(1, apps.count); i++) {
            SDFolderPopupEntry *entry = [SDFolderPopupEntry new];
            entry.item = item;
            entry.pid = apps.count ? apps[i].processIdentifier : 0;
            entry.title = apps.count > 1 ? sd_instance_label_for_pid(entry.pid, title, i, apps.count) : title;
            [entries addObject:entry];
        }
    }
    return entries;
}

#pragma mark Content

- (void)addHeaderTo:(SDFolderDropView *)root forFolder:(SDFolder *)folder layout:(SDFolderPopupLayout)layout {
    // Use dynamic AppKit system colors (never frozen colorWithAlphaComponent/CGColor).
    BOOL menuBar = [self showsMenuBarItemsOf:folder];
    CGFloat w = layout.size.width, h = layout.size.height, pad = layout.pad;
    NSTextField *title = [NSTextField labelWithString:folder.name];
    title.font = [NSFont systemFontOfSize:(menuBar ? 13 : 14) weight:NSFontWeightSemibold];
    title.textColor = NSColor.labelColor;
    title.alignment = NSTextAlignmentCenter;
    title.frame = NSMakeRect(pad + 26, h - (menuBar ? 25 : 29), w - pad * 2 - 52, 18);
    [root addSubview:title];

    // Subtle trailing action: gear on Menu Bar, + on Dock.
    NSImage *image = [NSImage imageWithSystemSymbolName:(menuBar ? @"gearshape" : @"plus")
                               accessibilityDescription:(menuBar ? @"Manage Folders" : @"Add")];
    if (menuBar) image = [image imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightMedium]];
    NSButton *button = [NSButton buttonWithImage:image target:self
                                          action:(menuBar ? @selector(onOpenManagerFromPopup:) : @selector(onAddItemsToActive:))];
    button.bordered = NO;
    button.contentTintColor = NSColor.secondaryLabelColor;
    button.frame = NSMakeRect(w - pad - 22, h - (menuBar ? 27 : 30), 22, 22);
    [root addSubview:button];

    root.menu = [NSMenu new];
    sd_folder_menu_add(root.menu, menuBar ? @"Add Menu Bar App…" : @"Add Apps or Files…", @selector(onAddItemsToActive:), self, nil);
    sd_folder_menu_add(root.menu, @"Manage Folders…", @selector(onOpenManagerFromPopup:), self, nil);
}

- (NSArray<SDFolderTileButton *> *)addTilesTo:(SDFolderDropView *)root entries:(NSArray<SDFolderPopupEntry *> *)entries
                                       folder:(SDFolder *)folder layout:(SDFolderPopupLayout)layout {
    BOOL menuBar = [self showsMenuBarItemsOf:folder];
    self.activeTileCells = [NSMutableArray new];
    self.activeTileFrames = [NSMutableArray new];
    self.activeTileKeys = [NSMutableArray new];
    if (!entries.count) {
        NSTextField *empty = [NSTextField labelWithString:(menuBar && folder.items.count) ? @"No running apps in this folder" : @"Click + to add apps or files"];
        empty.textColor = NSColor.secondaryLabelColor;
        empty.alignment = NSTextAlignmentCenter;
        empty.frame = NSMakeRect(layout.pad, layout.footerH + 34, layout.size.width - layout.pad * 2, 20);
        [root addSubview:empty];
        return @[];
    }
    NSDictionary *badges = menuBar ? @{} : sd_dock_badge_labels();
    NSMutableArray<SDFolderTileButton *> *tiles = [NSMutableArray new];
    for (NSUInteger i = 0; i < layout.count; i++) {
        SDFolderPopupEntry *entry = entries[layout.first + i];
        SDFolderItem *item = entry.item;
        NSView *cell = [[NSView alloc] initWithFrame:sd_folder_popup_cell_frame(layout, i)];
        SDFolderTileButton *tile = [self addTileTo:cell entry:entry folder:folder];
        [tile updateBadge:badges[item.path] ?: badges[item.name] ?: badges[entry.title]];
        [tiles addObject:tile];
        if (sd_ui_motion() && self.recentlyAddedPath.length &&
            ([item.path isEqual:self.recentlyAddedPath] || [item.bundleID isEqual:self.recentlyAddedPath])) {
            animateLanding(cell);
            self.recentlyAddedPath = nil;
        }
        [root addSubview:cell];
        [self.activeTileCells addObject:cell];
        [self.activeTileFrames addObject:[NSValue valueWithRect:cell.frame]];
        [self.activeTileKeys addObject:(item.path.length ? item.path : (item.bundleID ?: @""))];
    }
    return tiles;
}

- (SDFolderTileButton *)addTileTo:(NSView *)cell entry:(SDFolderPopupEntry *)entry folder:(SDFolder *)folder {
    BOOL menuBar = [self showsMenuBarItemsOf:folder], live = menuBar && folder.useLiveIcons;
    SDFolderItem *item = entry.item;
    CGFloat cellW = NSWidth(cell.frame);
    SDFolderTileButton *tile = [[SDFolderTileButton alloc] initWithFrame:NSMakeRect(6, live ? 20 : 26, cellW - 12, live ? 34 : 60)];
    tile.bordered = NO;
    tile.title = @"";
    tile.imagePosition = NSImageOnly;
    tile.itemPath = item.path;
    tile.itemBundleID = item.bundleID;
    tile.folderID = folder.folderID;
    tile.itemPID = entry.pid;
    tile.target = self;
    tile.action = @selector(onTileClick:);
    tile.isDockTile = !menuBar;
    tile.toolTip = (!menuBar && entry.title.length > 13) ? entry.title : nil;
    [tile setAccessibilityLabel:entry.title];
    tile.appIcon = item.path.length ? sd_ui_icon_for_path_size(item.path, @"app", 112) : [NSImage imageWithSystemSymbolName:@"app" accessibilityDescription:nil];
    sd_folder_tile_set_icon(tile, live ? [self statusImageForBundle:item.bundleID path:item.path] : nil, tile.appIcon);
    tile.menu = [self menuForEntry:entry folder:folder];
    [self addTileActionsTo:tile menuBar:menuBar];
    [cell addSubview:tile];

    NSTextField *label = [NSTextField labelWithString:entry.title];
    label.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    label.textColor = NSColor.labelColor;
    label.alignment = NSTextAlignmentCenter;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    label.frame = NSMakeRect(2, menuBar ? 4 : 10, cellW - 4, 15);
    [cell addSubview:label];

    if (!menuBar && item.bundleID.length) {
        SDRunningDotView *dot = [[SDRunningDotView alloc] initWithFrame:NSMakeRect(round(cellW / 2.0 - 2), 2, 4, 4)];
        dot.hidden = !isAppRunning(item);
        tile.runningDot = dot;
        [cell addSubview:dot];
    }
    return tile;
}

- (NSMenu *)menuForEntry:(SDFolderPopupEntry *)entry folder:(SDFolder *)folder {
    SDFolderItem *item = entry.item;
    NSMenu *menu = [NSMenu new];
    sd_folder_menu_add(menu, @"Open", @selector(onTileMenuOpen:), self,
        @{ @"folderID": folder.folderID, @"path": item.path ?: @"", @"bundleID": item.bundleID ?: @"", @"pid": @(entry.pid) });
    sd_folder_menu_add(menu, @"Show in Finder", @selector(onTileShowInFinder:), self, item.path);
    [menu addItem:NSMenuItem.separatorItem];
    sd_folder_menu_add(menu, @"Remove from Folder", @selector(onTileRemove:), self, item.path.length ? item.path : item.bundleID);
    return menu;
}

- (void)addTileActionsTo:(SDFolderTileButton *)tile menuBar:(BOOL)menuBar {
    __weak typeof(self) weakSelf = self;
    if (!menuBar && tile.itemPID > 0) {
        tile.hoverAction = ^(SDFolderTileButton *hoveredTile, BOOL hovered) {
            if (hovered && hoveredTile.window && hoveredTile.itemPID > 0) {
                NSRect inWin = [hoveredTile convertRect:hoveredTile.bounds toView:nil];
                sd_dock_preview_show_for_pid(hoveredTile.itemPID, [hoveredTile.window convertRectToScreen:inWin]);
            } else {
                sd_dock_preview_hide_soon();
            }
        };
    }
    if (menuBar && tile.itemBundleID.length) {
        tile.serviceMenuAction = ^BOOL(SDFolderTileButton *sender) { return [weakSelf showServiceMenu:sender]; };
    }
    tile.dragStartAction = ^(SDFolderTileButton *sender) {
        weakSelf.dragOutCompleted = NO;
        [weakSelf squeezeTilesAround:sender.superview];
    };
    tile.dragOutAction = ^(SDFolderTileButton *sender, NSPoint screenPoint) {
        (void)screenPoint;
        [weakSelf removeDraggedOutTile:sender];
    };
}

- (void)addPageDotsTo:(NSView *)root layout:(SDFolderPopupLayout)layout {
    if (layout.pageCount < 2) return;
    CGFloat dotW = 14, left = (layout.size.width - layout.pageCount * dotW) / 2.0;
    for (NSUInteger p = 0; p < layout.pageCount; p++) {
        NSButton *dot = [NSButton buttonWithTitle:(p == layout.page ? @"●" : @"○") target:self action:@selector(onPageClick:)];
        dot.bordered = NO;
        dot.tag = (NSInteger)p;
        dot.font = [NSFont systemFontOfSize:9];
        dot.frame = NSMakeRect(left + p * dotW, 6, dotW, 14);
        [root addSubview:dot];
    }
}

- (void)onPageClick:(NSButton *)sender {
    self.activePage = (NSUInteger)sender.tag;
    [self renderPopup];
}

#pragma mark Drops and reordering

- (void)acceptDropsIn:(SDFolderDropView *)root forFolder:(SDFolder *)folder {
    __weak typeof(self) weakSelf = self;
    NSString *fid = folder.folderID;
    root.folderID = fid;
    root.onDropFolderItem = ^BOOL(NSDictionary *info) { return [weakSelf transfer:info to:fid]; };
    root.onDropURLsWithSource = ^BOOL(NSArray<NSURL *> *urls, BOOL fromFinder) { return [weakSelf dropURLs:urls fromFinder:fromFinder intoFolder:fid]; };
}

- (BOOL)dropURLs:(NSArray<NSURL *> *)urls fromFinder:(BOOL)fromFinder intoFolder:(NSString *)fid {
    SDFolder *folder = [self.store folderWithID:fid];
    if (!folder) return NO;
    BOOL added = NO;
    NSMutableArray<NSString *> *unpin = [NSMutableArray new];
    for (NSURL *url in urls) {
        BOOL present = [folder addItem:sd_folder_dropped_item(url)];
        added = added || present;
        NSString *path = [url.path stringByStandardizingPath];
        for (SDFolderItem *item in folder.items) {
            if (present) break;
            present = [[item.path stringByStandardizingPath] isEqualToString:path];
        }
        if (sd_dock_should_unpin_after_url_drop(fromFinder, folder.surface == SDFolderSurfaceMenuBar, url.path, present)) [unpin addObject:url.path];
    }
    if (added) [self commitFolderChange:folder closeIfEmpty:NO animatePath:urls.lastObject.path];
    for (NSString *path in unpin) sd_dock_unpin_app_without_blink(path);
    return added || unpin.count > 0;
}

- (void)removeDraggedOutTile:(SDFolderTileButton *)tile {
    self.dragOutCompleted = YES;
    self.reorderSnapshot = nil;
    NSString *fid = tile.folderID;
    NSString *key = tile.itemPath.length ? tile.itemPath : tile.itemBundleID;
    if (!fid.length || !key.length) return;
    // Defer tearing down the popup until AppKit finishes ending the drag session.
    dispatch_async(dispatch_get_main_queue(), ^{
        SDFolder *folder = [self.store folderWithID:fid];
        if ([folder removeItemAtPath:key]) [self commitFolderChange:folder closeIfEmpty:YES animatePath:nil];
    });
}

- (void)allowReorderingIn:(SDFolderDropView *)root {
    __weak typeof(self) weakSelf = self;
    NSString *fid = root.folderID;
    root.onReorderHover = ^(NSDictionary *info, NSPoint point) { [weakSelf previewReorder:info at:point inFolder:fid]; };
    root.onReorderDrop = ^BOOL(NSDictionary *info, NSPoint point) {
        (void)point;
        SDFolder *folder = [weakSelf.store folderWithID:fid];
        if (!folder) return NO;
        weakSelf.reorderSnapshot = nil;
        [weakSelf commitFolderChange:folder closeIfEmpty:NO animatePath:reorderKey(info)];
        return YES;
    };
    root.onReorderCancel = ^{ [weakSelf cancelReorderInFolder:fid]; };
}

- (void)previewReorder:(NSDictionary *)info at:(NSPoint)point inFolder:(NSString *)fid {
    SDFolder *folder = [self.store folderWithID:fid];
    NSString *key = reorderKey(info);
    if (!folder || !key.length) return;
    NSUInteger from = [self.activeTileKeys indexOfObject:key];
    if (from == NSNotFound) return;
    NSUInteger to = sd_folder_reorder_target_index(point, self.activeTileFrames);
    if (to == NSNotFound || to == from || to >= folder.items.count) return;
    if (!self.reorderSnapshot) self.reorderSnapshot = folder.items;
    if (![folder moveItemFromIndex:from toIndex:to]) return;
    NSView *moved = self.activeTileCells[from];
    for (NSMutableArray *list in @[self.activeTileCells, self.activeTileKeys]) {
        id object = list[from];
        [list removeObjectAtIndex:from];
        [list insertObject:object atIndex:to];
    }
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = sd_ui_motion() ? 0.22 : 0.0;
        ctx.timingFunction = settleCurve();
        for (NSUInteger i = 0; i < MIN(self.activeTileCells.count, self.activeTileFrames.count); i++) {
            NSView *cell = self.activeTileCells[i];
            NSRect dest = self.activeTileFrames[i].rectValue;
            cell.animator.frame = dest;
            if (!sd_ui_motion() || cell == moved) continue;
            scaleAroundCentre(cell, dest);
            animateScale(cell, CATransform3DMakeScale(0.95, 0.95, 1.0), CATransform3DIdentity, 0.20, @"neighborSettle");
        }
    }];
}

- (void)cancelReorderInFolder:(NSString *)fid {
    if (self.dragOutCompleted) {
        self.dragOutCompleted = NO;
        self.reorderSnapshot = nil;
        return;
    }
    if (!self.reorderSnapshot) {
        for (NSView *cell in self.activeTileCells) {
            if (sd_ui_motion()) animateScale(cell, cell.layer.transform, CATransform3DIdentity, 0.18, @"releaseUnsqueeze");
            cell.layer.transform = CATransform3DIdentity;
        }
        return;
    }
    [self.store folderWithID:fid].items = [self.reorderSnapshot mutableCopy];
    self.reorderSnapshot = nil;
    if ([[self shownFolderID] isEqual:fid]) [self renderPopup];
}

// Sibling tiles softly contract when one is lifted.
- (void)squeezeTilesAround:(NSView *)lifted {
    if (!sd_ui_motion() || self.activeTileCells.count < 2 || ![self.activeTileCells containsObject:lifted]) return;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.20;
        ctx.timingFunction = settleCurve();
        CATransform3D squeezed = CATransform3DMakeScale(0.93, 0.93, 1.0);
        for (NSView *cell in self.activeTileCells) {
            if (cell == lifted) continue;
            scaleAroundCentre(cell, cell.frame);
            animateScale(cell, cell.layer.transform, squeezed, 0.18, @"grabSqueeze");
            cell.layer.transform = squeezed;
        }
    }];
}

#pragma mark Window

- (void)presentPopup:(NSView *)container size:(NSSize)size {
    if (!self.popup) self.popup = makePopup(size);
    // Always follow macOS system appearance (Light/Dark Auto) on folder popups.
    self.popup.appearance = nil;
    self.popup.contentView = container;
    NSScreen *screen = [self screenForAnchorRect:self.activeAnchorRect];
    NSRect full = screen ? screen.frame : NSMakeRect(0, 0, 1440, 900), visible = screen ? screen.visibleFrame : full;
    NSRect anchor = self.activeAnchorRect;
    NSPoint origin;
    if (NSIsEmptyRect(anchor)) {
        origin = NSMakePoint(round(NSMidX(visible) - size.width / 2.0), round(NSMidY(visible) - size.height / 2.0));
    } else if (self.activeFromDock) {
        // If Dock auto-hide slid the icon slightly below the screen bottom, anchor right at the bottom edge.
        if (NSMaxY(anchor) < NSMinY(full) + 4) anchor.origin.y = NSMinY(full) - anchor.size.height + 64;
        origin = sd_dock_popup_origin(anchor, size, full, visible);
    } else {
        origin = NSMakePoint(round(NSMidX(anchor) - size.width / 2.0), round(NSMinY(anchor) - size.height - 6));
    }
    origin = sd_folder_popup_clamp(origin, size, visible);
    [self.popup setFrame:(NSRect){origin, size} display:YES];
    [self.popup invalidateShadow];
    [self.popup orderFrontRegardless];
    [self.popup makeKeyWindow];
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

- (void)installPopupMonitors {
    if (self.popupMonitors) return;
    __weak typeof(self) weakSelf = self;
    NSEventMask press = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown;
    id outside = [NSEvent addGlobalMonitorForEventsMatchingMask:press handler:^(NSEvent *e) {
        SDFoldersCoordinator *coord = weakSelf;
        if (coord.trackingService || !coord.popup.visible) return;
        NSPoint mouse = NSEvent.mouseLocation;
        BOOL inDock = sd_dock_strip_contains(mouse), right = e.type == NSEventTypeRightMouseDown;
        BOOL dismiss = sd_popup_should_dismiss_on_mouse_down(mouse, coord.popup.frame, coord.activeFromDock, inDock, right);
        sd_logf("dock-drag", "press outside popup pt=(%.0f,%.0f) inDock=%d fromDock=%d right=%d dismiss=%d",
                mouse.x, mouse.y, inDock, coord.activeFromDock, right, dismiss);
        if (dismiss) [coord closePopup];
    }];
    id inside = [NSEvent addLocalMonitorForEventsMatchingMask:press handler:^NSEvent *(NSEvent *e) {
        SDFoldersCoordinator *coord = weakSelf;
        if (!coord.popup.visible || coord.trackingService || e.window == coord.popup) return e;
        if (NSPointInRect(NSEvent.mouseLocation, coord.popup.frame)) return e;
        NSStatusItem *own = coord.activeFolderID ? coord.statusItems[coord.activeFolderID] : nil;
        if (own && e.window == own.button.window) return e;
        [coord closePopup];
        return e;
    }];
    id escape = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
        if (e.keyCode != 53 || !weakSelf.popup.visible) return e;
        [weakSelf closePopup];
        return nil;
    }];
    NSMutableArray *monitors = [NSMutableArray new];
    if (outside) [monitors addObject:outside];
    if (inside) [monitors addObject:inside];
    if (escape) [monitors addObject:escape];
    self.popupMonitors = monitors;
}

#pragma mark Live icons in the open popup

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
    if ([self showsMenuBarItemsOf:active] && !active.useLiveIcons) return;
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

@end
