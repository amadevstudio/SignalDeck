#ifndef SD_MENUBAR_FOLDERS_INTERNAL_H
#define SD_MENUBAR_FOLDERS_INTERNAL_H

#import "menubar_folders.h"
#import <ApplicationServices/ApplicationServices.h>

id sd_mb_status_item_for_bundle_and_pid(NSString *bundleID, pid_t preferredPID, pid_t *outPID);
id sd_mb_ax_attribute(id obj, CFStringRef key);
NSArray *sd_mb_ax_children(id obj);
id sd_mb_ax_child_menu(id element);

#endif
