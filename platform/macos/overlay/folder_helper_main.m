// Minimal per-folder Dock helper. Runs with NSApplicationActivationPolicyAccessory
// so it stays pinned in the Dock with live badgeLabel while staying hidden from
// Cmd-Tab and Force Quit (matching Dockie 1.5+). Never mutates com.apple.dock.plist.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>

static NSString *const kClickedNotification = @"local.signaldeck.folder.clicked";
static NSString *const kDroppedNotification = @"local.signaldeck.folder.dropped";
static NSString *const kBadgeNotification = @"local.signaldeck.folder.badge";
static NSString *const kReloadIconNotification = @"local.signaldeck.folder.reloadIcon";
static NSString *const kQuitNotification = @"local.signaldeck.folder.quit";
static NSString *const kHostReadyNotification = @"local.signaldeck.host.ready";

static NSRect ownDockTileFrame(void) {
    if (!AXIsProcessTrusted()) return NSZeroRect;
    NSRunningApplication *dock = nil;
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if ([app.bundleIdentifier isEqual:@"com.apple.dock"]) { dock = app; break; }
    }
    if (!dock) return NSZeroRect;
    NSString *myPath = NSBundle.mainBundle.bundleURL.path;
    AXUIElementRef dockAX = AXUIElementCreateApplication(dock.processIdentifier);
    if (!dockAX) return NSZeroRect;
    AXUIElementSetMessagingTimeout(dockAX, 0.25f);
    NSRect found = NSZeroRect;
    CFTypeRef kids = NULL;
    if (AXUIElementCopyAttributeValue(dockAX, kAXChildrenAttribute, &kids) == kAXErrorSuccess && kids) {
        for (id child in (__bridge NSArray *)kids) {
            CFTypeRef roleRef = NULL;
            if (AXUIElementCopyAttributeValue((__bridge AXUIElementRef)child, kAXRoleAttribute, &roleRef) != kAXErrorSuccess || !roleRef)
                continue;
            BOOL isList = [(__bridge NSString *)roleRef isEqual:@"AXList"];
            CFRelease(roleRef);
            if (!isList) continue;
            CFTypeRef items = NULL;
            if (AXUIElementCopyAttributeValue((__bridge AXUIElementRef)child, kAXChildrenAttribute, &items) == kAXErrorSuccess && items) {
                for (id item in (__bridge NSArray *)items) {
                    AXUIElementRef el = (__bridge AXUIElementRef)item;
                    CFTypeRef urlRef = NULL;
                    if (AXUIElementCopyAttributeValue(el, kAXURLAttribute, &urlRef) == kAXErrorSuccess && urlRef) {
                        NSURL *url = (__bridge NSURL *)urlRef;
                        BOOL match = [url.path isEqual:myPath];
                        CFRelease(urlRef);
                        if (!match) continue;
                        CGPoint pos = CGPointZero;
                        CGSize sz = CGSizeZero;
                        CFTypeRef pRef = NULL, sRef = NULL;
                        if (AXUIElementCopyAttributeValue(el, kAXPositionAttribute, &pRef) == kAXErrorSuccess && pRef) {
                            AXValueGetValue((AXValueRef)pRef, kAXValueCGPointType, &pos);
                            CFRelease(pRef);
                        }
                        if (AXUIElementCopyAttributeValue(el, kAXSizeAttribute, &sRef) == kAXErrorSuccess && sRef) {
                            AXValueGetValue((AXValueRef)sRef, kAXValueCGSizeType, &sz);
                            CFRelease(sRef);
                        }
                        // Convert AX top-left coordinates to AppKit bottom-left coordinates.
                        CGFloat mainH = NSScreen.screens.firstObject ? NSHeight(NSScreen.screens.firstObject.frame) : 0;
                        found = NSMakeRect(pos.x, mainH - pos.y - sz.height, sz.width, sz.height);
                        break;
                    }
                }
                CFRelease(items);
            }
            if (!NSIsEmptyRect(found)) break;
        }
        CFRelease(kids);
    }
    CFRelease(dockAX);
    return found;
}

@interface SDFolderHelperDelegate : NSObject <NSApplicationDelegate>
@property(nonatomic, copy) NSString *folderID;
@property(nonatomic, copy) NSString *hostAppPath;
@property(nonatomic) BOOL suppressFirstReopen;
@property(nonatomic, copy) NSString *pendingNotificationName;
@property(nonatomic, copy) NSDictionary *pendingNotificationInfo;
@property(nonatomic) NSTimeInterval pendingNotificationTime;
@end

@implementation SDFolderHelperDelegate
- (BOOL)isHostRunning {
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if ([app.bundleIdentifier isEqual:@"local.signaldeck.app"]) return YES;
    }
    return NO;
}
- (void)ensureHostRunning {
    if ([self isHostRunning]) return;
    NSString *path = self.hostAppPath.length ? self.hostAppPath : @"/Applications/SignalDeck.app";
    if ([NSFileManager.defaultManager fileExistsAtPath:path]) {
        NSURL *url = [NSURL fileURLWithPath:path];
        NSWorkspaceOpenConfiguration *cfg = [NSWorkspaceOpenConfiguration new];
        cfg.activates = NO;
        [NSWorkspace.sharedWorkspace openApplicationAtURL:url configuration:cfg completionHandler:nil];
    }
}
- (void)deliverOrQueue:(NSString *)name info:(NSDictionary *)info {
    if ([self isHostRunning]) {
        [NSDistributedNotificationCenter.defaultCenter postNotificationName:name
                                                                      object:self.folderID
                                                                    userInfo:info
                                                          deliverImmediately:YES];
        return;
    }
    // Host is starting up: queue until SignalDeck posts local.signaldeck.host.ready.
    self.pendingNotificationName = name;
    self.pendingNotificationInfo = info;
    self.pendingNotificationTime = NSProcessInfo.processInfo.systemUptime;
    [self ensureHostRunning];
}
- (void)onHostReady:(NSNotification *)note {
    (void)note;
    if (!self.pendingNotificationName.length) return;
    NSTimeInterval age = NSProcessInfo.processInfo.systemUptime - self.pendingNotificationTime;
    NSString *name = self.pendingNotificationName;
    NSDictionary *info = self.pendingNotificationInfo;
    self.pendingNotificationName = nil;
    self.pendingNotificationInfo = nil;
    if (age <= 10.0) {
        [NSDistributedNotificationCenter.defaultCenter postNotificationName:name
                                                                      object:self.folderID
                                                                    userInfo:info
                                                          deliverImmediately:YES];
    }
}
- (void)postClick {
    NSRect frame = ownDockTileFrame();
    NSDictionary *info = @{
        @"id": self.folderID ?: @"",
        @"x": @(frame.origin.x),
        @"y": @(frame.origin.y),
        @"w": @(frame.size.width),
        @"h": @(frame.size.height),
    };
    [self deliverOrQueue:kClickedNotification info:info];
}
- (void)reloadIcon {
    NSURL *icnsURL = [NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Contents/Resources/AppIcon.icns"];
    NSImage *img = [[NSImage alloc] initWithContentsOfURL:icnsURL];
    if (img) {
        NSApp.applicationIconImage = img;
        [NSApp.dockTile display];
    }
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    self.folderID = [NSBundle.mainBundle objectForInfoDictionaryKey:@"SDFolderID"] ?: @"";
    self.hostAppPath = [NSBundle.mainBundle objectForInfoDictionaryKey:@"SDSignalDeckPath"] ?: @"/Applications/SignalDeck.app";
    self.suppressFirstReopen = YES;
    [self reloadIcon];
    NSDistributedNotificationCenter *dnc = NSDistributedNotificationCenter.defaultCenter;
    [dnc addObserver:self selector:@selector(onBadge:) name:kBadgeNotification object:self.folderID];
    [dnc addObserver:self selector:@selector(onReloadIcon:) name:kReloadIconNotification object:self.folderID];
    [dnc addObserver:self selector:@selector(onQuit:) name:kQuitNotification object:self.folderID];
    [dnc addObserver:self selector:@selector(onHostReady:) name:kHostReadyNotification object:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
        self.suppressFirstReopen = NO;
    });
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender; (void)flag;
    if (!self.suppressFirstReopen) [self postClick];
    return NO;
}
- (void)application:(NSApplication *)sender openURLs:(NSArray<NSURL *> *)urls {
    (void)sender;
    NSMutableArray *paths = [NSMutableArray array];
    for (NSURL *u in urls) if (u.isFileURL && u.path.length) [paths addObject:u.path];
    if (!paths.count) return;
    [self deliverOrQueue:kDroppedNotification info:@{ @"id": self.folderID ?: @"", @"paths": paths }];
}
- (void)onBadge:(NSNotification *)note {
    NSString *label = note.userInfo[@"label"];
    NSApp.dockTile.badgeLabel = (label.length ? label : nil);
}
- (void)onReloadIcon:(NSNotification *)note {
    (void)note;
    [self reloadIcon];
}
- (void)onQuit:(NSNotification *)note {
    (void)note;
    [NSApp terminate:nil];
}
- (void)dealloc {
    [NSDistributedNotificationCenter.defaultCenter removeObserver:self];
}
@end

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        SDFolderHelperDelegate *delegate = [SDFolderHelperDelegate new];
        NSApp.delegate = delegate;
        [NSApp run];
    }
    return 0;
}
