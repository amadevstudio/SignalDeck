#import "menubar_folders_internal.h"
#include <math.h>

static id trackingMenu(pid_t pid) {
    NSArray *windows=CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly,0));
    for (NSDictionary *window in windows) {
        if ([window[@"kCGWindowOwnerPID"] intValue]!=pid ||
            [window[@"kCGWindowLayer"] intValue]!=CGWindowLevelForKey(kCGPopUpMenuWindowLevelKey)) continue;
        CGRect frame;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)window[@"kCGWindowBounds"],&frame)) continue;
        AXUIElementRef sys=AXUIElementCreateSystemWide();
        AXUIElementSetMessagingTimeout(sys,0.12);
        for (CGFloat y=MAX(35,CGRectGetMinY(frame)+10);y<CGRectGetMaxY(frame);y+=22) {
            AXUIElementRef hit=NULL;
            AXUIElementCopyElementAtPosition(sys,CGRectGetMidX(frame),y,&hit);
            if (!hit) continue;
            pid_t owner=0;
            AXUIElementGetPid(hit,&owner);
            id node=CFBridgingRelease(hit);
            if (owner!=pid) continue;
            for (int i=0; node && i<4;i++,node=sd_mb_ax_attribute(node,kAXParentAttribute)) {
                if ([sd_mb_ax_attribute(node,kAXRoleAttribute) isEqual:@"AXMenu"]) {
                    CFRelease(sys);
                    return node;
                }
            }
        }
        CFRelease(sys);
    }
    return nil;
}

static id openContext(NSString *bid,pid_t pid) {
    if (trackingMenu(pid)) return nil;
    CGEventRef cursor=CGEventCreate(NULL);
    CGPoint before=CGEventGetLocation(cursor);
    CFRelease(cursor);
    if (!sd_menubar_show_menu_for_pid(bid,pid)) return nil;
    id menu=trackingMenu(pid);
    if (!NSThread.isMainThread) {
        for (int i=0;i<15 && !menu;i++) {
            [NSThread sleepForTimeInterval:.025];
            menu=trackingMenu(pid);
        }
    }
    CGWarpMouseCursorPosition(before);
    return menu;
}

static void cancelContext(id menu,pid_t pid) {
    if (menu && AXUIElementPerformAction((__bridge AXUIElementRef)menu,kAXCancelAction)!=kAXErrorSuccess && trackingMenu(pid)) {
        for (int i=0;i<2;i++) {
            CGEventRef event=CGEventCreateKeyboardEvent(NULL,53,i==0);
            CGEventPostToPid(pid,event);
            CFRelease(event);
        }
    }
}

@implementation SDServiceMenuCache {
    NSMutableDictionary<NSString *, NSMutableDictionary<NSNumber *, NSMenu *> *> *_menus;
}
- (instancetype)init {
    if ((self=[super init])) _menus=[NSMutableDictionary new];
    return self;
}
- (void)store:(NSMenu *)menu bundle:(NSString *)bid pid:(pid_t)pid {
    if (!bid.length || pid<=0) return;
    if (menu && !_menus[bid]) _menus[bid]=[NSMutableDictionary new];
    _menus[bid][@(pid)]=menu;
    if (!_menus[bid].count) [_menus removeObjectForKey:bid];
}
- (NSMenu *)menuFor:(NSString *)bid pid:(pid_t)pid {
    return _menus[bid][@(pid)];
}
- (void)keepBundles:(NSSet *)ids {
    for (NSString *bid in _menus.allKeys)
        if (![ids containsObject:bid]) [_menus removeObjectForKey:bid];
}
@end

static SDServiceMenuCache *serviceCache(void) {
    static SDServiceMenuCache *cache;
    if (!cache) cache=[SDServiceMenuCache new];
    return cache;
}

static pid_t servicePID(NSString *bid) {
    return sd_menubar_instances_for_bundle(bid).firstObject.processIdentifier;
}

static BOOL ownsService(NSString *bid,pid_t pid) {
    NSRunningApplication *app=[NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    return app && !app.terminated && [app.bundleIdentifier isEqual:bid];
}

void sd_forget_service_menu(NSString *bid,pid_t pid) {
    [serviceCache() store:nil bundle:bid pid:pid];
}

NSMenu *sd_cached_service_menu_for_pid(NSString *bid, pid_t preferredPID) {
    if (!bid.length) return nil;
    pid_t pid=preferredPID>0 ? preferredPID : servicePID(bid);
    return pid>0 && ownsService(bid,pid) ? [serviceCache() menuFor:bid pid:pid] : nil;
}

NSMenu *sd_cached_service_menu(NSString *bid) {
    return sd_cached_service_menu_for_pid(bid, 0);
}

@interface SDMenuCommand : NSObject
@property(nonatomic,copy) NSString *bundleID;
@property(nonatomic) pid_t pid;
@property(nonatomic,strong) id source;
@property(nonatomic,copy) NSArray *path;
@property(nonatomic,copy) void (^finished)(void);
@end
@implementation SDMenuCommand
- (void)invoke:(id)root tracking:(BOOL)tracking {
    pid_t pid=self.pid;
    if (!ownsService(self.bundleID,pid)) { NSBeep(); return; }
    id menu=root, command=nil;
    for (NSArray *step in self.path) {
        NSArray *rows=sd_mb_ax_children(menu);
        NSUInteger index=[step[0] unsignedIntegerValue];
        command=index<rows.count ? rows[index] : nil;
        if (![sd_mb_ax_attribute(command,kAXTitleAttribute) isEqual:step[1]]) { command=nil; break; }
        menu=sd_mb_ax_child_menu(command);
    }
    if (!command || menu || ![sd_mb_ax_attribute(command,kAXEnabledAttribute) boolValue] ||
        AXUIElementPerformAction((__bridge AXUIElementRef)command,kAXPressAction)!=kAXErrorSuccess) {
        if (tracking) cancelContext(root,pid);
        sd_forget_service_menu(self.bundleID,pid);
        NSBeep();
    }
    if (self.finished) self.finished();
}
- (void)perform:(id)sender {
    if (!ownsService(self.bundleID,self.pid)) { NSBeep(); return; }
    // A retained AXMenu can outlive its window. Never press a cached row
    // without validating its entire path against the live process.
    if (sd_mb_ax_children(self.source).count) {
        [self invoke:self.source tracking:NO];
        return;
    }
    BOOL restore=sd_spacer_collapsed();
    if (restore) sd_menubar_reveal_only(self.bundleID);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(restore?520:0)*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if (ownsService(self.bundleID,self.pid)) {
            id root=sd_mb_ax_child_menu(sd_mb_status_item_for_bundle_and_pid(self.bundleID,self.pid,NULL));
            BOOL tracking=!sd_mb_ax_children(root).count;
            if (tracking) root=openContext(self.bundleID,self.pid);
            [self invoke:root tracking:tracking];
        }
        if (restore) sd_spacer_collapse();
    });
}
@end

static NSMenu *copyCommands(id source,NSString *bid,pid_t pid,id root,NSArray *path,void (^finished)(void)) {
    if (path.count>5) return nil;
    NSMenu *menu=[NSMenu new];
    menu.autoenablesItems=NO;
    BOOL separator=NO;
    NSArray *rows=sd_mb_ax_children(source);
    for (NSUInteger i=0;i<rows.count;i++) {
        id row=rows[i];
        NSString *title=sd_mb_ax_attribute(row,kAXTitleAttribute);
        if (!title.length) { separator=menu.numberOfItems>0; continue; }
        if ([sd_mb_ax_attribute(row,CFSTR("AXHidden")) boolValue]) continue;
        NSArray *next=[path arrayByAddingObject:@[@(i),title]];
        if (separator) [menu addItem:NSMenuItem.separatorItem];
        separator=NO;
        NSMenuItem *item=[menu addItemWithTitle:title action:NULL keyEquivalent:@""];
        item.enabled=[sd_mb_ax_attribute(row,kAXEnabledAttribute) boolValue];
        if ([sd_mb_ax_attribute(row,kAXMenuItemMarkCharAttribute) length]) item.state=NSControlStateValueOn;
        id sub=sd_mb_ax_child_menu(row);
        if (sub) {
            item.submenu=copyCommands(sub,bid,pid,root,next,finished);
            if (!item.submenu.numberOfItems) item.enabled=NO;
        } else {
            SDMenuCommand *cmd=[SDMenuCommand new];
            cmd.bundleID=bid; cmd.pid=pid; cmd.source=root; cmd.path=next; cmd.finished=finished;
            item.representedObject=cmd;
            item.target=cmd;
            item.action=@selector(perform:);
        }
    }
    return menu.numberOfItems ? menu : nil;
}

BOOL sd_service_menu_is_open_for_pid(NSString *bid, pid_t preferredPID) {
    pid_t pid = preferredPID > 0 ? preferredPID : servicePID(bid);
    return pid > 0 && trackingMenu(pid) != nil;
}

BOOL sd_service_menu_is_open(NSString *bid) {
    return sd_service_menu_is_open_for_pid(bid, 0);
}

BOOL sd_service_menu_keep_native(BOOL dynamic, BOOL allowsNative) {
    return dynamic && allowsNative;
}

NSMenu *sd_service_menu_or_native_for_pid(NSString *bid, pid_t preferredPID, BOOL *openedNative, void (^finished)(void)) {
    if (openedNative) *openedNative = NO;
    NSMenu *cached = sd_cached_service_menu_for_pid(bid, preferredPID);
    if (cached) return cached;
    pid_t ownerPID = 0;
    id element = sd_mb_status_item_for_bundle_and_pid(bid, preferredPID, &ownerPID);
    if (!element) return nil;
    pid_t pid = ownerPID;
    if (pid <= 0) AXUIElementGetPid((__bridge AXUIElementRef)element, &pid);
    if (pid <= 0 || pid == getpid()) return nil;
    id root = sd_mb_ax_child_menu(element);
    BOOL dynamic = !sd_mb_ax_children(root).count;
    if (dynamic) root=openContext(bid,pid);
    if (!root) return nil;
    NSMenu *result = copyCommands(root, bid, pid, root, @[], finished);
    if (result) [serviceCache() store:result bundle:bid pid:pid];
    if (dynamic) {
        if (sd_service_menu_keep_native(dynamic, openedNative != NULL)) {
            *openedNative = YES;
            return nil;
        }
        cancelContext(root, pid);
    }
    return result;
}

NSMenu *sd_service_menu_or_native(NSString *bid, BOOL *openedNative, void (^finished)(void)) {
    return sd_service_menu_or_native_for_pid(bid, 0, openedNative, finished);
}

NSMenu *sd_service_menu(NSString *bid, void (^finished)(void)) {
    return sd_service_menu_or_native(bid, NULL, finished);
}

// Only read menus already exposed by Accessibility. Never post an input
// event during launch, application activation or folder preparation.
void sd_prepare_service_menus(NSSet *ids, void (^finished)(void)) {
    [serviceCache() keepBundles:ids];
    for (NSString *bid in ids) for (NSRunningApplication *app in sd_menubar_instances_for_bundle(bid)) {
        pid_t pid=app.processIdentifier;
        if (pid<=0 || pid==getpid() || sd_cached_service_menu_for_pid(bid,pid)) continue;
        id root=sd_mb_ax_child_menu(sd_mb_status_item_for_bundle_and_pid(bid,pid,NULL));
        if (!root) continue;
        NSMenu *menu=copyCommands(root,bid,pid,root,@[],finished);
        if (menu) [serviceCache() store:menu bundle:bid pid:pid];
    }
}

#pragma mark - Pure Command-Drag State Machine

BOOL sd_cmd_drag_meets_threshold(CGPoint startCG, CGPoint endCG) {
    return hypot(endCG.x - startCG.x, endCG.y - startCG.y) >= 12.0;
}

NSString *sd_folder_id_at_point(NSDictionary<NSString *, NSValue *> *frames, NSPoint appKitPoint) {
    for (NSString *fid in frames) {
        NSRect frame = NSInsetRect(frames[fid].rectValue, -4, -2);
        if (NSPointInRect(appKitPoint, frame)) return fid;
    }
    return nil;
}

@implementation SDCmdDragState {
    BOOL _active;
    NSUInteger _token;
    CGPoint _startCG;
    BOOL _resolved;
    BOOL _failed;
    NSString *_bundleID;
    NSString *_name;
    NSString *_path;
    NSString *_pendingFolderID;
}
- (BOOL)active { @synchronized(self) { return _active; } }
- (NSUInteger)token { @synchronized(self) { return _token; } }

- (void)resetLocked {
    _active = NO;
    _resolved = NO;
    _failed = NO;
    _bundleID = nil;
    _name = nil;
    _path = nil;
    _pendingFolderID = nil;
}

- (NSUInteger)beginAtPoint:(CGPoint)startCG {
    @synchronized(self) {
        _token++;
        _active = YES;
        _startCG = startCG;
        _resolved = NO;
        _failed = NO;
        _bundleID = nil;
        _name = nil;
        _path = nil;
        _pendingFolderID = nil;
        return _token;
    }
}

- (void)resolveToken:(NSUInteger)token bundleID:(NSString *)bid name:(NSString *)name path:(NSString *)path {
    void (^cb)(NSString *, NSString *, NSString *, NSString *) = nil;
    NSString *pendingFID = nil;
    @synchronized(self) {
        if (token != _token) return;
        if (!bid.length) {
            _failed = YES;
            if (_pendingFolderID.length) [self resetLocked];
            return;
        }
        _resolved = YES;
        _bundleID = [bid copy];
        _name = [name copy];
        _path = [path copy];
        if (_pendingFolderID.length) {
            pendingFID = _pendingFolderID;
            cb = self.onDrop;
            [self resetLocked];
        }
    }
    if (cb && pendingFID.length) cb(pendingFID, bid, name ?: bid, path ?: @"");
}

- (void)cancelToken:(NSUInteger)token {
    @synchronized(self) {
        if (token != _token) return;
        _failed = YES;
        if (_pendingFolderID.length) [self resetLocked];
    }
}

- (BOOL)endAtPoint:(CGPoint)endCG targetFolderID:(NSString *)folderID {
    void (^cb)(NSString *, NSString *, NSString *, NSString *) = nil;
    NSString *bid = nil, *name = nil, *path = nil;
    @synchronized(self) {
        if (!_active) return NO;
        _active = NO;
        if (!sd_cmd_drag_meets_threshold(_startCG, endCG) || !folderID.length || _failed) {
            [self resetLocked];
            return NO;
        }
        if (_resolved && _bundleID.length) {
            bid = _bundleID;
            name = _name ?: bid;
            path = _path ?: @"";
            cb = self.onDrop;
            [self resetLocked];
        } else {
            // AX lookup hasn't finished yet: defer the drop so it still fires on the 1st attempt.
            _pendingFolderID = [folderID copy];
            return YES;
        }
    }
    if (cb && bid.length) cb(folderID, bid, name, path);
    return YES;
}
@end
