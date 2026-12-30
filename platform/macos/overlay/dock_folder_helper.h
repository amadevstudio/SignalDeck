#ifndef SD_DOCK_FOLDER_HELPER_H
#define SD_DOCK_FOLDER_HELPER_H

#import <AppKit/AppKit.h>
#import "folders.h"

NS_ASSUME_NONNULL_BEGIN

// Render a dockie.dev-style native glass squircle folder icon (Grid 2x2, Grid 3x3, Stack, Symbol).
NSImage *sd_folder_render_icon(SDFolder *folder, CGFloat size);

// Same as sd_folder_render_icon with explicit appearance control (used by tests & dark/light rendering).
NSImage *sd_folder_render_icon_styled(SDFolder *folder, CGFloat size, BOOL dark);

// Render a tight rounded rectangle showing the first 4 icons for the menu bar.
NSImage *sd_folder_render_menubar_icon(SDFolder *folder, CGFloat size);

NSImage *sd_folder_preview(SDFolder *folder, CGFloat size, NSDictionary<NSString *, NSImage *> *icons);

// Write a multi-resolution Apple ICNS file using CGImageDestination (no external tool).
BOOL sd_folder_write_icns(SDFolder *folder, NSURL *outputURL);

// Write a high-res live-icon.png beside the folder bundle and notify NSDockTilePlugIn (zero Dock restart).
BOOL sd_dock_folder_write_live_icon(SDFolder *folder, NSURL *helpersDir);

// Returns YES if the folder's helper bundle exists at its current name and includes SDFolderDockTile.docktileplugin.
BOOL sd_dock_folder_has_live_plugin(SDFolder *folder, NSURL *helpersDir);

// Return localized Dock context-menu titles for a DockMenus.strings key (e.g. "OPTIONS", "REMOVE_FROM_DOCK").
NSArray<NSString *> *sd_dock_localized_menu_titles(NSString *key, NSArray<NSString *> *fallbacks);

// Strip trailing .app for clean popup labels (e.g. "Claude.app" -> "Claude").
NSString *sd_folder_display_name(NSString *rawName);

// Return the stable helper .app bundle URL for a folder (<folderID>.app, falls back to legacy <folderID>/<Name>.app).
NSURL * _Nullable sd_dock_folder_find_bundle(NSString *folderID, NSURL *helpersDir);

// Generate (or update) a self-contained ad-hoc signed helper .app bundle at stable <helpersDir>/<folderID>.app.
// Display name is stored in CFBundleDisplayName, LSHasLocalizedDisplayName, and InfoPlist.strings.
NSURL * _Nullable sd_dock_folder_write_bundle(SDFolder *folder,
                                               NSURL *helpersDir,
                                               NSString *helperBinaryPath,
                                               NSString * _Nullable hostAppPath,
                                               NSError * _Nullable * _Nullable outError);

// Remove a helper .app bundle (and ask any running instance to quit first).
BOOL sd_dock_folder_remove_bundle(NSString *folderID, NSURL *helpersDir);

// Pure helper: filter/repair only "local.signaldeck.folder.*" entries in Dock persistent-apps.
// Updates file-data & file-label for valid folders; only removes entries explicitly marked deleted.
// Returns the updated array, or nil if no changes were needed.
NSArray * _Nullable sd_dock_filter_persistent_apps(NSArray *persistentApps,
                                                   NSDictionary<NSString *, NSDictionary *> *validFoldersByID,
                                                   BOOL (^ _Nullable pathExists)(NSString *path));

// Update just one existing pin. A nil bundle means a confirmed deletion.
void sd_dock_update_pin(NSString *fid, NSURL * _Nullable bundle, NSString * _Nullable label);
void sd_dock_refresh_icon_cache(void);

// Pure check: YES if persistent-apps contains an entry pointing at appPath.
BOOL sd_dock_persistent_apps_contains_path(NSArray *persistentApps, NSString *appPath);

// Pure helper: remove entries pointing at appPath from persistent-apps. Returns nil if unchanged.
NSArray * _Nullable sd_dock_remove_app_from_persistent_apps(NSArray *persistentApps, NSString *appPath);

// Pure helper: remove entries matching any path in appPaths from persistent-apps. Returns nil if unchanged.
NSArray * _Nullable sd_dock_remove_apps_from_persistent_apps(NSArray *persistentApps, NSSet<NSString *> *appPaths);

// Enqueue an app path to be unpinned from com.apple.dock persistent-apps on the next coalesced Dock refresh.
void sd_dock_enqueue_unpin(NSString *appPath);

// Remove a pinned app from Dock (locale-independent, debounced Dock refresh; no-op in tests).
BOOL sd_dock_remove_app_from_dock(NSString *appPath);

// Remove a pinned app from Dock via Accessibility context menu (legacy fallback).
BOOL sd_dock_remove_app_via_ax(NSString *appPath);

// Look up the live AppKit screen-space frame of a folder helper's Dock tile using Accessibility.
// Must be called from the host app (which holds Accessibility permission).
NSRect sd_dock_tile_frame_for_folder(NSString *folderID, NSURL *helpersDir);

// Read live Dock unread badge labels (AXStatusLabel) mapped by bundle path/app name.
NSDictionary<NSString *, NSString *> *sd_dock_badge_labels(void);

// Sum numeric badges for items inside a folder; returns @"•" if non-numeric badge present, @"" if none.
NSString *sd_folder_aggregate_badge(SDFolder *folder, NSDictionary<NSString *, NSString *> *badges);

// Pure diff-filter: returns YES and updates cache if label changed for folderID.
BOOL sd_dock_badge_changed(NSString *folderID, NSString *label, NSMutableDictionary<NSString *, NSString *> *lastSent);

// Send a badge update to a running Dock folder helper.
void sd_dock_folder_send_badge(NSString *folderID, NSString *label);

// Ask a running Dock folder helper to reload Contents/Resources/AppIcon.icns into NSApp.applicationIconImage.
void sd_dock_folder_send_reload_icon(NSString *folderID);

// Relaunch guard: returns YES if a helper may be relaunched (max 3 times per 30s).
BOOL sd_dock_folder_allow_relaunch(NSString *folderID, NSTimeInterval now);

// Pure policies for Dock unpinning after drag-into-folder (zero I/O).
BOOL sd_dock_needs_fallback_unpin(BOOL axReturnedOK, BOOL stillInPersistentApps);
BOOL sd_dock_should_unpin_after_url_drop(BOOL fromFinder,
                                         BOOL isMenuBarSurface,
                                         NSString *path,
                                         BOOL itemInFolder);

// Ensure a Dock folder helper is running (launches it without activating).
BOOL sd_dock_folder_launch(NSString *folderID, NSURL *helpersDir);

NS_ASSUME_NONNULL_END

#endif
