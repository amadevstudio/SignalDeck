#ifndef SD_FOLDERS_PANEL_H
#define SD_FOLDERS_PANEL_H

#import <AppKit/AppKit.h>

// Start observers, load saved folders, sync Menu Bar icons and Dock helpers.
void sd_folders_start(void);

// Stop timers, remove Menu Bar icons, and always restore hidden macOS 27 items.
void sd_folders_shutdown(void);

// Open the Folders studio window (create/manage Dock & Menu Bar folders).
void sd_folders_open_manager(void);
void sd_folders_set_open_handler(void (^handler)(void));
NSView *sd_folders_embedded_view(NSRect frame);
void sd_folders_reload_embedded(void);
BOOL sd_folders_point_in_status_item(NSPoint screenPoint);

// Open a specific folder's floating glass popup (for tests or menu items).
void sd_folders_open_popup(NSString *folderID, NSRect anchorRect, BOOL fromDock);

#endif
