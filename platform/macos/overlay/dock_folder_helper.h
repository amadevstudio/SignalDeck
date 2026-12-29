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
// Updates file-data & file-label for valid folders; removes broken or deleted folder entries.
// Returns the updated array, or nil if no changes were needed.
NSArray * _Nullable sd_dock_filter_persistent_apps(NSArray *persistentApps,
                                                   NSDictionary<NSString *, NSDictionary *> *validFoldersByID,
                                                   BOOL (^ _Nullable pathExists)(NSString *path));

// Sync com.apple.dock persistent-apps for SignalDeck folder entries (restarts Dock only if changed).
BOOL sd_dock_sync_persistent_apps(NSArray<SDFolder *> *folders, NSURL *helpersDir);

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

// Debounced Dock restart to flush cached persistent-tile icons for LSUIElement folder helpers.
void sd_dock_refresh_icon_cache(void);

// Relaunch guard: returns YES if a helper may be relaunched (max 3 times per 30s).
BOOL sd_dock_folder_allow_relaunch(NSString *folderID, NSTimeInterval now);

// Ensure a Dock folder helper is running (launches it without activating).
BOOL sd_dock_folder_launch(NSString *folderID, NSURL *helpersDir);

NS_ASSUME_NONNULL_END

#endif
