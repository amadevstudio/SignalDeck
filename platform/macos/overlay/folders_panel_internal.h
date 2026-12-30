#ifndef SD_FOLDERS_PANEL_INTERNAL_H
#define SD_FOLDERS_PANEL_INTERNAL_H

#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import "folders_panel.h"
#import "folders.h"
#import "menubar_folders.h"
#import "dock_folder_helper.h"
#import "menu_internal.h"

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

NSString *sd_dock_folder_drop_target_id(NSPoint dropPt,
                                         NSDictionary<NSString *, NSValue *> *folderRects,
                                         NSString *activePopupFolderID,
                                         NSRect activePopupFrame);

NSString *sd_dock_folder_drop_target_with_hover(NSPoint dropPt,
                                                NSDictionary<NSString *, NSValue *> *folderRects,
                                                NSString *activePopupFolderID,
                                                NSRect activePopupFrame,
                                                NSString *recentHoverFID,
                                                NSTimeInterval recentHoverAge);

NSString *sd_dock_folder_drop_target(NSPoint dropPt,
                                     NSDictionary<NSString *, NSValue *> *liveRects,
                                     NSDictionary<NSString *, NSValue *> *initialRects,
                                     NSString *activePopupFolderID,
                                     NSRect activePopupFrame,
                                     NSString *recentHoverFID,
                                     NSTimeInterval recentHoverAge);

BOOL sd_popup_should_dismiss_on_mouse_down(NSPoint mousePt,
                                           NSRect popupFrame,
                                           BOOL activeFromDock,
                                           BOOL inDockStrip,
                                           BOOL isRightClick);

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
@property(nonatomic, strong) id dismissMonitor;
@property(nonatomic, strong) id localDismissMonitor;
@property(nonatomic, strong) id keyMonitor;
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
@property(nonatomic) BOOL dockDragActive;
@property(nonatomic) BOOL dockDragMoved;
@property(nonatomic) BOOL dockDragIsFolderHelper;
@property(nonatomic) NSUInteger dockDragToken;
@property(nonatomic) NSPoint dockDragStart;
@property(nonatomic, copy) NSString *dockDragPath;
@property(nonatomic) BOOL dockDragLookupDone;
@property(nonatomic) BOOL dockDragWaitingDrop;
@property(nonatomic) NSPoint dockDragDropPt;
@property(nonatomic, copy) NSDictionary<NSString *, NSValue *> *dockDragInitialFolderRects;
@property(nonatomic, copy) NSDictionary<NSString *, NSValue *> *dockDragFolderRects;
@property(nonatomic) NSTimeInterval dockDragRectsUpdatedAt;
@property(nonatomic, copy) NSString *dockDragHoverFID;
@property(nonatomic) NSTimeInterval dockDragHoverTime;
@property(nonatomic, copy) dispatch_block_t dockDragSpringBlock;
@property(nonatomic, copy) NSString *lastDockDragPath;
@property(nonatomic) NSTimeInterval lastDockDragAt;
@end

static SDFoldersCoordinator *g_coord;


@interface SDFoldersCoordinator (ManagerUI)
- (void)openManagerOrTab;
- (NSView *)embeddedManagerViewWithFrame:(NSRect)frame;
- (void)reloadManager;
- (void)showDockAddMenuForFolder:(SDFolder *)folder anchoredTo:(NSView *)anchor;
- (void)showMenuBarAppPickerForFolder:(SDFolder *)folder anchoredTo:(NSView *)anchor;
@end

@interface SDFoldersCoordinator (CoordinatorActions)
- (void)onPickDockItem:(NSMenuItem *)sender;
- (void)onChooseDockPanelMode:(NSMenuItem *)sender;
- (void)syncAll;
- (void)syncMenuBarItems;
- (void)syncHiddenMenuBarBundles;
- (void)closePopup;
- (void)renderPopup;
- (void)regenerateHelper:(SDFolder *)folder;
- (void)commitFolderChange:(SDFolder *)folder closeIfEmpty:(BOOL)closeIfEmpty animatePath:(NSString *)animatePath;
- (void)addItemsViaPanelToFolderID:(NSString *)folderID;
- (void)addItemsToFolderID:(NSString *)folderID anchorView:(NSView *)anchor;
- (void)openPopupForFolderID:(NSString *)folderID anchorRect:(NSRect)anchorRect fromDock:(BOOL)fromDock;
- (void)confirmAndDeleteFolderID:(NSString *)fid;
@end

#endif
