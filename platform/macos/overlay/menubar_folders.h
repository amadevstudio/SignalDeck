#ifndef SD_MENUBAR_FOLDERS_H
#define SD_MENUBAR_FOLDERS_H

#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>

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

typedef NS_ENUM(NSInteger, SDAXShowMenuResult) {
    SDAXShowMenuResultFailed = 0,
    SDAXShowMenuResultTriggered = 1,
    SDAXShowMenuResultFallbackClick = 2,
};

typedef NS_ENUM(NSInteger, SDServiceMenuOutcome) {
    SDServiceMenuOutcomeFallback = 0,
    SDServiceMenuOutcomeShowInFolder = 1,
    SDServiceMenuOutcomeKeepNative = 2,
};

@interface SDServiceMenuItemSnapshot : NSObject
@property(nonatomic, copy) NSString *title;
@property(nonatomic) BOOL enabled;
@property(nonatomic) BOOL checked;
@property(nonatomic) BOOL separatorBefore;
@property(nonatomic, copy) NSArray *path;
@property(nonatomic, copy) NSArray<SDServiceMenuItemSnapshot *> *children;
@end

SDAXShowMenuResult sd_menubar_classify_show_menu_error(AXError err);
SDServiceMenuOutcome sd_service_menu_decide_outcome(BOOL fromCache,
                                                    BOOL dynamic,
                                                    BOOL allowsNative,
                                                    BOOL hasExtractedMenu,
                                                    BOOL nativeWindowOpen);
NSMenu *sd_service_menu_build_from_snapshots(NSArray<SDServiceMenuItemSnapshot *> *snapshots,
                                             NSString *bundleID,
                                             pid_t pid,
                                             id sourceRoot,
                                             void (^finished)(void));
void sd_service_menu_fetch_async(NSString *bundleID,
                                 pid_t preferredPID,
                                 BOOL allowsNative,
                                 void (^finished)(void),
                                 void (^completion)(SDServiceMenuOutcome outcome, NSMenu *menu));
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
// object is the revealed bundle ID, or nil when the system reveals the entire group.
FOUNDATION_EXPORT NSNotificationName const SDMenuBarItemsRevealed;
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

@interface SDStatusIconObservation : NSObject
+ (instancetype)observeBundle:(NSString *)bid changed:(void (^)(void))changed;
- (void)start;
@end

void sd_menubar_icons(NSSet<NSString *> *bundleIDs, void (^completion)(NSDictionary<NSString *, NSImage *> *));

// Persistent disk cache for Live menu bar icons so restarts and transient capture misses
// never downgrade Live icons back to plain .app icons.
NSURL *sd_default_icon_cache_directory(void);
BOOL sd_save_cached_menubar_icon(NSString *bundleID, NSImage *image, NSURL *cacheDir);
NSDictionary<NSString *, NSImage *> *sd_load_cached_menubar_icons(NSSet<NSString *> *bundleIDs, NSURL *cacheDir);

// Extract a centered, background-free status icon from a raw menu bar capture.
// Rejects blank or edge-clipped captures (*clipped = YES).
NSImage *sd_status_tile_from_image(CGImageRef sample, NSSize size, BOOL *clipped);
// Pure domain model for menu bar hiding vs standalone Live Activities toggle (zero I/O).
typedef NS_ENUM(NSInteger, SDMenuBarHideMode) {
    SDMenuBarHideModeNone = 0,
    SDMenuBarHideModeLiveActivitiesOnly = 1,
    SDMenuBarHideModeFolders = 2,
};

@interface SDMenuBarHideDecision : NSObject
@property(nonatomic, readonly) SDMenuBarHideMode mode;
@property(nonatomic, readonly) BOOL assertionActive;
@property(nonatomic, readonly) BOOL toggleEnabled;
@property(nonatomic, readonly) BOOL liveActivitiesHidden;
@property(nonatomic, readonly, copy) NSSet<NSString *> *effectiveHiddenIDs;
@end

SDMenuBarHideDecision *sd_menubar_decide_hiding(NSSet<NSString *> *folderHiddenIDs,
                                                BOOL hasHidingFolder,
                                                BOOL hideLiveActivitiesOnly,
                                                NSString *revealOnlyBundleID);

// Live Activities control (for Quick Toggles).
// When any menu bar folder has Hide originals enabled, MBAssessmentModeAssertion already
// suppresses Live Activities, so the standalone toggle locks to disabled immediately.
void sd_menubar_set_has_hiding_folder(BOOL hasHiding);
BOOL sd_menubar_folders_hide_active(void);
BOOL sd_menubar_hide_live_activities_only(void);
void sd_menubar_set_hide_live_activities_only(BOOL hide);
void sd_menubar_clear_folder_bundles(void);

// Pure helpers for Clock / Control Center hover workaround (temporarily lifts
// MBAssessmentModeAssertion so Notification Center & Control Center remain clickable).
static const CGFloat SDMenuBarStripHeight = 40.0;
BOOL sd_menubar_point_in_strip(NSPoint loc, NSArray<NSValue *> *screenFrames, CGFloat stripHeight);
BOOL sd_menubar_point_in_live_strip(NSPoint loc);
// Main thread. Return YES over a folder button to skip system accessibility lookup.
typedef BOOL (^SDFolderHoverHandler)(NSPoint location, BOOL inStrip, BOOL dragging);
void sd_menubar_set_folder_hover_handler(SDFolderHoverHandler handler);
BOOL sd_menubar_is_system_trigger_id(NSString *axID);

// Native macOS 27 per-app Menu Bar switches (group.com.apple.controlcenter).
// Unlike MBAssessmentModeAssertion, this never blocks Clock, Control Center, or Live Activities.
NSDictionary<NSString *, NSNumber *> *sd_tracked_apps_states(NSData *plistData, NSError **outError);
NSString *sd_tracked_apps_owner(NSData *plistData, NSString *bundleID, NSError **outError);
NSData *sd_tracked_apps_setting_allowed(NSData *plistData,
                                        NSDictionary<NSString *, NSNumber *> *changes,
                                        NSError **outError);
NSURL *sd_native_journal_default_url(void);
NSSet<NSString *> *sd_native_journal_load(NSURL *url, NSError **outError);
BOOL sd_native_journal_save(NSURL *url, NSSet<NSString *> *bundleIDs, NSError **outError);
NSURL *sd_native_prefs_container_url(void);
BOOL sd_native_prefs_has_access(void);
BOOL sd_native_prefs_request_access(NSError **outError);
BOOL sd_native_hider_enabled(void);
void sd_native_hider_set_enabled(BOOL enabled);
NSString *sd_native_hider_last_error(void);
BOOL sd_native_hider_apply(NSSet<NSString *> *hiddenBundleIDs,
                           NSSet<NSString *> *visibleBundleIDs,
                           NSError **outError);
BOOL sd_native_hider_restore(NSError **outError);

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
