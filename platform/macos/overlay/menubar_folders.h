#ifndef SD_MENUBAR_FOLDERS_H
#define SD_MENUBAR_FOLDERS_H

#import <AppKit/AppKit.h>

@interface SDMenuBarAppInfo : NSObject
@property(nonatomic, copy) NSString *bundleID;
@property(nonatomic, copy) NSString *name;
@property(nonatomic, copy) NSString *appPath;
@property(nonatomic) pid_t pid;
@property(nonatomic) NSUInteger itemCount;
@end

@interface SDServiceMenuCache : NSObject
- (void)store:(NSMenu *)menu bundle:(NSString *)bid pid:(pid_t)pid;
- (NSMenu *)menuFor:(NSString *)bid pid:(pid_t)pid;
- (void)keepBundles:(NSSet *)ids;
@end
void sd_forget_service_menu(NSString *bid,pid_t pid);
void sd_prepare_service_menus(NSSet *ids, void (^finished)(void));
NSMenu *sd_cached_service_menu(NSString *bid);
NSMenu *sd_cached_service_menu_for_pid(NSString *bid, pid_t preferredPID);
NSArray<NSRunningApplication *> *sd_menubar_instances_for_bundle(NSString *bundleID);
NSString *sd_instance_label_for_pid(pid_t pid, NSString *baseName, NSUInteger index, NSUInteger total);
NSImage *sd_bundle_tray_template_icon(NSString *appPath);
// Menu bar hiding helpers (MBAssessmentModeAssertion on macOS 27+).
BOOL sd_service_menu_keep_native(BOOL dynamic, BOOL allowsNative);
NSMenu *sd_service_menu(NSString *bundleID, void (^finished)(void));
NSMenu *sd_service_menu_or_native(NSString *bundleID, BOOL *openedNative, void (^finished)(void));
NSMenu *sd_service_menu_or_native_for_pid(NSString *bundleID, pid_t preferredPID, BOOL *openedNative, void (^finished)(void));
BOOL sd_service_menu_is_open(NSString *bundleID);
BOOL sd_service_menu_is_open_for_pid(NSString *bundleID, pid_t preferredPID);
void sd_spacer_reveal(void);
void sd_menubar_reveal_only(NSString *bundleID);
void sd_spacer_collapse(void);
BOOL sd_spacer_collapsed(void);

BOOL sd_menubar_hider_supported(void);

// Enumerate running apps that currently expose AXExtrasMenuBar items (0.2s AX timeout).
NSArray<SDMenuBarAppInfo *> *sd_menubar_running_items(void);

// Open the app's native menu bar item via AXExtrasMenuBar -> AXPress.
// Falls back to activating the app when no status item is exposed.
BOOL sd_menubar_open_item(NSString *bundleID, pid_t preferredPID);

// Never substitute AXPress or app activation for a secondary click.
BOOL sd_menubar_show_menu(NSString *bundleID);
BOOL sd_menubar_show_menu_for_pid(NSString *bundleID, pid_t preferredPID);

// Only collapse when the selected items occupy the leading section.
// Passing an empty set immediately invalidates any active assertion and restores all icons.
// Returns YES on success (or when already cleared), NO when unsupported or rejected.
BOOL sd_menubar_apply_hidden_bundles(NSSet<NSString *> *hiddenBundleIDs);

// Always call on app shutdown to guarantee the menu bar is restored.
void sd_menubar_restore_all(void);

void sd_menubar_icons(NSSet<NSString *> *bundleIDs, void (^completion)(NSDictionary<NSString *, NSImage *> *));

// Persistent disk cache for Live menu bar icons so restarts and transient capture misses
// never downgrade Live icons back to plain .app icons.
NSURL *sd_default_icon_cache_directory(void);
BOOL sd_save_cached_menubar_icon(NSString *bundleID, NSImage *image, NSURL *cacheDir);
NSDictionary<NSString *, NSImage *> *sd_load_cached_menubar_icons(NSSet<NSString *> *bundleIDs, NSURL *cacheDir);

// Extract a centered, background-free status icon from a raw menu bar capture.
// Rejects blank or edge-clipped captures (*clipped = YES).
NSImage *sd_status_tile_from_image(CGImageRef sample, NSSize size, BOOL *clipped);
// Pure helpers for MBAssessmentModeAssertion allowed-list calculation (zero I/O).
NSArray<NSString *> *sd_menubar_build_allowed_bundles(NSSet<NSString *> *runningIDs,
                                                      NSSet<NSString *> *pendingLaunchIDs,
                                                      NSSet<NSString *> *hiddenIDs,
                                                      NSString *selfBundleID);
BOOL sd_menubar_needs_allowed_refresh(NSSet<NSString *> *candidateIDs,
                                      NSSet<NSString *> *hiddenIDs,
                                      NSSet<NSString *> *lastAllowedIDs);

// Pure helpers for Command-drag into menu bar folders (zero AX/IO).
BOOL sd_cmd_drag_meets_threshold(CGPoint startCG, CGPoint endCG);
NSString *sd_folder_id_at_point(NSDictionary<NSString *, NSValue *> *frames, NSPoint appKitPoint);

@interface SDCmdDragState : NSObject
@property(nonatomic, readonly) BOOL active;
@property(nonatomic, readonly) NSUInteger token;
@property(nonatomic, copy) void (^onDrop)(NSString *folderID, NSString *bundleID, NSString *name, NSString *path);
- (NSUInteger)beginAtPoint:(CGPoint)startCG;
- (void)resolveToken:(NSUInteger)token bundleID:(NSString *)bid name:(NSString *)name path:(NSString *)path;
- (void)cancelToken:(NSUInteger)token;
- (BOOL)endAtPoint:(CGPoint)endCG targetFolderID:(NSString *)folderID;
@end

#endif
