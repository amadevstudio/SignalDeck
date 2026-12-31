#import "menubar_folders_internal.h"
#import <ApplicationServices/ApplicationServices.h>
#include <assert.h>

@interface SDTestStatusTarget : NSObject
@property(nonatomic) BOOL clicked;
- (void)ping:(id)sender;
@end
@implementation SDTestStatusTarget
- (void)ping:(id)sender { (void)sender; self.clicked = YES; }
@end

static int g_fakeShowCount = 0;
static int g_fakePollCount = 0;
static int g_fakeCancelCount = 0;
static int g_fakeInvokeCount = 0;
static int g_fakeCollapseCount = 0;
static BOOL g_fakePopoverOnly = NO;
static BOOL g_fakeCollapsed = YES;
static BOOL g_fakeMenuTriggered = NO;
static NSString *g_fakeRevealedBundle = nil;
static NSArray *g_fakeInvokedPath = nil;

static void resetFakeServicePort(BOOL popoverOnly) {
    g_fakeShowCount = 0;
    g_fakePollCount = 0;
    g_fakeCancelCount = 0;
    g_fakeInvokeCount = 0;
    g_fakeCollapseCount = 0;
    g_fakePopoverOnly = popoverOnly;
    g_fakeCollapsed = YES;
    g_fakeMenuTriggered = NO;
    g_fakeRevealedBundle = nil;
    g_fakeInvokedPath = nil;
}

static BOOL fakeOwnsProcess(NSString *bid, pid_t pid) {
    return ([bid isEqual:@"com.test.dot"] && pid == 4242) ||
           ([bid isEqual:@"com.test.popover"] && pid == 4243);
}
static pid_t fakeDefaultPID(NSString *bid) {
    if ([bid isEqual:@"com.test.dot"]) return 4242;
    if ([bid isEqual:@"com.test.popover"]) return 4243;
    return 0;
}
static id fakeStatusItem(NSString *bid, pid_t preferredPID, pid_t *outPID) {
    pid_t pid = preferredPID > 0 ? preferredPID : fakeDefaultPID(bid);
    if (!fakeOwnsProcess(bid, pid)) return nil;
    if (outPID) *outPID = pid;
    return @"fake-status-element";
}
static BOOL fakeShowMenu(NSString *bid, pid_t pid) {
    (void)bid; (void)pid;
    assert(!NSThread.isMainThread);
    g_fakeShowCount++;
    g_fakeMenuTriggered = YES;
    return YES;
}
static id fakeStaticMenu(id statusElement) {
    (void)statusElement;
    return nil; // Dynamic menu: empty until opened.
}
static id fakeTrackingMenu(pid_t pid) {
    (void)pid;
    assert(!NSThread.isMainThread);
    if (!g_fakeMenuTriggered) return nil;
    g_fakePollCount++;
    if (g_fakePopoverOnly) return nil;
    // Simulate a dynamic app menu appearing after ~50ms (3rd poll).
    return g_fakePollCount >= 3 ? @"fake-live-menu" : nil;
}
static BOOL fakeHasPopupWindow(pid_t pid) {
    (void)pid;
    if (!g_fakeMenuTriggered) return NO;
    if (g_fakePopoverOnly) {
        g_fakePollCount++;
        return g_fakePollCount >= 2;
    }
    return g_fakePollCount >= 3;
}
static NSArray<SDServiceMenuItemSnapshot *> *fakeSnapshotMenu(id menuRoot) {
    if (![menuRoot isEqual:@"fake-live-menu"]) return @[];
    SDServiceMenuItemSnapshot *open = [SDServiceMenuItemSnapshot new];
    open.title = @"Open in ChatGPT";
    open.enabled = YES;
    open.path = @[@[@0, @"Open in ChatGPT"]];

    SDServiceMenuItemSnapshot *dark = [SDServiceMenuItemSnapshot new];
    dark.title = @"Dark";
    dark.enabled = YES;
    dark.checked = YES;
    dark.path = @[@[@1, @"Appearance"], @[@0, @"Dark"]];

    SDServiceMenuItemSnapshot *app = [SDServiceMenuItemSnapshot new];
    app.title = @"Appearance";
    app.enabled = YES;
    app.children = @[dark];

    SDServiceMenuItemSnapshot *rem = [SDServiceMenuItemSnapshot new];
    rem.title = @"Remove";
    rem.enabled = YES;
    rem.separatorBefore = YES;
    rem.path = @[@[@3, @"Remove"]];
    return @[open, app, rem];
}
static BOOL fakeHasLiveChildren(id menuRoot) {
    (void)menuRoot;
    return NO; // Simulate closed native menu after click 1.
}
static BOOL fakeInvokePath(id menuRoot, NSArray *path) {
    assert(!NSThread.isMainThread);
    if (![menuRoot isEqual:@"fake-live-menu"]) return NO;
    g_fakeInvokeCount++;
    g_fakeInvokedPath = [path copy];
    return YES;
}
static void fakeCancelMenu(id menuRoot, pid_t pid) {
    (void)menuRoot; (void)pid;
    g_fakeCancelCount++;
}
static BOOL fakeIsCollapsed(void) { return g_fakeCollapsed; }
static void fakeRevealOnly(NSString *bid) { g_fakeRevealedBundle = [bid copy]; }
static void fakeCollapse(void) { g_fakeCollapseCount++; }

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];

        assert(sd_service_menu(@"",nil)==nil);
        SDServiceMenuCache *cache=[SDServiceMenuCache new];
        NSMenu *source=[NSMenu new];
        [source addItemWithTitle:@"First" action:NULL keyEquivalent:@""];
        [cache store:source bundle:@"test" pid:123];
        assert([[cache menuFor:@"test" pid:123].itemArray.firstObject.title isEqual:@"First"]);
        assert(![cache menuFor:@"other" pid:123]);
        NSMenu *second=[NSMenu new];
        [cache store:second bundle:@"test" pid:124];
        [cache keepBundles:[NSSet setWithObject:@"test"]];
        assert([cache menuFor:@"test" pid:123]==source);
        assert([cache menuFor:@"test" pid:124]==second);
        [cache store:nil bundle:@"test" pid:124];
        assert(![cache menuFor:@"test" pid:124]);
        assert([cache menuFor:@"test" pid:123]==source);
        [cache keepBundles:[NSSet set]];
        // An expired tile must never fall back to another instance.
        assert(!sd_menubar_open_item(NSBundle.mainBundle.bundleIdentifier ?: @"", INT_MAX));
        assert(![cache menuFor:@"test" pid:123]);
        [cache store:source bundle:@"test" pid:123];
        [cache keepBundles:[NSSet set]];
        assert(![cache menuFor:@"test" pid:123]);
        // Verify sd_status_tile_from_image: centered mono, edge-clipped rejection, blank, colored.
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGBitmapInfo bmi = (CGBitmapInfo)kCGImageAlphaPremultipliedLast;
        {
            // Centered white circle on black -> template glyph, not clipped, full opacity.
            CGContextRef c = CGBitmapContextCreate(NULL, 64, 48, 8, 256, cs, bmi);
            CGContextSetRGBFillColor(c, 0, 0, 0, 1); CGContextFillRect(c, CGRectMake(0, 0, 64, 48));
            CGContextSetRGBFillColor(c, 1, 1, 1, 1); CGContextFillEllipseInRect(c, CGRectMake(20, 12, 24, 24));
            CGImageRef img = CGBitmapContextCreateImage(c);
            BOOL clipped = YES;
            NSImage *tile = sd_status_tile_from_image(img, NSMakeSize(32, 24), &clipped);
            assert(tile && !clipped && tile.isTemplate);
            NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tile.TIFFRepresentation];
            double maxA = 0.0;
            for (NSInteger y = 0; y < rep.pixelsHigh; y += 4)
                for (NSInteger x = 0; x < rep.pixelsWide; x += 4)
                    maxA = MAX(maxA, [rep colorAtX:x y:y].alphaComponent);
            assert(maxA > 0.95);
            CGImageRelease(img); CGContextRelease(c);
        }
        {
            // Dimmed (appearsDisabled) grey circle on dark menu bar (e.g. Pause in Flow mode):
            // must preserve a crisp non-empty template shape AND visibly reduced opacity (not erased to 0 or boosted to 1.0).
            CGContextRef c = CGBitmapContextCreate(NULL, 64, 48, 8, 256, cs, bmi);
            CGContextSetRGBFillColor(c, 0.10, 0.10, 0.10, 1); CGContextFillRect(c, CGRectMake(0, 0, 64, 48));
            CGContextSetRGBFillColor(c, 0.38, 0.38, 0.38, 1); CGContextFillEllipseInRect(c, CGRectMake(20, 12, 24, 24));
            CGImageRef img = CGBitmapContextCreateImage(c);
            BOOL clipped = YES;
            NSImage *tile = sd_status_tile_from_image(img, NSMakeSize(32, 24), &clipped);
            assert(tile && !clipped && tile.isTemplate);
            NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tile.TIFFRepresentation];
            double maxA = 0.0;
            NSUInteger solidCount = 0;
            for (NSInteger y = 0; y < rep.pixelsHigh; y += 4) {
                for (NSInteger x = 0; x < rep.pixelsWide; x += 4) {
                    double a = [rep colorAtX:x y:y].alphaComponent;
                    if (a > maxA) maxA = a;
                    if (a > 0.30) solidCount++;
                }
            }
            assert(solidCount > 200);
            assert(maxA >= 0.35 && maxA <= 0.72);
            CGImageRelease(img); CGContextRelease(c);
        }
        {
            // Blurred menu bar wallpaper gradient with no sharp icon strokes -> must be rejected as nil.
            CGContextRef c = CGBitmapContextCreate(NULL, 64, 48, 8, 256, cs, bmi);
            for (int y = 0; y < 48; y++) {
                for (int x = 0; x < 64; x++) {
                    double dx = (x - 32.0) / 32.0, dy = (y - 24.0) / 24.0;
                    double bump = MAX(0.0, 1.0 - (dx * dx + dy * dy));
                    double v = 0.12 + 0.22 * bump; // smooth gradient peak ~0.34, neighbor step < 0.02
                    CGContextSetRGBFillColor(c, v, v, v, 1);
                    CGContextFillRect(c, CGRectMake(x, y, 1, 1));
                }
            }
            CGImageRef img = CGBitmapContextCreateImage(c);
            BOOL clipped = YES;
            assert(!sd_status_tile_from_image(img, NSMakeSize(32, 24), &clipped) && !clipped);
            CGImageRelease(img); CGContextRelease(c);
        }
        {
            // White circle touching right edge (clipped ChatGPT regression) -> nil, clipped=YES.
            CGContextRef c = CGBitmapContextCreate(NULL, 64, 48, 8, 256, cs, bmi);
            CGContextSetRGBFillColor(c, 0, 0, 0, 1); CGContextFillRect(c, CGRectMake(0, 0, 64, 48));
            CGContextSetRGBFillColor(c, 1, 1, 1, 1); CGContextFillEllipseInRect(c, CGRectMake(48, 12, 24, 24));
            CGImageRef img = CGBitmapContextCreateImage(c);
            BOOL clipped = NO;
            NSImage *tile = sd_status_tile_from_image(img, NSMakeSize(32, 24), &clipped);
            assert(!tile && clipped);
            CGImageRelease(img); CGContextRelease(c);
        }
        {
            // Blank black capture -> nil, not clipped.
            CGContextRef c = CGBitmapContextCreate(NULL, 64, 48, 8, 256, cs, bmi);
            CGContextSetRGBFillColor(c, 0, 0, 0, 1); CGContextFillRect(c, CGRectMake(0, 0, 64, 48));
            CGImageRef img = CGBitmapContextCreateImage(c);
            BOOL clipped = YES;
            assert(!sd_status_tile_from_image(img, NSMakeSize(32, 24), &clipped) && !clipped);
            CGImageRelease(img); CGContextRelease(c);
        }
        {
            // Centered red circle on black -> non-template (preserves color).
            CGContextRef c = CGBitmapContextCreate(NULL, 64, 48, 8, 256, cs, bmi);
            CGContextSetRGBFillColor(c, 0, 0, 0, 1); CGContextFillRect(c, CGRectMake(0, 0, 64, 48));
            CGContextSetRGBFillColor(c, 1, 0, 0, 1); CGContextFillEllipseInRect(c, CGRectMake(20, 12, 24, 24));
            CGImageRef img = CGBitmapContextCreateImage(c);
            BOOL clipped = YES;
            NSImage *tile = sd_status_tile_from_image(img, NSMakeSize(32, 24), &clipped);
            assert(tile && !clipped && !tile.isTemplate);
            CGImageRelease(img); CGContextRelease(c);
        }
        CGColorSpaceRelease(cs);

        // Verify pure Command-drag helpers: threshold, hit-testing, and deferred drop.
        assert(!sd_cmd_drag_meets_threshold(CGPointMake(100, 12), CGPointMake(108, 12)));
        assert(sd_cmd_drag_meets_threshold(CGPointMake(100, 12), CGPointMake(112, 12)));
        NSDictionary *frames = @{
            @"ai": [NSValue valueWithRect:NSMakeRect(1000, 1042, 32, 30)],
            @"base": [NSValue valueWithRect:NSMakeRect(1040, 1042, 32, 30)],
        };
        assert([sd_folder_id_at_point(frames, NSMakePoint(1016, 1056)) isEqual:@"ai"]);
        assert([sd_folder_id_at_point(frames, NSMakePoint(997, 1056)) isEqual:@"ai"]); // within 4pt X tolerance
        assert(!sd_folder_id_at_point(frames, NSMakePoint(900, 1056)));

        __block NSString *droppedFID = nil;
        __block NSString *droppedBID = nil;
        SDCmdDragState *drag = [SDCmdDragState new];
        drag.onDrop = ^(NSString *fid, NSString *bid, NSString *name, NSString *path) {
            (void)name; (void)path;
            droppedFID = fid;
            droppedBID = bid;
        };
        // Case 1: AX resolves before mouseUp -> immediate drop.
        NSUInteger t1 = [drag beginAtPoint:CGPointMake(800, 12)];
        [drag resolveToken:t1 bundleID:@"com.example.one" name:@"One" path:@"/Applications/One.app"];
        assert([drag endAtPoint:CGPointMake(1016, 12) targetFolderID:@"ai"]);
        assert([droppedFID isEqual:@"ai"] && [droppedBID isEqual:@"com.example.one"]);

        // Case 2: mouseUp arrives BEFORE AX reply -> deferred drop fires when AX resolves!
        droppedFID = nil; droppedBID = nil;
        NSUInteger t2 = [drag beginAtPoint:CGPointMake(800, 12)];
        assert([drag endAtPoint:CGPointMake(1050, 12) targetFolderID:@"base"]);
        assert(!droppedFID);
        [drag resolveToken:t2 bundleID:@"com.example.two" name:@"Two" path:@"/Applications/Two.app"];
        assert([droppedFID isEqual:@"base"] && [droppedBID isEqual:@"com.example.two"]);

        // Case 3: Stale token ignored; short drag (< 12pt) rejected.
        droppedFID = nil; droppedBID = nil;
        NSUInteger t3 = [drag beginAtPoint:CGPointMake(800, 12)];
        assert(![drag endAtPoint:CGPointMake(805, 12) targetFolderID:@"ai"]);
        [drag resolveToken:t3 bundleID:@"com.example.stale" name:@"Stale" path:@""];
        assert(!droppedFID);

        // Pure allowed-list helpers for WillLaunch & LSUIElement/Helper apps.
        {
            NSSet *running = [NSSet setWithArray:@[@"com.apple.Finder", @"com.anthropic.claudefordesktop"]];
            NSSet *pending = [NSSet setWithArray:@[@"com.example.new-utility"]];
            NSSet *hidden = [NSSet setWithArray:@[@"com.anthropic.claudefordesktop"]];
            NSArray *allowed = sd_menubar_build_allowed_bundles(running, pending, hidden, @"local.signaldeck.app");
            NSSet *allowedSet = [NSSet setWithArray:allowed];
            assert([allowedSet containsObject:@"com.apple.Finder"]);
            assert([allowedSet containsObject:@"com.example.new-utility"]); // WillLaunch included before running
            assert(![allowedSet containsObject:@"com.anthropic.claudefordesktop"]); // hidden excluded
            assert([allowedSet containsObject:@"local.signaldeck.app"]);
            assert([allowedSet containsObject:@"com.apple.controlcenter"]);
            assert([allowedSet containsObject:@"com.apple.TextInputMenuAgent"]);
            assert([allowedSet containsObject:@"com.apple.MenuBarAgent"]);
            assert([allowedSet containsObject:@"com.apple.systemuiserver"]);
            assert([allowedSet containsObject:@"com.apple.notificationcenterui"]);

            // Pure helpers for Clock / Control Center hover workaround (temporarily lifts assertion so clicks work).
            NSArray<NSValue *> *screens = @[
                [NSValue valueWithRect:NSMakeRect(0, 0, 2560, 1072)],
                [NSValue valueWithRect:NSMakeRect(-720, -208, 720, 1280)],
            ];
            assert(sd_menubar_point_in_strip(NSMakePoint(2450, 1060), screens, 40)); // primary top bar
            assert(sd_menubar_point_in_strip(NSMakePoint(-100, 1060), screens, 40)); // secondary top bar
            assert(!sd_menubar_point_in_strip(NSMakePoint(1200, 500), screens, 40)); // mid primary
            assert(!sd_menubar_point_in_strip(NSMakePoint(-300, 500), screens, 40)); // mid secondary
            assert(!sd_menubar_point_in_strip(NSMakePoint(3000, 1060), screens, 40)); // off-screen
            assert(!sd_menubar_point_in_live_strip(NSMakePoint(-99999, -99999)));
            if (NSScreen.screens.count) {
                NSRect sf = NSScreen.screens.firstObject.frame;
                assert(sd_menubar_point_in_live_strip(NSMakePoint(NSMidX(sf), NSMaxY(sf) - 10)));
                assert(!sd_menubar_point_in_live_strip(NSMakePoint(NSMidX(sf), NSMidY(sf))));
            }
            assert(sd_menubar_is_system_trigger_id(@"com.apple.menuextra.clock"));
            assert(sd_menubar_is_system_trigger_id(@"com.apple.menuextra.controlcenter"));
            assert(!sd_menubar_is_system_trigger_id(@"com.apple.menuextra.wifi"));
            assert(!sd_menubar_is_system_trigger_id(@""));

            // Refresh triggers only for new non-hidden, non-allowed bundleIDs.
            assert(sd_menubar_needs_allowed_refresh([NSSet setWithObject:@"com.example.helper"], hidden, allowedSet));
            assert(!sd_menubar_needs_allowed_refresh([NSSet setWithObject:@"com.anthropic.claudefordesktop"], hidden, allowedSet));
            assert(!sd_menubar_needs_allowed_refresh([NSSet setWithObject:@"com.apple.Finder"], hidden, allowedSet));
            assert(!sd_menubar_needs_allowed_refresh([NSSet set], hidden, allowedSet));

            // Pure domain policy for folders vs standalone Live Activities toggle (zero I/O, no real assertion).
            NSSet *empty = [NSSet set];
            NSSet *one = [NSSet setWithObject:@"com.anthropic.claudefordesktop"];
            NSSet *two = [NSSet setWithArray:@[@"com.anthropic.claudefordesktop", @"anomaly.hex"]];

            // 1. No hiding folders, toggle off -> None, toggle enabled, Live Activities visible.
            SDMenuBarHideDecision *d1 = sd_menubar_decide_hiding(empty, NO, NO, nil);
            assert(d1.mode == SDMenuBarHideModeNone);
            assert(d1.assertionActive == NO);
            assert(d1.toggleEnabled == YES);
            assert(d1.liveActivitiesHidden == NO);
            assert(d1.effectiveHiddenIDs.count == 0);

            // 2. No hiding folders, Live Activities hidden -> LiveActivitiesOnly with empty hiddenIDs.
            SDMenuBarHideDecision *d2 = sd_menubar_decide_hiding(empty, NO, YES, nil);
            assert(d2.mode == SDMenuBarHideModeLiveActivitiesOnly);
            assert(d2.assertionActive == YES);
            assert(d2.toggleEnabled == YES);
            assert(d2.liveActivitiesHidden == YES);
            assert(d2.effectiveHiddenIDs.count == 0);

            // 3. Hiding folder enabled BEFORE warmIcons populates selected (450ms launch window) -> locked immediately.
            SDMenuBarHideDecision *d3 = sd_menubar_decide_hiding(empty, YES, NO, nil);
            assert(d3.mode == SDMenuBarHideModeFolders);
            assert(d3.toggleEnabled == NO);
            assert(d3.liveActivitiesHidden == YES);
            assert(d3.assertionActive == NO); // wait until folder bundles are supplied to activate

            // 4. Hiding folder with bundles -> Folders mode, toggle disabled.
            SDMenuBarHideDecision *d4 = sd_menubar_decide_hiding(two, YES, NO, nil);
            assert(d4.mode == SDMenuBarHideModeFolders);
            assert(d4.assertionActive == YES);
            assert(d4.toggleEnabled == NO);
            assert(d4.liveActivitiesHidden == YES);
            assert([d4.effectiveHiddenIDs isEqual:two]);

            // 5. Reveal-only on the sole hidden app: stays LiveActivitiesOnly if user hid LA, otherwise None.
            SDMenuBarHideDecision *d5 = sd_menubar_decide_hiding(one, YES, YES, @"com.anthropic.claudefordesktop");
            assert(d5.assertionActive == YES);
            assert(d5.effectiveHiddenIDs.count == 0);
            assert(d5.liveActivitiesHidden == YES);

            SDMenuBarHideDecision *d6 = sd_menubar_decide_hiding(one, YES, NO, @"com.anthropic.claudefordesktop");
            assert(d6.assertionActive == NO);
            assert(d6.effectiveHiddenIDs.count == 0);

            // 6. Reveal-only on one of two hidden apps -> keeps the other hidden.
            SDMenuBarHideDecision *d7 = sd_menubar_decide_hiding(two, YES, NO, @"com.anthropic.claudefordesktop");
            assert(d7.assertionActive == YES);
            assert([d7.effectiveHiddenIDs isEqual:[NSSet setWithObject:@"anomaly.hex"]]);

            // Pure reconcile plan for Native mode vs Compatibility mode:
            // Native mode with hidden folder bundles MUST apply native, MUST NOT restore native,
            // and MUST invalidate any leftover compatibility assertion unless Live Activities is hidden.
            SDMenuBarReconcilePlan pNativeFolders = sd_menubar_plan_reconcile(YES, YES, NO, YES);
            assert(pNativeFolders.applyNative && !pNativeFolders.restoreNative);
            assert(!pNativeFolders.activateAssertion && pNativeFolders.invalidateAssertion);
            assert(pNativeFolders.expectNativeFolded);

            SDMenuBarReconcilePlan pNativeBoth = sd_menubar_plan_reconcile(YES, YES, YES, YES);
            assert(pNativeBoth.applyNative && !pNativeBoth.restoreNative);
            assert(pNativeBoth.activateAssertion && !pNativeBoth.invalidateAssertion);
            assert(pNativeBoth.expectNativeFolded);

            SDMenuBarReconcilePlan pNativeEmpty = sd_menubar_plan_reconcile(YES, NO, NO, NO);
            assert(!pNativeEmpty.applyNative && pNativeEmpty.restoreNative);
            assert(!pNativeEmpty.activateAssertion && pNativeEmpty.invalidateAssertion);
            assert(!pNativeEmpty.expectNativeFolded);

            SDMenuBarReconcilePlan pCompatFolders = sd_menubar_plan_reconcile(NO, YES, NO, YES);
            assert(!pCompatFolders.applyNative && pCompatFolders.restoreNative);
            assert(pCompatFolders.activateAssertion && !pCompatFolders.invalidateAssertion);
            assert(!pCompatFolders.expectNativeFolded);

            // Native macOS 27 trackedApplications document parser & writer (zero I/O).
            NSArray *samplePlist = @[
                @{ @"bundle": @{ @"_0": @"com.anthropic.claudefordesktop" } },
                @{ @"isAllowed": (__bridge id)kCFBooleanTrue,
                   @"location": @{ @"bundle": @{ @"_0": @"com.anthropic.claudefordesktop" } },
                   @"menuItemLocations": @[ @{ @"bundle": @{ @"_0": @"com.anthropic.helper" } } ] },
                @{ @"bundle": @{ @"_0": @"com.openai.codex" } },
                @{ @"isAllowed": (__bridge id)kCFBooleanFalse },
            ];
            NSData *sampleData = [NSPropertyListSerialization dataWithPropertyList:samplePlist
                                                                            format:NSPropertyListBinaryFormat_v1_0
                                                                           options:0
                                                                             error:nil];
            assert(sampleData.length > 0);
            NSError *pErr = nil;
            NSDictionary *states = sd_tracked_apps_states(sampleData, &pErr);
            assert(states && !pErr);
            assert([states[@"com.anthropic.claudefordesktop"] boolValue] == YES);
            assert([states[@"com.openai.codex"] boolValue] == NO);
            assert([sd_tracked_apps_owner(sampleData, @"com.anthropic.helper", &pErr) isEqual:@"com.anthropic.claudefordesktop"]);
            assert(!sd_tracked_apps_owner(sampleData, @"com.unknown.app", &pErr));

            NSData *updated = sd_tracked_apps_setting_allowed(sampleData, @{ @"com.anthropic.claudefordesktop": @NO }, &pErr);
            assert(updated && !pErr);
            NSDictionary *updatedStates = sd_tracked_apps_states(updated, &pErr);
            assert([updatedStates[@"com.anthropic.claudefordesktop"] boolValue] == NO);
            assert([updatedStates[@"com.openai.codex"] boolValue] == NO);
            // Missing owner rejected.
            assert(!sd_tracked_apps_setting_allowed(sampleData, @{ @"com.missing.app": @NO }, &pErr));
            // Malformed plist rejected.
            assert(!sd_tracked_apps_states([@"bad" dataUsingEncoding:NSUTF8StringEncoding], &pErr));

            // Durable native recovery journal round-trip.
            NSURL *jURL = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"sd-journal-%@.json", NSUUID.UUID.UUIDString]]];
            assert(sd_native_journal_load(jURL, &pErr).count == 0);
            NSSet *owned = [NSSet setWithArray:@[@"com.openai.codex", @"anomaly.hex"]];
            assert(sd_native_journal_save(jURL, owned, &pErr));
            assert([sd_native_journal_load(jURL, &pErr) isEqual:owned]);
            assert(sd_native_journal_save(jURL, [NSSet set], &pErr));
            assert(sd_native_journal_load(jURL, &pErr).count == 0);
            [NSFileManager.defaultManager removeItemAtURL:jURL error:nil];
        }

        // Dynamic menu policy: never close & teleport an already-opened native menu.
        assert(sd_service_menu_keep_native(YES, YES));
        assert(!sd_service_menu_keep_native(YES, NO));
        assert(!sd_service_menu_keep_native(NO, YES));
        assert(!sd_service_menu_keep_native(NO, NO));

        // Pure AXShowMenu error classification: timeout/cannotComplete may mean the modal menu opened.
        assert(sd_menubar_classify_show_menu_error(kAXErrorSuccess) == SDAXShowMenuResultTriggered);
        assert(sd_menubar_classify_show_menu_error(kAXErrorCannotComplete) == SDAXShowMenuResultTriggered);
        assert(sd_menubar_classify_show_menu_error(kAXErrorActionUnsupported) == SDAXShowMenuResultFallbackClick);
        assert(sd_menubar_classify_show_menu_error(kAXErrorNotImplemented) == SDAXShowMenuResultFallbackClick);
        assert(sd_menubar_classify_show_menu_error(kAXErrorInvalidUIElement) == SDAXShowMenuResultFailed);

        // Pure service-menu outcome policy (cached vs dynamic native vs static vs fallback).
        assert(sd_service_menu_decide_outcome(YES, YES, YES, YES, NO) == SDServiceMenuOutcomeShowInFolder);
        assert(sd_service_menu_decide_outcome(NO, YES, YES, YES, YES) == SDServiceMenuOutcomeKeepNative);
        assert(sd_service_menu_decide_outcome(NO, YES, YES, YES, NO) == SDServiceMenuOutcomeKeepNative);
        assert(sd_service_menu_decide_outcome(NO, YES, YES, NO, YES) == SDServiceMenuOutcomeKeepNative);
        assert(sd_service_menu_decide_outcome(NO, YES, NO, YES, YES) == SDServiceMenuOutcomeShowInFolder);
        assert(sd_service_menu_decide_outcome(NO, YES, YES, NO, NO) == SDServiceMenuOutcomeFallback);
        assert(sd_service_menu_decide_outcome(NO, NO, YES, YES, NO) == SDServiceMenuOutcomeShowInFolder);
        assert(sd_service_menu_decide_outcome(NO, NO, YES, NO, NO) == SDServiceMenuOutcomeFallback);

        // Thread-safe snapshot -> main-thread NSMenu builder.
        {
            SDServiceMenuItemSnapshot *subChild = [SDServiceMenuItemSnapshot new];
            subChild.title = @"Dark";
            subChild.enabled = YES;
            subChild.checked = YES;
            subChild.path = @[@[@1, @"Appearance"], @[@0, @"Dark"]];

            SDServiceMenuItemSnapshot *openItem = [SDServiceMenuItemSnapshot new];
            openItem.title = @"Open in ChatGPT";
            openItem.enabled = YES;
            openItem.path = @[@[@0, @"Open in ChatGPT"]];

            SDServiceMenuItemSnapshot *appSub = [SDServiceMenuItemSnapshot new];
            appSub.title = @"Appearance";
            appSub.enabled = YES;
            appSub.children = @[subChild];

            SDServiceMenuItemSnapshot *remItem = [SDServiceMenuItemSnapshot new];
            remItem.title = @"Remove";
            remItem.enabled = NO;
            remItem.separatorBefore = YES;
            remItem.path = @[@[@3, @"Remove"]];

            NSMenu *built = sd_service_menu_build_from_snapshots(@[openItem, appSub, remItem], @"com.openai.sky.app", 1234, nil, nil);
            assert(built && built.numberOfItems == 4);
            assert([[built itemAtIndex:0].title isEqual:@"Open in ChatGPT"]);
            assert([built itemAtIndex:0].enabled);
            assert([[built itemAtIndex:1].title isEqual:@"Appearance"]);
            assert([built itemAtIndex:1].submenu.numberOfItems == 1);
            assert([built itemAtIndex:1].submenu.itemArray.firstObject.state == NSControlStateValueOn);
            assert([built itemAtIndex:2].isSeparatorItem);
            assert([[built itemAtIndex:3].title isEqual:@"Remove"]);
            assert(![built itemAtIndex:3].enabled);
            assert(sd_service_menu_build_from_snapshots(@[], @"com.openai.sky.app", 1234, nil, nil) == nil);
        }

        // Async service menu fetch for empty bundleID resolves on main thread to fallback.
        {
            __block BOOL called = NO;
            __block SDServiceMenuOutcome gotOutcome = SDServiceMenuOutcomeShowInFolder;
            __block NSMenu *gotMenu = nil;
            sd_service_menu_fetch_async(@"", 0, YES, nil, ^(SDServiceMenuOutcome outcome, NSMenu *menu) {
                assert(NSThread.isMainThread);
                called = YES;
                gotOutcome = outcome;
                gotMenu = menu;
            });
            NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:1.0];
            while (!called && dl.timeIntervalSinceNow > 0) {
                [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
            }
            assert(called && gotOutcome == SDServiceMenuOutcomeFallback && gotMenu == nil);
        }

        // End-to-end behavioral regression tests via injectable SDServiceMenuPort:
        // Locks down click 1 (keep native + cache), click 2 (instant cache hit in folder),
        // cached dynamic command execution, and native popup without AXMenu items.
        {
            SDServiceMenuPort fakePort = {
                .ownsProcess = fakeOwnsProcess,
                .defaultPID = fakeDefaultPID,
                .statusItem = fakeStatusItem,
                .showMenu = fakeShowMenu,
                .staticMenu = fakeStaticMenu,
                .trackingMenu = fakeTrackingMenu,
                .hasPopupWindow = fakeHasPopupWindow,
                .snapshotMenu = fakeSnapshotMenu,
                .hasLiveChildren = fakeHasLiveChildren,
                .invokePath = fakeInvokePath,
                .cancelMenu = fakeCancelMenu,
                .isCollapsed = fakeIsCollapsed,
                .revealOnly = fakeRevealOnly,
                .collapse = fakeCollapse,
                .revealDelayMs = 10,
            };
            sd_service_menu_set_port_for_testing(&fakePort);

            // 1. Click 1 on uncached dynamic app (like ChatGPT Dot):
            //    Must poll off main thread, keep native menu open (no cancel), and populate cache.
            resetFakeServicePort(NO);
            __block BOOL done = NO;
            __block BOOL finishedCalled = NO;
            __block SDServiceMenuOutcome gotOutcome = SDServiceMenuOutcomeFallback;
            __block NSMenu *gotMenu = nil;
            sd_service_menu_fetch_async(@"com.test.dot", 4242, YES, ^{ finishedCalled = YES; },
                                        ^(SDServiceMenuOutcome outcome, NSMenu *menu) {
                assert(NSThread.isMainThread);
                gotOutcome = outcome;
                gotMenu = menu;
                done = YES;
            });
            NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:2.0];
            while (!done && dl.timeIntervalSinceNow > 0) {
                [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
            }
            assert(done);
            assert(gotOutcome == SDServiceMenuOutcomeKeepNative);
            assert(gotMenu == nil);
            assert(g_fakeShowCount == 1);
            assert(g_fakePollCount >= 3);
            assert(g_fakeCancelCount == 0);
            NSMenu *cachedAfterFirst = sd_cached_service_menu_for_pid(@"com.test.dot", 4242);
            assert(cachedAfterFirst && cachedAfterFirst.numberOfItems == 4);
            assert([[cachedAfterFirst itemAtIndex:0].title isEqual:@"Open in ChatGPT"]);

            // 2. Click 2 on same app: instant cache hit in folder, zero native showMenu/polling.
            resetFakeServicePort(NO);
            done = NO;
            gotOutcome = SDServiceMenuOutcomeFallback;
            gotMenu = nil;
            sd_service_menu_fetch_async(@"com.test.dot", 4242, YES, nil,
                                        ^(SDServiceMenuOutcome outcome, NSMenu *menu) {
                assert(NSThread.isMainThread);
                gotOutcome = outcome;
                gotMenu = menu;
                done = YES;
            });
            assert(done); // Cached hit resolves synchronously on main thread.
            assert(gotOutcome == SDServiceMenuOutcomeShowInFolder);
            assert(gotMenu == cachedAfterFirst);
            assert(g_fakeShowCount == 0 && g_fakePollCount == 0 && g_fakeCancelCount == 0);

            // 3. Clicking a cached dynamic menu item executes off main thread, collapses, and keeps cache.
            resetFakeServicePort(NO);
            finishedCalled = NO;
            NSMenuItem *firstItem = [cachedAfterFirst itemAtIndex:0];
            assert(firstItem.target && firstItem.action);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            [firstItem.target performSelector:firstItem.action withObject:firstItem];
#pragma clang diagnostic pop
            dl = [NSDate dateWithTimeIntervalSinceNow:2.0];
            while (!finishedCalled && dl.timeIntervalSinceNow > 0) {
                [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
            }
            assert(finishedCalled);
            assert([g_fakeRevealedBundle isEqual:@"com.test.dot"]);
            assert(g_fakeShowCount == 1 && g_fakePollCount >= 3);
            assert(g_fakeInvokeCount == 1);
            NSArray *expectedPath = @[@[@0, @"Open in ChatGPT"]];
            assert([g_fakeInvokedPath isEqual:expectedPath]);
            assert(g_fakeCollapseCount == 1 && g_fakeCancelCount == 0);
            assert(sd_cached_service_menu_for_pid(@"com.test.dot", 4242) == cachedAfterFirst);

            // 4. Native popup without AXMenu items still resolves to KeepNative (never killed).
            resetFakeServicePort(YES);
            done = NO;
            gotOutcome = SDServiceMenuOutcomeFallback;
            sd_service_menu_fetch_async(@"com.test.popover", 4243, YES, nil,
                                        ^(SDServiceMenuOutcome outcome, NSMenu *menu) {
                assert(NSThread.isMainThread);
                gotOutcome = outcome;
                gotMenu = menu;
                done = YES;
            });
            dl = [NSDate dateWithTimeIntervalSinceNow:2.0];
            while (!done && dl.timeIntervalSinceNow > 0) {
                [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
            }
            assert(done);
            assert(gotOutcome == SDServiceMenuOutcomeKeepNative);
            assert(gotMenu == nil);
            assert(g_fakeCancelCount == 0);

            sd_forget_service_menu(@"com.test.dot", 4242);
            sd_forget_service_menu(@"com.test.popover", 4243);
            sd_service_menu_set_port_for_testing(NULL);
        }

        // Multi-instance labels & TrayIconTemplate fallback.
        assert([sd_instance_label_for_pid(0, @"Claude", 0, 1) isEqual:@"Claude"]);
        assert([sd_instance_label_for_pid(0, @"Claude", 1, 2) isEqual:@"Claude #2"]);
        if ([NSFileManager.defaultManager fileExistsAtPath:@"/Applications/Claude.app/Contents/Resources/TrayIconTemplate.png"]) {
            NSImage *tray = sd_bundle_tray_template_icon(@"/Applications/Claude.app");
            assert(tray && tray.isTemplate);
        }

        BOOL hider = sd_menubar_hider_supported();
        printf("menubar hider supported (macOS 27+): %d\n", hider);
        assert(sd_menubar_apply_hidden_bundles([NSSet set]) == YES);

        if (AXIsProcessTrusted()) {
            // Test AXExtrasMenuBar discovery + AXPress on our own fixture NSStatusItem only.
            NSStatusItem *item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
            item.button.title = @"SDT";
            SDTestStatusTarget *target = [SDTestStatusTarget new];
            item.button.target = target;
            item.button.action = @selector(ping:);
            BOOL opened = NO;
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:1.5];
            while (!opened && deadline.timeIntervalSinceNow > 0) {
                [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
                opened = sd_menubar_open_item(@"", getpid());
            }
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];
            [NSStatusBar.systemStatusBar removeStatusItem:item];
            if (opened) {
                printf("AXPress own NSStatusItem: opened=%d clicked=%d\n", opened, target.clicked);
                assert(target.clicked);
            } else {
                // On macOS 27 an active MBAssessmentModeAssertion from another app
                // hides unbundled test binaries from AXExtrasMenuBar.
                puts("AXPress own NSStatusItem skipped (suppressed by active menu bar assessment mode)");
            }

            NSArray *running = sd_menubar_running_items();
            printf("running menu bar apps discovered: %lu\n", (unsigned long)running.count);
        } else {
            puts("AX not granted; skipped live AXPress check");
        }

        // Persistent disk cache for Live icons preserves template vs color mode & rejects bad IDs
        NSURL *iconTmp = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        NSImage *tmplImg = [NSImage imageWithSize:NSMakeSize(22, 22) flipped:NO drawingHandler:^BOOL(NSRect r) {
            [NSColor.blackColor setFill];
            NSRectFill(NSInsetRect(r, 4, 4));
            return YES;
        }];
        tmplImg.template = YES;
        NSImage *colorImg = [NSImage imageWithSize:NSMakeSize(22, 22) flipped:NO drawingHandler:^BOOL(NSRect r) {
            [NSColor.orangeColor setFill];
            NSRectFill(r);
            return YES;
        }];
        colorImg.template = NO;
        assert(sd_save_cached_menubar_icon(@"com.example.tmpl", tmplImg, iconTmp));
        assert(sd_save_cached_menubar_icon(@"com.example.color", colorImg, iconTmp));
        assert(!sd_save_cached_menubar_icon(@"../escape", colorImg, iconTmp));
        assert(!sd_save_cached_menubar_icon(@"", colorImg, iconTmp));
        NSDictionary *loadedIcons = sd_load_cached_menubar_icons([NSSet setWithArray:@[@"com.example.tmpl", @"com.example.color", @"com.example.missing"]], iconTmp);
        assert(loadedIcons.count == 2);
        NSImage *lTmpl = loadedIcons[@"com.example.tmpl"];
        NSImage *lColor = loadedIcons[@"com.example.color"];
        assert(lTmpl && lTmpl.isTemplate);
        assert(lColor && !lColor.isTemplate);
        // Updating template <-> color replaces the previous variant cleanly
        assert(sd_save_cached_menubar_icon(@"com.example.tmpl", colorImg, iconTmp));
        NSDictionary *reloadedIcons = sd_load_cached_menubar_icons([NSSet setWithObject:@"com.example.tmpl"], iconTmp);
        assert(reloadedIcons[@"com.example.tmpl"] && !((NSImage *)reloadedIcons[@"com.example.tmpl"]).isTemplate);
        // Verify SD_ICON_CACHE_DIR isolates tests from the real user icon_cache directory
        setenv("SD_ICON_CACHE_DIR", iconTmp.path.UTF8String, 1);
        assert([sd_default_icon_cache_directory().path isEqual:iconTmp.path]);
        unsetenv("SD_ICON_CACHE_DIR");
        [NSFileManager.defaultManager removeItemAtURL:iconTmp error:nil];

        sd_menubar_restore_all();
        puts("menubar_tests: ok");
    }
    return 0;
}
