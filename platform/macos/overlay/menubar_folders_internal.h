#ifndef SD_MENUBAR_FOLDERS_INTERNAL_H
#define SD_MENUBAR_FOLDERS_INTERNAL_H

#import "menubar_folders.h"
#import <ApplicationServices/ApplicationServices.h>

id sd_mb_status_item_for_bundle_and_pid(NSString *bundleID, pid_t preferredPID, pid_t *outPID);
id sd_mb_ax_attribute(id obj, CFStringRef key);
NSArray *sd_mb_ax_children(id obj);
id sd_mb_ax_child_menu(id element);

// Internal OS/AX boundary for menubar_service_menu.m (injectable in tests only).
typedef struct {
    BOOL (*ownsProcess)(NSString *bundleID, pid_t pid);
    pid_t (*defaultPID)(NSString *bundleID);
    id (*statusItem)(NSString *bundleID, pid_t preferredPID, pid_t *outPID);
    BOOL (*showMenu)(NSString *bundleID, pid_t pid);
    id (*staticMenu)(id statusElement);
    id (*trackingMenu)(pid_t pid);
    BOOL (*hasPopupWindow)(pid_t pid);
    NSArray<SDServiceMenuItemSnapshot *> *(*snapshotMenu)(id menuRoot);
    BOOL (*hasLiveChildren)(id menuRoot);
    BOOL (*invokePath)(id menuRoot, NSArray *path);
    void (*cancelMenu)(id menuRoot, pid_t pid);
    BOOL (*isCollapsed)(void);
    void (*revealOnly)(NSString *bundleID);
    void (*collapse)(void);
    uint64_t revealDelayMs;
} SDServiceMenuPort;

const SDServiceMenuPort *sd_service_menu_default_port(void);
void sd_service_menu_set_port_for_testing(const SDServiceMenuPort *port);

// Pure reconcile plan for Native mode vs Compatibility mode (zero I/O).
typedef struct {
    BOOL applyNative;
    BOOL restoreNative;
    BOOL activateAssertion;
    BOOL invalidateAssertion;
    BOOL expectNativeFolded;
} SDMenuBarReconcilePlan;

SDMenuBarReconcilePlan sd_menubar_plan_reconcile(BOOL nativeReady,
                                                 BOOL hasSelectedBundles,
                                                 BOOL hideLiveActivitiesOnly,
                                                 BOOL hasHidingFolder);

#endif
