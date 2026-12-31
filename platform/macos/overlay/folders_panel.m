#import "folders_panel_internal.h"
#import "folder_events.h"

SDFolderItem *sd_folder_item(NSString *path, NSString *name) {
    NSString *bundleID = [path.pathExtension.lowercaseString isEqual:@"app"] ? [NSBundle bundleWithPath:path].bundleIdentifier : nil;
    if (!name) name = sd_folder_display_name([NSFileManager.defaultManager displayNameAtPath:path] ?: path.lastPathComponent);
    return [[SDFolderItem alloc] initWithPath:path bundleID:bundleID ?: @"" name:name];
}

SDFolderItem *sd_folder_dropped_item(NSURL *url) {
    return [[SDFolderItem alloc] initWithPath:url.path bundleID:[NSBundle bundleWithURL:url].bundleIdentifier ?: @""
                                         name:url.lastPathComponent.stringByDeletingPathExtension];
}

// Lifecycle and folder changes. Each surface lives in its own category file.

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
    [self stopObservingRunningApps];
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
    [self observeRunningApps];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(onHostWillTerminate:)
        name:NSApplicationWillTerminateNotification object:nil];
    [dnc addObserver:self selector:@selector(helperReady:) name:kSDFolderReady object:nil];
    [dnc postNotificationName:kSDHostReady object:nil userInfo:nil deliverImmediately:YES];
    [self syncAll];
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
    [self stopObservingRunningApps];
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
    [self reloadManagerIfVisible];
}

- (void)reloadManagerIfVisible {
    if (self.managerWindow.visible || self.embeddedScroll.window.visible) [self reloadManager];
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
        if (closeIfEmpty && ![self shownItemsOfFolder:folder].count) [self closePopup];
        else [self renderPopup];
    }
    [self reloadManagerIfVisible];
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
        if ([self.activeFolderID isEqual:src.folderID] && ![self shownItemsOfFolder:src].count) [self closePopup];
        else if (self.popup.visible) [self renderPopup];
    });
    return YES;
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

@end

static SDFoldersCoordinator *g_coord;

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
