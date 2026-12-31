#import "folders_panel_internal.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

// What the user can do with a tile: open it, use its status menu, remove or add items.

static NSOpenPanel *addItemsPanel(NSInteger mode) {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowsMultipleSelection = YES;
    panel.treatsFilePackagesAsDirectories = NO;
    panel.level = NSModalPanelWindowLevel;
    NSString *directory;
    if (mode == 2) {
        // Folder mode
        panel.canChooseDirectories = YES;
        panel.canChooseFiles = NO;
        panel.prompt = @"Add Folder";
        directory = NSHomeDirectory();
    } else if (mode == 1) {
        // File mode
        panel.canChooseDirectories = NO;
        panel.canChooseFiles = YES;
        panel.prompt = @"Add File";
        directory = [NSHomeDirectory() stringByAppendingPathComponent:@"Desktop"];
    } else {
        // App mode (strictly .app bundles / applications)
        panel.canChooseDirectories = NO;
        panel.canChooseFiles = YES;
        panel.allowedContentTypes = @[UTTypeApplicationBundle, UTTypeApplication];
        panel.prompt = @"Add App";
        directory = @"/Applications";
    }
    panel.directoryURL = [NSURL fileURLWithPath:directory];
    return panel;
}

@implementation SDFoldersCoordinator (TileActions)

- (void)openItemAtPath:(NSString *)path bundleID:(NSString *)bid pid:(pid_t)pid inFolder:(NSString *)fid {
    BOOL statusItem = bid.length && [self showsMenuBarItemsOf:[self.store folderWithID:fid]];
    [self closePopup];
    if (statusItem) [self activateStatusItem:bid pid:pid];
    else if (path.length) [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:path]];
    else if (bid.length) sd_menubar_open_item(bid, 0);
}

- (void)onTileClick:(SDFolderTileButton *)sender {
    [self openItemAtPath:sender.itemPath bundleID:sender.itemBundleID pid:sender.itemPID inFolder:sender.folderID];
}

- (void)onTileMenuOpen:(NSMenuItem *)sender {
    NSDictionary *d = sender.representedObject;
    [self openItemAtPath:d[@"path"] bundleID:d[@"bundleID"] pid:[d[@"pid"] intValue] inFolder:d[@"folderID"]];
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

- (void)onOpenManagerFromPopup:(id)sender {
    (void)sender;
    [self closePopup];
    [self openManagerOrTab];
}

#pragma mark Status item menus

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

#pragma mark Adding items

- (void)onAddItemsToActive:(id)sender {
    NSString *fid = self.activeFolderID;
    if (!fid.length) return;
    SDFolder *f = [self.store folderWithID:fid];
    if (!f) return;
    NSView *anchor = [sender isKindOfClass:NSView.class] ? (NSView *)sender : self.popup.contentView;
    BOOL menuBar = [self showsMenuBarItemsOf:f];
    // Delay one runloop tick when launched from a context menu item so the second menu opens cleanly.
    dispatch_async(dispatch_get_main_queue(), ^{
        SDFolder *cur = [self.store folderWithID:fid];
        if (!cur) return;
        if (menuBar) [self showMenuBarAppPickerForFolder:cur anchoredTo:anchor];
        else [self showDockAddMenuForFolder:cur anchoredTo:anchor];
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
    if ([folder addItem:sd_folder_item(path, name ?: path.lastPathComponent)]) {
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
    BOOL reopen = [[self shownFolderID] isEqual:folderID];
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
    NSOpenPanel *panel = addItemsPanel(mode);
    [panel makeKeyAndOrderFront:nil];
    if ([panel runModal] != NSModalResponseOK) return;
    BOOL changed = NO;
    for (NSURL *url in panel.URLs) if ([folder addItem:sd_folder_item(url.path, nil)]) changed = YES;
    if (!changed) return;
    [self.store save];
    [self regenerateHelper:folder];
    [self syncAll];
    if ([[self shownFolderID] isEqual:folderID]) [self renderPopup];
    else if (reopen && !self.popup.visible) [self openPopupForFolderID:folderID anchorRect:anchor fromDock:fromDock];
}

@end
