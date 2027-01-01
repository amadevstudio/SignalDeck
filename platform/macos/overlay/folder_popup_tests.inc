#import "folders_panel_internal.h"
@interface SDFoldersCoordinator (Tested)
- (void)refreshPopupIcons;
- (void)captureAndCollapseAfterActionForBundle:(NSString *)bid collapse:(BOOL)collapse;
@end
// Captures nothing: the test answers.
@interface SDTestIconSource : SDMenuBarIconSource
@property(nonatomic) NSUInteger requests;
@property(nonatomic,copy) NSSet *requestedIDs;
@property(nonatomic,copy) void (^reply)(NSDictionary *,NSDictionary *);
@end
@implementation SDTestIconSource
- (void)capture:(NSSet *)ids badges:(BOOL)badges done:(void (^)(SDIcons *,SDBadges *))done {
    (void)badges;
    assert(ids.count);
    self.requestedIDs=ids;
    self.requests++;
    self.reply=done;
}
- (void)watch:(NSSet *)ids changed:(void (^)(NSString *))changed { (void)ids; (void)changed; }
@end
@interface SDTestRunningApps : SDRunningApps
@property(nonatomic,copy) NSSet<NSString *> *simulated;
@end
@implementation SDTestRunningApps
- (NSSet<NSString *> *)bundleIDs { return self.simulated ?: [NSSet set]; }
- (NSSet<NSString *> *)paths { return [NSSet set]; }
@end
@interface SDTestFolders : SDFoldersCoordinator
@property(nonatomic) NSUInteger clicks;
@property(nonatomic,strong) SDTestIconSource *source;
@property(nonatomic,strong) SDTestRunningApps *running;
@end
@implementation SDTestFolders
- (instancetype)init {
    if ((self = [super init])) {
        _source = [SDTestIconSource new];
        self.icons = [[SDLiveIcons alloc] initWithHost:self source:_source];
        _running = [SDTestRunningApps new];
        _running.simulated = [NSSet setWithObjects:@"local.fixture", @"local.second", nil];
        _running.observer = self;
        self.runningApps = _running;
    }
    return self;
}
- (BOOL)showServiceMenu:(NSButton *)tile {
    assert([tile.accessibilityLabel isEqual:@"App"]);
    self.clicks++;
    return YES;
}
@end
static void liveIconChecks(void) {
    SDTestFolders *c=[SDTestFolders new];
    SDFolder *f=[c.store createFolderNamed:@"Sample" surface:SDFolderSurfaceMenuBar];
    NSString *bid=@"local.fixture";
    NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *res=[path stringByAppendingPathComponent:@"Contents/Resources"];
    assert([NSFileManager.defaultManager createDirectoryAtPath:res withIntermediateDirectories:YES attributes:nil error:nil]);
    NSImage *glyph=[NSImage imageWithSystemSymbolName:@"circle.fill" accessibilityDescription:nil];
    assert([glyph.TIFFRepresentation writeToFile:[res stringByAppendingPathComponent:@"TrayIconTemplate.png"] atomically:YES]);
    [f addItem:[[SDFolderItem alloc] initWithPath:path bundleID:bid name:@"App"]];
    assert([[c previewIconsForFolder:f][bid] isTemplate]); // the app's own template before the first capture
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    assert(![c.icons hasCaptured:[NSSet setWithObject:bid]]); // A fallback must never suppress real capture.
    NSStatusItem *item=[NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    item.visible=NO;
    NSMutableDictionary *items=[c valueForKey:@"statusItems"];
    items[f.folderID]=item;
    for (int i=0;i<30;i++) [c.icons changed:bid];
    [c.icons changed:@"other"];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.65]];
    assert(c.source.requests==1 && [c.source.requestedIDs containsObject:bid] && !c.popup.visible);
    [c.icons changed:bid];
    [c.icons changed:bid];
    c.source.reply(@{bid:glyph},@{});
    assert([c previewIconsForFolder:f][bid]==glyph);
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.65]];
    assert(c.source.requests==2);
    NSData *before=item.button.image.TIFFRepresentation;
    assert(before.length && item.button.image.size.width==20);
    c.source.reply(@{},@{});
    assert([c previewIconsForFolder:f][bid]==glyph);
    f.useLiveIcons=NO;
    assert(![c previewIconsForFolder:f].count);
    [c.icons changed:bid];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.65]];
    assert(c.source.requests==2);
    f.useLiveIcons=YES;
    NSView *drop=[NSClassFromString(@"SDFolderStatusDropView") new];
    assert(drop.trackingAreas.count && [drop respondsToSelector:NSSelectorFromString(@"setOnEnter:")]);
    [drop setValue:[^{ [c.icons changed:bid]; } copy] forKey:@"onEnter"];
    [drop mouseEntered:[NSEvent enterExitEventWithType:NSEventTypeMouseEntered location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:1 trackingNumber:1 userData:NULL]];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.65]];
    assert(c.source.requests==3);
    NSImage *next=[NSImage imageWithSystemSymbolName:@"star.fill" accessibilityDescription:nil];
    c.source.reply(@{bid:next},@{});
    NSData *after=item.button.image.TIFFRepresentation;
    assert(!c.popup.visible && after.length && ![before isEqual:after]);

    // Real hardware hover regression checks:
    // 1. Adding drop view (whose hitTest: returns nil) must attach a tracking area directly
    //    to the hit-testable superview (si.button) and remove it cleanly on detach.
    NSUInteger btnAreasBefore = item.button.trackingAreas.count;
    [item.button addSubview:drop];
    BOOL attachedToButton = NO;
    for (NSTrackingArea *ta in item.button.trackingAreas) {
        if (ta.owner == drop) { attachedToButton = YES; break; }
    }
    assert(attachedToButton);
    [drop removeFromSuperview];
    assert(item.button.trackingAreas.count == btnAreasBefore);

    // 2. Pure menu-bar-strip hover helper (for inactive accessory apps on macOS 27):
    NSArray<NSValue *> *screens = @[[NSValue valueWithRect:NSMakeRect(0, 0, 1440, 900)]];
    NSDictionary<NSString *, NSValue *> *frames = @{ f.folderID: [NSValue valueWithRect:NSMakeRect(1100, 876, 28, 24)] };
    assert([sd_folder_hovered_status_id(NSMakePoint(1110, 888), frames, screens) isEqual:f.folderID]);
    assert(sd_folder_hovered_status_id(NSMakePoint(1050, 888), frames, screens) == nil);
    assert(sd_folder_hovered_status_id(NSMakePoint(1110, 500), frames, screens) == nil);

    // A user-triggered reveal lasts only 500 ms after leaving the clock.
    // Start the batch early enough to leave room for the 120 ms stability check.
    f.hideOriginals=YES;
    [c originalsRevealed:nil];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.22]];
    assert(c.source.requests==4 && !c.popup.visible);
    c.source.reply(@{bid:glyph},@{});
    assert([c previewIconsForFolder:f][bid]==glyph);
    // A single reveal must not query unrelated hidden apps. Duplicate and
    // adjacent reveals share a batch, with no follow-up timer.
    NSString *other=@"local.second";
    [f addItem:[[SDFolderItem alloc] initWithPath:@"/second.app" bundleID:other name:@"Second"]];
    NSNotification *one=[NSNotification notificationWithName:SDMenuBarItemsRevealed object:bid];
    NSNotification *two=[NSNotification notificationWithName:one.name object:other];
    [c originalsRevealed:two];
    [c originalsRevealed:two];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.22]];
    assert(c.source.requests==5 && [c.source.requestedIDs isEqual:[NSSet setWithObject:other]]);
    [c originalsRevealed:one];
    [c originalsRevealed:two];
    c.source.reply(@{},@{});
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.22]];
    assert(c.source.requests==6 && c.source.requestedIDs.count==2);
    c.source.reply(@{},@{});
    [c originalsRevealed:[NSNotification notificationWithName:one.name object:@"local.unrelated"]];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.45]];
    assert(c.source.requests==6 && !c.popup.visible);
    [NSStatusBar.systemStatusBar removeStatusItem:item];
}
static void folderChecks(void) {
    liveIconChecks();
    SDTestFolders *c=[SDTestFolders new];
    SDFolder *f=[c.store createFolderNamed:@"Sample" surface:SDFolderSurfaceBoth];
    [f addItem:[[SDFolderItem alloc] initWithPath:@"/fixture.app" bundleID:@"local.fixture" name:@"App"]];
    void (^late)(NSDictionary *,NSDictionary *)=nil;
    for (int i=0;i<3;i++) {
        [c openPopupForFolderID:f.folderID anchorRect:NSZeroRect fromDock:i==1];
        NSView *container = c.popup.contentView;
        assert(!c.popup.hidesOnDeactivate);
        assert(c.popup.hasShadow);
        NSView *v = container;
        if (@available(macOS 26.0, *)) {
            assert([v isKindOfClass:NSGlassEffectView.class]);
            NSGlassEffectView *g = (id)v;
            assert(g.cornerRadius == 20);
            assert(g.wantsLayer && g.layer.masksToBounds && g.layer.cornerRadius == 20);
            assert([g.layer.cornerCurve isEqual:kCACornerCurveContinuous]);
            v = g.contentView;
        } else {
            NSVisualEffectView *ev = (id)v;
            assert(ev.maskImage && ev.maskImage.capInsets.left > 0);
            assert(ev.material == NSVisualEffectMaterialMenu && ev.layer.cornerRadius == 13);
        }
        NSButton *tile=nil;
        for(NSView *cell in v.subviews) for(NSView *child in cell.subviews)
            if([child isKindOfClass:NSClassFromString(@"SDFolderTileButton")]) tile=(id)child;
        assert(tile && tile.menu);
        assert(fabs(NSMidX(tile.superview.frame)-NSMidX(v.bounds))<1);
        assert([c respondsToSelector:NSSelectorFromString(@"refreshPopupIcons")]);
        assert([tile respondsToSelector:NSSelectorFromString(@"serviceMenuAction")]);
        if(i!=1){
            [tile rightMouseDown:[NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:c.popup.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1]];
            NSEvent *e=[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSZeroPoint modifierFlags:NSEventModifierFlagControl timestamp:0 windowNumber:c.popup.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
            [tile mouseDown:e];
        } else assert(![tile valueForKey:@"serviceMenuAction"]);
        if (i!=1) {
            assert(![c respondsToSelector:NSSelectorFromString(@"iconTimer")]);
            assert(c.source.reply);
            NSImage *image=[NSImage imageWithSize:NSMakeSize(16,16) flipped:NO drawingHandler:^BOOL(NSRect r){return YES;}];
            c.source.reply(@{@"local.fixture":image},@{@"App":@"7"});
            assert(tile.imageScaling == NSImageScaleNone);
            assert(tile.image.size.width == 22 && tile.image.size.height == 22 && [[[tile valueForKey:@"badge"] valueForKey:@"text"] isEqual:@"7"]);
            NSImage *firstTile = tile.image;
            if (late) { late(@{},@{}); assert(tile.image == firstTile); }
            [c refreshPopupIcons];
            c.source.reply(@{},@{});
            assert(tile.image.size.width == 22 && [[tile valueForKey:@"badge"] isHidden]);
            [c refreshPopupIcons];
            late=c.source.reply;
            assert(c.popup.contentView == container && tile.window == c.popup);
        }
        [c closePopup];
        assert(![c respondsToSelector:NSSelectorFromString(@"iconTimer")]);
    }
    assert(c.clicks==4);
    __block BOOL removed=NO;
    id drag=[NSClassFromString(@"SDFolderTileButton") new];
    [drag setValue:[^(id sender,NSPoint pt){removed=YES;} copy] forKey:@"dragOutAction"];
    [drag draggingSession:(id)drag endedAtPoint:NSMakePoint(100,100) operation:NSDragOperationNone];
    assert(!removed);
    [drag draggingSession:(id)drag endedAtPoint:NSMakePoint(100,100) operation:NSDragOperationDelete];
    assert(removed);
    extern NSUInteger sd_folder_reorder_target_index(NSPoint point, NSArray<NSValue *> *cellRects);
    NSArray<NSValue *> *slots = @[
        [NSValue valueWithRect:NSMakeRect(0, 100, 90, 90)],
        [NSValue valueWithRect:NSMakeRect(100, 100, 90, 90)],
        [NSValue valueWithRect:NSMakeRect(200, 100, 90, 90)],
    ];
    assert(sd_folder_reorder_target_index(NSMakePoint(45, 145), slots) == 0);
    assert(sd_folder_reorder_target_index(NSMakePoint(145, 145), slots) == 1);
    assert(sd_folder_reorder_target_index(NSMakePoint(295, 145), slots) == 2); // nearest gutter/right edge
    assert(sd_folder_reorder_target_index(NSMakePoint(10, 10), @[]) == NSNotFound);
    extern BOOL sd_folder_should_remove_after_drag(BOOL isDockTile, NSDragOperation operation, NSPoint screenPoint, NSRect popupFrame, BOOL droppedInDockStrip);
    extern BOOL sd_drag_pasteboard_is_from_finder(NSArray<NSString *> *types);
    NSRect popRect = NSMakeRect(100, 100, 200, 200);
    // Dock tile dropped onto Dock with Copy/Link moves out of folder.
    assert(sd_folder_should_remove_after_drag(YES, NSDragOperationCopy, NSMakePoint(200, 20), popRect, YES));
    assert(sd_folder_should_remove_after_drag(YES, NSDragOperationLink, NSMakePoint(200, 20), popRect, YES));
    // Dock tile dropped onto Desktop/Finder (outside Dock strip) copies, keeping item in folder.
    assert(!sd_folder_should_remove_after_drag(YES, NSDragOperationCopy, NSMakePoint(500, 500), popRect, NO));
    assert(!sd_folder_should_remove_after_drag(YES, NSDragOperationLink, NSMakePoint(500, 500), popRect, NO));
    // Cancelled drag stays in folder even over Dock.
    assert(!sd_folder_should_remove_after_drag(YES, NSDragOperationNone, NSMakePoint(200, 20), popRect, YES));
    // Inside popup never removes.
    assert(!sd_folder_should_remove_after_drag(YES, NSDragOperationCopy, NSMakePoint(150, 150), popRect, YES));
    // Menu bar tile dropped over Dock with Copy stays in folder.
    assert(!sd_folder_should_remove_after_drag(NO, NSDragOperationCopy, NSMakePoint(200, 20), popRect, YES));
    // Explicit Trash Delete outside popup always removes.
    assert(sd_folder_should_remove_after_drag(YES, NSDragOperationDelete, NSMakePoint(500, 500), popRect, NO));
    // Menu bar tile drag-out onto menu bar strip removes (restores app to menu bar),
    // while transfer onto another folder (Move), Esc cancel, or stray desktop drop stays safe.
    extern BOOL sd_folder_should_remove_after_drag_ex(BOOL isDockTile, NSDragOperation operation, NSPoint screenPoint, NSRect popupFrame, BOOL droppedInDockStrip, BOOL droppedInMenuBarStrip, BOOL cancelledWithEscape);
    assert(sd_folder_should_remove_after_drag_ex(NO, NSDragOperationNone, NSMakePoint(900, 888), popRect, NO, YES, NO));
    assert(!sd_folder_should_remove_after_drag_ex(NO, NSDragOperationMove, NSMakePoint(900, 888), popRect, NO, YES, NO));
    assert(!sd_folder_should_remove_after_drag_ex(NO, NSDragOperationNone, NSMakePoint(900, 888), popRect, NO, YES, YES));
    assert(!sd_folder_should_remove_after_drag_ex(NO, NSDragOperationNone, NSMakePoint(500, 500), popRect, NO, NO, NO));
    assert(!sd_folder_should_remove_after_drag_ex(NO, NSDragOperationNone, NSMakePoint(150, 150), popRect, NO, YES, NO));
    assert(!sd_folder_should_remove_after_drag_ex(YES, NSDragOperationNone, NSMakePoint(900, 888), popRect, NO, YES, NO));
    assert(sd_drag_pasteboard_is_from_finder(@[@"public.file-url", @"com.apple.finder.noderef"]));
    assert(!sd_drag_pasteboard_is_from_finder(@[@"public.file-url"]));
    // Menu bar folders must only display currently running apps (popup + status bar icon),
    // while Dock folders continue displaying all configured apps regardless of running state.
    SDTestFolders *rf = [SDTestFolders new];
    rf.icons.after = ^(NSTimeInterval delay, dispatch_block_t block) { (void)delay; (void)block; }; // no background captures
    rf.running.simulated = [NSSet setWithObject:@"local.running"];
    SDFolder *mb = [rf.store createFolderNamed:@"AI" surface:SDFolderSurfaceMenuBar];
    [mb addItem:[[SDFolderItem alloc] initWithPath:@"/Applications/Stopped.app" bundleID:@"local.stopped" name:@"Stopped"]];
    [mb addItem:[[SDFolderItem alloc] initWithPath:@"/Applications/Running.app" bundleID:@"local.running" name:@"Running"]];
    NSImage *runImg = [NSImage imageWithSystemSymbolName:@"circle.fill" accessibilityDescription:nil];
    NSImage *stopImg = [NSImage imageWithSystemSymbolName:@"xmark.circle" accessibilityDescription:nil];
    [rf.icons accept:@{ @"local.running": runImg, @"local.stopped": stopImg } badges:nil];

    NSDictionary *prev = [rf previewIconsForFolder:mb];
    assert(prev[@"local.running"] == runImg && prev[@"local.stopped"] == nil);

    [rf syncMenuBarItems];
    NSMutableDictionary *stItems = [rf valueForKey:@"statusItems"];
    assert(stItems[mb.folderID] != nil);

    [rf openPopupForFolderID:mb.folderID anchorRect:NSZeroRect fromDock:NO];
    NSView *mbRoot = rf.popup.contentView;
    if (@available(macOS 26.0, *)) mbRoot = [(NSGlassEffectView *)mbRoot contentView];
    NSMutableArray<NSString *> *shownBids = [NSMutableArray new];
    for (NSView *cell in mbRoot.subviews) {
        for (NSView *child in cell.subviews) {
            if ([child isKindOfClass:NSClassFromString(@"SDFolderTileButton")]) {
                [shownBids addObject:[child valueForKey:@"itemBundleID"] ?: @""];
            }
        }
    }
    assert(shownBids.count == 1 && [shownBids[0] isEqual:@"local.running"]);
    [rf closePopup];

    // When zero apps in a menu bar folder are running, remove its status item and show empty running hint if opened manually.
    rf.running.simulated = [NSSet set];
    [rf syncMenuBarItems];
    assert(stItems[mb.folderID] == nil);
    [rf openPopupForFolderID:mb.folderID anchorRect:NSZeroRect fromDock:NO];
    NSView *emptyRoot = rf.popup.contentView;
    if (@available(macOS 26.0, *)) emptyRoot = [(NSGlassEffectView *)emptyRoot contentView];
    BOOL foundEmptyHint = NO;
    NSUInteger emptyTiles = 0;
    for (NSView *sub in emptyRoot.subviews) {
        if ([sub isKindOfClass:NSTextField.class] && [((NSTextField *)sub).stringValue containsString:@"No running"]) {
            foundEmptyHint = YES;
        }
        for (NSView *child in sub.subviews) {
            if ([child isKindOfClass:NSClassFromString(@"SDFolderTileButton")]) emptyTiles++;
        }
    }
    assert(emptyTiles == 0 && foundEmptyHint);
    [rf closePopup];

    // Surface=Both: menu bar popup filters to running apps, Dock popup keeps all apps.
    rf.running.simulated = [NSSet setWithObject:@"local.running"];
    SDFolder *both = [rf.store createFolderNamed:@"Hybrid" surface:SDFolderSurfaceBoth];
    [both addItem:[[SDFolderItem alloc] initWithPath:@"/Applications/Stopped.app" bundleID:@"local.stopped" name:@"Stopped"]];
    [both addItem:[[SDFolderItem alloc] initWithPath:@"/Applications/Running.app" bundleID:@"local.running" name:@"Running"]];
    [rf openPopupForFolderID:both.folderID anchorRect:NSZeroRect fromDock:NO];
    NSView *bBarRoot = rf.popup.contentView;
    if (@available(macOS 26.0, *)) bBarRoot = [(NSGlassEffectView *)bBarRoot contentView];
    NSUInteger barCount = 0;
    for (NSView *cell in bBarRoot.subviews) for (NSView *child in cell.subviews)
        if ([child isKindOfClass:NSClassFromString(@"SDFolderTileButton")]) barCount++;
    assert(barCount == 1);
    [rf closePopup];

    [rf openPopupForFolderID:both.folderID anchorRect:NSZeroRect fromDock:YES];
    NSView *bDockRoot = rf.popup.contentView;
    if (@available(macOS 26.0, *)) bDockRoot = [(NSGlassEffectView *)bDockRoot contentView];
    NSUInteger dockCount = 0;
    for (NSView *cell in bDockRoot.subviews) for (NSView *child in cell.subviews)
        if ([child isKindOfClass:NSClassFromString(@"SDFolderTileButton")]) dockCount++;
    assert(dockCount == 2);
    [rf closePopup];

    // Regression: LSUIElement (menu-bar-only) apps like macshot never fire NSWorkspace
    // didLaunch/didTerminate notifications; KVO on NSWorkspace.runningApplications must
    // remove the empty folder status item, close its open popup, and restore it on relaunch.
    NSRunningApplication *sampleApp = nil;
    for (NSRunningApplication *a in NSWorkspace.sharedWorkspace.runningApplications) {
        if (a.bundleIdentifier.length && a.processIdentifier > 0) { sampleApp = a; break; }
    }
    assert(sampleApp != nil);
    NSString *sampleBid = sampleApp.bundleIdentifier;
    NSString *samplePath = sampleApp.bundleURL.path ?: @"/Applications/LSUISample.app";
    SDFolder *lsui = [rf.store createFolderNamed:@"Base" surface:SDFolderSurfaceMenuBar];
    [lsui addItem:[[SDFolderItem alloc] initWithPath:samplePath bundleID:sampleBid name:@"LSUI"]];
    rf.running.simulated = [NSSet setWithObject:sampleBid];
    [rf syncMenuBarItems];
    assert(stItems[lsui.folderID] != nil);
    [rf openPopupForFolderID:lsui.folderID anchorRect:NSZeroRect fromDock:NO];
    assert(rf.popup.visible);
    rf.running.simulated = [NSSet set];
    [rf.running listChanged:@{
        NSKeyValueChangeKindKey: @(NSKeyValueChangeRemoval),
        NSKeyValueChangeOldKey: @[sampleApp],
    }];
    assert(stItems[lsui.folderID] == nil);
    assert(!rf.popup.visible);

    // Relaunch via KVO insertion brings the status item back immediately.
    rf.running.simulated = [NSSet setWithObject:sampleBid];
    [rf.running listChanged:@{
        NSKeyValueChangeKindKey: @(NSKeyValueChangeInsertion),
        NSKeyValueChangeNewKey: @[sampleApp],
    }];
    assert(stItems[lsui.folderID] != nil);

    // Regression: after a native menu closes (e.g., Pause toggled Flow), recapture the live icon
    // before re-collapsing so state/dimming changes propagate immediately to the folder button.
    NSUInteger reqBefore = rf.source.requests;
    rf.source.reply = nil;
    NSImage *dimGlyph = [NSImage imageWithSystemSymbolName:@"pause.circle" accessibilityDescription:nil];
    [rf captureAndCollapseAfterActionForBundle:sampleBid collapse:NO];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.20]];
    assert(rf.source.requests == reqBefore + 1 && [rf.source.requestedIDs containsObject:sampleBid] && rf.source.reply != nil);
    rf.source.reply(@{ sampleBid: dimGlyph }, @{});
    assert([rf.icons iconForBundle:sampleBid appPath:nil] == dimGlyph);

    for (NSStatusItem *si in stItems.allValues.copy) [NSStatusBar.systemStatusBar removeStatusItem:si];
    [stItems removeAllObjects];
}
