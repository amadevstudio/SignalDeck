// Minimal per-folder Dock helper. Runs with NSApplicationActivationPolicyAccessory
// so it stays pinned in the Dock with live badgeLabel while staying hidden from
// Cmd-Tab and Force Quit (matching Dockie 1.5+). Never mutates com.apple.dock.plist.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>

#import "folder_events.h"
static NSString *const kBadgeNotification = @"local.signaldeck.folder.badge";
static NSString *const kReloadIconNotification = @"local.signaldeck.folder.reloadIcon";
static NSString *const kQuitNotification = @"local.signaldeck.folder.quit";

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
@property(nonatomic,strong) NSMutableArray<NSDictionary *> *pending;
@property(nonatomic) BOOL receivedFiles;
@end

@implementation SDFolderHelperDelegate
- (void)ensureHostRunning {
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if ([app.bundleIdentifier isEqual:@"local.signaldeck.app"]) return;
    }
    NSString *path = self.hostAppPath.length ? self.hostAppPath : @"/Applications/SignalDeck.app";
    if ([NSFileManager.defaultManager fileExistsAtPath:path]) {
        NSURL *url = [NSURL fileURLWithPath:path];
        NSWorkspaceOpenConfiguration *cfg = [NSWorkspaceOpenConfiguration new];
        cfg.activates = NO;
        cfg.arguments = @[@"--login"];
        [NSWorkspace.sharedWorkspace openApplicationAtURL:url configuration:cfg completionHandler:nil];
    }
}
- (void)announce {
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:kSDFolderReady
        object:self.folderID userInfo:nil deliverImmediately:YES];
}
- (void)queueEvent:(NSDictionary *)event {
    if (!self.pending) self.pending=[NSMutableArray new];
    [self.pending addObject:event];
    if (!self.folderID.length) return;
    [self ensureHostRunning];
    [self announce];
}
- (void)hostReady:(NSNotification *)note {
    if (note.object && ![self.folderID isEqual:note.object]) return;
    NSArray *pending=self.pending.copy;
    [self.pending removeAllObjects];
    for (NSDictionary *event in pending) {
        NSMutableDictionary *payload=event.mutableCopy;
        payload[@"id"]=self.folderID;
        [NSDistributedNotificationCenter.defaultCenter postNotificationName:event[@"paths"] ? kDroppedNotification : kClickedNotification
            object:self.folderID userInfo:payload deliverImmediately:YES];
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
    [self queueEvent:info];
}
- (NSURL *)findLiveIconURLInBundle:(NSURL *)bundleURL {
    if (!bundleURL) return nil;
    NSURL *plistURL = [bundleURL URLByAppendingPathComponent:@"Contents/Info.plist"];
    NSDictionary *plist = [NSDictionary dictionaryWithContentsOfURL:plistURL];
    NSString *iconName = [plist[@"CFBundleIconFile"] isKindOfClass:NSString.class] ? plist[@"CFBundleIconFile"] : @"AppIcon";
    if (!iconName.pathExtension.length) iconName = [iconName stringByAppendingPathExtension:@"icns"];
    NSURL *cand = [[bundleURL URLByAppendingPathComponent:@"Contents/Resources" isDirectory:YES] URLByAppendingPathComponent:iconName];
    if ([NSFileManager.defaultManager fileExistsAtPath:cand.path]) return cand;
    NSURL *fallback = [bundleURL URLByAppendingPathComponent:@"Contents/Resources/AppIcon.icns"];
    return [NSFileManager.defaultManager fileExistsAtPath:fallback.path] ? fallback : nil;
}
- (void)reloadIcon {
    // Always resolve the live bundle path by folderID: after atomic RENAME_SWAP
    // NSBundle.mainBundle.bundleURL can keep pointing at the deleted staging directory.
    NSURL *icnsURL = nil;
    if (self.folderID.length) {
        NSURL *appSupport = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                                 inDomains:NSUserDomainMask].firstObject;
        NSURL *foldersRoot = [appSupport URLByAppendingPathComponent:@"SignalDeck/Folders" isDirectory:YES];
        NSURL *folderDir = [foldersRoot URLByAppendingPathComponent:self.folderID isDirectory:YES];
        NSArray<NSURL *> *kids = [NSFileManager.defaultManager contentsOfDirectoryAtURL:folderDir
                                                             includingPropertiesForKeys:nil
                                                                                options:NSDirectoryEnumerationSkipsHiddenFiles
                                                                                  error:nil];
        for (NSURL *u in kids) {
            if ([u.pathExtension.lowercaseString isEqual:@"app"]) {
                NSURL *candidate = [self findLiveIconURLInBundle:u];
                if (candidate) { icnsURL = candidate; break; }
            }
        }
        if (!icnsURL) {
            NSURL *legacyBundle = [foldersRoot URLByAppendingPathComponent:[self.folderID stringByAppendingPathExtension:@"app"] isDirectory:YES];
            icnsURL = [self findLiveIconURLInBundle:legacyBundle];
        }
    }
    if (!icnsURL) {
        icnsURL = [self findLiveIconURLInBundle:NSBundle.mainBundle.bundleURL];
    }
    NSImage *img = nil;
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)icnsURL, NULL);
    if (src) {
        NSDictionary *opts = @{
            (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (__bridge NSString *)kCGImageSourceShouldCache: @NO,
            (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @256,
        };
        CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
        CFRelease(src);
        if (cg) {
            img = [[NSImage alloc] initWithCGImage:cg size:NSMakeSize(128, 128)];
            CGImageRelease(cg);
        }
    }
    if (!img) {
        img = [[NSImage alloc] initWithContentsOfURL:icnsURL];
    }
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
    [dnc addObserver:self selector:@selector(hostReady:) name:kSDHostReady object:nil];
    if (self.pending.count) [self ensureHostRunning];
    [self announce];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
        self.suppressFirstReopen = NO;
        if (!self.receivedFiles && ![NSProcessInfo.processInfo.arguments containsObject:@"--background"])
            [self postClick];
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
    self.receivedFiles=YES;
    [self queueEvent:@{@"paths":paths}];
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
