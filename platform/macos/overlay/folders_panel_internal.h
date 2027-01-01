#ifndef SD_FOLDERS_PANEL_INTERNAL_H
#define SD_FOLDERS_PANEL_INTERNAL_H

#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import "folders_panel.h"
#import "folders.h"
#import "menubar_folders.h"
#import "dock_folder_helper.h"
#import "menu_internal.h"
#import "folder_rules.h"
#import "folder_drag_tap.h"
#import "folder_live_icons.h"
#import "folder_running_apps.h"

extern NSString *const kFolderItemPasteboardType;

void sd_folder_animate_hover(NSStatusBarButton *btn, BOOL active);
void sd_folder_animate_absorb(NSStatusBarButton *btn);

@interface SDBadgeView : NSView
@property(nonatomic, copy) NSString *text;
+ (NSSize)sizeForText:(NSString *)text;
@end

@interface SDFolderPopupPanel : NSPanel
@end

@interface SDFolderStatusDropView : NSView <NSDraggingDestination>
@property(nonatomic, copy) NSString *folderID;
@property(nonatomic, copy) BOOL (^onDropURLs)(NSString *folderID, NSArray<NSURL *> *urls);
@property(nonatomic, copy) BOOL (^onDropFolderItem)(NSString *folderID, NSDictionary *info);
@property(nonatomic, weak) NSStatusBarButton *targetButton;
@property(nonatomic, copy) void (^onEnter)(void);
@end

NSUInteger sd_folder_reorder_target_index(NSPoint point, NSArray<NSValue *> *cellRects);
BOOL sd_folder_should_remove_after_drag(BOOL isDockTile,
                                        NSDragOperation operation,
                                        NSPoint screenPoint,
                                        NSRect popupFrame,
                                        BOOL droppedInDockStrip);
BOOL sd_folder_should_remove_after_drag_ex(BOOL isDockTile,
                                           NSDragOperation operation,
                                           NSPoint screenPoint,
                                           NSRect popupFrame,
                                           BOOL droppedInDockStrip,
                                           BOOL droppedInMenuBarStrip,
                                           BOOL cancelledWithEscape);
BOOL sd_drag_pasteboard_is_from_finder(NSArray<NSString *> *types);
NSString *sd_folder_hovered_status_id(NSPoint mouseLoc,
                                      NSDictionary<NSString *, NSValue *> *buttonFrames,
                                      NSArray<NSValue *> *screenFrames);

@interface SDFolderDropView : NSView <NSDraggingDestination>
@property(nonatomic, copy) NSString *folderID;
@property(nonatomic, copy) BOOL (^onDropURLs)(NSArray<NSURL *> *urls);
@property(nonatomic, copy) BOOL (^onDropURLsWithSource)(NSArray<NSURL *> *urls, BOOL fromFinder);
@property(nonatomic, copy) BOOL (^onDropFolderItem)(NSDictionary *info);
@property(nonatomic, copy) void (^onReorderHover)(NSDictionary *info, NSPoint localPoint);
@property(nonatomic, copy) BOOL (^onReorderDrop)(NSDictionary *info, NSPoint localPoint);
@property(nonatomic, copy) void (^onReorderCancel)(void);
@property(nonatomic) BOOL dropActive;
@property(nonatomic) BOOL reorderPerformedDrop;
@end

@interface SDFolderTileButton : NSButton <NSDraggingSource>
@property(nonatomic, copy) NSString *folderID;
@property(nonatomic, copy) NSString *itemPath;
@property(nonatomic, copy) NSString *itemBundleID;
@property(nonatomic) pid_t itemPID;
@property(nonatomic, copy) NSString *itemName;
@property(nonatomic, strong) NSImage *appIcon;
@property(nonatomic, strong) NSView *runningDot;
@property(nonatomic, strong) SDBadgeView *badgeView;
@property(nonatomic, strong) SDBadgeView *badge;
@property(nonatomic) BOOL hovered;
@property(nonatomic) BOOL isDockTile;
@property(nonatomic, strong) NSTrackingArea *hoverArea;
@property(nonatomic, copy) void (^clickAction)(SDFolderTileButton *sender);
@property(nonatomic, copy) void (^hoverAction)(SDFolderTileButton *sender, BOOL hovered);
@property(nonatomic, copy) void (^rightClickAction)(SDFolderTileButton *sender);
@property(nonatomic, copy) void (^dragStartAction)(SDFolderTileButton *sender);
@property(nonatomic, copy) void (^dragOutAction)(SDFolderTileButton *sender, NSPoint screenPoint);
@property(nonatomic, copy) BOOL (^serviceMenuAction)(SDFolderTileButton *sender);
- (void)updateBadge:(NSString *)label;
@end

// An item for a path. A nil name uses the Finder name. Only .app bundles get a bundle ID.
SDFolderItem *sd_folder_item(NSString *path, NSString *name);
SDFolderItem *sd_folder_dropped_item(NSURL *url);
NSMenuItem *sd_folder_menu_add(NSMenu *menu, NSString *title, SEL action, id target, id object);
void sd_folder_tile_set_icon(SDFolderTileButton *tile, NSImage *live, NSImage *fallback);
NSString *sd_folder_tile_badge(SDFolderTileButton *tile, NSDictionary<NSString *, NSString *> *badges);

// The real Dock, read through Accessibility.
@interface SDLiveDock : NSObject <SDDockReader>
@end

// The real menu bar icons and their disk cache.
@interface SDMenuBarIconSource : NSObject <SDIconSource>
@end

// Owns the folders and connects the parts: running apps, live icons and drags are objects of
// their own, the views and the Dock helpers are categories with one file each.
@interface SDFoldersCoordinator : NSObject <NSWindowDelegate, SDRunningAppsObserver>
@property(nonatomic, strong) SDFolderStore *store;
@property(nonatomic, strong) SDRunningApps *runningApps;
@property(nonatomic, strong) SDLiveIcons *icons;
@property(nonatomic, strong) SDDockDrag *dockDrag;
@property(nonatomic, strong) SDDragTap *dragTap;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSStatusItem *> *statusItems;
@property(nonatomic, strong) SDFolderPopupPanel *popup;
@property(nonatomic, copy) NSString *activeFolderID;
@property(nonatomic) NSUInteger activePage;
@property(nonatomic) NSRect activeAnchorRect;
@property(nonatomic) BOOL activeFromDock;
@property(nonatomic) BOOL suspendedDockAutoHide;
@property(nonatomic, copy) NSString *recentlyAddedPath;
@property(nonatomic, strong) NSMutableArray<NSView *> *activeTileCells;
@property(nonatomic, strong) NSMutableArray<NSValue *> *activeTileFrames;
@property(nonatomic, strong) NSMutableArray<NSString *> *activeTileKeys;
@property(nonatomic, copy) NSArray<SDFolderItem *> *reorderSnapshot;
@property(nonatomic) BOOL dragOutCompleted;
@property(nonatomic, copy) NSArray *popupMonitors;
@property(nonatomic, copy) NSString *hoveredStatusFolderID;
@property(nonatomic, strong) NSTimer *badgeTimer;
@property(nonatomic) BOOL badgeRefreshing;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *lastDockBadges;
@property(nonatomic, copy) NSArray<SDFolderTileButton *> *tiles;
@property(nonatomic) BOOL refreshingIcons;
@property(nonatomic) BOOL trackingService;
@property(nonatomic, strong) NSWindow *managerWindow;
@property(nonatomic, strong) NSScrollView *managerScroll;
@property(nonatomic, strong) NSView *embeddedView;
@property(nonatomic, strong) NSScrollView *embeddedScroll;
@property(nonatomic, copy) void (^openHandler)(void);
@property(nonatomic, strong) dispatch_queue_t helperQueue;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *requestedHelpers;
- (void)start;
- (void)shutdown;
- (void)syncAll;
- (void)syncDragTap;
- (NSArray<SDFolderItem *> *)visibleMenuBarItemsForFolder:(SDFolder *)folder;
- (void)reloadManagerIfVisible;
- (void)commitFolderChange:(SDFolder *)folder closeIfEmpty:(BOOL)closeIfEmpty animatePath:(NSString *)animatePath;
- (BOOL)transfer:(NSDictionary *)info to:(NSString *)folderID;
- (void)confirmAndDeleteFolderID:(NSString *)fid;
@end

@interface SDFoldersCoordinator (LiveIcons) <SDLiveIconsHost>
- (NSDictionary *)previewIconsForFolder:(SDFolder *)folder;
- (void)originalsRevealed:(NSNotification *)note;
- (void)serviceActivated:(NSNotification *)note;
- (void)iconsAfterWake:(NSNotification *)note;
- (void)refreshLiveFolderIconsForID:(NSString *)fid;
- (void)syncHiddenMenuBarBundles;
@end

@interface SDFoldersCoordinator (StatusItems) <SDCmdDragHost>
- (void)syncMenuBarItems;
@end

@interface SDFoldersCoordinator (DockSync) <SDDockDragHost>
- (void)syncDockHelpers;
- (void)regenerateHelper:(SDFolder *)folder;
- (void)syncBadgeTimer;
- (void)refreshDockBadges;
- (void)suspendDockAutoHideIfNeeded;
- (void)restoreDockAutoHideIfNeeded;
- (void)helperReady:(NSNotification *)note;
- (void)onAppearanceChanged:(NSNotification *)note;
- (void)onHostWillTerminate:(NSNotification *)note;
- (void)onDockFolderClicked:(NSNotification *)note;
- (void)onDockFolderDropped:(NSNotification *)note;
@end

@interface SDFoldersCoordinator (PopupView)
// Menu bar folders list running apps only. The same folder opened from the Dock lists everything.
- (BOOL)showsMenuBarItemsOf:(SDFolder *)folder;
- (NSArray<SDFolderItem *> *)shownItemsOfFolder:(SDFolder *)folder;
- (void)openPopupForFolderID:(NSString *)folderID anchorRect:(NSRect)anchorRect fromDock:(BOOL)fromDock;
- (void)renderPopup;
- (void)closePopup;
@end

@interface SDFoldersCoordinator (TileActions)
- (BOOL)showServiceMenu:(SDFolderTileButton *)tile;
- (void)onTileClick:(SDFolderTileButton *)sender;
- (void)onTileMenuOpen:(NSMenuItem *)sender;
- (void)onTileShowInFinder:(NSMenuItem *)sender;
- (void)onTileRemove:(NSMenuItem *)sender;
- (void)onOpenManagerFromPopup:(id)sender;
- (void)onAddItemsToActive:(id)sender;
- (void)onPickDockItem:(NSMenuItem *)sender;
- (void)onChooseDockPanelMode:(NSMenuItem *)sender;
- (void)addItemsViaPanelToFolderID:(NSString *)folderID;
@end

@interface SDFoldersCoordinator (ManagerUI)
- (void)openManagerOrTab;
- (NSView *)embeddedManagerViewWithFrame:(NSRect)frame;
- (void)reloadManager;
- (void)showDockAddMenuForFolder:(SDFolder *)folder anchoredTo:(NSView *)anchor;
- (void)showMenuBarAppPickerForFolder:(SDFolder *)folder anchoredTo:(NSView *)anchor;
@end

#endif
