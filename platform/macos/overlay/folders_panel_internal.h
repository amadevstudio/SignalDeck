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
#import "folder_dock_drag.h"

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
BOOL sd_dock_strip_contains(NSPoint point);

// The real Dock, read through Accessibility.
@interface SDLiveDock : NSObject <SDDockReader>
@end

// Owns the folders and their state. Behavior is grouped by reason to change, one file per category.
@interface SDFoldersCoordinator : NSObject <NSWindowDelegate>
@property(nonatomic, strong) SDFolderStore *store;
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
@property(nonatomic,strong) NSMutableDictionary<NSString *, NSImage *> *iconCache;
@property(nonatomic) NSUInteger syncToken;
@property(nonatomic) BOOL trackingService;
@property(nonatomic, strong) NSWindow *managerWindow;
@property(nonatomic, strong) NSScrollView *managerScroll;
@property(nonatomic, strong) NSView *embeddedView;
@property(nonatomic, strong) NSScrollView *embeddedScroll;
@property(nonatomic, copy) void (^openHandler)(void);
@property(nonatomic) CFMachPortRef menuDragTap;
@property(nonatomic) CFRunLoopSourceRef menuDragSource;
@property(nonatomic, strong) SDCmdDragState *cmdDragState;
@property(nonatomic, weak) NSStatusBarButton *cmdDragHoverButton;
@property(nonatomic, strong) SDDockDrag *dockDrag;
@property(nonatomic, strong) dispatch_queue_t helperQueue;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *requestedHelpers;
@property(nonatomic, strong) NSMutableDictionary *templates;
@property(nonatomic, strong) NSMutableSet<NSString *> *pendingIcons;
@property(nonatomic) BOOL iconBatchActive;
@property(nonatomic, copy) dispatch_block_t scheduledCapture;
@property(nonatomic) BOOL revealPending;
@property(nonatomic) NSUInteger observationGeneration;
@property(nonatomic, copy) NSArray<SDStatusIconObservation *> *observations;
@property(nonatomic, strong) NSMutableSet<NSNumber *> *terminatingPIDs;
@property(nonatomic, strong) NSMutableSet<NSNumber *> *handledLaunchPIDs;
@property(nonatomic, strong) NSMutableSet<NSNumber *> *handledTerminatedPIDs;
@property(nonatomic) BOOL observingRunningApps;
- (void)start;
- (void)shutdown;
- (void)syncAll;
- (void)reloadManagerIfVisible;
- (void)commitFolderChange:(SDFolder *)folder closeIfEmpty:(BOOL)closeIfEmpty animatePath:(NSString *)animatePath;
- (BOOL)transfer:(NSDictionary *)info to:(NSString *)folderID;
- (void)confirmAndDeleteFolderID:(NSString *)fid;
@end

@interface SDFoldersCoordinator (RunningApps)
- (void)observeRunningApps;
- (void)stopObservingRunningApps;
- (void)onAppLaunched:(NSNotification *)note;
- (void)onServiceTerminated:(NSNotification *)note;
- (NSSet<NSString *> *)runningBundleIDs;
- (NSSet<NSString *> *)runningAppPaths;
- (NSArray<NSRunningApplication *> *)runningInstancesForBundleID:(NSString *)bundleID;
- (NSArray<SDFolderItem *> *)visibleMenuBarItemsForFolder:(SDFolder *)folder;
@end

@interface SDFoldersCoordinator (LiveIcons)
- (NSSet *)liveBundleIDs;
- (NSImage *)statusImageForBundle:(NSString *)bid path:(NSString *)path;
- (NSDictionary *)previewIconsForFolder:(SDFolder *)folder;
- (void)observeStatusItems:(NSSet *)ids;
- (void)originalsRevealed:(NSNotification *)note;
- (void)serviceActivated:(NSNotification *)note;
- (void)iconsAfterWake:(NSNotification *)note;
- (void)statusIconChanged:(NSString *)bid;
- (void)refreshLiveFolderIconsForID:(NSString *)fid;
- (void)loadIcons:(NSSet *)ids completion:(void (^)(NSDictionary *, NSDictionary *))completion;
- (void)applyIcons:(NSDictionary *)icons badges:(NSDictionary *)badges;
- (void)syncHiddenMenuBarBundles;
- (void)warmIcons:(NSSet *)ids beforeHiding:(NSSet *)hidden token:(NSUInteger)token attempts:(NSUInteger)attempts;
@end

@interface SDFoldersCoordinator (StatusItems)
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

@interface SDFoldersCoordinator (DragTap)
- (void)syncMenuBarDragTap;
- (void)stopMenuBarDragTap;
// Called by the event tap, on the main thread.
- (void)beginCmdDragAt:(CGPoint)eventPoint;
- (void)moveCmdDragTo:(NSPoint)point;
- (void)endCmdDragAt:(NSPoint)point eventPoint:(CGPoint)eventPoint;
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
