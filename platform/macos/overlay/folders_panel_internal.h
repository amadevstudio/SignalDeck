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
@end

@interface SDFolderDropView : NSView <NSDraggingDestination>
@property(nonatomic, copy) NSString *folderID;
@property(nonatomic, copy) BOOL (^onDropURLs)(NSArray<NSURL *> *urls);
@property(nonatomic, copy) BOOL (^onDropFolderItem)(NSDictionary *info);
@property(nonatomic) BOOL dropActive;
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
@property(nonatomic, copy) void (^rightClickAction)(SDFolderTileButton *sender);
@property(nonatomic, copy) void (^dragOutAction)(SDFolderTileButton *sender, NSPoint screenPoint);
@property(nonatomic, copy) BOOL (^serviceMenuAction)(SDFolderTileButton *sender);
- (void)updateBadge:(NSString *)label;
@end

@interface SDFoldersCoordinator : NSObject <NSWindowDelegate>
@property(nonatomic, strong) SDFolderStore *store;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSStatusItem *> *statusItems;
@property(nonatomic, strong) SDFolderPopupPanel *popup;
@property(nonatomic, copy) NSString *activeFolderID;
@property(nonatomic) NSUInteger activePage;
@property(nonatomic) NSRect activeAnchorRect;
@property(nonatomic) BOOL activeFromDock;
@property(nonatomic, strong) id dismissMonitor;
@property(nonatomic, strong) id localDismissMonitor;
@property(nonatomic, strong) id keyMonitor;
@property(nonatomic, strong) NSTimer *badgeTimer;
@property(nonatomic) BOOL badgeRefreshing;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *lastDockBadges;
@property(nonatomic, strong) NSTimer *iconTimer;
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
@end

static SDFoldersCoordinator *g_coord;


@interface SDFoldersCoordinator (ManagerUI)
- (void)openManagerOrTab;
- (NSView *)embeddedManagerViewWithFrame:(NSRect)frame;
- (void)reloadManager;
- (void)showMenuBarAppPickerForFolder:(SDFolder *)folder anchoredTo:(NSView *)anchor;
@end

@interface SDFoldersCoordinator (CoordinatorActions)
- (void)syncAll;
- (void)syncMenuBarItems;
- (void)syncHiddenMenuBarBundles;
- (void)closePopup;
- (void)renderPopup;
- (void)regenerateHelper:(SDFolder *)folder;
- (void)addItemsViaPanelToFolderID:(NSString *)folderID;
- (void)addItemsToFolderID:(NSString *)folderID anchorView:(NSView *)anchor;
- (void)openPopupForFolderID:(NSString *)folderID anchorRect:(NSRect)anchorRect fromDock:(BOOL)fromDock;
- (void)confirmAndDeleteFolderID:(NSString *)fid;
@end

#endif
