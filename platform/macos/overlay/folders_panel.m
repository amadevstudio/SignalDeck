#import <QuartzCore/QuartzCore.h>
#import "folders_panel.h"
#import "folders.h"
#import "menubar_folders.h"
#import "dock_folder_helper.h"
#import "menu_internal.h"

static NSString *const kClickedNotification = @"local.signaldeck.folder.clicked";
static NSString *const kDroppedNotification = @"local.signaldeck.folder.dropped";

static NSString *helperBinaryPath(void) {
    NSString *bundled = [NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Contents/MacOS/sd-folder-helper"].path;
    return bundled;
}

static NSString *bundleIDForPath(NSString *path) {
    if (!path.length) return @"";
    if ([path.pathExtension.lowercaseString isEqual:@"app"]) {
        NSBundle *b = [NSBundle bundleWithPath:path];
        if (b.bundleIdentifier.length) return b.bundleIdentifier;
    }
    return @"";
}

static BOOL isAppRunning(SDFolderItem *item) {
    if (!item.bundleID.length) return NO;
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if ([app.bundleIdentifier isEqual:item.bundleID]) return YES;
    }
    return NO;
}

@interface SDBadgeView : NSView
@property(nonatomic, copy) NSString *text;
@end
@implementation SDBadgeView
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (BOOL)isFlipped { return NO; }
+ (NSSize)sizeForText:(NSString *)text {
    NSFont *font = [NSFont monospacedDigitSystemFontOfSize:11.0 weight:NSFontWeightSemibold];
    NSDictionary *attrs = @{ NSFontAttributeName: font };
    CGFloat tw = ceil([text sizeWithAttributes:attrs].width);
    CGFloat h = 18.0;
    CGFloat w = MAX(h, tw + 10.0);
    return NSMakeSize(w, h);
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (!self.text.length) return;
    NSRect pill = NSInsetRect(self.bounds, 1.0, 1.0);
    CGFloat r = pill.size.height / 2.0;
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:r yRadius:r];

    [NSGraphicsContext saveGraphicsState];
    NSShadow *sh = [NSShadow new];
    sh.shadowColor = [NSColor colorWithWhite:0.0 alpha:0.32];
    sh.shadowOffset = NSMakeSize(0, -1.0);
    sh.shadowBlurRadius = 2.0;
    [sh set];
    [[NSColor colorWithCalibratedRed:1.0 green:0.231 blue:0.188 alpha:1.0] setFill];
    [path fill];
    [NSGraphicsContext restoreGraphicsState];

    [[NSColor colorWithWhite:1.0 alpha:0.16] setStroke];
    path.lineWidth = 0.5;
    [path stroke];

    NSFont *font = [NSFont monospacedDigitSystemFontOfSize:11.0 weight:NSFontWeightSemibold];
    NSDictionary *attrs = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: NSColor.whiteColor,
    };
    NSSize sz = [self.text sizeWithAttributes:attrs];
    CGFloat tx = NSMidX(pill) - sz.width / 2.0;
    CGFloat ty = NSMidY(pill) - font.capHeight / 2.0 + font.descender;
    [self.text drawAtPoint:NSMakePoint(tx, ty) withAttributes:attrs];
}
@end

@interface SDFolderPopupPanel : NSPanel
@end
@implementation SDFolderPopupPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

static NSString *const kFolderItemPasteboardType = @"local.signaldeck.folder-item";

static void animateFolderHover(NSStatusBarButton *btn, BOOL active);
static void animateFolderAbsorb(NSStatusBarButton *btn);

@interface SDFolderStatusDropView : NSView <NSDraggingDestination>
@property(nonatomic, copy) NSString *folderID;
@property(nonatomic, copy) BOOL (^onDropURLs)(NSString *folderID, NSArray<NSURL *> *urls);
@property(nonatomic, copy) BOOL (^onDropFolderItem)(NSString *folderID, NSDictionary *info);
@property(nonatomic, weak) NSStatusBarButton *targetButton;
@end
@implementation SDFolderStatusDropView
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL, kFolderItemPasteboardType]];
        self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    }
    return self;
}
- (NSView *)hitTest:(NSPoint)point {
    (void)point;
    return nil; // Never block clicks, right-clicks, or Command-drag reordering.
}
- (NSDragOperation)operationForSender:(id<NSDraggingInfo>)sender {
    NSString *raw = [sender.draggingPasteboard stringForType:kFolderItemPasteboardType];
    if (raw.length) {
        NSData *d = [raw dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *info = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if ([info isKindOfClass:NSDictionary.class] && ![info[@"folderID"] isEqual:self.folderID]) {
            return NSDragOperationMove;
        }
        return NSDragOperationNone;
    }
    NSArray *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    return urls.count ? NSDragOperationCopy : NSDragOperationNone;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    NSDragOperation op = [self operationForSender:sender];
    if (op != NSDragOperationNone) animateFolderHover(self.targetButton, YES);
    return op;
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    return [self operationForSender:sender];
}
- (void)draggingExited:(id<NSDraggingInfo>)sender {
    (void)sender;
    animateFolderHover(self.targetButton, NO);
}
- (void)draggingEnded:(id<NSDraggingInfo>)sender {
    (void)sender;
    animateFolderHover(self.targetButton, NO);
}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    return [self operationForSender:sender] != NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSString *raw = [sender.draggingPasteboard stringForType:kFolderItemPasteboardType];
    if (raw.length && self.onDropFolderItem && self.folderID.length) {
        NSData *d = [raw dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *info = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if ([info isKindOfClass:NSDictionary.class]) {
            BOOL ok = self.onDropFolderItem(self.folderID, info);
            if (ok) animateFolderAbsorb(self.targetButton);
            else animateFolderHover(self.targetButton, NO);
            return ok;
        }
    }
    NSArray *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (!urls.count || !self.onDropURLs || !self.folderID.length) {
        animateFolderHover(self.targetButton, NO);
        return NO;
    }
    BOOL ok = self.onDropURLs(self.folderID, urls);
    if (ok) animateFolderAbsorb(self.targetButton);
    else animateFolderHover(self.targetButton, NO);
    return ok;
}
@end

@interface SDFolderDropView : NSView <NSDraggingDestination>
@property(nonatomic, copy) NSString *folderID;
@property(nonatomic, copy) BOOL (^onDropURLs)(NSArray<NSURL *> *urls);
@property(nonatomic, copy) BOOL (^onDropFolderItem)(NSDictionary *info);
@property(nonatomic) BOOL dropActive;
@end
@implementation SDFolderDropView
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL, kFolderItemPasteboardType]];
    }
    return self;
}
- (NSDragOperation)operationForSender:(id<NSDraggingInfo>)sender {
    NSString *raw = [sender.draggingPasteboard stringForType:kFolderItemPasteboardType];
    if (raw.length) {
        NSData *d = [raw dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *info = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if ([info isKindOfClass:NSDictionary.class] && ![info[@"folderID"] isEqual:self.folderID]) {
            return NSDragOperationMove;
        }
        return NSDragOperationNone;
    }
    NSArray *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    return urls.count > 0 ? NSDragOperationCopy : NSDragOperationNone;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    NSDragOperation op = [self operationForSender:sender];
    self.dropActive = (op != NSDragOperationNone);
    if (self.dropActive) {
        self.layer.borderWidth = 2.0;
        [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
            self.layer.borderColor = [NSColor.controlAccentColor colorWithAlphaComponent:0.7].CGColor;
        }];
    }
    return op;
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    return [self operationForSender:sender];
}
- (void)draggingExited:(id<NSDraggingInfo>)sender {
    (void)sender;
    self.dropActive = NO;
    self.layer.borderWidth = 0;
}
- (void)draggingEnded:(id<NSDraggingInfo>)sender {
    (void)sender;
    self.dropActive = NO;
    self.layer.borderWidth = 0;
}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    return [self operationForSender:sender] != NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    self.dropActive = NO;
    self.layer.borderWidth = 0;
    NSString *raw = [sender.draggingPasteboard stringForType:kFolderItemPasteboardType];
    if (raw.length && self.onDropFolderItem) {
        NSData *d = [raw dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *info = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if ([info isKindOfClass:NSDictionary.class]) return self.onDropFolderItem(info);
    }
    NSArray *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (!urls.count || !self.onDropURLs) return NO;
    return self.onDropURLs(urls);
}
@end

@interface SDFolderTileButton : NSButton <NSDraggingSource>
@property(nonatomic, copy) NSString *itemPath;
@property(nonatomic, copy) NSString *itemBundleID;
@property(nonatomic, copy) NSString *folderID;
@property(nonatomic) pid_t itemPID;
@property(nonatomic, copy) BOOL (^serviceMenuAction)(NSButton *);
@property(nonatomic, copy) void (^dragOutAction)(SDFolderTileButton *tile, NSPoint screenPoint);
@property(nonatomic, strong) NSImage *appIcon;
@property(nonatomic, strong) SDBadgeView *badge;
@property(nonatomic, strong) NSView *runningDot;
@property(nonatomic) BOOL hovered;
@property(nonatomic, strong) NSTrackingArea *hoverArea;
@end
@implementation SDFolderTileButton
- (void)updateBadge:(NSString *)text {
    if (!text.length) { self.badge.hidden = YES; return; }
    if (!self.badge) {
        self.badge = [SDBadgeView new];
        [self.superview addSubview:self.badge];
    }
    self.badge.hidden = NO;
    if ([self.badge.text isEqual:text]) return;
    self.badge.text = text;
    NSSize size = [SDBadgeView sizeForText:text];
    self.badge.frame = NSMakeRect(round(NSWidth(self.superview.bounds)-size.width-12),
        round(NSHeight(self.superview.bounds)-size.height-7),size.width+2,size.height+2);
    self.badge.needsDisplay = YES;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (self.hoverArea) [self removeTrackingArea:self.hoverArea];
    self.hoverArea = [[NSTrackingArea alloc] initWithRect:self.bounds
                                                  options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                    owner:self
                                                 userInfo:nil];
    [self addTrackingArea:self.hoverArea];
}
- (void)mouseEntered:(NSEvent *)event { (void)event; self.hovered = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event { (void)event; self.hovered = NO; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)dirtyRect {
    if (self.hovered) {
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 6, 2) xRadius:11 yRadius:11];
        [[NSColor.labelColor colorWithAlphaComponent:0.08] setFill];
        [bg fill];
    }
    [super drawRect:dirtyRect];
}
- (void)rightMouseDown:(NSEvent *)event {
    if (!(event.modifierFlags & NSEventModifierFlagOption) &&
        self.serviceMenuAction && self.serviceMenuAction(self)) return;
    if (self.menu) [NSMenu popUpContextMenu:self.menu withEvent:event forView:self];
    else [super rightMouseDown:event];
}
- (void)mouseDown:(NSEvent *)event {
    if (event.modifierFlags & NSEventModifierFlagControl) {
        [self rightMouseDown:event];
        return;
    }
    if (!self.dragOutAction) {
        [super mouseDown:event];
        return;
    }
    NSPoint start = event.locationInWindow;
    BOOL dragged = NO;
    while (YES) {
        NSEvent *next = [self.window nextEventMatchingMask:(NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp)
                                                 untilDate:NSDate.distantFuture
                                                    inMode:NSEventTrackingRunLoopMode
                                                   dequeue:YES];
        if (!next) break;
        if (next.type == NSEventTypeLeftMouseUp) {
            if (!dragged) [self sendAction:self.action to:self.target];
            break;
        }
        if (next.type == NSEventTypeLeftMouseDragged) {
            NSPoint p = next.locationInWindow;
            if (hypot(p.x - start.x, p.y - start.y) >= 6.0) {
                dragged = YES;
                // Use a private pasteboard type (never a real /Applications/*.app file URL)
                // so macOS never triggers App Management TCC or Shelf file-drag detection.
                NSDictionary *payload = @{
                    @"folderID": self.folderID ?: @"",
                    @"path": self.itemPath ?: @"",
                    @"bundleID": self.itemBundleID ?: @"",
                    @"name": self.accessibilityLabel ?: @""
                };
                NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
                NSString *json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
                NSPasteboardItem *pb = [NSPasteboardItem new];
                [pb setString:json forType:kFolderItemPasteboardType];
                NSDraggingItem *di = [[NSDraggingItem alloc] initWithPasteboardWriter:pb];
                NSImage *img = self.image ?: self.appIcon;
                NSSize sz = img.size;
                CGFloat dim = (sz.width > 0 && sz.width <= 32) ? sz.width : 32;
                NSImage *dragImg = img;
                if (img && img.isTemplate) {
                    NSImage *tinted = [[NSImage alloc] initWithSize:NSMakeSize(dim, dim)];
                    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
                        [tinted lockFocus];
                        [img drawInRect:NSMakeRect(0, 0, dim, dim) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
                        [NSColor.labelColor setFill];
                        NSRectFillUsingOperation(NSMakeRect(0, 0, dim, dim), NSCompositingOperationSourceAtop);
                        [tinted unlockFocus];
                    }];
                    tinted.template = NO;
                    dragImg = tinted;
                }
                NSRect frame = NSMakeRect(NSMidX(self.bounds) - dim / 2.0, NSMidY(self.bounds) - dim / 2.0, dim, dim);
                [di setDraggingFrame:frame contents:dragImg];
                NSDraggingSession *session = [self beginDraggingSessionWithItems:@[di] event:event source:self];
                session.animatesToStartingPositionsOnCancelOrFail = NO;
                self.alphaValue = 0.25;
                break;
            }
        }
    }
}
- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    (void)session;
    return context == NSDraggingContextOutsideApplication ? NSDragOperationDelete : NSDragOperationMove;
}
- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)screenPoint operation:(NSDragOperation)operation {
    (void)session;
    self.alphaValue = 1.0;
    if (!self.dragOutAction) return;
    // If dropped onto another folder view inside SignalDeck, the drop handler already moved it.
    if (operation == NSDragOperationMove) return;
    NSRect wf = self.window ? self.window.frame : NSZeroRect;
    if (!NSPointInRect(screenPoint, wf)) {
        self.dragOutAction(self, screenPoint);
    }
}
- (BOOL)accessibilityPerformShowMenu {
    if (self.serviceMenuAction && self.serviceMenuAction(self)) return YES;
    return [super accessibilityPerformShowMenu];
}
@end

@interface SDFoldersCoordinator : NSObject <NSWindowDelegate>
@property(nonatomic, strong) SDFolderStore *store;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSStatusItem *> *statusItems;
@property(nonatomic, strong) SDFolderPopupPanel *popup;
@property(nonatomic, copy) NSString *activeFolderID;
@property(nonatomic) NSUInteger activePage;
@property(nonatomic) NSRect activeAnchorRect;
@property(nonatomic) BOOL activeFromDock;
@property(nonatomic, strong) id dismissMonitor;
@property(nonatomic, strong) id localDismissMonitor;
@property(nonatomic, strong) id keyMonitor;
@property(nonatomic, strong) NSTimer *badgeTimer;
@property(nonatomic) BOOL badgeRefreshing;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *lastDockBadges;
@property(nonatomic, strong) NSTimer *iconTimer;
@property(nonatomic, copy) NSArray<SDFolderTileButton *> *tiles;
@property(nonatomic) BOOL refreshingIcons;
@property(nonatomic,strong) NSMutableDictionary<NSString *, NSImage *> *iconCache;
@property(nonatomic) NSUInteger syncToken;
@property(nonatomic) BOOL trackingService;
@property(nonatomic, strong) NSWindow *managerWindow;
@property(nonatomic, strong) NSScrollView *managerScroll;
@property(nonatomic, strong) NSView *embeddedView;
@property(nonatomic, strong) NSScrollView *embeddedScroll;
@property(nonatomic, copy) void (^openHandler)(void);
@property(nonatomic) CFMachPortRef menuDragTap;
@property(nonatomic) CFRunLoopSourceRef menuDragSource;
@property(nonatomic, strong) SDCmdDragState *cmdDragState;
@property(nonatomic, weak) NSStatusBarButton *cmdDragHoverButton;
@end

static SDFoldersCoordinator *g_coord;

@implementation SDFoldersCoordinator

- (instancetype)init {
    if ((self = [super init])) {
        _store = [[SDFolderStore alloc] initWithFileURL:[SDFolderStore defaultFileURL]];
        _statusItems = [NSMutableDictionary new];
        _iconCache = [NSMutableDictionary new];
    }
    return self;
}

- (void)start {
    [self.store load];
    NSDistributedNotificationCenter *dnc = NSDistributedNotificationCenter.defaultCenter;
    [dnc addObserver:self selector:@selector(onDockFolderClicked:) name:kClickedNotification object:nil];
    [dnc addObserver:self selector:@selector(onDockFolderDropped:) name:kDroppedNotification object:nil];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self
                                                       selector:@selector(onAppLaunched:)
                                                           name:NSWorkspaceDidLaunchApplicationNotification
                                                         object:nil];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(onServiceTerminated:)
        name:NSWorkspaceDidTerminateApplicationNotification object:nil];
    [self syncAll];
}

- (void)onServiceTerminated:(NSNotification *)note {
    NSRunningApplication *app=note.userInfo[NSWorkspaceApplicationKey];
    sd_forget_service_menu(app.bundleIdentifier,app.processIdentifier);
}

- (void)onAppLaunched:(NSNotification *)note {
    NSRunningApplication *app=note.userInfo[NSWorkspaceApplicationKey];
    for (SDFolder *folder in self.store.folders) {
        if (folder.surface==SDFolderSurfaceDock) continue;
        for (SDFolderItem *item in folder.items) {
            if ([app.bundleIdentifier isEqual:item.bundleID]) {
                [self syncHiddenMenuBarBundles];
                return;
            }
        }
    }
}

- (void)shutdown {
    self.syncToken++;
    [self closePopup];
    [self.badgeTimer invalidate];
    self.badgeTimer = nil;
    for (NSStatusItem *si in self.statusItems.allValues) {
        [NSStatusBar.systemStatusBar removeStatusItem:si];
    }
    [self.statusItems removeAllObjects];
    [NSDistributedNotificationCenter.defaultCenter removeObserver:self];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
    [self stopMenuBarDragTap];
    [self.managerWindow orderOut:nil];
    self.managerWindow = nil;
    sd_menubar_restore_all();
}

- (void)syncAll {
    [self syncMenuBarItems];
    [self syncDockHelpers];
    [self syncHiddenMenuBarBundles];
    [self syncBadgeTimer];
    [self syncMenuBarDragTap];
    if (self.managerWindow.visible || self.embeddedScroll.window.visible) [self reloadManager];
}

- (void)syncMenuBarItems {
    NSMutableSet *keep = [NSMutableSet new];
    for (SDFolder *f in self.store.folders) {
        if (f.surface != SDFolderSurfaceMenuBar && f.surface != SDFolderSurfaceBoth) continue;
        // Don't clutter the menu bar with an empty folder.
        if (!f.items.count) continue;
        [keep addObject:f.folderID];
        NSStatusItem *si = self.statusItems[f.folderID];
        if (!si) {
            si = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
            si.autosaveName = [NSString stringWithFormat:@"SignalDeck.Folder.%@", f.folderID];
            si.button.target = self;
            si.button.action = @selector(onStatusItemClick:);
            [si.button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
            si.button.identifier = f.folderID;
            SDFolderStatusDropView *drop = [[SDFolderStatusDropView alloc] initWithFrame:si.button.bounds];
            drop.folderID = f.folderID;
            drop.targetButton = si.button;
            __weak typeof(self) weakSelf = self;
            drop.onDropURLs = ^BOOL(NSString *fid, NSArray<NSURL *> *urls) {
                SDFolder *target = [weakSelf.store folderWithID:fid];
                if (!target) return NO;
                BOOL added = NO;
                for (NSURL *url in urls) {
                    NSBundle *b = [NSBundle bundleWithURL:url];
                    NSString *bid = b.bundleIdentifier ?: @"";
                    NSString *name = [url.lastPathComponent stringByDeletingPathExtension];
                    if ([target addItem:[[SDFolderItem alloc] initWithPath:url.path bundleID:bid name:name]]) added = YES;
                }
                if (added) {
                    [weakSelf.store save];
                    [weakSelf regenerateHelper:target];
                    [weakSelf syncAll];
                }
                return added;
            };
            drop.onDropFolderItem = ^BOOL(NSString *dstFID, NSDictionary *info) {
                NSString *srcFID = info[@"folderID"];
                NSString *path = info[@"path"];
                NSString *bid = info[@"bundleID"];
                NSString *name = info[@"name"];
                if ([srcFID isEqual:dstFID]) return NO;
                SDFolder *src = [weakSelf.store folderWithID:srcFID];
                SDFolder *dst = [weakSelf.store folderWithID:dstFID];
                if (!dst) return NO;
                NSString *key = path.length ? path : bid;
                if (src && key.length) [src removeItemAtPath:key];
                BOOL added = [dst addItem:[[SDFolderItem alloc] initWithPath:(path ?: @"") bundleID:(bid ?: @"") name:(name ?: @"")]];
                if (added) {
                    [weakSelf.store save];
                    if (src) [weakSelf regenerateHelper:src];
                    [weakSelf regenerateHelper:dst];
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [weakSelf syncMenuBarItems];
                        [weakSelf syncDockHelpers];
                        NSSet *hidden = [weakSelf.store hiddenMenuBarBundleIDs];
                        if (hidden.count) sd_menubar_apply_hidden_bundles(hidden);
                        else sd_menubar_restore_all();
                        if (src && !src.items.count && [weakSelf.activeFolderID isEqual:src.folderID]) [weakSelf closePopup];
                        else if (weakSelf.popup.visible) [weakSelf renderPopup];
                        if (weakSelf.managerWindow.visible || weakSelf.embeddedScroll.window.visible) [weakSelf reloadManager];
                    });
                }
                return added;
            };
            [si.button addSubview:drop];
            self.statusItems[f.folderID] = si;
        }
        NSImage *img = sd_folder_preview(f, 20, f.useLiveIcons ? self.iconCache.copy : @{});
        img.template = NO;
        si.button.image = img;
        si.button.imagePosition = NSImageOnly;
        si.button.toolTip = f.name;
    }
    for (NSString *fid in self.statusItems.allKeys.copy) {
        if (![keep containsObject:fid]) {
            [NSStatusBar.systemStatusBar removeStatusItem:self.statusItems[fid]];
            [self.statusItems removeObjectForKey:fid];
        }
    }
}

- (void)syncDockHelpers {
    static NSMutableSet<NSString *> *refreshedThisLaunch;
    if (!refreshedThisLaunch) refreshedThisLaunch = [NSMutableSet new];
    NSURL *dir = [SDFolderStore defaultHelpersDirectory];
    NSString *bin = helperBinaryPath();
    BOOL hasBin = [NSFileManager.defaultManager fileExistsAtPath:bin];
    for (SDFolder *f in self.store.folders) {
        if (f.surface != SDFolderSurfaceDock && f.surface != SDFolderSurfaceBoth) continue;
        if (hasBin) {
            NSURL *bundleURL = sd_dock_folder_find_bundle(f.folderID, dir);
            BOOL needsMigration = bundleURL && ![bundleURL.lastPathComponent isEqual:[f.folderID stringByAppendingString:@".app"]];
            if (!bundleURL || needsMigration || ![refreshedThisLaunch containsObject:f.folderID]) {
                sd_dock_folder_write_bundle(f, dir, bin, NSBundle.mainBundle.bundlePath, nil);
                [refreshedThisLaunch addObject:f.folderID];
            }
            sd_dock_folder_launch(f.folderID, dir);
        }
    }
    sd_dock_sync_persistent_apps(self.store.folders, dir);
}

- (void)syncHiddenMenuBarBundles {
    NSUInteger token=++self.syncToken;
    NSSet *hidden=[self.store hiddenMenuBarBundleIDs];
    NSMutableSet *ids=[NSMutableSet new];
    for (SDFolder *folder in self.store.folders) if (folder.surface!=SDFolderSurfaceDock && folder.useLiveIcons)
        for (SDFolderItem *item in folder.items) if (item.bundleID.length) [ids addObject:item.bundleID];
    for (NSString *key in self.iconCache.allKeys) if (![ids containsObject:key]) [self.iconCache removeObjectForKey:key];
    __weak typeof(self) weakSelf=self;
    sd_prepare_service_menus(ids, ^{ [weakSelf closePopup]; });
    NSMutableSet *missing = [ids mutableCopy];
    [missing minusSet:[NSSet setWithArray:self.iconCache.allKeys]];
    if (!hidden.count) {
        sd_menubar_restore_all();
    } else if (missing.count && sd_spacer_collapsed() && CGPreflightScreenCaptureAccess()) {
        // Briefly reveal so newly-requested Live icons can be captured before re-hiding.
        sd_spacer_reveal();
    }
    [self warmIcons:ids beforeHiding:hidden token:token attempts:3];
}

- (void)warmIcons:(NSSet *)ids beforeHiding:(NSSet *)hidden token:(NSUInteger)token attempts:(NSUInteger)attempts {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,450*NSEC_PER_MSEC),dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        sd_menubar_icons(ids, ^(NSDictionary *icons) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (token!=self.syncToken) return;
                BOOL gotNew = icons.count > 0;
                [self.iconCache addEntriesFromDictionary:icons];
                [self syncMenuBarItems];
                if (gotNew && self.popup.visible && self.activeFolderID) {
                    SDFolder *active = [self.store folderWithID:self.activeFolderID];
                    if (active && active.surface != SDFolderSurfaceDock && !self.activeFromDock && active.useLiveIcons)
                        [self renderPopup];
                }
                NSMutableSet *missing=[ids mutableCopy];
                [missing minusSet:[NSSet setWithArray:self.iconCache.allKeys]];
                if (missing.count && attempts>1 && CGPreflightScreenCaptureAccess())
                    [self warmIcons:missing beforeHiding:hidden token:token attempts:attempts-1];
                else if (hidden.count) sd_menubar_apply_hidden_bundles(hidden);
            });
        });
    });
}

static void animateFolderHover(NSStatusBarButton *btn, BOOL active) {
    if (!btn) return;
    btn.wantsLayer = YES;
    btn.highlighted = active;
    CALayer *layer = btn.layer;
    NSRect b = btn.bounds;
    layer.anchorPoint = CGPointMake(0.5, 0.5);
    layer.position = CGPointMake(NSMidX(b), NSMidY(b));
    [CATransaction begin];
    [CATransaction setAnimationDuration:0.16];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
    layer.transform = active ? CATransform3DMakeScale(1.18, 1.18, 1.0) : CATransform3DIdentity;
    [CATransaction commit];
}

static void animateFolderAbsorb(NSStatusBarButton *btn) {
    if (!btn) return;
    btn.wantsLayer = YES;
    btn.highlighted = NO;
    CALayer *layer = btn.layer;
    NSRect b = btn.bounds;
    layer.anchorPoint = CGPointMake(0.5, 0.5);
    layer.position = CGPointMake(NSMidX(b), NSMidY(b));
    layer.transform = CATransform3DIdentity;
    CAKeyframeAnimation *pop = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    pop.values = @[@1.18, @0.84, @1.10, @0.97, @1.0];
    pop.keyTimes = @[@0.0, @0.28, @0.58, @0.80, @1.0];
    pop.duration = 0.42;
    pop.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [layer addAnimation:pop forKey:@"sdFolderAbsorb"];
}

- (void)stopMenuBarDragTap {
    if (self.cmdDragHoverButton) { animateFolderHover(self.cmdDragHoverButton, NO); self.cmdDragHoverButton = nil; }
    if (self.cmdDragState) [self.cmdDragState cancelToken:self.cmdDragState.token];
    if (self.menuDragSource) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), self.menuDragSource, kCFRunLoopCommonModes);
        CFRelease(self.menuDragSource);
        self.menuDragSource = NULL;
    }
    if (self.menuDragTap) {
        CFMachPortInvalidate(self.menuDragTap);
        CFRelease(self.menuDragTap);
        self.menuDragTap = NULL;
    }
}

static NSString *folderIDAtAppKitPoint(SDFoldersCoordinator *coord, NSPoint pt, NSStatusBarButton **outBtn) {
    NSMutableDictionary<NSString *, NSValue *> *frames = [NSMutableDictionary dictionaryWithCapacity:coord.statusItems.count];
    for (NSString *fid in coord.statusItems) {
        NSStatusItem *si = coord.statusItems[fid];
        if (!si.button.window) continue;
        frames[fid] = [NSValue valueWithRect:si.button.window.frame];
    }
    NSString *hit = sd_folder_id_at_point(frames, pt);
    if (hit && outBtn) *outBtn = coord.statusItems[hit].button;
    return hit;
}

static CGEventRef menuBarDragTapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *userInfo) {
    (void)proxy;
    SDFoldersCoordinator *coord = (__bridge SDFoldersCoordinator *)userInfo;
    if (!coord) return event;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (coord.menuDragTap) CGEventTapEnable(coord.menuDragTap, true);
        return event;
    }
    CGPoint cgPt = CGEventGetLocation(event);
    CGEventFlags flags = CGEventGetFlags(event);

    if (type == kCGEventLeftMouseDown) {
        if (!(flags & kCGEventFlagMaskCommand)) return event;
        if (cgPt.y > 40.0 || !coord.statusItems.count) return event;
        NSUInteger token = [coord.cmdDragState beginAtPoint:cgPt];
        __weak SDFoldersCoordinator *weakCoord = coord;
        // All AX IPC and icon pre-capture run strictly off the CGEventTap callback.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            AXUIElementRef sys = AXUIElementCreateSystemWide();
            AXUIElementSetMessagingTimeout(sys, 0.25f);
            AXUIElementRef hit = NULL;
            AXError err = AXUIElementCopyElementAtPosition(sys, (float)cgPt.x, (float)cgPt.y, &hit);
            CFRelease(sys);
            SDFoldersCoordinator *c = weakCoord;
            if (!c) { if (hit) CFRelease(hit); return; }
            if (err != kAXErrorSuccess || !hit) {
                [c.cmdDragState cancelToken:token];
                return;
            }
            pid_t ownerPID = 0;
            AXUIElementGetPid(hit, &ownerPID);
            CFRelease(hit);
            if (ownerPID <= 0 || ownerPID == getpid()) {
                [c.cmdDragState cancelToken:token];
                return;
            }
            NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:ownerPID];
            NSString *bid = app.bundleIdentifier ?: @"";
            NSSet *skip = [NSSet setWithArray:@[@"com.apple.MenuBarAgent", @"com.apple.TextInputMenuAgent", @"com.apple.controlcenter", @"local.signaldeck.app"]];
            if (!bid.length || [skip containsObject:bid]) {
                [c.cmdDragState cancelToken:token];
                return;
            }
            NSString *name = app.localizedName ?: bid;
            NSString *path = app.bundleURL.path ?: @"";
            // Pre-capture the live icon in the background before completing resolve if uncached.
            if (!c.iconCache[bid] && CGPreflightScreenCaptureAccess()) {
                sd_menubar_icons([NSSet setWithObject:bid], ^(NSDictionary *icons) {
                    if (icons.count) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [c.iconCache addEntriesFromDictionary:icons];
                        });
                    }
                });
            }
            [c.cmdDragState resolveToken:token bundleID:bid name:name path:path];
        });
        return event;
    }

    if (!coord.cmdDragState.active) return event;

    CGFloat primaryH = NSScreen.screens.firstObject.frame.size.height;
    NSPoint appKitPt = NSMakePoint(cgPt.x, primaryH - cgPt.y);

    if (type == kCGEventLeftMouseDragged) {
        NSStatusBarButton *hoverBtn = nil;
        folderIDAtAppKitPoint(coord, appKitPt, &hoverBtn);
        if (coord.cmdDragHoverButton != hoverBtn) {
            NSStatusBarButton *old = coord.cmdDragHoverButton;
            coord.cmdDragHoverButton = hoverBtn;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (old) animateFolderHover(old, NO);
                if (hoverBtn) animateFolderHover(hoverBtn, YES);
            });
        }
        return event;
    }

    if (type == kCGEventLeftMouseUp) {
        NSStatusBarButton *old = coord.cmdDragHoverButton;
        coord.cmdDragHoverButton = nil;
        NSString *targetFID = folderIDAtAppKitPoint(coord, appKitPt, NULL);
        BOOL accepted = [coord.cmdDragState endAtPoint:cgPt targetFolderID:targetFID];
        if (!accepted && old) {
            dispatch_async(dispatch_get_main_queue(), ^{
                animateFolderHover(old, NO);
            });
        }
    }
    return event;
}

- (void)syncMenuBarDragTap {
    if (!AXIsProcessTrusted() || !self.statusItems.count) {
        [self stopMenuBarDragTap];
        return;
    }
    if (!self.cmdDragState) {
        self.cmdDragState = [SDCmdDragState new];
        __weak typeof(self) weakSelf = self;
        self.cmdDragState.onDrop = ^(NSString *targetFID, NSString *bid, NSString *name, NSString *path) {
            dispatch_async(dispatch_get_main_queue(), ^{
                SDFoldersCoordinator *coord = weakSelf;
                if (!coord) return;
                SDFolder *folder = [coord.store folderWithID:targetFID];
                NSStatusItem *si = coord.statusItems[targetFID];
                if (!folder) {
                    if (si.button) animateFolderHover(si.button, NO);
                    return;
                }
                if ([folder addItem:[[SDFolderItem alloc] initWithPath:(path ?: @"") bundleID:bid name:(name ?: bid)]]) {
                    [coord.store save];
                    [coord regenerateHelper:folder];
                    if (si.button) animateFolderAbsorb(si.button);
                    [coord syncMenuBarItems];
                    [coord syncDockHelpers];
                    NSSet *hidden = [coord.store hiddenMenuBarBundleIDs];
                    if (folder.useLiveIcons && !coord.iconCache[bid] && CGPreflightScreenCaptureAccess()) {
                        NSUInteger token = ++coord.syncToken;
                        if (sd_spacer_collapsed()) sd_menubar_reveal_only(bid);
                        [coord warmIcons:[NSSet setWithObject:bid] beforeHiding:hidden token:token attempts:3];
                    } else if (hidden.count) {
                        sd_menubar_apply_hidden_bundles(hidden);
                    }
                    if (coord.managerWindow.visible || coord.embeddedScroll.window.visible) [coord reloadManager];
                } else if (si.button) {
                    animateFolderHover(si.button, NO);
                }
            });
        };
    }
    if (self.menuDragTap) return;
    CGEventMask mask = CGEventMaskBit(kCGEventLeftMouseDown) |
                       CGEventMaskBit(kCGEventLeftMouseDragged) |
                       CGEventMaskBit(kCGEventLeftMouseUp);
    CFMachPortRef tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionListenOnly,
                                         mask, menuBarDragTapCallback, (__bridge void *)self);
    if (!tap) return;
    CFRunLoopSourceRef src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), src, kCFRunLoopCommonModes);
    CGEventTapEnable(tap, true);
    self.menuDragTap = tap;
    self.menuDragSource = src;
}

- (void)syncBadgeTimer {
    BOOL need = NO;
    for (SDFolder *f in self.store.folders) {
        if (f.surface == SDFolderSurfaceDock || f.surface == SDFolderSurfaceBoth) { need = YES; break; }
    }
    if (need && !self.badgeTimer) {
        __weak typeof(self) weakSelf = self;
        self.badgeTimer = [NSTimer scheduledTimerWithTimeInterval:2.5 repeats:YES block:^(__unused NSTimer *t) {
            [weakSelf refreshDockBadges];
        }];
    } else if (!need && self.badgeTimer) {
        [self.badgeTimer invalidate];
        self.badgeTimer = nil;
    }
}

- (void)refreshDockBadges {
    if (self.badgeRefreshing) return;
    self.badgeRefreshing = YES;
    NSArray<SDFolder *> *snapshot = self.store.folders.copy;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary<NSString *, NSString *> *badges = sd_dock_badge_labels();
        dispatch_async(dispatch_get_main_queue(), ^{
            SDFoldersCoordinator *owner = weakSelf;
            if (!owner) return;
            owner.badgeRefreshing = NO;
            if (!owner.lastDockBadges) owner.lastDockBadges = [NSMutableDictionary new];
            for (SDFolder *f in snapshot) {
                if (f.surface == SDFolderSurfaceDock || f.surface == SDFolderSurfaceBoth) {
                    NSString *label = sd_folder_aggregate_badge(f, badges);
                    if (sd_dock_badge_changed(f.folderID, label, owner.lastDockBadges)) {
                        sd_dock_folder_send_badge(f.folderID, label);
                    }
                }
            }
        });
    });
}

- (void)regenerateHelper:(SDFolder *)folder {
    if (!folder || (folder.surface != SDFolderSurfaceDock && folder.surface != SDFolderSurfaceBoth)) return;
    NSString *bin = helperBinaryPath();
    if (![NSFileManager.defaultManager fileExistsAtPath:bin]) return;
    sd_dock_folder_write_bundle(folder, [SDFolderStore defaultHelpersDirectory], bin, NSBundle.mainBundle.bundlePath, nil);
}

- (void)onStatusItemClick:(NSStatusBarButton *)sender {
    NSString *fid = sender.identifier;
    if (!fid.length) return;
    NSEvent *ev = NSApp.currentEvent;
    BOOL rightClick = ev && (ev.type == NSEventTypeRightMouseUp || ev.type == NSEventTypeRightMouseDown ||
                             (ev.modifierFlags & NSEventModifierFlagControl));
    if (rightClick) {
        [self closePopup];
        SDFolder *f = [self.store folderWithID:fid];
        if (!f) return;
        NSMenu *ctx = [[NSMenu alloc] initWithTitle:f.name];
        NSMenuItem *open = [[NSMenuItem alloc] initWithTitle:@"Open Folder" action:@selector(onStatusMenuOpen:) keyEquivalent:@""];
        open.target = self; open.representedObject = fid;
        [ctx addItem:open];
        NSMenuItem *manage = [[NSMenuItem alloc] initWithTitle:@"Manage Folders…" action:@selector(onStatusMenuManage:) keyEquivalent:@""];
        manage.target = self;
        [ctx addItem:manage];
        if (sd_menubar_hider_supported()) {
            NSMenuItem *hide = [[NSMenuItem alloc] initWithTitle:@"Hide Originals" action:@selector(onStatusMenuToggleHide:) keyEquivalent:@""];
            hide.target = self; hide.representedObject = fid;
            hide.state = f.hideOriginals ? NSControlStateValueOn : NSControlStateValueOff;
            [ctx addItem:hide];
        }
        [ctx addItem:NSMenuItem.separatorItem];
        NSMenuItem *del = [[NSMenuItem alloc] initWithTitle:@"Delete Folder" action:@selector(onStatusMenuDelete:) keyEquivalent:@""];
        del.target = self; del.representedObject = fid;
        [ctx addItem:del];
        [NSMenu popUpContextMenu:ctx withEvent:ev forView:sender];
        return;
    }
    if (self.popup.visible && [self.activeFolderID isEqual:fid]) {
        [self closePopup];
        return;
    }
    NSRect winFrame = [sender convertRect:sender.bounds toView:nil];
    NSRect screenFrame = sender.window ? [sender.window convertRectToScreen:winFrame] : NSZeroRect;
    [self openPopupForFolderID:fid anchorRect:screenFrame fromDock:NO];
}

- (void)onStatusMenuOpen:(NSMenuItem *)sender {
    NSString *fid = sender.representedObject;
    NSStatusItem *si = self.statusItems[fid];
    NSRect sr = si.button.window ? [si.button.window convertRectToScreen:[si.button convertRect:si.button.bounds toView:nil]] : NSZeroRect;
    [self openPopupForFolderID:fid anchorRect:sr fromDock:NO];
}

- (void)onStatusMenuManage:(id)sender { (void)sender; [self openManagerOrTab]; }

- (void)onStatusMenuToggleHide:(NSMenuItem *)sender {
    SDFolder *f = [self.store folderWithID:sender.representedObject];
    if (!f) return;
    f.hideOriginals = !f.hideOriginals;
    [self.store save];
    [self syncHiddenMenuBarBundles];
    if (self.managerWindow.visible || self.embeddedScroll.window.visible) [self reloadManager];
}

- (void)confirmAndDeleteFolderID:(NSString *)fid {
    SDFolder *f = [self.store folderWithID:fid];
    if (!f) return;
    [self closePopup];
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = [NSString stringWithFormat:@"Delete “%@”?", f.name];
    alert.informativeText = (f.surface == SDFolderSurfaceDock)
        ? @"Removes the folder and its Dock helper. Apps themselves are not deleted."
        : @"Removes the folder and restores any hidden menu bar icons. Apps themselves are not deleted.";
    NSButton *delBtn = [alert addButtonWithTitle:@"Delete"];
    delBtn.hasDestructiveAction = YES;
    NSButton *cancelBtn = [alert addButtonWithTitle:@"Cancel"];
    cancelBtn.keyEquivalent = @"\r";
    delBtn.keyEquivalent = @"";
    [NSApp activateIgnoringOtherApps:YES];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    sd_dock_folder_remove_bundle(fid, [SDFolderStore defaultHelpersDirectory]);
    [self.store deleteFolderWithID:fid];
    [self.store save];
    sd_dock_sync_persistent_apps(self.store.folders, [SDFolderStore defaultHelpersDirectory]);
    [self syncAll];
}

- (void)onStatusMenuDelete:(NSMenuItem *)sender {
    [self confirmAndDeleteFolderID:sender.representedObject];
}

- (void)onDockFolderClicked:(NSNotification *)note {
    NSString *fid = note.userInfo[@"id"];
    if (!fid.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.popup.visible && [self.activeFolderID isEqual:fid]) {
            [self closePopup];
            return;
        }
        // Resolve the Dock tile frame from SignalDeck itself (which holds Accessibility),
        // because SDFolderHelper is a separate helper binary without TCC trust.
        NSRect anchor = sd_dock_tile_frame_for_folder(fid, [SDFolderStore defaultHelpersDirectory]);
        if (NSIsEmptyRect(anchor)) {
            anchor = NSMakeRect([note.userInfo[@"x"] doubleValue],
                                [note.userInfo[@"y"] doubleValue],
                                [note.userInfo[@"w"] doubleValue],
                                [note.userInfo[@"h"] doubleValue]);
        }
        [self openPopupForFolderID:fid anchorRect:anchor fromDock:YES];
    });
}

- (void)onDockFolderDropped:(NSNotification *)note {
    NSString *fid = note.userInfo[@"id"];
    NSArray *paths = note.userInfo[@"paths"];
    if (!fid.length || !paths.count) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        SDFolder *folder = [self.store folderWithID:fid];
        if (!folder) return;
        BOOL changed = NO;
        for (NSString *path in paths) {
            if (![path isKindOfClass:NSString.class] || !path.isAbsolutePath) continue;
            NSString *name = [NSFileManager.defaultManager displayNameAtPath:path] ?: path.lastPathComponent;
            SDFolderItem *item = [[SDFolderItem alloc] initWithPath:path bundleID:bundleIDForPath(path) name:name];
            if ([folder addItem:item]) changed = YES;
        }
        if (changed) {
            [self.store save];
            [self regenerateHelper:folder];
            [self syncAll];
            if (self.popup.visible && [self.activeFolderID isEqual:fid]) {
                [self renderPopup];
            }
        }
    });
}

- (void)stopPopupIcons {
    [self.iconTimer invalidate];
    self.iconTimer = nil;
    self.tiles = nil;
    self.refreshingIcons = NO;
}

- (void)refreshPopupIcons {
    if (self.trackingService || !self.tiles.count || self.refreshingIcons || !self.popup.visible) return;
    SDFolder *active = [self.store folderWithID:self.activeFolderID];
    BOOL isMenuBarSurface = active && active.surface != SDFolderSurfaceDock && !self.activeFromDock;
    if (isMenuBarSurface && !active.useLiveIcons) return;
    if (isMenuBarSurface && sd_spacer_collapsed()) {
        BOOL allCached = YES;
        for (SDFolderTileButton *tile in self.tiles) {
            if (tile.itemBundleID.length && !self.iconCache[tile.itemBundleID]) { allCached = NO; break; }
        }
        if (allCached) return;
    }
    self.refreshingIcons = YES;
    NSMutableSet *ids = [NSMutableSet set];
    for (SDFolderTileButton *tile in self.tiles)
        if (tile.itemBundleID.length) [ids addObject:tile.itemBundleID];
    __weak typeof(self) weakSelf = self;
    __weak NSView *root = self.popup.contentView;
    [self loadIcons:ids completion:^(NSDictionary *icons, NSDictionary *badges) {
        SDFoldersCoordinator *owner = weakSelf;
        if (!root || root != owner.popup.contentView) return;
        owner.refreshingIcons = NO;
        if (icons.count) {
            [owner.iconCache addEntriesFromDictionary:icons];
            if (owner.statusItems.count) [owner syncMenuBarItems];
        }
        for (SDFolderTileButton *tile in owner.tiles) {
            NSRunningApplication *app = tile.itemBundleID.length ?
                [NSRunningApplication runningApplicationsWithBundleIdentifier:tile.itemBundleID].firstObject : nil;
            tile.runningDot.hidden = !app;
            NSImage *live = owner.iconCache[tile.itemBundleID];
            if (live) {
                live = [live copy];
                live.size = NSMakeSize(22, 22);
                tile.imageScaling = NSImageScaleNone;
            } else {
                tile.imageScaling = NSImageScaleProportionallyUpOrDown;
            }
            tile.contentTintColor = (live && live.isTemplate) ? NSColor.labelColor : nil;
            tile.image = live ?: app.icon ?: tile.appIcon;
            [tile updateBadge:badges[tile.itemPath] ?: badges[tile.accessibilityLabel] ?: badges[tile.toolTip]];
        }
    }];
}

- (void)loadIcons:(NSSet *)ids completion:(void (^)(NSDictionary *, NSDictionary *))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSDictionary *badges = sd_dock_badge_labels();
        sd_menubar_icons(ids, ^(NSDictionary *icons) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(icons,badges); });
        });
    });
}

- (void)closePopup {
    [self stopPopupIcons];
    if (self.dismissMonitor) {
        [NSEvent removeMonitor:self.dismissMonitor];
        self.dismissMonitor = nil;
    }
    if (self.localDismissMonitor) {
        [NSEvent removeMonitor:self.localDismissMonitor];
        self.localDismissMonitor = nil;
    }
    if (self.keyMonitor) {
        [NSEvent removeMonitor:self.keyMonitor];
        self.keyMonitor = nil;
    }
    [self.popup orderOut:nil];
    self.popup.contentView = nil;
    self.activeFolderID = nil;
}

- (NSScreen *)screenForAnchorRect:(NSRect)anchor {
    NSPoint target = NSIsEmptyRect(anchor) ? NSEvent.mouseLocation : NSMakePoint(NSMidX(anchor), NSMidY(anchor));
    for (NSScreen *sc in NSScreen.screens) {
        if (NSPointInRect(target, sc.frame)) return sc;
    }
    // If the Dock tile is slightly below the bottom edge (auto-hide), match by X span.
    for (NSScreen *sc in NSScreen.screens) {
        if (target.x >= NSMinX(sc.frame) && target.x <= NSMaxX(sc.frame)) return sc;
    }
    return NSScreen.mainScreen ?: NSScreen.screens.firstObject;
}

- (void)openPopupForFolderID:(NSString *)folderID anchorRect:(NSRect)anchorRect fromDock:(BOOL)fromDock {
    SDFolder *folder = [self.store folderWithID:folderID];
    if (!folder) return;
    self.activeFolderID = folderID;
    self.activePage = 0;
    self.activeAnchorRect = anchorRect;
    self.activeFromDock = fromDock;
    [self renderPopup];
}

- (void)renderPopup {
    SDFolder *folder = [self.store folderWithID:self.activeFolderID];
    if (!folder) { [self closePopup]; return; }

    [self stopPopupIcons];
    NSMutableArray *tiles = [NSMutableArray new];
    BOOL isMenuBarSurface = (folder.surface != SDFolderSurfaceDock && !self.activeFromDock);
    // Expand menu bar items with multiple running instances (e.g. Claude + Claude-work)
    // into one tile per process so each instance can be clicked/managed individually.
    NSMutableArray<NSDictionary *> *displayEntries = [NSMutableArray new];
    for (SDFolderItem *item in folder.items) {
        NSString *baseDisplay = sd_folder_display_name(item.name);
        if (isMenuBarSurface && item.bundleID.length) {
            NSArray<NSRunningApplication *> *apps = sd_menubar_instances_for_bundle(item.bundleID);
            if (apps.count > 1) {
                for (NSUInteger idx = 0; idx < apps.count; idx++) {
                    pid_t pid = apps[idx].processIdentifier;
                    NSString *label = sd_instance_label_for_pid(pid, baseDisplay, idx, apps.count);
                    [displayEntries addObject:@{ @"item": item, @"pid": @(pid), @"display": label }];
                }
                continue;
            }
        }
        [displayEntries addObject:@{ @"item": item, @"pid": @0, @"display": baseDisplay }];
    }

    // Hug actual item count when < 4 items (matches Dockie's balanced popup card).
    const NSUInteger maxCols = 4, maxRows = 3, perPage = maxCols * maxRows;
    NSUInteger totalEntries = displayEntries.count;
    NSUInteger pageCount = MAX(1, (totalEntries + perPage - 1) / perPage);
    if (self.activePage >= pageCount) self.activePage = pageCount - 1;
    NSUInteger itemsOnPage = totalEntries ? MIN(perPage, totalEntries - self.activePage * perPage) : 0;
    NSUInteger cols = (pageCount > 1 || itemsOnPage >= 4) ? 4 : MAX(2, itemsOnPage ? itemsOnPage : 3);
    NSUInteger visRows = itemsOnPage ? MAX(1, (itemsOnPage + cols - 1) / cols) : 1;

    BOOL useLive = isMenuBarSurface && folder.useLiveIcons;
    CGFloat cellW = useLive ? 86 : 92, cellH = useLive ? 58 : 92;
    CGFloat pad = useLive ? 10 : 14, headerH = useLive ? 32 : 38, footerH = (pageCount > 1 ? 26 : (useLive ? 8 : 12));
    CGFloat w = pad * 2 + cols * cellW;
    CGFloat h = headerH + visRows * cellH + footerH;

    if (!self.popup) {
        self.popup = [[SDFolderPopupPanel alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
                                                           styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                             backing:NSBackingStoreBuffered
                                                               defer:NO];
        self.popup.opaque = NO;
        self.popup.backgroundColor = NSColor.clearColor;
        self.popup.hasShadow = YES;
        self.popup.level = NSPopUpMenuWindowLevel;
        self.popup.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle;
    }

    NSView *container = nil;
    SDFolderDropView *root = nil;
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
        glass.cornerRadius = 20;
        root = [[SDFolderDropView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
        // Light frosted scrim keeps text/glyphs crisp over high-contrast split backgrounds.
        root.wantsLayer = YES;
        [root.effectiveAppearance performAsCurrentDrawingAppearance:^{
            root.layer.backgroundColor = [NSColor.windowBackgroundColor colorWithAlphaComponent:0.55].CGColor;
        }];
        root.layer.cornerRadius = 20;
        root.layer.masksToBounds = YES;
        glass.contentView = root;
        container = glass;
    } else {
        SDPopupBackdrop *backdrop = [[SDPopupBackdrop alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
        root = [[SDFolderDropView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
        root.wantsLayer = YES;
        root.layer.cornerRadius = 13;
        root.layer.masksToBounds = YES;
        [backdrop addSubview:root];
        container = backdrop;
    }
    __weak typeof(self) weakDropSelf = self;
    NSString *dropFolderID = folder.folderID;
    root.folderID = dropFolderID;
    root.onDropFolderItem = ^BOOL(NSDictionary *info) {
        NSString *srcFID = info[@"folderID"];
        NSString *path = info[@"path"];
        NSString *bid = info[@"bundleID"];
        NSString *name = info[@"name"];
        if ([srcFID isEqual:dropFolderID]) return NO;
        SDFolder *src = [weakDropSelf.store folderWithID:srcFID];
        SDFolder *dst = [weakDropSelf.store folderWithID:dropFolderID];
        if (!dst) return NO;
        NSString *key = path.length ? path : bid;
        if (src && key.length) [src removeItemAtPath:key];
        BOOL added = [dst addItem:[[SDFolderItem alloc] initWithPath:(path ?: @"") bundleID:(bid ?: @"") name:(name ?: @"")]];
        if (added) {
            [weakDropSelf.store save];
            if (src) [weakDropSelf regenerateHelper:src];
            [weakDropSelf regenerateHelper:dst];
            [weakDropSelf syncAll];
            if ([weakDropSelf.activeFolderID isEqual:dropFolderID] && weakDropSelf.popup.visible) [weakDropSelf renderPopup];
        }
        return added;
    };
    root.onDropURLs = ^BOOL(NSArray<NSURL *> *urls) {
        SDFolder *target = [weakDropSelf.store folderWithID:dropFolderID];
        if (!target) return NO;
        BOOL added = NO;
        for (NSURL *url in urls) {
            NSBundle *b = [NSBundle bundleWithURL:url];
            NSString *bid = b.bundleIdentifier ?: @"";
            NSString *name = [url.lastPathComponent stringByDeletingPathExtension];
            if ([target addItem:[[SDFolderItem alloc] initWithPath:url.path bundleID:bid name:name]]) {
                added = YES;
            }
        }
        if (added) {
            [weakDropSelf.store save];
            [weakDropSelf regenerateHelper:target];
            [weakDropSelf syncAll];
            if ([weakDropSelf.activeFolderID isEqual:dropFolderID] && weakDropSelf.popup.visible) {
                [weakDropSelf renderPopup];
            }
        }
        return added;
    };

    // Header: centered title + subtle trailing action button (gear on Menu Bar, + on Dock).
    NSTextField *title = [NSTextField labelWithString:folder.name];
    title.font = [NSFont systemFontOfSize:(isMenuBarSurface ? 13 : 14) weight:NSFontWeightSemibold];
    title.textColor = [NSColor.labelColor colorWithAlphaComponent:0.88];
    title.alignment = NSTextAlignmentCenter;
    title.frame = NSMakeRect(pad + 26, h - (isMenuBarSurface ? 25 : 29), w - pad * 2 - 52, 18);
    [root addSubview:title];

    NSString *actionSym = isMenuBarSurface ? @"gearshape" : @"plus";
    SEL actionSel = isMenuBarSurface ? @selector(onOpenManagerFromPopup:) : @selector(onAddItemsToActive:);
    NSImage *hdrImg = [NSImage imageWithSystemSymbolName:actionSym accessibilityDescription:(isMenuBarSurface ? @"Manage Folders" : @"Add")];
    if (isMenuBarSurface) {
        hdrImg = [hdrImg imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightMedium]];
    }
    NSButton *hdrBtn = [NSButton buttonWithImage:hdrImg
                                          target:self
                                          action:actionSel];
    hdrBtn.bordered = NO;
    hdrBtn.contentTintColor = [NSColor.labelColor colorWithAlphaComponent:0.55];
    hdrBtn.frame = NSMakeRect(w - pad - 22, h - (isMenuBarSurface ? 27 : 30), 22, 22);
    [root addSubview:hdrBtn];

    // Background context menu for quick add/manage.
    NSMenu *bgMenu = [NSMenu new];
    NSMenuItem *bgAdd = [[NSMenuItem alloc] initWithTitle:(isMenuBarSurface ? @"Add Menu Bar App…" : @"Add Apps or Files…")
                                                   action:@selector(onAddItemsToActive:)
                                            keyEquivalent:@""];
    bgAdd.target = self;
    [bgMenu addItem:bgAdd];
    NSMenuItem *bgMgr = [[NSMenuItem alloc] initWithTitle:@"Manage Folders…" action:@selector(onOpenManagerFromPopup:) keyEquivalent:@""];
    bgMgr.target = self;
    [bgMenu addItem:bgMgr];
    root.menu = bgMenu;

    if (!folder.items.count) {
        NSTextField *empty = [NSTextField labelWithString:@"Click + to add apps or files"];
        empty.textColor = NSColor.secondaryLabelColor;
        empty.alignment = NSTextAlignmentCenter;
        empty.frame = NSMakeRect(pad, footerH + 34, w - pad * 2, 20);
        [root addSubview:empty];
    } else {
        NSDictionary *badges = isMenuBarSurface ? @{} : sd_dock_badge_labels();
        NSUInteger start = self.activePage * perPage;
        for (NSUInteger i = 0; i < itemsOnPage; i++) {
            NSDictionary *entry = displayEntries[start + i];
            SDFolderItem *item = entry[@"item"];
            pid_t entryPID = [entry[@"pid"] intValue];
            NSUInteger col = i % cols, row = i / cols;
            CGFloat x = itemsOnPage == 1 ? (w - cellW) / 2 : pad + col * cellW;
            CGFloat y = h - headerH - (row + 1) * cellH;
            NSString *display = entry[@"display"];

            NSView *cell = [[NSView alloc] initWithFrame:NSMakeRect(x, y, cellW, cellH)];
            CGFloat btnH = useLive ? 34 : 60;
            CGFloat btnY = useLive ? 20 : 26;
            SDFolderTileButton *btn = [[SDFolderTileButton alloc] initWithFrame:NSMakeRect(6, btnY, cellW - 12, btnH)];
            btn.bordered = NO;
            btn.title = @"";
            btn.imagePosition = NSImageOnly;
            btn.imageScaling = NSImageScaleProportionallyUpOrDown;
            btn.image = item.path.length ? sd_ui_icon_for_path_size(item.path, @"app", 112) : [NSImage imageWithSystemSymbolName:@"app" accessibilityDescription:nil];
            btn.itemPath = item.path;
            btn.itemBundleID = item.bundleID;
            btn.folderID = folder.folderID;
            btn.itemPID = entryPID;
            btn.target = self;
            btn.action = @selector(onTileClick:);
            btn.toolTip = isMenuBarSurface ? nil : display;
            [btn setAccessibilityLabel:display];
            if (isMenuBarSurface && item.bundleID.length) {
                __weak typeof(self) weakSelf = self;
                btn.serviceMenuAction = ^BOOL(NSButton *tile) {
                    return [weakSelf showServiceMenu:(SDFolderTileButton *)tile];
                };
            }
            {
                __weak typeof(self) weakSelf = self;
                btn.dragOutAction = ^(SDFolderTileButton *tile, NSPoint screenPoint) {
                    (void)screenPoint;
                    NSString *fid = tile.folderID;
                    NSString *key = tile.itemPath.length ? tile.itemPath : tile.itemBundleID;
                    if (!fid.length || !key.length) return;
                    // Defer tearing down the popup until AppKit finishes ending the drag session.
                    dispatch_async(dispatch_get_main_queue(), ^{
                        SDFolder *target = [weakSelf.store folderWithID:fid];
                        if (!target || ![target removeItemAtPath:key]) return;
                        [weakSelf.store save];
                        [weakSelf regenerateHelper:target];
                        [weakSelf syncAll];
                        if (!target.items.count) [weakSelf closePopup];
                        else if ([weakSelf.activeFolderID isEqual:target.folderID] && weakSelf.popup.visible) [weakSelf renderPopup];
                    });
                };
            }
            NSMenu *ctx = [NSMenu new];
            NSMenuItem *open = [[NSMenuItem alloc] initWithTitle:@"Open" action:@selector(onTileMenuOpen:) keyEquivalent:@""];
            open.target = self; open.representedObject = @{ @"folderID": folder.folderID, @"path": item.path ?: @"", @"bundleID": item.bundleID ?: @"" };
            NSMenuItem *show = [[NSMenuItem alloc] initWithTitle:@"Show in Finder" action:@selector(onTileShowInFinder:) keyEquivalent:@""];
            show.target = self; show.representedObject = item.path;
            NSMenuItem *rem = [[NSMenuItem alloc] initWithTitle:@"Remove from Folder" action:@selector(onTileRemove:) keyEquivalent:@""];
            rem.target = self; rem.representedObject = item.path.length ? item.path : item.bundleID;
            [ctx addItem:open];
            [ctx addItem:show];
            [ctx addItem:NSMenuItem.separatorItem];
            [ctx addItem:rem];
            btn.menu = ctx;
            [cell addSubview:btn];

            btn.appIcon = btn.image;
            if (isMenuBarSurface) {
                NSImage *live = useLive ? self.iconCache[item.bundleID] : nil;
                if (!live && useLive) live = sd_bundle_tray_template_icon(item.path);
                if (live) {
                    live = [live copy];
                    live.size = NSMakeSize(22, 22);
                    btn.imageScaling = NSImageScaleNone;
                    btn.contentTintColor = live.isTemplate ? NSColor.labelColor : nil;
                    btn.image = live;
                }
            }
            [tiles addObject:btn];
            [btn updateBadge:badges[item.path] ?: badges[item.name] ?: badges[display]];

            NSTextField *lbl = [NSTextField labelWithString:display];
            lbl.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
            lbl.alignment = NSTextAlignmentCenter;
            lbl.lineBreakMode = NSLineBreakByTruncatingTail;
            lbl.frame = NSMakeRect(2, isMenuBarSurface ? 4 : 10, cellW - 4, 15);
            [cell addSubview:lbl];

            if (!isMenuBarSurface && item.bundleID.length) {
                NSView *dot = [[NSView alloc] initWithFrame:NSMakeRect(cellW / 2 - 2, 2, 4, 4)];
                dot.wantsLayer = YES;
                dot.layer.backgroundColor = [NSColor.labelColor colorWithAlphaComponent:0.55].CGColor;
                dot.layer.cornerRadius = 2;
                dot.hidden = !isAppRunning(item);
                btn.runningDot = dot;
                [cell addSubview:dot];
            }
            [root addSubview:cell];
        }
    }

    if (pageCount > 1) {
        CGFloat dotW = 14, totalW = pageCount * dotW;
        CGFloat sx = (w - totalW) / 2.0;
        for (NSUInteger p = 0; p < pageCount; p++) {
            NSButton *dot = [NSButton buttonWithTitle:(p == self.activePage ? @"●" : @"○") target:self action:@selector(onPageClick:)];
            dot.bordered = NO;
            dot.tag = (NSInteger)p;
            dot.font = [NSFont systemFontOfSize:9];
            dot.frame = NSMakeRect(sx + p * dotW, 6, dotW, 14);
            [root addSubview:dot];
        }
    }

    self.popup.contentView = container;
    NSScreen *screen = [self screenForAnchorRect:self.activeAnchorRect];
    NSRect sf = screen ? screen.frame : NSMakeRect(0, 0, 1440, 900);
    NSRect vf = screen ? screen.visibleFrame : sf;
    NSPoint origin;
    if (self.activeFromDock && !NSIsEmptyRect(self.activeAnchorRect)) {
        NSRect anchor = self.activeAnchorRect;
        // If Dock auto-hide slid the icon slightly below the screen bottom, anchor right at the bottom edge.
        if (NSMaxY(anchor) < NSMinY(sf) + 4) {
            anchor.origin.y = NSMinY(sf) - anchor.size.height + 64;
        }
        origin = sd_dock_popup_origin_for_orientation(anchor, NSMakeSize(w, h), sf, vf, @"bottom");
    } else if (!NSIsEmptyRect(self.activeAnchorRect)) {
        origin = NSMakePoint(round(NSMidX(self.activeAnchorRect) - w / 2.0), round(NSMinY(self.activeAnchorRect) - h - 6));
    } else {
        origin = NSMakePoint(round(NSMidX(vf) - w / 2.0), round(NSMidY(vf) - h / 2.0));
    }
    origin.x = MAX(NSMinX(vf) + 8, MIN(origin.x, NSMaxX(vf) - w - 8));
    origin.y = MAX(NSMinY(vf) + 8, MIN(origin.y, NSMaxY(vf) - h - 8));
    [self.popup setFrame:NSMakeRect(origin.x, origin.y, w, h) display:YES];
    [self.popup invalidateShadow];
    [self.popup orderFrontRegardless];
    [self.popup makeKeyWindow];
    if (isMenuBarSurface && tiles.count) {
        self.tiles = tiles;
        __weak typeof(self) weakSelf = self;
        self.iconTimer = [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *timer) {
            [weakSelf refreshPopupIcons];
        }];
        [self refreshPopupIcons];
    }

    if (!self.dismissMonitor) {
        __weak typeof(self) weakSelf = self;
        NSEventMask mask = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown;
        self.dismissMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:mask handler:^(__unused NSEvent *e) {
            // Never dismiss on clicks or right-clicks inside the popup itself.
            if (weakSelf.trackingService) return;
            if (weakSelf.popup.visible && NSPointInRect(NSEvent.mouseLocation, weakSelf.popup.frame)) return;
            [weakSelf closePopup];
        }];
    }
    if (!self.localDismissMonitor) {
        __weak typeof(self) weakSelf = self;
        NSEventMask mask = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown;
        self.localDismissMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^NSEvent *(NSEvent *e) {
            if (!weakSelf.popup.visible || weakSelf.trackingService) return e;
            if (e.window == weakSelf.popup) return e;
            if (NSPointInRect(NSEvent.mouseLocation, weakSelf.popup.frame)) return e;
            NSStatusItem *si = weakSelf.activeFolderID ? weakSelf.statusItems[weakSelf.activeFolderID] : nil;
            if (si && e.window == si.button.window) return e;
            [weakSelf closePopup];
            return e;
        }];
    }
    if (!self.keyMonitor) {
        __weak typeof(self) weakSelf = self;
        self.keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
            if (e.keyCode == 53 && weakSelf.popup.visible) { [weakSelf closePopup]; return nil; }
            return e;
        }];
    }
}

- (void)onPageClick:(NSButton *)sender {
    self.activePage = (NSUInteger)sender.tag;
    [self renderPopup];
}

- (void)recollapseAfterNativeMenu:(NSString *)bid pid:(pid_t)pid checksLeft:(int)checks {
    if (checks <= 0 || !sd_service_menu_is_open_for_pid(bid, pid)) {
        sd_spacer_collapse();
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [weakSelf recollapseAfterNativeMenu:bid pid:pid checksLeft:checks - 1];
    });
}

- (BOOL)showServiceMenu:(SDFolderTileButton *)tile {
    if (![self.activeFolderID isEqual:tile.folderID] || self.trackingService) return NO;
    self.trackingService=YES;
    pid_t pid = tile.itemPID;
    NSMenu *cached=sd_cached_service_menu_for_pid(tile.itemBundleID, pid);
    if (cached) {
        [cached popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMidX(tile.bounds),NSMidY(tile.bounds)) inView:tile];
        self.trackingService=NO;
        return YES;
    }
    BOOL restore=sd_spacer_collapsed();
    NSString *bid=tile.itemBundleID;
    if (restore) sd_menubar_reveal_only(bid);
    __weak typeof(self) weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(restore?520:120)*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if (tile.window!=self.popup || !self.popup.visible) {
            self.trackingService=NO;
            if (restore) sd_spacer_collapse();
            return;
        }
        BOOL openedNative = NO;
        NSMenu *menu = sd_service_menu_or_native_for_pid(bid, pid, &openedNative, ^{ [weakSelf closePopup]; });
        if (openedNative) {
            // Native menu is already open at the app's status item: don't teleport it.
            self.trackingService = NO;
            [weakSelf closePopup];
            if (restore) [weakSelf recollapseAfterNativeMenu:bid pid:pid checksLeft:100];
            return;
        }
        if (restore) sd_spacer_collapse();
        // Let AppKit finish dispatching the source menu's dismissal before
        // beginning another tracking loop in the folder.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,120*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            if (self.popup.visible && tile.window==self.popup)
                [(menu ?: tile.menu) popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMidX(tile.bounds),NSMidY(tile.bounds)) inView:tile];
            self.trackingService=NO;
        });
    });
    return YES;
}

- (void)activateStatusItem:(NSString *)bid pid:(pid_t)pid {
    if (!sd_spacer_collapsed()) { sd_menubar_open_item(bid, pid); return; }
    sd_menubar_reveal_only(bid);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,220*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        sd_menubar_open_item(bid, pid);
        sd_spacer_collapse();
    });
}

- (void)onTileClick:(SDFolderTileButton *)sender {
    SDFolder *folder = [self.store folderWithID:sender.folderID];
    NSString *path = sender.itemPath;
    NSString *bid = sender.itemBundleID;
    pid_t pid = sender.itemPID;
    BOOL isMenuBarFolder = (folder && folder.surface != SDFolderSurfaceDock && !self.activeFromDock);
    [self closePopup];
    if (isMenuBarFolder && bid.length) {
        [self activateStatusItem:bid pid:pid];
        return;
    }
    if (path.length) {
        [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:path]];
    } else if (bid.length) {
        sd_menubar_open_item(bid, 0);
    }
}

- (void)onOpenManagerFromPopup:(id)sender {
    (void)sender;
    [self closePopup];
    [self openManagerOrTab];
}

- (void)onTileMenuOpen:(NSMenuItem *)sender {
    NSDictionary *d = sender.representedObject;
    SDFolder *folder = [self.store folderWithID:d[@"folderID"]];
    NSString *path = d[@"path"];
    NSString *bid = d[@"bundleID"];
    BOOL isMenuBarFolder = (folder && folder.surface != SDFolderSurfaceDock && !self.activeFromDock);
    [self closePopup];
    if (isMenuBarFolder && bid.length) {
        [self activateStatusItem:bid pid:0];
        return;
    }
    if (path.length) [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:path]];
    else if (bid.length) sd_menubar_open_item(bid, 0);
}

- (void)onTileShowInFinder:(NSMenuItem *)sender {
    NSString *path = sender.representedObject;
    if (path.length) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:path]]];
}

- (void)onTileRemove:(NSMenuItem *)sender {
    SDFolder *folder = [self.store folderWithID:self.activeFolderID];
    if (!folder) return;
    if ([folder removeItemAtPath:sender.representedObject]) {
        [self.store save];
        [self regenerateHelper:folder];
        [self syncAll];
        [self renderPopup];
    }
}

- (void)onAddItemsToActive:(id)sender {
    NSString *fid = self.activeFolderID;
    if (!fid.length) return;
    SDFolder *f = [self.store folderWithID:fid];
    if (!f) return;
    if (f.surface != SDFolderSurfaceDock && !self.activeFromDock) {
        NSView *anchor = [sender isKindOfClass:NSView.class] ? (NSView *)sender : self.popup.contentView;
        // Delay one runloop tick when launched from a context menu item so the second menu opens cleanly.
        dispatch_async(dispatch_get_main_queue(), ^{
            SDFolder *cur = [self.store folderWithID:fid];
            if (cur) [self showMenuBarAppPickerForFolder:cur anchoredTo:anchor];
        });
        return;
    }
    [self addItemsViaPanelToFolderID:fid];
}

- (void)addItemsViaPanelToFolderID:(NSString *)folderID {
    SDFolder *folder = [self.store folderWithID:folderID];
    if (!folder) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowsMultipleSelection = YES;
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = YES;
    panel.treatsFilePackagesAsDirectories = NO;
    panel.directoryURL = [NSURL fileURLWithPath:@"/Applications"];
    if ([panel runModal] != NSModalResponseOK) return;
    BOOL changed = NO;
    for (NSURL *url in panel.URLs) {
        NSString *name = [NSFileManager.defaultManager displayNameAtPath:url.path] ?: url.lastPathComponent;
        SDFolderItem *item = [[SDFolderItem alloc] initWithPath:url.path bundleID:bundleIDForPath(url.path) name:name];
        if ([folder addItem:item]) changed = YES;
    }
    if (changed) {
        [self.store save];
        [self regenerateHelper:folder];
        [self syncAll];
    }
}

#pragma mark - Manager Window

- (void)openManagerOrTab {
    if (self.openHandler) {
        [self closePopup];
        self.openHandler();
        return;
    }
    [self openManager];
}

- (NSView *)embeddedManagerViewWithFrame:(NSRect)frame {
    if (!self.embeddedView) {
        NSView *container = [[NSView alloc] initWithFrame:frame];
        container.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

        NSButton *newDock = [NSButton buttonWithTitle:@"+ Dock Folder" target:self action:@selector(onNewDockFolder:)];
        newDock.bezelStyle = NSBezelStyleRounded;
        newDock.frame = NSMakeRect(0, frame.size.height - 30, 122, 26);
        newDock.autoresizingMask = NSViewMinYMargin;
        [container addSubview:newDock];

        NSButton *newBar = [NSButton buttonWithTitle:@"+ Menu Bar Folder" target:self action:@selector(onNewMenuBarFolder:)];
        newBar.bezelStyle = NSBezelStyleRounded;
        newBar.frame = NSMakeRect(130, frame.size.height - 30, 146, 26);
        newBar.autoresizingMask = NSViewMinYMargin;
        [container addSubview:newBar];

        self.embeddedScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, MAX(80, frame.size.height - 42))];
        self.embeddedScroll.hasVerticalScroller = YES;
        self.embeddedScroll.drawsBackground = NO;
        self.embeddedScroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [container addSubview:self.embeddedScroll];

        self.embeddedView = container;
    } else {
        self.embeddedView.frame = frame;
    }
    [self reloadManager];
    return self.embeddedView;
}

- (void)openManager {
    if (!self.managerWindow) {
        self.managerWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 520, 440)
                                                         styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                                                           backing:NSBackingStoreBuffered
                                                             defer:NO];
        self.managerWindow.title = @"SignalDeck Folders";
        self.managerWindow.releasedWhenClosed = NO;
        self.managerWindow.delegate = self;
        [self.managerWindow center];

        NSView *content = self.managerWindow.contentView;
        NSButton *newDock = [NSButton buttonWithTitle:@"+ Dock Folder" target:self action:@selector(onNewDockFolder:)];
        newDock.frame = NSMakeRect(16, 400, 120, 28);
        newDock.autoresizingMask = NSViewMinYMargin;
        [content addSubview:newDock];

        NSButton *newBar = [NSButton buttonWithTitle:@"+ Menu Bar Folder" target:self action:@selector(onNewMenuBarFolder:)];
        newBar.frame = NSMakeRect(144, 400, 144, 28);
        newBar.autoresizingMask = NSViewMinYMargin;
        [content addSubview:newBar];

        self.managerScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(16, 16, 488, 374)];
        self.managerScroll.hasVerticalScroller = YES;
        self.managerScroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [content addSubview:self.managerScroll];
    }
    [self reloadManager];
    [NSApp activateIgnoringOtherApps:YES];
    [self.managerWindow makeKeyAndOrderFront:nil];
}

- (void)reloadManagerIntoScroll:(NSScrollView *)scrollView {
    if (!scrollView) return;
    CGFloat w = MAX(320, NSWidth(scrollView.bounds));
    BOOL hiderOK = sd_menubar_hider_supported();

    NSMutableArray<SDFolder *> *barFolders = [NSMutableArray new];
    NSMutableArray<SDFolder *> *dockFolders = [NSMutableArray new];
    for (SDFolder *f in self.store.folders) {
        if (f.surface == SDFolderSurfaceDock) [dockFolders addObject:f];
        else [barFolders addObject:f];
    }

    NSMutableArray<NSDictionary *> *sections = [NSMutableArray new];
    if (barFolders.count) {
        [sections addObject:@{ @"title": @"MENU BAR", @"hint": @"", @"folders": barFolders }];
    }
    if (dockFolders.count) {
        [sections addObject:@{ @"title": @"DOCK", @"hint": @"Drag .app to Dock", @"folders": dockFolders }];
    }

    CGFloat totalH = 12;
    for (NSUInteger s = 0; s < sections.count; s++) {
        if (s > 0) totalH += 14; // breathing room between sections
        totalH += 22;            // section header
        NSArray<SDFolder *> *list = sections[s][@"folders"];
        for (SDFolder *f in list) {
            CGFloat rowH = (f.surface == SDFolderSurfaceDock) ? 66 : 82;
            totalH += rowH + 8;
        }
    }
    CGFloat h = MAX(NSHeight(scrollView.bounds), totalH);
    NSView *doc = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];

    CGFloat cursorY = h - 4;
    for (NSUInteger s = 0; s < sections.count; s++) {
        NSDictionary *sec = sections[s];
        NSArray<SDFolder *> *list = sec[@"folders"];
        if (s > 0) {
            cursorY -= 6;
            NSView *sep = [[NSView alloc] initWithFrame:NSMakeRect(6, cursorY, w - 24, 1)];
            sep.wantsLayer = YES;
            sep.layer.backgroundColor = [NSColor.separatorColor colorWithAlphaComponent:0.45].CGColor;
            [doc addSubview:sep];
            cursorY -= 8;
        }

        cursorY -= 20;
        NSString *headerText = sec[@"title"];
        NSString *hintText = sec[@"hint"];
        NSTextField *hdr = [NSTextField labelWithString:(hintText.length ? [NSString stringWithFormat:@"%@  ·  %@", headerText, hintText] : headerText)];
        hdr.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
        hdr.textColor = NSColor.secondaryLabelColor;
        hdr.frame = NSMakeRect(8, cursorY, w - 60, 16);
        [doc addSubview:hdr];

        NSTextField *cnt = [NSTextField labelWithString:[NSString stringWithFormat:@"%lu", (unsigned long)list.count]];
        cnt.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
        cnt.textColor = NSColor.tertiaryLabelColor;
        cnt.alignment = NSTextAlignmentRight;
        cnt.frame = NSMakeRect(w - 46, cursorY, 30, 16);
        [doc addSubview:cnt];
        cursorY -= 4;

        for (SDFolder *f in list) {
            CGFloat rowH = (f.surface == SDFolderSurfaceDock) ? 66 : 82;
            cursorY -= rowH;
            CGFloat cardW = w - 16;
            NSView *card = [[NSView alloc] initWithFrame:NSMakeRect(4, cursorY, cardW, rowH)];
            card.wantsLayer = YES;
            card.layer.backgroundColor = [NSColor.labelColor colorWithAlphaComponent:0.06].CGColor;
            card.layer.cornerRadius = 12;

            NSImageView *icon = [NSImageView imageViewWithImage:sd_folder_render_icon(f, 44)];
            icon.frame = NSMakeRect(12, round((rowH - 44) / 2.0), 44, 44);
            [card addSubview:icon];

            NSUInteger n = f.items.count;
            NSString *itemsStr = [NSString stringWithFormat:@"%lu %@", (unsigned long)n, n == 1 ? @"item" : @"items"];
            NSString *metaText = (f.surface == SDFolderSurfaceBoth) ? [NSString stringWithFormat:@"Menu Bar + Dock · %@", itemsStr] : itemsStr;

            CGFloat textBaseY = (f.surface == SDFolderSurfaceDock) ? 16 : 34;
            NSTextField *name = [NSTextField labelWithString:f.name];
            name.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
            name.frame = NSMakeRect(66, textBaseY + 18, MAX(100, cardW - 280), 18);
            [card addSubview:name];

            NSTextField *meta = [NSTextField labelWithString:metaText];
            meta.font = [NSFont systemFontOfSize:11];
            meta.textColor = NSColor.secondaryLabelColor;
            meta.frame = NSMakeRect(66, textBaseY, MAX(100, cardW - 280), 16);
            [card addSubview:meta];

            if (f.surface != SDFolderSurfaceDock) {
                NSButton *hideChk = [NSButton checkboxWithTitle:(hiderOK ? @"Hide originals" : @"Hide originals (requires macOS 27)")
                                                         target:self action:@selector(onToggleHideOriginals:)];
                hideChk.identifier = f.folderID;
                hideChk.state = f.hideOriginals ? NSControlStateValueOn : NSControlStateValueOff;
                hideChk.enabled = hiderOK;
                hideChk.font = [NSFont systemFontOfSize:11];
                hideChk.frame = NSMakeRect(64, 10, 120, 18);
                [card addSubview:hideChk];

                NSSegmentedControl *mode = [NSSegmentedControl segmentedControlWithLabels:@[@"App icons", @"Live icons"]
                                                                             trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                                   target:self
                                                                                   action:@selector(onToggleIconMode:)];
                mode.identifier = f.folderID;
                mode.controlSize = NSControlSizeSmall;
                mode.selectedSegment = f.useLiveIcons ? 1 : 0;
                mode.frame = NSMakeRect(cardW - 178, 8, 170, 22);
                [card addSubview:mode];
            }

            CGFloat btnY = (f.surface == SDFolderSurfaceDock) ? round((rowH - 26) / 2.0) : 44;
            NSButton *add = [NSButton buttonWithTitle:@"Add…" target:self action:@selector(onManagerAdd:)];
            add.identifier = f.folderID;
            add.frame = NSMakeRect(cardW - 208, btnY, 62, 26);
            [card addSubview:add];

            NSButton *open = [NSButton buttonWithTitle:(f.surface == SDFolderSurfaceMenuBar ? @"Open" : @"Show") target:self action:@selector(onManagerOpen:)];
            open.identifier = f.folderID;
            open.frame = NSMakeRect(cardW - 140, btnY, 62, 26);
            [card addSubview:open];

            NSButton *del = [NSButton buttonWithTitle:@"Delete" target:self action:@selector(onManagerDelete:)];
            del.identifier = f.folderID;
            del.frame = NSMakeRect(cardW - 72, btnY, 62, 26);
            [card addSubview:del];

            [doc addSubview:card];
            cursorY -= 8;
        }
    }
    if (!self.store.folders.count) {
        NSTextField *hint = [NSTextField labelWithString:@"Create a Dock or Menu Bar folder to group apps without Screen Recording."];
        hint.textColor = NSColor.secondaryLabelColor;
        hint.alignment = NSTextAlignmentCenter;
        hint.frame = NSMakeRect(20, h / 2 - 12, w - 40, 24);
        [doc addSubview:hint];
    }
    scrollView.documentView = doc;
}

- (void)reloadManager {
    if (self.managerScroll && self.managerWindow.visible) [self reloadManagerIntoScroll:self.managerScroll];
    if (self.embeddedScroll) [self reloadManagerIntoScroll:self.embeddedScroll];
}

- (void)promptCreateFolder:(SDFolderSurface)surface {
    NSAlert *alert = [NSAlert new];
    alert.messageText = surface == SDFolderSurfaceDock ? @"New Dock Folder" : @"New Menu Bar Folder";
    NSTextField *input = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];
    input.placeholderString = @"Work, Media, Dev…";
    alert.accessoryView = input;
    [alert addButtonWithTitle:@"Create"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    SDFolder *f = [self.store createFolderNamed:input.stringValue surface:surface];
    [self.store save];
    [self regenerateHelper:f];
    [self syncAll];
}

- (void)onNewDockFolder:(id)sender { (void)sender; [self promptCreateFolder:SDFolderSurfaceDock]; }
- (void)onNewMenuBarFolder:(id)sender { (void)sender; [self promptCreateFolder:SDFolderSurfaceMenuBar]; }

- (void)onToggleHideOriginals:(NSButton *)sender {
    SDFolder *f = [self.store folderWithID:sender.identifier];
    if (!f) return;
    f.hideOriginals = (sender.state == NSControlStateValueOn);
    [self.store save];
    [self syncHiddenMenuBarBundles];
}

- (void)onToggleIconMode:(NSSegmentedControl *)sender {
    SDFolder *f = [self.store folderWithID:sender.identifier];
    if (!f) return;
    f.useLiveIcons = (sender.selectedSegment == 1);
    [self.store save];
    [self syncMenuBarItems];
    [self syncHiddenMenuBarBundles];
    if ([self.activeFolderID isEqual:f.folderID] && self.popup.visible) [self renderPopup];
}

- (void)onManagerAdd:(NSButton *)sender {
    SDFolder *f = [self.store folderWithID:sender.identifier];
    if (!f) return;
    if (f.surface == SDFolderSurfaceMenuBar) {
        [self showMenuBarAppPickerForFolder:f anchoredTo:sender];
        return;
    }
    [self addItemsViaPanelToFolderID:sender.identifier];
}

- (void)showMenuBarAppPickerForFolder:(SDFolder *)folder anchoredTo:(NSView *)anchor {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Add to Folder"];
    NSMutableSet<NSString *> *seenBundleIDs = [NSMutableSet new];
    NSArray<SDMenuBarAppInfo *> *running = sd_menubar_running_items();
    for (SDMenuBarAppInfo *info in running) {
        if (!info.bundleID.length || [info.bundleID isEqual:@"local.signaldeck.app"]) continue;
        [seenBundleIDs addObject:info.bundleID];
        NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:info.name action:@selector(onPickMenuBarApp:) keyEquivalent:@""];
        mi.target = self;
        mi.representedObject = @{ @"folderID": folder.folderID, @"bundleID": info.bundleID, @"name": info.name, @"path": info.appPath ?: @"" };
        if (info.appPath.length) {
            NSImage *ic = sd_ui_icon_for_path(info.appPath, @"app");
            ic.size = NSMakeSize(16, 16);
            mi.image = ic;
        }
        BOOL already = NO;
        for (SDFolderItem *it in folder.items) {
            if ([it.bundleID isEqual:info.bundleID]) { already = YES; break; }
        }
        mi.state = already ? NSControlStateValueOn : NSControlStateValueOff;
        [menu addItem:mi];
    }
    // Keep already-added items toggleable even when hidden by MBAssessmentModeAssertion or not currently running.
    for (SDFolderItem *it in folder.items) {
        if (!it.bundleID.length || [seenBundleIDs containsObject:it.bundleID]) continue;
        [seenBundleIDs addObject:it.bundleID];
        NSString *display = sd_folder_display_name(it.name);
        NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:display action:@selector(onPickMenuBarApp:) keyEquivalent:@""];
        mi.target = self;
        mi.representedObject = @{ @"folderID": folder.folderID, @"bundleID": it.bundleID, @"name": display, @"path": it.path ?: @"" };
        if (it.path.length) {
            NSImage *ic = sd_ui_icon_for_path(it.path, @"app");
            ic.size = NSMakeSize(16, 16);
            mi.image = ic;
        }
        mi.state = NSControlStateValueOn;
        [menu addItem:mi];
    }
    if (!menu.numberOfItems) {
        NSMenuItem *empty = [[NSMenuItem alloc] initWithTitle:(AXIsProcessTrusted() ? @"No menu bar apps detected" : @"Grant Accessibility to list menu bar apps") action:nil keyEquivalent:@""];
        empty.enabled = NO;
        [menu addItem:empty];
    }
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *browse = [[NSMenuItem alloc] initWithTitle:@"Choose App or File…" action:@selector(onPickBrowseFiles:) keyEquivalent:@""];
    browse.target = self;
    browse.representedObject = folder.folderID;
    [menu addItem:browse];
    if (anchor && anchor.window) {
        NSPoint loc = (anchor == self.popup.contentView) ? NSMakePoint(NSWidth(anchor.bounds) - 24, NSHeight(anchor.bounds) - 32)
                                                         : NSMakePoint(0, NSHeight(anchor.bounds));
        [menu popUpMenuPositioningItem:nil atLocation:loc inView:anchor];
    } else {
        [menu popUpMenuPositioningItem:nil atLocation:NSEvent.mouseLocation inView:nil];
    }
}

- (void)onPickMenuBarApp:(NSMenuItem *)sender {
    NSDictionary *d = sender.representedObject;
    SDFolder *f = [self.store folderWithID:d[@"folderID"]];
    if (!f) return;
    NSString *bid = d[@"bundleID"], *path = d[@"path"], *name = d[@"name"];
    BOOL removed = NO;
    for (SDFolderItem *it in f.items.copy) {
        if ([it.bundleID isEqual:bid]) { [f.items removeObject:it]; removed = YES; }
    }
    if (!removed) {
        [f addItem:[[SDFolderItem alloc] initWithPath:path bundleID:bid name:name]];
    }
    [self.store save];
    [self regenerateHelper:f];
    [self syncAll];
    if (self.popup.visible && [self.activeFolderID isEqual:f.folderID]) [self renderPopup];
}

- (void)onPickBrowseFiles:(NSMenuItem *)sender {
    [self addItemsViaPanelToFolderID:sender.representedObject];
}

- (void)onManagerOpen:(NSButton *)sender {
    SDFolder *f = [self.store folderWithID:sender.identifier];
    if (!f) return;
    if (f.surface == SDFolderSurfaceMenuBar) {
        NSStatusItem *si = self.statusItems[f.folderID];
        NSRect anchor = (si && si.button.window) ? si.button.window.frame : NSZeroRect;
        [self openPopupForFolderID:f.folderID anchorRect:anchor fromDock:NO];
    } else {
        NSURL *url = sd_dock_folder_find_bundle(f.folderID, [SDFolderStore defaultHelpersDirectory]);
        if (url && [NSFileManager.defaultManager fileExistsAtPath:url.path]) {
            [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[url]];
        }
    }
}

- (void)onManagerDelete:(NSButton *)sender {
    [self confirmAndDeleteFolderID:sender.identifier];
}

@end

static SDFoldersCoordinator *coord(void) {
    if (!g_coord) g_coord = [SDFoldersCoordinator new];
    return g_coord;
}

void sd_folders_start(void) { [coord() start]; }
void sd_folders_shutdown(void) { [g_coord shutdown]; g_coord = nil; }
void sd_folders_open_manager(void) { [coord() openManagerOrTab]; }
void sd_folders_set_open_handler(void (^handler)(void)) { coord().openHandler = handler; }
NSView *sd_folders_embedded_view(NSRect frame) { return [coord() embeddedManagerViewWithFrame:frame]; }
void sd_folders_reload_embedded(void) { [coord() reloadManager]; }
BOOL sd_folders_point_in_status_item(NSPoint screenPoint) {
    if (!g_coord) return NO;
    for (NSStatusItem *si in g_coord.statusItems.allValues) {
        if (si.button.window && NSPointInRect(screenPoint, si.button.window.frame)) return YES;
    }
    return NO;
}
void sd_folders_open_popup(NSString *folderID, NSRect anchorRect, BOOL fromDock) {
    [coord() openPopupForFolderID:folderID anchorRect:anchorRect fromDock:fromDock];
}
