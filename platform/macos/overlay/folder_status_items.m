#import "folders_panel_internal.h"

// Folder icons in the menu bar and their menus.

@implementation SDFoldersCoordinator (StatusItems)

- (void)syncMenuBarItems {
    NSMutableSet *keep = [NSMutableSet new];
    for (SDFolder *f in self.store.folders) {
        if (f.surface == SDFolderSurfaceDock) continue;
        NSArray<SDFolderItem *> *visible = [self visibleMenuBarItemsForFolder:f];
        // Don't clutter the menu bar with a folder that has no running apps.
        if (!visible.count) continue;
        [keep addObject:f.folderID];
        if (!self.statusItems[f.folderID]) self.statusItems[f.folderID] = [self makeStatusItemForFolderID:f.folderID];
        NSStatusBarButton *button = self.statusItems[f.folderID].button;
        NSImage *img = sd_folder_preview_items(visible, 20, [self previewIconsForFolder:f]);
        img.template = NO;
        button.image = img;
        button.imagePosition = NSImageOnly;
        button.toolTip = f.name;
        for (NSView *sub in button.subviews) {
            if ([sub isKindOfClass:SDFolderStatusDropView.class]) sub.frame = button.bounds;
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

- (NSStatusItem *)makeStatusItemForFolderID:(NSString *)fid {
    NSStatusItem *si = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    si.autosaveName = [NSString stringWithFormat:@"SignalDeck.Folder.%@", fid];
    si.button.target = self;
    si.button.action = @selector(onStatusItemClick:);
    [si.button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
    si.button.identifier = fid;
    SDFolderStatusDropView *drop = [[SDFolderStatusDropView alloc] initWithFrame:si.button.bounds];
    drop.folderID = fid;
    drop.targetButton = si.button;
    __weak typeof(self) weakSelf = self;
    drop.onEnter = ^{ [weakSelf refreshLiveFolderIconsForID:fid]; };
    drop.onDropURLs = ^BOOL(NSString *target, NSArray<NSURL *> *urls) {
        SDFolder *folder = [weakSelf.store folderWithID:target];
        if (!folder) return NO;
        BOOL added = NO;
        for (NSURL *url in urls) if ([folder addItem:sd_folder_dropped_item(url)]) added = YES;
        if (added) [weakSelf commitFolderChange:folder closeIfEmpty:NO animatePath:urls.lastObject.path];
        return added;
    };
    drop.onDropFolderItem = ^BOOL(NSString *target, NSDictionary *info) { return [weakSelf transfer:info to:target]; };
    [si.button addSubview:drop];
    return si;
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

- (void)onStatusItemClick:(NSStatusBarButton *)sender {
    NSString *fid = sender.identifier;
    if (!fid.length) return;
    NSEvent *ev = NSApp.currentEvent;
    BOOL rightClick = ev && (ev.type == NSEventTypeRightMouseUp || ev.type == NSEventTypeRightMouseDown ||
                             (ev.modifierFlags & NSEventModifierFlagControl));
    if (rightClick) {
        [self closePopup];
        SDFolder *f = [self.store folderWithID:fid];
        if (f) [NSMenu popUpContextMenu:[self statusMenuForFolder:f] withEvent:ev forView:sender];
        return;
    }
    if ([[self shownFolderID] isEqual:fid]) {
        [self closePopup];
        return;
    }
    NSRect winFrame = [sender convertRect:sender.bounds toView:nil];
    NSRect screenFrame = sender.window ? [sender.window convertRectToScreen:winFrame] : NSZeroRect;
    [self openPopupForFolderID:fid anchorRect:screenFrame fromDock:NO];
}

- (NSMenu *)statusMenuForFolder:(SDFolder *)f {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:f.name];
    sd_folder_menu_add(menu, @"Open Folder", @selector(onStatusMenuOpen:), self, f.folderID);
    sd_folder_menu_add(menu, @"Manage Folders…", @selector(onStatusMenuManage:), self, nil);
    if (sd_menubar_hider_supported()) {
        NSMenuItem *hide = sd_folder_menu_add(menu, @"Hide Originals", @selector(onStatusMenuToggleHide:), self, f.folderID);
        hide.state = f.hideOriginals ? NSControlStateValueOn : NSControlStateValueOff;
    }
    [menu addItem:NSMenuItem.separatorItem];
    sd_folder_menu_add(menu, @"Delete Folder", @selector(onStatusMenuDelete:), self, f.folderID);
    return menu;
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
    [self reloadManagerIfVisible];
}

- (void)onStatusMenuDelete:(NSMenuItem *)sender {
    [self confirmAndDeleteFolderID:sender.representedObject];
}

#pragma mark SDCmdDragHost

- (SDFolderRects *)statusItemFrames {
    NSMutableDictionary<NSString *, NSValue *> *frames = [NSMutableDictionary dictionaryWithCapacity:self.statusItems.count];
    for (NSString *fid in self.statusItems) {
        NSWindow *window = self.statusItems[fid].button.window;
        if (window) frames[fid] = [NSValue valueWithRect:window.frame];
    }
    return frames;
}

- (void)highlightFolder:(NSString *)fid on:(BOOL)on {
    NSStatusBarButton *button = self.statusItems[fid].button;
    if (button) sd_folder_animate_hover(button, on);
}

- (void)pickedUpBundle:(NSString *)bid { [self.icons prefetch:bid]; }

- (void)dropItem:(SDFolderItem *)item intoFolder:(NSString *)fid {
    SDFolder *folder = [self.store folderWithID:fid];
    BOOL added = [folder addItem:item];
    NSSet *hidden = folder ? [self.store hiddenMenuBarBundleIDs] : nil;
    void (^hide)(void) = ^{ if (hidden.count) sd_menubar_apply_hidden_bundles(hidden); };
    if (!added) {
        if (hidden.count) [self.icons supersede];
        hide();
        [self highlightFolder:fid on:NO];
        return;
    }
    [self.store save];
    [self regenerateHelper:folder];
    NSStatusBarButton *button = self.statusItems[fid].button;
    if (button) sd_folder_animate_absorb(button);
    [self syncMenuBarItems];
    [self syncDockHelpers];
    [self.icons watch:[self liveBundleIDs]];
    NSSet *bundle = [NSSet setWithObject:item.bundleID];
    if (folder.useLiveIcons && ![self.icons hasCaptured:bundle] && CGPreflightScreenCaptureAccess()) {
        [self.icons warmUp:bundle ready:hide];
    } else {
        [self.icons supersede];
        hide();
    }
    [self reloadManagerIfVisible];
}

@end
